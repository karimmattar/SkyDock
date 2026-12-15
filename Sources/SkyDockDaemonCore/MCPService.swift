import Foundation
import SkyDockKit

/// The MCP side of the hub:
///
/// * **Injection**: turns a chat's MCP profile into the servers its agent gets on
///   `session/new` / `session/load`, with programs resolved to absolute paths and secrets
///   filled in from the Keychain.
/// * **SkyDock's own MCP server** (Streamable HTTP on 127.0.0.1): tools to list, start and
///   delete chats, hand tasks to another provider, run automations and notify the notch. Each
///   chat's agent gets its own token, so a call always carries the chat it came from.
final class MCPService: SkyDockMCPBackend, @unchecked Sendable {
    static let tokenSecret = "skydock.mcp.token"
    static let portKey = "mcp.port"
    static let serverName = "skydock"
    /// Chats an agent may start through the tools, per caller, in `rateWindow`.
    static let rateLimit = 12
    static let rateWindow: TimeInterval = 600
    /// How deep agents may dispatch to agents (a dispatched chat dispatching once more).
    static let maxDepth = 2

    let store: Store
    let secrets: SecretStore
    let environment: EnvironmentResolver
    let sessions: SessionManager
    let bus: EventBus
    /// Runs an automation now: (id or name, input, trigger) → run id. Set by the daemon.
    var runAutomation: ((String, String?, String) async throws -> String)?
    /// Extra routes served on the same port (webhooks): path prefix → handler.
    var extraRoutes: [String: (HTTPRequest) async -> HTTPResponse] = [:]
    /// The program agents start for the stdio bridge (this daemon: `skydockd mcp-stdio`).
    let bridgeCommand: [String]

    private let lock = NSLock()
    private var tokens: [String: String] = [:]      // token → chat id
    private var chatTokens: [String: String] = [:]  // chat id → token
    private var recentCreations: [String: [Date]] = [:]
    private var recentNotifications: [Date] = []
    private var server: HTTPServer?
    private(set) var masterToken = ""

    init(store: Store, secrets: SecretStore, environment: EnvironmentResolver, sessions: SessionManager, bus: EventBus,
         bridgeCommand: [String]) {
        self.store = store
        self.secrets = secrets
        self.environment = environment
        self.sessions = sessions
        self.bus = bus
        self.bridgeCommand = bridgeCommand
    }

    // MARK: Server

    var port: UInt16 { lock.locked { server?.port ?? 0 } }
    var url: String? { port == 0 ? nil : "http://127.0.0.1:\(port)/mcp" }

    /// Starts the HTTP endpoint, on the port it had last time when that's free.
    func start() throws {
        if let existing = secrets.secret(Self.tokenSecret), existing.count >= 32 {
            masterToken = existing
        } else {
            masterToken = randomToken()
            try? secrets.setSecret(masterToken, for: Self.tokenSecret)
        }
        let previous = (try? store.value(Self.portKey)).flatMap { UInt16($0) } ?? 0
        var started: HTTPServer?
        for candidate in [previous, 0] where started == nil {
            let server = HTTPServer(host: "127.0.0.1", port: candidate) { [weak self] request, respond in
                guard let self else { respond(.text(503, "Stopping")); return }
                Task { respond(await self.route(request)) }
            }
            do {
                try server.start()
                started = server
            } catch {
                if candidate == 0 { throw error }
            }
        }
        guard let started else { return }
        lock.locked { server = started }
        try? store.setValue(String(started.port), for: Self.portKey)
    }

    func stop() {
        lock.locked {
            server?.stop()
            server = nil
        }
    }

    func rotateToken() {
        masterToken = randomToken()
        try? secrets.setSecret(masterToken, for: Self.tokenSecret)
    }

    func route(_ request: HTTPRequest) async -> HTTPResponse {
        if request.path == "/mcp" || request.path == "/mcp/" {
            return await MCPHTTPEndpoint.handle(request, port: port, authenticate: { [weak self] token in
                self?.caller(forToken: token, transport: "http")
            }, backend: self, appVersion: SkyDockInfo.version)
        }
        for (prefix, handler) in extraRoutes where request.path.hasPrefix(prefix) {
            return await handler(request)
        }
        return .text(404, "Not found")
    }

    // MARK: Tokens

    /// The token a chat's agent uses (made on first use, kept while the daemon runs).
    func token(forChat chatID: String) -> String {
        lock.locked {
            if let existing = chatTokens[chatID] { return existing }
            let token = "sdc_" + randomToken()
            chatTokens[chatID] = token
            tokens[token] = chatID
            return token
        }
    }

    func forgetToken(forChat chatID: String) {
        lock.locked {
            if let token = chatTokens.removeValue(forKey: chatID) { tokens[token] = nil }
        }
    }

