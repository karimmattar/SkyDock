import Foundation
import SkyDockKit

/// SkyDock's optional A2A server: offers the automations marked "exposed" as skills to other
/// agents (another Mac, a container, an orchestrator). Off by default; on 127.0.0.1 unless the
/// person picks another address; every call needs the server's bearer token.
///
/// Answers 1.0 (`SendMessage`, `GetTask`, `CancelTask`) and 0.3 (`message/send`, `tasks/get`,
/// `tasks/cancel`). A task is an automation run.
final class A2AServer: @unchecked Sendable {
    static let tokenSecret = "skydock.a2a.token"
    static let enabledKey = "a2a.server.enabled"
    static let hostKey = "a2a.server.host"
    static let portKey = "a2a.server.port"

    struct Settings: Codable, Equatable {
        var enabled: Bool
        var host: String
        var port: UInt16
    }

    let store: Store
    let secrets: SecretStore
    let automations: AutomationEngine
    let sessions: SessionManager
    private let lock = NSLock()
    private var server: HTTPServer?

    init(store: Store, secrets: SecretStore, automations: AutomationEngine, sessions: SessionManager) {
        self.store = store
        self.secrets = secrets
        self.automations = automations
        self.sessions = sessions
    }

    // MARK: Settings and lifecycle (state queue)

    var settings: Settings {
        let enabled: String? = (try? store.value(Self.enabledKey)) ?? nil
        let host: String? = (try? store.value(Self.hostKey)) ?? nil
        let port: String? = (try? store.value(Self.portKey)) ?? nil
        return Settings(enabled: enabled == "1", host: host ?? "127.0.0.1", port: port.flatMap { UInt16($0) } ?? 0)
    }

    var token: String {
        if let existing = secrets.secret(Self.tokenSecret), existing.count >= 32 { return existing }
        let fresh = "sda_" + randomToken()
        try? secrets.setSecret(fresh, for: Self.tokenSecret)
        return fresh
    }

    var url: String? {
        lock.locked {
            guard let server, server.port != 0 else { return nil }
            let host = server.host == "0.0.0.0" ? Self.hostName() : server.host
            return "http://\(host):\(server.port)/a2a"
        }
    }

