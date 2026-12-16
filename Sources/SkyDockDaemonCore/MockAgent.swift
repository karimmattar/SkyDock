import Foundation
import SkyDockKit

/// A small ACP agent for tests, CI and demos (`skydockd mock-agent`). It speaks the same
/// protocol as the real adapters and acts on words in the prompt:
///
/// | Prompt contains | It… |
/// |---|---|
/// | `write` | asks permission to edit, then writes `mock-output.txt` through the client |
/// | `run` | asks permission to run a command (nothing is run) |
/// | `narrate` | with `write` or `run`, says what it's about to do before the tool call |
/// | `spend X` | reports that the chat has cost $X so far, before any `sleep` |
/// | `sleep N` | works for N seconds (stops early when cancelled) |
/// | `plan` | sends a plan |
/// | `mcp` | lists the MCP servers it was given |
/// | `fail` | answers the prompt with an error |
/// | `refuse` | says, as a normal answer, that its model isn't supported (as Codex does) |
/// | `crash` | exits |
/// | anything else | echoes the prompt back in pieces, with a thought |
///
/// `MOCK_REQUIRE_AUTH=1` makes `session/new` require `authenticate` first.
public final class MockAgent: @unchecked Sendable {
    struct Session {
        var cwd: String
        var mode = "default"
        var model = "mock-large"
        var history: [(role: String, text: String)] = []
        var mcpServers: [String] = []
        var cancelled = false
    }

    private let peer: JSONRPCPeer
    private let lock = NSLock()
    private var sessions: [String: Session] = [:]
    private var counter = 0
    private var authenticated = false
    private let requireAuth: Bool
    /// Plays Gemini CLI refusing a personal Google sign-in it no longer supports.
    private let retiredSignIn: Bool

    public init(readFD: Int32 = 0, writeFD: Int32 = 1, environment: [String: String] = ProcessInfo.processInfo.environment) {
        peer = JSONRPCPeer(readFD: readFD, writeFD: writeFD, label: "mock-agent")
        requireAuth = environment["MOCK_REQUIRE_AUTH"] == "1"
        retiredSignIn = environment["MOCK_RETIRED_SIGNIN"] == "1"
    }

    /// Starts answering; `onClose` runs when the client goes away.
    public func start(onClose: @escaping () -> Void) {
        peer.onRequest = { [weak self] method, params, reply in
            guard let self else { return }
            self.handle(method, params ?? [:], reply: reply)
        }
        peer.onNotification = { [weak self] method, params in
            guard let self, method == ACP.Method.sessionCancel, let id = params?["sessionId"]?.stringValue else { return }
            self.mutate(id) { $0.cancelled = true }
        }
        peer.onClose = onClose
        peer.start()
    }

    private func mutate(_ id: String, _ change: (inout Session) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if var session = sessions[id] {
            change(&session)
            sessions[id] = session
        }
    }

    private func session(_ id: String) -> Session? {
        lock.lock()
        defer { lock.unlock() }
        return sessions[id]
    }

    private func newID() -> String {
        lock.lock()
        defer { lock.unlock() }
        counter += 1
        return "mock-\(getpid())-\(counter)"
    }

    static let modes: JSONValue = [
        "availableModes": [
            ["id": "default", "name": "Default", "description": "Asks before edits and commands"],
            ["id": "acceptEdits", "name": "Accept Edits"],
            ["id": "plan", "name": "Plan"],
            ["id": "bypassPermissions", "name": "Bypass Permissions"],
        ],
        "currentModeId": "default",
    ]

    /// The model picker, as a config option (like Claude's and Codex's adapters).
    static func configOptions(model: String) -> JSONValue {
        [[
            "id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": .string(model),
            "options": [
                ["value": "mock-large", "name": "Mock Large", "description": "Thorough"],
                ["value": "mock-small", "name": "Mock Small", "description": "Quick"],
            ],
        ]]
    }