    /// Who a token belongs to: a chat, or outside tools (the main token). Nil when unknown.
    func caller(forToken token: String, transport: String) -> MCPCaller? {
        if !masterToken.isEmpty, MCPHTTPEndpoint.constantTimeEquals(token, masterToken) {
            return MCPCaller(chatID: nil, transport: transport)
        }
        let chatID = lock.locked { tokens[token] }
        return chatID.map { MCPCaller(chatID: $0, transport: transport) }
    }

    // MARK: Injection (state queue)

    /// The servers to hand a chat's agent.
    func servers(for chat: ChatSession, agent: ACP.AgentInfo) -> [ACP.ResolvedMCPServer] {
        let profile = chat.mcpProfileID.flatMap { try? store.mcpProfile(id: $0) } ?? (try? store.defaultMCPProfile())
        guard let profile else { return [] }
        let configured = (try? store.mcpServers()) ?? []
        var result: [ACP.ResolvedMCPServer] = []
        let path = environment.path
        for id in profile.serverIDs {
            guard let server = configured.first(where: { $0.id == id }), server.enabled,
                  server.name != Self.serverName else { continue }
            switch server.transport {
            case .stdio:
                guard let command = server.command?.trimmingCharacters(in: .whitespaces), !command.isEmpty,
                      let resolved = command.hasPrefix("/") ? command : LoginEnvironment.resolve(command, path: path) else {
                    sessions.chat(chat.id, noted: .info, payload: [
                        "message": .string("The MCP server “\(server.name)” was left out: its program wasn't found."),
                    ])
                    continue
                }
                var env = server.env.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
                for (name, secret) in server.secretEnv.sorted(by: { $0.key < $1.key }) {
                    if let value = secrets.secret(secret) { env.append((name, value)) }
                }
                // Programs like npx need the person's PATH to find node.
                if !env.contains(where: { $0.0 == "PATH" }) { env.append(("PATH", path)) }
                result.append(.stdio(name: server.name, command: resolved, args: server.args, env: env))
            case .http:
                guard let url = server.url else { continue }
                guard agent.mcpHTTP else {
                    sessions.chat(chat.id, noted: .info, payload: [
                        "message": .string("\(chat.provider.agentName) can't use web MCP servers, so “\(server.name)” was left out."),
                    ])
                    continue
                }
                var headers = server.headers.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
                for (name, secret) in server.secretHeaders.sorted(by: { $0.key < $1.key }) {
                    if let value = secrets.secret(secret) { headers.append((name, value)) }
                }
                result.append(.http(name: server.name, url: url, headers: headers))
            }
        }
        if profile.includeSkyDockTools {
            let token = token(forChat: chat.id)
            if agent.mcpHTTP, let url {
                result.append(.http(name: Self.serverName, url: url, headers: [("Authorization", "Bearer \(token)")]))
            } else if let program = bridgeCommand.first {
                result.append(.stdio(name: Self.serverName, command: program, args: Array(bridgeCommand.dropFirst()),
                                     env: [("SKYDOCK_MCP_TOKEN", token),
                                           ("SKYDOCK_DAEMON_SOCKET", SkyDockHome.socketPath())]))
            }
        }
        return result
    }

    // MARK: Stdio bridge

    /// One MCP message relayed by the stdio bridge over the daemon socket. The bridge passes the
    /// chat token it was started with; without one the caller is an outside tool (same user,
    /// checked by the socket).
    func handleBridged(_ message: JSONValue, token: String?) async -> JSONValue? {
        let who: MCPCaller
        if let token, !token.isEmpty {
            guard let known = self.caller(forToken: token, transport: "stdio") else {
                return JSONRPCMessage.errorResponse(id: JSONRPCMessage.parse(message)?.id,
                                                    error: JSONRPCError(code: -32001, message: "Unknown SkyDock token")).json
            }
            who = known
        } else {
            who = MCPCaller(chatID: nil, transport: "stdio")
        }
        return await SkyDockMCP.handle(message, caller: who, backend: self, appVersion: SkyDockInfo.version)
    }

    // MARK: Tools

    func callTool(_ name: String, arguments: JSONValue, caller: MCPCaller) async -> MCPToolOutput {
        do {
            switch name {
            case "skydock_list_chats": return try await listChats(arguments)
            case "skydock_get_chat": return try await getChat(arguments)
            case "skydock_create_chat": return try await createChat(arguments, caller: caller, dispatch: false)
            case "skydock_dispatch_task": return try await createChat(arguments, caller: caller, dispatch: true)
            case "skydock_delete_chat": return try await deleteChat(arguments, caller: caller)
            case "skydock_run_automation": return try await runAutomationTool(arguments)
            case "skydock_notify_island": return notify(arguments, caller: caller)
            default: return .failure("Unknown tool \(name)")
            }
        } catch let error as AgentError {
            return .failure(error.description)
        } catch {
            return .failure("\(error)")
        }
    }