    /// This Mac's host name (gethostname: no DNS lookup, never blocks).
    static func hostName() -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return "localhost" }
        let name = String(cString: buffer)
        return name.isEmpty ? "localhost" : name
    }

    func apply(_ settings: Settings) throws {
        guard ["127.0.0.1", "0.0.0.0"].contains(settings.host) || settings.host.split(separator: ".").count == 4 else {
            throw AgentError.invalid("Use 127.0.0.1 (this Mac only), 0.0.0.0 (all networks) or an IPv4 address of this Mac.")
        }
        try store.setValue(settings.enabled ? "1" : "0", for: Self.enabledKey)
        try store.setValue(settings.host, for: Self.hostKey)
        try store.setValue(String(settings.port), for: Self.portKey)
        stop()
        if settings.enabled { try start() }
    }

    func start() throws {
        let settings = self.settings
        guard settings.enabled else { return }
        _ = token
        let server = HTTPServer(host: settings.host, port: settings.port, maxBodyBytes: 1_048_576) { [weak self] request, respond in
            guard let self else { respond(.text(503, "Stopping")); return }
            Task { respond(await self.route(request)) }
        }
        try server.start()
        lock.locked { self.server = server }
        if settings.port == 0 { try? store.setValue(String(server.port), for: Self.portKey) }
    }

    func stop() {
        lock.locked {
            server?.stop()
            server = nil
        }
    }

    // MARK: HTTP

    func route(_ request: HTTPRequest) async -> HTTPResponse {
        let authorized = MCPHTTPEndpoint.bearerToken(request.header("authorization"))
            .map { MCPHTTPEndpoint.constantTimeEquals($0, token) } ?? false
        if request.method == "GET", A2A.wellKnownPaths.contains(request.path) {
            // The card lists automation names: on a network address, only for callers with the
            // token. On 127.0.0.1 it's open to tools on this Mac, but not to web pages that
            // rename themselves to reach it (DNS rebinding): the Host must be this Mac.
            let (host, port) = lock.locked { (server?.host ?? "127.0.0.1", server?.port ?? 0) }
            let local = host == "127.0.0.1"
            guard authorized || (local && Self.isLoopbackHost(request.header("host"), port: port)) else {
                return .json(401, ["error": "unauthorized"])
            }
            return .json(200, await DaemonQueue.run { self.card() })
        }
        guard request.path == "/a2a" || request.path == "/a2a/" else { return .text(404, "Not found") }
        guard request.method == "POST" else { return HTTPResponse(status: 405, headers: [("Allow", "POST")], body: Data()) }
        guard authorized else {
            return HTTPResponse(status: 401, headers: [("WWW-Authenticate", "Bearer"), ("Content-Type", "application/json")],
                                body: Data(#"{"error":"unauthorized"}"#.utf8))
        }
        guard let json = try? JSONParser.parse(String(decoding: request.body, as: UTF8.self)),
              case let .request(id, method, params)? = JSONRPCMessage.parse(json) else {
            return .json(400, JSONRPCMessage.errorResponse(id: nil, error: JSONRPCError(code: JSONRPCError.invalidRequestCode,
                                                                                         message: "Send one JSON-RPC request")).json)
        }
        let result = await answer(method: method, params: params ?? [:])
        switch result {
        case let .success(value): return .json(200, JSONRPCMessage.response(id: id, result: value).json)
        case let .failure(error): return .json(200, JSONRPCMessage.errorResponse(id: id, error: error).json)
        }
    }

    /// `127.0.0.1:<port>`, `localhost:<port>` or `[::1]:<port>`.
    static func isLoopbackHost(_ header: String?, port: UInt16) -> Bool {
        guard let header = header?.lowercased() else { return false }
        return ["127.0.0.1", "localhost", "[::1]"].contains { header == $0 || header == "\($0):\(port)" }
    }

    func exposed() -> [Automation] {
        ((try? store.automations()) ?? []).filter { $0.exposed && $0.enabled }
    }

    func card() -> JSONValue {
        let endpoint = url ?? "http://127.0.0.1/a2a"
        // Names only: prompts can hold details of the person's work that callers needn't see.
        let skills: [JSONValue] = exposed().map { automation in
            ["id": .string(automation.id), "name": .string(automation.name),
                    "description": .string("Runs the “\(automation.name)” automation with \(automation.provider.displayName). "
                                           + "Send text as its input."),
                    "tags": ["automation", .string(automation.provider.rawValue)],
                    "inputModes": ["text/plain"], "outputModes": ["text/plain"]]
        }
        return [
            "name": "SkyDock automations",
            "description": "Automations from SkyDock on a Mac. Send text as the input of the skill you choose (metadata.skillId).",
            "version": .string(SkyDockInfo.version),
            "supportedInterfaces": [["url": .string(endpoint), "protocolBinding": "JSONRPC", "protocolVersion": "1.0"]],
            // 0.3 clients read these.
            "url": .string(endpoint),
            "preferredTransport": "JSONRPC",
            "protocolVersion": "0.3.0",
            "capabilities": ["streaming": false, "pushNotifications": false],
            "defaultInputModes": ["text/plain"],
            "defaultOutputModes": ["text/plain"],
            "securitySchemes": ["bearer": ["type": "http", "scheme": "bearer",
                                           "httpAuthSecurityScheme": ["scheme": "Bearer"]]],
            "security": [["bearer": []]],
            "skills": .array(skills),
        ]
    }

    // MARK: JSON-RPC

    func answer(method: String, params: JSONValue) async -> Result<JSONValue, JSONRPCError> {
        let dialect: A2A.Dialect = method.contains("/") ? .v03 : .v1
        switch method {
        case "SendMessage", "message/send":
            return await send(params, dialect: dialect)
        case "GetTask", "tasks/get":
            guard let id = params["id"]?.stringValue else { return .failure(.invalidParams("id is required")) }
            guard let task = await DaemonQueue.run({ self.task(runID: id, dialect: dialect) }) else {
                return .failure(JSONRPCError(code: -32001, message: "Task not found"))
            }
            return .success(task)
        case "CancelTask", "tasks/cancel":
            guard let id = params["id"]?.stringValue else { return .failure(.invalidParams("id is required")) }
            let task: JSONValue? = await DaemonQueue.run {
                guard self.task(runID: id, dialect: dialect) != nil else { return nil }
                try? self.automations.cancel(runID: id)
                return self.task(runID: id, dialect: dialect)
            }
            guard let task else { return .failure(JSONRPCError(code: -32001, message: "Task not found")) }
            return .success(task)
        default:
            return .failure(.methodNotFound(method))
        }
    }

    private func send(_ params: JSONValue, dialect: A2A.Dialect) async -> Result<JSONValue, JSONRPCError> {
        let message = params["message"] ?? [:]
        let text = A2A.text(ofParts: message["parts"]?.arrayValue)
        let skillID = params[path: "metadata", "skillId"]?.stringValue ?? message[path: "metadata", "skillId"]?.stringValue
        let blocking: Bool = dialect == .v1
            ? !(params[path: "configuration", "returnImmediately"]?.boolValue ?? false)
            : (params[path: "configuration", "blocking"]?.boolValue ?? false)
        let started: Result<AutomationRun, JSONRPCError> = await DaemonQueue.run {
            let candidates = self.exposed()
            guard let (automation, input) = Self.pick(from: candidates, skillID: skillID, text: text) else {
                let names = candidates.map(\.name).joined(separator: ", ")
                return .failure(.invalidParams(candidates.isEmpty ? "No automations are offered"
                    : "Choose a skill: start the message with its name (\(names)), or set metadata.skillId"))
            }
            do {
                return .success(try self.automations.start(automation, trigger: "a2a", input: input, manual: true))
            } catch {
                return .failure(JSONRPCError(code: -32003, message: (error as? AgentError)?.description ?? "\(error)"))
            }
        }
        guard case let .success(run) = started else {
            if case let .failure(error) = started { return .failure(error) }
            return .failure(.internalError("Couldn't start"))
        }
        if blocking {
            // Wait for the run, up to ten minutes; then answer with where it is.
            _ = await automations.waitForRun(run.id, timeout: 600)
        }
        guard let task = await DaemonQueue.run({ self.task(runID: run.id, dialect: dialect) }) else {
            return .failure(.internalError("The run disappeared"))
        }
        return .success(dialect == .v1 ? ["task": task] : task)
    }

    /// The automation a message is for: `metadata.skillId` (id or name), a message that starts
    /// with a skill's name ("Nightly review: …", the rest is the input), or the only one offered.
    static func pick(from candidates: [Automation], skillID: String?, text: String) -> (Automation, String)? {
        if let skillID {
            return candidates.first { $0.id == skillID || $0.name.caseInsensitiveCompare(skillID) == .orderedSame }
                .map { ($0, text) }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Longest name first, so "Review" doesn't take "Review PRs".
        for automation in candidates.sorted(by: { $0.name.count > $1.name.count }) {
            for prefix in [automation.name, "/" + automation.name] where trimmed.lowercased().hasPrefix(prefix.lowercased()) {
                let rest = trimmed.dropFirst(prefix.count)
                guard rest.isEmpty || rest.first == ":" || rest.first == " " || rest.first == "\n" else { continue }
                let input = rest.drop { $0 == ":" || $0 == " " || $0 == "\n" }
                return (automation, String(input))
            }
        }
        return candidates.count == 1 ? (candidates[0], text) : nil
    }

    /// A run as an A2A task, or nil when it isn't one of an exposed automation's runs.
    func task(runID: String, dialect: A2A.Dialect) -> JSONValue? {
        guard let run = try? store.run(id: runID), let automation = try? store.automation(id: run.automationID),
              automation.exposed else { return nil }
        let state: A2A.TaskState
        switch run.status {
        case .queued: state = .submitted
        case .running: state = .working
        case .succeeded: state = .completed
        case .failed, .timedOut: state = .failed
        case .cancelled: state = .canceled
        case .skipped: state = .rejected
        }
        var answer: String?
        if state == .completed, let chatID = run.sessionID {
            answer = finalAnswer(chatID: chatID) ?? run.summary
        }
        return A2A.taskJSON(id: run.id, contextID: run.sessionID ?? run.id, state: state,
                            message: run.error ?? (state == .working ? "Running \(automation.name)" : nil),
                            artifactText: answer, dialect: dialect)
    }

    /// The agent's text after the last prompt.
    func finalAnswer(chatID: String) -> String? {
        guard let events = try? store.recentEvents(sessionID: chatID, limit: 300) else { return nil }
        let start = (events.lastIndex { $0.kind == .userPrompt } ?? -1) + 1
        let text = events[start...].filter { $0.kind == .textChunk }.compactMap(\.text).joined()
        return text.isEmpty ? nil : text
    }
}
