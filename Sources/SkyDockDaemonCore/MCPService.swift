import Foundation
import SkyDockKit

/// The MCP side of the hub:
///
/// * **Injection**: turns a chat's MCP profile into the servers its agent gets on
///   `session/new` / `session/load`, with programs resolved to absolute paths and secrets
///   filled in from the Keychain.
/// * **SkyDock's own MCP server** (Streamable HTTP on 127.0.0.1): tools to list, start and
///   delete chats, hand tasks to another provider, share notes and artifacts, run automations
///   and notify the notch. Each chat's agent gets its own token, so a call always carries the
///   chat it came from, and what it can see and change is bound to that chat:
///   - it lists and reads only related chats (same task or folder, or ones it started);
///   - it deletes only chats it started;
///   - it starts chats only inside its own folder, and never more than its own permissions;
///   - chats automations run (nobody is watching) can't start chats or automations.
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
    let context: ContextService
    /// The daemon's socket, for the stdio bridge.
    let socketPath: String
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
    private var currentMasterToken = ""

    /// The token outside tools use. Read on the HTTP server's threads, so behind the lock.
    var masterToken: String { lock.locked { currentMasterToken } }

    init(store: Store, secrets: SecretStore, environment: EnvironmentResolver, sessions: SessionManager, bus: EventBus,
         context: ContextService, bridgeCommand: [String], socketPath: String) {
        self.store = store
        self.secrets = secrets
        self.environment = environment
        self.sessions = sessions
        self.bus = bus
        self.context = context
        self.bridgeCommand = bridgeCommand
        self.socketPath = socketPath
    }

    // MARK: Server

    var port: UInt16 { lock.locked { server?.port ?? 0 } }
    var url: String? { port == 0 ? nil : "http://127.0.0.1:\(port)/mcp" }

    /// Starts the HTTP endpoint, on the port it had last time when that's free.
    func start() throws {
        if let existing = secrets.secret(Self.tokenSecret), existing.count >= 32 {
            lock.locked { currentMasterToken = existing }
        } else {
            let fresh = randomToken()
            lock.locked { currentMasterToken = fresh }
            try? secrets.setSecret(fresh, for: Self.tokenSecret)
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
        let fresh = randomToken()
        lock.locked { currentMasterToken = fresh }
        try? secrets.setSecret(fresh, for: Self.tokenSecret)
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
        let (master, chatID) = lock.locked { (currentMasterToken, tokens[token]) }
        if !master.isEmpty, MCPHTTPEndpoint.constantTimeEquals(token, master) {
            return MCPCaller(chatID: nil, transport: transport)
        }
        return chatID.map { MCPCaller(chatID: $0, transport: transport) }
    }

    // MARK: Injection (state queue)

    /// The servers to hand a chat's agent.
    func servers(for chat: ChatSession, agent: ACP.AgentInfo) -> [ACP.ResolvedMCPServer] {
        let profile = chat.mcpProfileID.flatMap { try? store.mcpProfile(id: $0) } ?? (try? store.defaultMCPProfile())
        return servers(for: chat, profile: profile, webServers: agent.mcpHTTP, includeSkyDock: true)
    }

    /// The servers a chat with a model through the gateway uses: only the profile chosen for it
    /// (none by default), and never SkyDock's own tools, which are scoped to a folder.
    func toolServers(forGatewayChat chat: ChatSession) -> [ACP.ResolvedMCPServer] {
        guard let id = chat.mcpProfileID, let profile = try? store.mcpProfile(id: id) else { return [] }
        return servers(for: chat, profile: profile, webServers: true, includeSkyDock: false)
    }

    private func servers(for chat: ChatSession, profile: MCPProfile?, webServers: Bool, includeSkyDock: Bool) -> [ACP.ResolvedMCPServer] {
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
                // Only the person's own secrets: never a provider's API key or SkyDock's tokens.
                for (name, secret) in server.secretEnv.sorted(by: { $0.key < $1.key })
                where MCPServerConfig.isUserSecretName(secret) {
                    if let value = secrets.secret(secret) { env.append((name, value)) }
                }
                // Programs like npx need the person's PATH to find node.
                if !env.contains(where: { $0.0 == "PATH" }) { env.append(("PATH", path)) }
                result.append(.stdio(name: server.name, command: resolved, args: server.args, env: env))
            case .http:
                guard let url = server.url else { continue }
                guard webServers else {
                    sessions.chat(chat.id, noted: .info, payload: [
                        "message": .string("\(chat.provider.agentName) can't use web MCP servers, so “\(server.name)” was left out."),
                    ])
                    continue
                }
                var headers = server.headers.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
                for (name, secret) in server.secretHeaders.sorted(by: { $0.key < $1.key })
                where MCPServerConfig.isUserSecretName(secret) {
                    if let value = secrets.secret(secret) { headers.append((name, value)) }
                }
                result.append(.http(name: server.name, url: url, headers: headers))
            }
        }
        if includeSkyDock, profile.includeSkyDockTools {
            let token = token(forChat: chat.id)
            if webServers, let url {
                result.append(.http(name: Self.serverName, url: url, headers: [("Authorization", "Bearer \(token)")]))
            } else if let program = bridgeCommand.first {
                result.append(.stdio(name: Self.serverName, command: program, args: Array(bridgeCommand.dropFirst()),
                                     env: [("SKYDOCK_MCP_TOKEN", token), ("SKYDOCK_DAEMON_SOCKET", socketPath)]))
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
            // Nobody watches an automation's chat: it can't start more agents or automations.
            let starts = ["skydock_create_chat", "skydock_dispatch_task", "skydock_run_automation", "skydock_delete_chat"]
            if starts.contains(name), let chatID = caller.chatID, await DaemonQueue.run({ self.sessions.isUnattended(chatID) }) {
                return .failure("Automation runs can't start or delete chats or run automations. Report what's needed instead.")
            }
            switch name {
            case "skydock_list_chats": return try await listChats(arguments, caller: caller)
            case "skydock_get_chat": return try await getChat(arguments, caller: caller)
            case "skydock_create_chat": return try await createChat(arguments, caller: caller, dispatch: false)
            case "skydock_dispatch_task": return try await createChat(arguments, caller: caller, dispatch: true)
            case "skydock_delete_chat": return try await deleteChat(arguments, caller: caller)
            case "skydock_run_automation": return try await runAutomationTool(arguments, caller: caller)
            case "skydock_notify_island": return notify(arguments, caller: caller)
            case "skydock_memory_search", "skydock_memory_list", "skydock_memory_write", "skydock_memory_delete",
                 "skydock_artifact_put", "skydock_artifact_get", "skydock_artifact_list":
                return try await contextTool(name, arguments, caller: caller)
            default: return .failure("Unknown tool \(name)")
            }
        } catch let error as AgentError {
            return .failure(error.description)
        } catch let error as LocalizedError {
            return .failure(error.errorDescription ?? "\(error)")
        } catch {
            return .failure("\(error)")
        }
    }

    // MARK: Resources

    func resources(caller: MCPCaller) async -> [MCPResource] {
        await DaemonQueue.run { self.context.resources(for: self.context.reach(chatID: caller.chatID)) }
    }

    func readResource(_ uri: String, caller: MCPCaller) async -> String? {
        await DaemonQueue.run { self.context.readResource(uri, reach: self.context.reach(chatID: caller.chatID)) }
    }

    static func chatSummary(_ chat: ChatSession) -> JSONValue {
        .object(dropNils: [
            ("chat_id", .string(chat.id)), ("title", .string(chat.title)), ("provider", .string(chat.provider.rawValue)),
            ("status", .string(chat.status.rawValue)), ("workspace_path", .string(chat.workspacePath)),
            ("model", chat.model.map(JSONValue.string)), ("origin", .string(chat.origin.rawValue)), ("last_message", chat.lastMessage.map(JSONValue.string)),
            ("updated_at", .string(ISO8601DateFormatter().string(from: chat.updatedAt))),
        ])
    }

    /// The calling agent's chat, or nil for outside tools (which see everything).
    private func callerChat(_ caller: MCPCaller) async -> ChatSession? {
        guard let chatID = caller.chatID else { return nil }
        return await DaemonQueue.run { try? self.store.session(id: chatID) }
    }

    private func listChats(_ args: JSONValue, caller: MCPCaller) async throws -> MCPToolOutput {
        let limit = min(100, max(1, args["limit"]?.intValue ?? 20))
        let provider = args["provider"]?.stringValue.flatMap(AgentProvider.init(loose:))
        let query = args["query"]?.stringValue
        let callerChat = await callerChat(caller)
        if caller.chatID != nil, callerChat == nil { return .failure("Your chat no longer exists.") }
        let chats = try await DaemonQueue.run { () -> [ChatSession] in
            guard let callerChat else { return try self.store.sessions(query: query, provider: provider, limit: limit) }
            return try self.store.sessions(query: query, provider: provider, limit: 500)
                .filter { self.context.isRelated($0, to: callerChat) }.prefix(limit).map { $0 }
        }
        let lines = chats.map { "\($0.id)  \($0.agentName) · \($0.projectName) · \($0.status.rawValue) — \($0.title)" }
        return MCPToolOutput(text: lines.isEmpty ? "No chats." : lines.joined(separator: "\n"),
                             structured: ["chats": .array(chats.map(Self.chatSummary))])
    }

    private func getChat(_ args: JSONValue, caller: MCPCaller) async throws -> MCPToolOutput {
        guard let id = args["chat_id"]?.stringValue else { return .failure("chat_id is required") }
        let limit = min(200, max(1, args["max_events"]?.intValue ?? 40))
        let callerChat = await callerChat(caller)
        if caller.chatID != nil, callerChat == nil { return .failure("Your chat no longer exists.") }
        let (chat, events): (ChatSession?, [SessionEvent]) = try await DaemonQueue.run {
            guard let chat = try self.store.session(id: id),
                  callerChat.map({ self.context.isRelated(chat, to: $0) }) ?? true else { return (nil, []) }
            return (chat, try self.store.recentEvents(sessionID: id, limit: limit))
        }
        // The same answer for chats that don't exist and ones this chat can't see.
        guard let chat else { return .failure("No chat with id \(id) that you can read") }
        var lines = ["\(chat.title) — \(chat.agentName) in \(chat.workspacePath) (\(chat.status.rawValue))"]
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
            return .failure("provider must be claude, gpt, gemini or antigravity")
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
        if caller.chatID != nil, parent == nil { return .failure("Your chat no longer exists.") }
        guard let workspace = args["workspace_path"]?.stringValue ?? parent?.workspacePath, workspace.hasPrefix("/") else {
            return .failure("workspace_path must be an absolute folder path")
        }
        // An agent works on its own folder: what it starts can't reach outside it.
        if let parent, !WorkspacePolicy.contains(root: WorkspacePolicy.resolved(parent.workspacePath),
                                                 path: WorkspacePolicy.resolved(workspace)) {
            return .failure("workspace_path must be inside your own chat's folder (\(parent.workspacePath)).")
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
            // A dispatched task shares its parent's task: the same notes and artifacts.
            if dispatch, let parent { chat.taskID = try self.context.ensureTask(for: parent.id) }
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
        if let callerID = caller.chatID, await !DaemonQueue.run({ self.context.isDescendant(id, of: callerID) }) {
            return .failure("You can only delete chats you started.")
        }
        try await DaemonQueue.run { try self.sessions.delete(chatID: id) }
        forgetToken(forChat: id)
        return MCPToolOutput(text: "Deleted chat \(id).", structured: ["deleted": .string(id)])
    }

    private func runAutomationTool(_ args: JSONValue, caller: MCPCaller) async throws -> MCPToolOutput {
        guard let reference = args["automation"]?.stringValue else { return .failure("automation is required") }
        guard let runAutomation else { return .failure("Automations aren't available.") }
        let depth = await DaemonQueue.run { self.depth(of: caller.chatID) }
        guard depth < Self.maxDepth else {
            return .failure("This chat was itself started by an agent; it can't run automations.")
        }
        guard allowCreation(by: caller) else {
            return .failure("Too many chats and runs started through SkyDock in the last \(Int(Self.rateWindow / 60)) minutes. Try again later.")
        }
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

// MARK: - Shared context tools

extension MCPService {
    static func memoryJSON(_ m: MemoryEntry) -> JSONValue {
        .object(dropNils: [
            ("memory_id", .string(m.id)), ("scope", .string(m.scope.rawValue)), ("key", .string(m.key)),
            ("content", .string(m.content)), ("tags", .array(m.tags.map(JSONValue.string))),
            ("source", .string(m.source)), ("pinned", .bool(m.pinned)), ("version", JSONValue(m.version)),
            ("updated_at", .string(ISO8601DateFormatter().string(from: m.updatedAt))),
        ])
    }

    static func artifactJSON(_ a: ArtifactRecord) -> JSONValue {
        [
            "artifact_id": .string(a.id), "scope": .string(a.scope.rawValue), "name": .string(a.name),
            "kind": .string(a.kind), "mime_type": .string(a.mimeType), "summary": .string(a.summary),
            "size_bytes": JSONValue(a.sizeBytes), "line_count": JSONValue(a.lineCount), "source": .string(a.source),
            "created_at": .string(ISO8601DateFormatter().string(from: a.createdAt)),
        ]
    }

    /// Memory and artifact tools. Agents' calls are bound to their chat's task and folder;
    /// outside tools name a folder with `workspace_path`.
    func contextTool(_ name: String, _ args: JSONValue, caller: MCPCaller) async throws -> MCPToolOutput {
        let workspaceArg = caller.chatID == nil ? args["workspace_path"]?.stringValue : nil
        let writer: ContextService.Writer = caller.chatID.map { .agent(chatID: $0) } ?? .outsideTool
        return try await DaemonQueue.run { () -> MCPToolOutput in
            let reach = self.context.reach(chatID: caller.chatID, workspace: workspaceArg)
            if caller.chatID != nil, reach.chat == nil { return .failure("Your chat no longer exists.") }
            let scopeArg = args["scope"]?.stringValue
            switch name {
            case "skydock_memory_search":
                let query = args["query"]?.stringValue ?? ""
                let limit = min(50, max(1, args["limit"]?.intValue ?? 10))
                let found = try self.store.searchMemory(query, in: reach.places(scopeArg), limit: limit)
                let text = found.isEmpty ? "No notes match “\(query)”."
                    : found.map { "[\($0.scope.rawValue)] \($0.key) (v\($0.version), \($0.source)): \($0.content)" }
                        .joined(separator: "\n\n")
                return MCPToolOutput(text: text, structured: ["notes": .array(found.map(Self.memoryJSON))])

            case "skydock_memory_list":
                let limit = min(100, max(1, args["limit"]?.intValue ?? 30))
                let notes = try self.store.memoryEntries(in: reach.places(scopeArg),
                                                         pinnedOnly: args["pinned_only"]?.boolValue ?? false, limit: limit)
                let text = notes.isEmpty ? "No notes yet."
                    : notes.map { "[\($0.scope.rawValue)]\($0.pinned ? " 📌" : "") \($0.key): " + Format.summarize($0.content, limit: 200) }
                        .joined(separator: "\n")
                return MCPToolOutput(text: text, structured: ["notes": .array(notes.map(Self.memoryJSON))])

            case "skydock_memory_write":
                let scope = MemoryScope(rawValue: scopeArg ?? "workspace") ?? .workspace
                let place = try self.context.place(for: scope, writer: writer, reach: reach)
                let source = self.context.source(of: writer)
                let tags = args["tags"]?.stringArrayValue ?? []
                let content = args["content"]?.stringValue ?? ""
                if SecretScanner.looksSecret(content) {
                    return .failure("That looks like it contains a secret (a key or token). Notes are shared with every agent; leave secrets out.")
                }
                let entry = try self.store.writeMemory(place: place, key: args["key"]?.stringValue ?? "", content: content,
                                                       tags: tags, source: source.name, sourceSessionID: source.sessionID,
                                                       expectedVersion: args["expected_version"]?.intValue)
                self.context.published("memory", scope: place)
                return MCPToolOutput(text: "Saved “\(entry.key)” (\(entry.scope.title.lowercased()), version \(entry.version)).",
                                     structured: Self.memoryJSON(entry))

            case "skydock_memory_delete":
                let entry: MemoryEntry?
                if let id = args["memory_id"]?.stringValue {
                    entry = try self.store.memoryEntry(id: id)
                } else if let key = args["key"]?.stringValue {
                    let scope = MemoryScope(rawValue: scopeArg ?? "workspace") ?? .workspace
                    let place = try self.context.place(for: scope, writer: writer, reach: reach)
                    entry = try self.store.memoryEntry(place: place, key: key)
                } else {
                    return .failure("Give memory_id, or key (and scope).")
                }
                guard let entry, entry.deletedAt == nil else { return .failure("No such note.") }
                // The writer must be allowed to write where the note is.
                let place = try self.context.place(for: entry.scope, writer: writer, reach: reach)
                guard place.scopeID == entry.scopeID else { return .failure("That note isn't in your task or folder.") }
                try self.store.deleteMemory(id: entry.id)
                self.context.published("memory", scope: place)
                return MCPToolOutput(text: "Deleted “\(entry.key)”. The person can restore it in SkyDock.",
                                     structured: ["deleted": .string(entry.id)])

            case "skydock_artifact_put":
                let scope = MemoryScope(rawValue: scopeArg ?? "workspace") ?? .workspace
                let place = try self.context.place(for: scope, writer: writer, reach: reach, allowGlobal: false)
                let source = self.context.source(of: writer)
                let body = args["body"]?.stringValue ?? ""
                if SecretScanner.looksSecret(body) {
                    return .failure("That looks like it contains a secret (a key or token). Artifacts are shared with every agent; leave secrets out.")
                }
                let mime = args["mime_type"]?.stringValue.flatMap { $0.hasPrefix("text/") || $0 == "application/json" ? $0 : nil }
                let record = try self.store.saveArtifact(place: place, name: args["name"]?.stringValue ?? "",
                                                         kind: args["kind"]?.stringValue ?? "note",
                                                         mimeType: mime ?? "text/markdown",
                                                         summary: args["summary"]?.stringValue ?? "", body: body,
                                                         source: source.name, sourceSessionID: source.sessionID)
                self.context.published("artifacts", scope: place)
                return MCPToolOutput(text: "Saved artifact \(record.id) “\(record.name)” (\(record.lineCount) lines).",
                                     structured: Self.artifactJSON(record))

            case "skydock_artifact_get":
                guard let id = args["artifact_id"]?.stringValue, let record = try self.store.artifact(id: id),
                      reach.places().contains(.init(record.scope, record.scopeID)) || !reach.isAgent else {
                    return .failure("No artifact with that id that you can read.")
                }
                let body = try self.store.artifactBody(id: id) ?? ""
                let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
                let start = max(1, args["start_line"]?.intValue ?? 1)
                let count = min(4000, max(1, args["max_lines"]?.intValue ?? 800))
                let slice = start <= lines.count ? lines[(start - 1)..<min(lines.count, start - 1 + count)] : []
                let end = start - 1 + slice.count
                var text = slice.joined(separator: "\n")
                if end < lines.count {
                    text += "\n\n[Lines \(start)–\(end) of \(lines.count). Read on with start_line \(end + 1).]"
                }
                return MCPToolOutput(text: text, structured: Self.artifactJSON(record)
                    .setting("start_line", to: JSONValue(start)).setting("end_line", to: JSONValue(end)))

            case "skydock_artifact_list":
                let limit = min(100, max(1, args["limit"]?.intValue ?? 30))
                let list = try self.store.artifacts(in: reach.places(scopeArg), limit: limit)
                let text = list.isEmpty ? "No artifacts yet."
                    : list.map { "\($0.id)  [\($0.scope.rawValue)] \($0.name) (\($0.kind), \($0.lineCount) lines): \($0.summary)" }
                        .joined(separator: "\n")
                return MCPToolOutput(text: text, structured: ["artifacts": .array(list.map(Self.artifactJSON))])

            default:
                return .failure("Unknown tool \(name)")
            }
        }
    }
}

extension NSLock {
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