    static func chatSummary(_ chat: ChatSession) -> JSONValue {
        .object(dropNils: [
            ("chat_id", .string(chat.id)), ("title", .string(chat.title)), ("provider", .string(chat.provider.rawValue)),
            ("status", .string(chat.status.rawValue)), ("workspace_path", .string(chat.workspacePath)),
            ("model", chat.model.map(JSONValue.string)), ("origin", .string(chat.origin.rawValue)), ("last_message", chat.lastMessage.map(JSONValue.string)),
            ("updated_at", .string(ISO8601DateFormatter().string(from: chat.updatedAt))),
        ])
    }

    private func listChats(_ args: JSONValue) async throws -> MCPToolOutput {
        let limit = min(100, max(1, args["limit"]?.intValue ?? 20))
        let provider = args["provider"]?.stringValue.flatMap(AgentProvider.init(loose:))
        let query = args["query"]?.stringValue
        let chats = try await DaemonQueue.run { try self.store.sessions(query: query, provider: provider, limit: limit) }
        let lines = chats.map { "\($0.id)  \($0.provider.displayName) · \($0.projectName) · \($0.status.rawValue) — \($0.title)" }
        return MCPToolOutput(text: lines.isEmpty ? "No chats." : lines.joined(separator: "\n"),
                             structured: ["chats": .array(chats.map(Self.chatSummary))])
    }

    private func getChat(_ args: JSONValue) async throws -> MCPToolOutput {
        guard let id = args["chat_id"]?.stringValue else { return .failure("chat_id is required") }
        let limit = min(200, max(1, args["max_events"]?.intValue ?? 40))
        let (chat, events): (ChatSession?, [SessionEvent]) = try await DaemonQueue.run {
            (try self.store.session(id: id), try self.store.recentEvents(sessionID: id, limit: limit))
        }
        guard let chat else { return .failure("No chat with id \(id)") }
        var lines = ["\(chat.title) — \(chat.provider.displayName) in \(chat.workspacePath) (\(chat.status.rawValue))"]
        for event in events {
            switch event.kind {
            case .userPrompt: lines.append("User: " + (event.text ?? ""))
            case .textChunk: lines.append("Assistant: " + (event.text ?? ""))
            case .toolCall: lines.append("Tool: " + (event.payload["title"]?.stringValue ?? "call"))
            case .error: lines.append("Error: " + (event.text ?? ""))
            case .turnEnd: lines.append("(turn ended: \(event.payload["stopReason"]?.stringValue ?? "end_turn"))")
            default: continue
            }
        }
        let structuredEvents: [JSONValue] = events.map {
            ["seq": JSONValue($0.seq), "kind": .string($0.kind.rawValue), "payload": $0.payload]
        }
        return MCPToolOutput(text: lines.joined(separator: "\n"),
                             structured: Self.chatSummary(chat).setting("events", to: .array(structuredEvents)))
    }

    /// How many dispatch hops led to this chat.
    func depth(of chatID: String?) -> Int {
        var depth = 0
        var current = chatID
        var seen = Set<String>()
        while let id = current, !seen.contains(id), let chat = try? store.session(id: id), chat.origin == .mcp {
            seen.insert(id)
            depth += 1
            current = chat.parentID
        }
        return depth
    }

    private func allowCreation(by caller: MCPCaller) -> Bool {
        let key = caller.chatID ?? "outside"
        let now = Date()
        return lock.locked {
            var recent = (recentCreations[key] ?? []).filter { now.timeIntervalSince($0) < Self.rateWindow }
            guard recent.count < Self.rateLimit else { return false }
            recent.append(now)
            recentCreations[key] = recent
            return true
        }
    }