    private func update(_ sessionID: String, _ update: JSONValue) {
        peer.notify(ACP.Method.sessionUpdate, params: ["sessionId": .string(sessionID), "update": update])
    }

    private func text(_ sessionID: String, _ text: String, kind: String = "agent_message_chunk") {
        update(sessionID, ["sessionUpdate": .string(kind), "content": ["type": "text", "text": .string(text)]])
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func handle(_ method: String, _ params: JSONValue, reply: @escaping (Result<JSONValue, JSONRPCError>) -> Void) {
        switch method {
        case ACP.Method.initialize:
            reply(.success([
                "protocolVersion": 1,
                "agentCapabilities": [
                    "loadSession": true,
                    "promptCapabilities": ["image": true, "audio": false, "embeddedContext": true],
                    "mcpCapabilities": ["http": true, "sse": false],
                    "sessionCapabilities": ["list": [:], "resume": [:], "close": [:], "delete": [:], "fork": [:]],
                ],
                "agentInfo": ["name": "mock-agent", "title": "SkyDock Mock Agent", "version": "1.0.0"],
                "authMethods": retiredSignIn ? [["id": "oauth-personal", "name": "Google"], ["id": "gemini-api-key", "name": "API key"]]
                    : requireAuth ? [["id": "api-key", "name": "API key", "type": "agent"]] : [],
            ]))
        case ACP.Method.authenticate:
            lock.lock()
            authenticated = true
            lock.unlock()
            reply(.success([:]))
        case ACP.Method.sessionNew:
            lock.lock()
            let allowed = !(requireAuth || retiredSignIn) || authenticated
            lock.unlock()
            if !allowed, retiredSignIn {
                reply(.failure(JSONRPCError(code: JSONRPCError.internalErrorCode, message:
                    "This client is no longer supported for Gemini Code Assist for individuals. Please migrate to the "
                    + "Antigravity suite of products, or set GOOGLE_CLOUD_PROJECT to use Gemini Code Assist Standard.")))
                return
            }
            guard allowed else {
                reply(.failure(JSONRPCError(code: JSONRPCError.authRequiredCode, message: "Authentication required")))
                return
            }
            let id = newID()
            let servers = (params["mcpServers"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
            lock.lock()
            sessions[id] = Session(cwd: params["cwd"]?.stringValue ?? "/", mcpServers: servers)
            lock.unlock()
            reply(.success(["sessionId": .string(id), "modes": Self.modes, "configOptions": Self.configOptions(model: "mock-large")]))
        case ACP.Method.sessionLoad, ACP.Method.sessionResume:
            guard let id = params["sessionId"]?.stringValue, let existing = session(id) else {
                reply(.failure(JSONRPCError(code: JSONRPCError.resourceNotFoundCode, message: "Unknown session")))
                return
            }
            if method == ACP.Method.sessionLoad {
                for entry in existing.history {
                    text(id, entry.text, kind: entry.role == "user" ? "user_message_chunk" : "agent_message_chunk")
                }
            }
            reply(.success(["modes": Self.modes.setting("currentModeId", to: .string(existing.mode)),
                            "configOptions": Self.configOptions(model: existing.model)]))
        case ACP.Method.sessionFork:
            guard let id = params["sessionId"]?.stringValue, let existing = session(id) else {
                reply(.failure(JSONRPCError(code: JSONRPCError.resourceNotFoundCode, message: "Unknown session")))
                return
            }
            // Like Codex: the fork keeps the conversation but starts on the default model.
            let copy = newID()
            var forked = existing
            forked.model = "mock-large"
            lock.lock()
            sessions[copy] = forked
            lock.unlock()
            reply(.success(["sessionId": .string(copy), "modes": Self.modes, "configOptions": Self.configOptions(model: forked.model)]))
        case ACP.Method.sessionSetMode:
            guard let id = params["sessionId"]?.stringValue, let mode = params["modeId"]?.stringValue, session(id) != nil else {
                reply(.failure(.invalidParams("sessionId and modeId")))
                return
            }
            mutate(id) { $0.mode = mode }
            update(id, ["sessionUpdate": "current_mode_update", "currentModeId": .string(mode)])
            reply(.success([:]))
        case ACP.Method.sessionSetConfigOption:
            guard let id = params["sessionId"]?.stringValue, params["configId"]?.stringValue == "model",
                  let value = params["value"]?.stringValue, ["mock-large", "mock-small"].contains(value), session(id) != nil else {
                reply(.failure(.invalidParams("unknown option or value")))
                return
            }
            mutate(id) { $0.model = value }
            reply(.success(["configOptions": Self.configOptions(model: value)]))
        case ACP.Method.sessionDelete, ACP.Method.sessionClose:
            if let id = params["sessionId"]?.stringValue {
                lock.lock()
                sessions[id] = nil
                lock.unlock()
            }
            reply(.success([:]))
        case ACP.Method.sessionPrompt:
            guard let id = params["sessionId"]?.stringValue, session(id) != nil else {
                reply(.failure(JSONRPCError(code: JSONRPCError.resourceNotFoundCode, message: "Unknown session")))
                return
            }
            mutate(id) { $0.cancelled = false }
            let blocks = params["prompt"]?.arrayValue ?? []
            Task { reply(await self.prompt(id, blocks: blocks)) }
        default:
            reply(.failure(.methodNotFound(method)))
        }
    }

    private func prompt(_ id: String, blocks: [JSONValue]) async -> Result<JSONValue, JSONRPCError> {
        let promptText = blocks.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }
            .joined(separator: "\n")
        let attachments = blocks.filter { $0["type"]?.stringValue != "text" }.count
        mutate(id) { $0.history.append(("user", promptText)) }
        let lower = promptText.lowercased()
        let cwd = session(id)?.cwd ?? "/"
        var answer = ""

        if lower.contains("crash") { Foundation.exit(3) }
        if lower.contains("fail") {
            return .failure(JSONRPCError(code: JSONRPCError.internalErrorCode, message: "The mock agent was asked to fail"))
        }
        if lower.contains("refuse") {
            let model = session(id)?.model ?? "mock-large"
            text(id, "The '\(model)' model is not supported when using Codex with a ChatGPT account.\n")
            return .success(["stopReason": "end_turn"])
        }
        text(id, "Thinking about it…", kind: "agent_thought_chunk")

        if lower.contains("plan") {
            update(id, ["sessionUpdate": "plan", "entries": [
                ["content": "Read the code", "status": "completed", "priority": "high"],
                ["content": "Make the change", "status": "in_progress", "priority": "medium"],
            ]])
        }
        if lower.contains("mcp") {
            answer += "MCP servers: " + (session(id)?.mcpServers.joined(separator: ", ") ?? "") + ". "
        }
        if lower.contains("write") || lower.contains("run") {
            let edit = lower.contains("write")
            let toolID = "tool-\(UUID().uuidString.prefix(8))"
            let path = cwd + "/mock-output.txt"
            let toolCall: JSONValue = edit
                ? ["toolCallId": .string(toolID), "title": "Write mock-output.txt", "kind": "edit", "status": "pending",
                   "locations": [["path": .string(path)]],
                   "content": [["type": "diff", "path": .string(path), "oldText": .null, "newText": "hello from the mock agent\n"]]]
                : ["toolCallId": .string(toolID), "title": "Run `echo hi`", "kind": "execute", "status": "pending",
                   "rawInput": ["command": "echo hi"]]
            if lower.contains("narrate") { text(id, "Let me look.") }
            update(id, toolCall.setting("sessionUpdate", to: "tool_call"))
            let response = try? await peer.call(ACP.Method.requestPermission, params: [
                "sessionId": .string(id), "toolCall": toolCall,
                "options": [
                    ["optionId": "allow", "name": "Allow", "kind": "allow_once"],
                    ["optionId": "always", "name": "Always allow", "kind": "allow_always"],
                    ["optionId": "reject", "name": "Reject", "kind": "reject_once"],
                ],
            ], timeout: 3600)
            let selected = response?[path: "outcome", "outcome"]?.stringValue == "selected"
                ? response?[path: "outcome", "optionId"]?.stringValue : nil
            if session(id)?.cancelled == true {
                return .success(["stopReason": "cancelled"])
            }
            if let selected, selected != "reject" {
                if edit {
                    _ = try? await peer.call(ACP.Method.writeTextFile, params: [
                        "sessionId": .string(id), "path": .string(path), "content": "hello from the mock agent\n",
                    ], timeout: 30)
                }
                update(id, ["sessionUpdate": "tool_call_update", "toolCallId": .string(toolID), "status": "completed",
                            "content": [["type": "content", "content": ["type": "text", "text": edit ? "Wrote the file" : "hi"]]]])
                answer += edit ? "I wrote mock-output.txt. " : "The command printed hi. "
            } else {
                update(id, ["sessionUpdate": "tool_call_update", "toolCallId": .string(toolID), "status": "failed"])
                answer += "I wasn't allowed to do that. "
            }
        }
        // "spend 2.5": reports what the chat has cost (usage_update), as Claude's adapter does.
        // Before any sleep, so "spend 2.5 then sleep 30" is over a budget at once and is
        // stopped mid-sleep, as a real agent that keeps working past its budget would be.
        if let range = lower.range(of: #"spend (\d+(\.\d+)?)"#, options: .regularExpression),
           let amount = Double(lower[range].dropFirst(6)) {
            update(id, ["sessionUpdate": "usage_update", "used": 1200, "size": 200_000,
                        "cost": ["amount": JSONValue(amount), "currency": "USD"]])
            answer += "I spent $\(amount). "
        }
        if let range = lower.range(of: #"sleep (\d+)"#, options: .regularExpression),
           let seconds = Int(lower[range].dropFirst(6)) {
            for _ in 0..<(seconds * 10) {
                if session(id)?.cancelled == true { return .success(["stopReason": "cancelled"]) }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            answer += "I slept \(seconds) seconds. "
        }
        // "ask skydock": asks to use one of SkyDock's own read-only tools.
        if lower.contains("ask skydock") {
            let toolCall: JSONValue = ["toolCallId": .string("tool-sd"), "title": "mcp__skydock__skydock_memory_search",
                                       "kind": "other", "status": "pending"]
            let response = try? await peer.call(ACP.Method.requestPermission, params: [
                "sessionId": .string(id), "toolCall": toolCall,
                "options": [["optionId": "allow", "name": "Allow", "kind": "allow_once"],
                            ["optionId": "reject", "name": "Reject", "kind": "reject_once"]],
            ], timeout: 3600)
            answer += response?[path: "outcome", "optionId"]?.stringValue == "allow" ? "SkyDock's tool was allowed. "
                : "SkyDock's tool was refused. "
        }
        if lower.contains("which model") {
            answer += "Model: \(session(id)?.model ?? "?"). "
        }
        if lower.contains("title") {
            update(id, ["sessionUpdate": "session_info_update", "title": "Mock title"])
        }
        if answer.isEmpty {
            answer = "Echo: \(promptText)" + (attachments > 0 ? " (+\(attachments) attachment\(attachments == 1 ? "" : "s"))" : "")
        }
        // Stream it in pieces, like a real agent.
        let pieces = stride(from: 0, to: answer.count, by: max(1, answer.count / 3 + 1)).map { start -> String in
            let from = answer.index(answer.startIndex, offsetBy: start)
            let to = answer.index(from, offsetBy: min(max(1, answer.count / 3 + 1), answer.distance(from: from, to: answer.endIndex)))
            return String(answer[from..<to])
        }
        for piece in pieces {
            if session(id)?.cancelled == true { return .success(["stopReason": "cancelled"]) }
            text(id, piece)
        }
        mutate(id) { $0.history.append(("assistant", answer)) }
        return .success(["stopReason": "end_turn"])
    }
}