    private func createChat(_ args: JSONValue, caller: MCPCaller, dispatch: Bool) async throws -> MCPToolOutput {
        guard let provider = args["provider"]?.stringValue.flatMap(AgentProvider.init(loose:)) else {
            return .failure("provider must be claude, gpt or gemini")
        }
        let prompt = args["prompt"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if dispatch, prompt.isEmpty { return .failure("prompt is required") }
        let parent = try await DaemonQueue.run { try caller.chatID.flatMap { try self.store.session(id: $0) } }
        let depth = await DaemonQueue.run { self.depth(of: caller.chatID) }
        guard depth < Self.maxDepth else {
            return .failure("This chat was itself started by an agent; SkyDock doesn't let it start more (limit \(Self.maxDepth)).")
        }
        guard allowCreation(by: caller) else {
            return .failure("Too many chats started through SkyDock in the last \(Int(Self.rateWindow / 60)) minutes. Try again later.")
        }
        guard let workspace = args["workspace_path"]?.stringValue ?? parent?.workspacePath, workspace.hasPrefix("/") else {
            return .failure("workspace_path must be an absolute folder path")
        }
        let mode = ProviderCatalog.capMode(args["permission_mode"]?.stringValue, provider: provider,
                                           parentMode: parent?.permissionMode, parentProvider: parent?.provider)
        let given = args["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = given.flatMap { $0.isEmpty ? nil : Format.summarize($0, limit: 80) }
        let requestedModel = args["model"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chat = ChatSession(title: title ?? (prompt.isEmpty ? "New chat" : ChatSession.title(fromPrompt: prompt)),
                               provider: provider, workspacePath: WorkspacePolicy.resolved(workspace),
                               permissionMode: mode, mcpProfileID: parent?.mcpProfileID, origin: .mcp, parentID: parent?.id,
                               customTitle: title != nil)
        let created = try await DaemonQueue.run { () -> ChatSession in
            var chat = chat
            chat.model = requestedModel.flatMap { $0.isEmpty ? nil : $0 } ?? (try? self.store.providerSettings(provider))?.defaultModel
            let created = try self.sessions.create(chat)
            if !prompt.isEmpty { try self.sessions.startTurn(chatID: created.id, text: prompt, attachments: []) }
            return created
        }
        let wait = dispatch ? min(600, max(0, args["wait_seconds"]?.intValue ?? 0)) : 0
        if wait > 0 {
            if let result = await sessions.waitForTurn(chatID: created.id, timeout: TimeInterval(wait)) {
                let text = result.error.map { "The task failed: \($0)" } ?? result.answer ?? "(No answer text.)"
                return MCPToolOutput(text: text, structured: [
                    "chat_id": .string(created.id), "status": .string(result.error == nil ? "finished" : "error"),
                    "stop_reason": .string(result.stopReason), "answer": result.answer.map(JSONValue.string) ?? .null,
                ], isError: result.error != nil)
            }
            return MCPToolOutput(text: "Still working after \(wait) seconds. Follow it with skydock_get_chat (chat_id \(created.id)).",
                                 structured: ["chat_id": .string(created.id), "status": "running"])
        }
        let note = mode != args["permission_mode"]?.stringValue && args["permission_mode"] != nil
            ? " It runs in “\(mode)” mode, which is as far as your own chat's permissions go." : ""
        return MCPToolOutput(text: "Started chat \(created.id) with \(provider.displayName) in \(created.workspacePath).\(note)",
                             structured: ["chat_id": .string(created.id), "permission_mode": .string(mode),
                                          "status": .string(prompt.isEmpty ? "idle" : "running")])
    }

    private func deleteChat(_ args: JSONValue, caller: MCPCaller) async throws -> MCPToolOutput {
        guard let id = args["chat_id"]?.stringValue else { return .failure("chat_id is required") }
        let chat = try await DaemonQueue.run { try self.store.session(id: id) }
        guard let chat else { return .failure("No chat with id \(id)") }
        guard chat.origin == .mcp else {
            return .failure("That chat was started by a person; only chats started through these tools can be deleted here.")
        }
        guard id != caller.chatID else { return .failure("A chat can't delete itself.") }
        try await DaemonQueue.run { try self.sessions.delete(chatID: id) }
        forgetToken(forChat: id)
        return MCPToolOutput(text: "Deleted chat \(id).", structured: ["deleted": .string(id)])
    }

    private func runAutomationTool(_ args: JSONValue) async throws -> MCPToolOutput {
        guard let reference = args["automation"]?.stringValue else { return .failure("automation is required") }
        guard let runAutomation else { return .failure("Automations aren't available.") }
        let runID = try await runAutomation(reference, args["input"]?.stringValue, "mcp")
        return MCPToolOutput(text: "Started the automation (run \(runID)).", structured: ["run_id": .string(runID)])
    }

    private func notify(_ args: JSONValue, caller: MCPCaller) -> MCPToolOutput {
        let title = Format.summarize(args["title"]?.stringValue ?? "", limit: 80)
        guard !title.isEmpty else { return .failure("title is required") }
        let now = Date()
        let allowed = lock.locked { () -> Bool in
            recentNotifications = recentNotifications.filter { now.timeIntervalSince($0) < 60 }
            guard recentNotifications.count < 20 else { return false }
            recentNotifications.append(now)
            return true
        }
        guard allowed else { return .failure("Too many notifications in the last minute.") }
        let style = ["info", "success", "warning", "error"].contains(args["style"]?.stringValue ?? "")
            ? args["style"]!.stringValue! : "info"
        bus.publish(DaemonEventType.notify, .object(dropNils: [
            ("title", .string(title)),
            ("body", args["body"]?.stringValue.map { .string(Format.summarize($0, limit: 200)) }),
            ("style", .string(style)),
            ("sessionID", caller.chatID.map(JSONValue.string)),
        ]))
        return MCPToolOutput(text: "Shown in the notch.")
    }
}

extension NSLock {
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
