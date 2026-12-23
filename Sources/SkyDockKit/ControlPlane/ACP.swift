import Foundation

/// The Agent Client Protocol (ACP, agentclientprotocol.com), version 1, from the client's side.
///
/// SkyDock is the client: it starts an agent (Gemini CLI, the Claude Agent adapter, the Codex
/// adapter) and talks JSON-RPC to it over the agent's stdin and stdout. This file holds the
/// pure parts: message builders, capability parsing and the translation of each agent's
/// updates into SkyDock's own `SessionEvent`s. The daemon does the I/O.
public enum ACP {
    public static let protocolVersion = 1

    public enum Method {
        public static let initialize = "initialize"
        public static let authenticate = "authenticate"
        public static let sessionNew = "session/new"
        public static let sessionLoad = "session/load"
        public static let sessionResume = "session/resume"
        public static let sessionPrompt = "session/prompt"
        public static let sessionCancel = "session/cancel"
        public static let sessionSetMode = "session/set_mode"
        public static let sessionSetConfigOption = "session/set_config_option"
        /// The older, unstable way to pick a model, for agents without a "model" config option.
        public static let sessionSetModel = "session/set_model"
        public static let sessionList = "session/list"
        public static let sessionClose = "session/close"
        public static let sessionDelete = "session/delete"
        public static let sessionFork = "session/fork"
        // Agent → client.
        public static let sessionUpdate = "session/update"
        public static let requestPermission = "session/request_permission"
        public static let readTextFile = "fs/read_text_file"
        public static let writeTextFile = "fs/write_text_file"
    }

    // MARK: initialize

    public static func initializeParams(version: String) -> JSONValue {
        [
            "protocolVersion": JSONValue(protocolVersion),
            "clientCapabilities": [
                "fs": ["readTextFile": true, "writeTextFile": true],
                "terminal": false,
                // SkyDock can sign an agent in to a model gateway (its own): Codex then offers
                // its `gateway` sign-in method.
                "auth": ["_meta": ["gateway": true]],
            ],
            "clientInfo": ["name": "skydock", "title": "SkyDock", "version": .string(version)],
        ]
    }

    public struct AuthMethod: Equatable, Sendable {
        public var id: String
        public var name: String
        public var description: String?
        /// `agent` (the agent handles it) or `terminal` (needs an interactive terminal).
        public var type: String
        /// For terminal sign-ins: the program and arguments the agent asks the client to run
        /// in a terminal (`_meta["terminal-auth"]`, or a `terminal` method's own `args`).
        public var terminalCommand: [String]?

        public init(id: String, name: String, description: String? = nil, type: String = "agent",
                    terminalCommand: [String]? = nil) {
            self.id = id
            self.name = name
            self.description = description
            self.type = type
            self.terminalCommand = terminalCommand
        }
    }

    /// What an agent said about itself in its `initialize` reply.
    public struct AgentInfo: Equatable, Sendable {
        public var protocolVersion: Int
        public var name: String?
        public var version: String?
        public var loadSession = false
        public var promptImage = false
        public var promptAudio = false
        public var promptEmbeddedContext = false
        public var mcpHTTP = false
        public var mcpSSE = false
        public var canList = false
        public var canResume = false
        public var canClose = false
        public var canDelete = false
        public var canFork = false
        public var authMethods: [AuthMethod] = []

        public init(protocolVersion: Int = ACP.protocolVersion) {
            self.protocolVersion = protocolVersion
        }

        public init(initializeResult r: JSONValue) {
            protocolVersion = r["protocolVersion"]?.intValue ?? ACP.protocolVersion
            name = r[path: "agentInfo", "title"]?.stringValue ?? r[path: "agentInfo", "name"]?.stringValue
            version = r[path: "agentInfo", "version"]?.stringValue
            let caps = r["agentCapabilities"] ?? [:]
            loadSession = caps["loadSession"]?.boolValue ?? false
            promptImage = caps[path: "promptCapabilities", "image"]?.boolValue ?? false
            promptAudio = caps[path: "promptCapabilities", "audio"]?.boolValue ?? false
            promptEmbeddedContext = caps[path: "promptCapabilities", "embeddedContext"]?.boolValue ?? false
            mcpHTTP = caps[path: "mcpCapabilities", "http"]?.boolValue ?? false
            mcpSSE = caps[path: "mcpCapabilities", "sse"]?.boolValue ?? false
            // Session capabilities are `{}` when offered; absent or `null` (or `false`) when not.
            func offered(_ key: String) -> Bool {
                guard let value = caps[path: "sessionCapabilities", key] else { return false }
                if case .null = value { return false }
                if let flag = value.boolValue { return flag }
                return true
            }
            canList = offered("list")
            canResume = offered("resume")
            canClose = offered("close")
            canDelete = offered("delete")
            canFork = offered("fork")
            authMethods = (r["authMethods"]?.arrayValue ?? []).compactMap { m in
                guard let id = m["id"]?.stringValue ?? m["methodId"]?.stringValue else { return nil }
                var terminal: [String]?
                if let meta = m[path: "_meta", "terminal-auth"], let command = meta["command"]?.stringValue, command.hasPrefix("/") {
                    terminal = [command] + (meta["args"]?.stringArrayValue ?? [])
                }
                return AuthMethod(id: id, name: m["name"]?.stringValue ?? id,
                                  description: m["description"]?.stringValue, type: m["type"]?.stringValue ?? "agent",
                                  terminalCommand: terminal)
            }
        }
    }

    // MARK: Sessions

    /// An MCP server ready to hand to an agent: commands resolved to absolute paths, secrets
    /// filled in.
    public enum ResolvedMCPServer: Equatable, Sendable {
        case stdio(name: String, command: String, args: [String], env: [(String, String)])
        case http(name: String, url: String, headers: [(String, String)])

        public var name: String {
            switch self {
            case let .stdio(name, _, _, _), let .http(name, _, _): return name
            }
        }

        public var json: JSONValue {
            switch self {
            case let .stdio(name, command, args, env):
                // ACP v1: stdio entries have no `type`.
                return [
                    "name": .string(name),
                    "command": .string(command),
                    "args": .array(args.map(JSONValue.string)),
                    "env": .array(env.map { ["name": .string($0.0), "value": .string($0.1)] }),
                ]
            case let .http(name, url, headers):
                return [
                    "type": "http",
                    "name": .string(name),
                    "url": .string(url),
                    "headers": .array(headers.map { ["name": .string($0.0), "value": .string($0.1)] }),
                ]
            }
        }

        public static func == (a: ResolvedMCPServer, b: ResolvedMCPServer) -> Bool { a.json == b.json }
    }

    /// The servers an agent can take: http only when it says it supports it.
    public static func mcpServersJSON(_ servers: [ResolvedMCPServer], agent: AgentInfo) -> JSONValue {
        .array(servers.filter { server in
            if case .http = server { return agent.mcpHTTP }
            return true
        }.map(\.json))
    }

    public static func newSessionParams(cwd: String, mcpServers: JSONValue) -> JSONValue {
        ["cwd": .string(cwd), "mcpServers": mcpServers]
    }

    public static func loadSessionParams(sessionID: String, cwd: String, mcpServers: JSONValue) -> JSONValue {
        ["sessionId": .string(sessionID), "cwd": .string(cwd), "mcpServers": mcpServers]
    }

    /// What `session/new` (or load/resume/fork) told us about the session.
    public struct SessionSetup: Equatable, Sendable {
        public var sessionID: String?
        public var modes: [SessionModeInfo]
        public var currentModeID: String?
        /// When the agent offers modes as a config option instead of `modes`.
        public var modeConfigOptionID: String?
        public var models: [AgentModelInfo]
        public var currentModelID: String?
        /// The config option that picks the model; nil means `session/set_model`.
        public var modelConfigOptionID: String?

        public init(sessionID: String? = nil, modes: [SessionModeInfo] = [], currentModeID: String? = nil,
                    modeConfigOptionID: String? = nil, models: [AgentModelInfo] = [], currentModelID: String? = nil,
                    modelConfigOptionID: String? = nil) {
            self.sessionID = sessionID
            self.modes = modes
            self.currentModeID = currentModeID
            self.modeConfigOptionID = modeConfigOptionID
            self.models = models
            self.currentModelID = currentModelID
            self.modelConfigOptionID = modelConfigOptionID
        }

        public init(result r: JSONValue, unrestricted: Set<String> = []) {
            sessionID = r["sessionId"]?.stringValue
            modes = []
            if let available = r[path: "modes", "availableModes"]?.arrayValue {
                modes = available.compactMap { m in
                    guard let id = m["id"]?.stringValue else { return nil }
                    return SessionModeInfo(id: id, name: m["name"]?.stringValue ?? id,
                                           detail: m["description"]?.stringValue, isUnrestricted: unrestricted.contains(id))
                }
                currentModeID = r[path: "modes", "currentModeId"]?.stringValue
            }
            // Config options of category "mode" (newer agents; Codex offers both).
            for option in r["configOptions"]?.arrayValue ?? [] where option["category"]?.stringValue == "mode" {
                modeConfigOptionID = option["id"]?.stringValue
                if modes.isEmpty {
                    modes = (option["options"]?.arrayValue ?? []).compactMap { o in
                        guard let id = o["value"]?.stringValue ?? o["id"]?.stringValue else { return nil }
                        return SessionModeInfo(id: id, name: o["name"]?.stringValue ?? id,
                                               detail: o["description"]?.stringValue, isUnrestricted: unrestricted.contains(id))
                    }
                    currentModeID = option["currentValue"]?.stringValue ?? option["value"]?.stringValue
                }
                break
            }
            // The model: a config option of category "model" (Claude and Codex), else the older
            // `models` list. Codex offers both; its config option also lists the model it's set to.
            models = []
            if let option = r["configOptions"]?.arrayValue?.first(where: ACP.isModelOption) {
                modelConfigOptionID = option["id"]?.stringValue
                models = ACP.selectChoices(option).map { AgentModelInfo(id: $0.value, name: $0.name, detail: $0.detail) }
                currentModelID = option["currentValue"]?.stringValue ?? option["value"]?.stringValue
            } else if let available = r[path: "models", "availableModels"]?.arrayValue {
                models = available.compactMap { m in
                    guard let id = m["modelId"]?.stringValue else { return nil }
                    return AgentModelInfo(id: id, name: m["name"]?.stringValue ?? id, detail: m["description"]?.stringValue)
                }
                currentModelID = r[path: "models", "currentModelId"]?.stringValue
            }
        }
    }

    /// A config option that picks the model.
    static func isModelOption(_ option: JSONValue) -> Bool {
        (option["category"]?.stringValue ?? option["id"]?.stringValue) == "model"
    }

    /// The choices of a select config option, flattening groups.
    static func selectChoices(_ option: JSONValue) -> [(value: String, name: String, detail: String?)] {
        var choices: [(value: String, name: String, detail: String?)] = []
        for entry in option["options"]?.arrayValue ?? [] {
            if let group = entry["options"]?.arrayValue {
                for item in group {
                    guard let value = item["value"]?.stringValue else { continue }
                    choices.append((value, item["name"]?.stringValue ?? value, item["description"]?.stringValue))
                }
            } else if let value = entry["value"]?.stringValue ?? entry["id"]?.stringValue {
                choices.append((value, entry["name"]?.stringValue ?? value, entry["description"]?.stringValue))
            }
        }
        return choices
    }

    // MARK: Prompts

    public static func textBlock(_ text: String) -> JSONValue {
        ["type": "text", "text": .string(text)]
    }

    public static func imageBlock(base64: String, mimeType: String, uri: String? = nil) -> JSONValue {
        .object(dropNils: [("type", "image"), ("data", .string(base64)), ("mimeType", .string(mimeType)),
                           ("uri", uri.map(JSONValue.string))])
    }

    public static func resourceBlock(uri: String, text: String, mimeType: String?) -> JSONValue {
        [
            "type": "resource",
            "resource": .object(dropNils: [("uri", .string(uri)), ("text", .string(text)),
                                           ("mimeType", mimeType.map(JSONValue.string))]),
        ]
    }

    public static func resourceLinkBlock(uri: String, name: String, mimeType: String?, size: Int64?) -> JSONValue {
        .object(dropNils: [("type", "resource_link"), ("uri", .string(uri)), ("name", .string(name)),
                           ("mimeType", mimeType.map(JSONValue.string)), ("size", size.map { JSONValue($0) })])
    }

    public static func promptParams(sessionID: String, blocks: [JSONValue]) -> JSONValue {
        ["sessionId": .string(sessionID), "prompt": .array(blocks)]
    }

    /// `end_turn`, `max_tokens`, `max_turn_requests`, `refusal` or `cancelled`.
    public static func stopReason(_ result: JSONValue) -> String {
        result["stopReason"]?.stringValue ?? "end_turn"
    }

    // MARK: Updates

    public struct ToolCall: Equatable, Sendable {
        public var id: String
        public var title: String?
        public var kind: String?
        public var status: String?
        public var locations: [String]
        public var rawInput: JSONValue?
        /// Text output shown by the agent (content blocks of type text).
        public var output: String?
        /// Files changed by diff blocks.
        public var diffPaths: [String]
        /// The changes themselves, when the agent sent their text.
        public var diffs: [FileDiff] = []

        public init(id: String, title: String? = nil, kind: String? = nil, status: String? = nil, locations: [String] = [],
                    rawInput: JSONValue? = nil, output: String? = nil, diffPaths: [String] = [], diffs: [FileDiff] = []) {
            self.id = id
            self.title = title
            self.kind = kind
            self.status = status
            self.locations = locations
            self.rawInput = rawInput
            self.output = output
            self.diffPaths = diffPaths
            self.diffs = diffs
        }

        public var json: JSONValue {
            .object(dropNils: [
                ("toolCallId", .string(id)),
                ("title", title.map(JSONValue.string)),
                ("kind", kind.map(JSONValue.string)),
                ("status", status.map(JSONValue.string)),
                ("locations", locations.isEmpty ? nil : .array(locations.map(JSONValue.string))),
                ("input", rawInput),
                ("output", output.map(JSONValue.string)),
                ("diffPaths", diffPaths.isEmpty ? nil : .array(diffPaths.map(JSONValue.string))),
                ("diffs", diffs.isEmpty ? nil : .array(diffs.map(\.json))),
            ])
        }
    }

    public struct PlanEntry: Equatable, Sendable {
        public var content: String
        public var status: String
        public var priority: String
    }

    public enum Update: Equatable, Sendable {
        case agentText(String)
        case thought(String)
        case userText(String)
        case toolCall(ToolCall)
        case toolCallUpdate(ToolCall)
        case plan([PlanEntry])
        case modeChanged(String)
        /// Config options changed: the new mode and model, when they're among them.
        case configChanged(mode: String?, model: String?)
        case titleChanged(String)
        /// What the session has used (context tokens) and cost so far.
        case usage(ChatUsage)
        case ignored
    }

    /// Text of a content block, with a short stand-in for images and resources.
    public static func text(ofContent block: JSONValue?) -> String? {
        guard let block else { return nil }
        switch block["type"]?.stringValue {
        case "text": return block["text"]?.stringValue
        case "image": return "[image]"
        case "audio": return "[audio]"
        case "resource_link": return block["uri"]?.stringValue.map { "[\($0)]" }
        case "resource":
            return block[path: "resource", "text"]?.stringValue ?? block[path: "resource", "uri"]?.stringValue
        default: return block["text"]?.stringValue
        }
    }

    static func toolCall(from u: JSONValue) -> ToolCall? {
        guard let id = u["toolCallId"]?.stringValue else { return nil }
        var output: [String] = []
        var diffs: [String] = []
        var changes: [FileDiff] = []
        for item in u["content"]?.arrayValue ?? [] {
            switch item["type"]?.stringValue {
            case "content":
                if let text = text(ofContent: item["content"]) { output.append(text) }
            case "diff":
                if let path = item["path"]?.stringValue { diffs.append(path) }
                if let change = FileDiff(json: item) { changes.append(change) }
            default:
                break
            }
        }
        let locations = (u["locations"]?.arrayValue ?? []).compactMap { location -> String? in
            guard let path = location["path"]?.stringValue else { return nil }
            if let line = location["line"]?.intValue { return "\(path):\(line)" }
            return path
        }
        return ToolCall(id: id, title: u["title"]?.stringValue, kind: u["kind"]?.stringValue,
                        status: u["status"]?.stringValue, locations: locations, rawInput: u["rawInput"],
                        output: output.isEmpty ? nil : output.joined(separator: "\n"), diffPaths: diffs, diffs: changes)
    }

    /// Reads one `session/update` notification's `update` object.
    public static func normalize(update u: JSONValue) -> Update {
        switch u["sessionUpdate"]?.stringValue {
        case "agent_message_chunk":
            return text(ofContent: u["content"]).map(Update.agentText) ?? .ignored
        case "agent_thought_chunk":
            return text(ofContent: u["content"]).map(Update.thought) ?? .ignored
        case "user_message_chunk":
            return text(ofContent: u["content"]).map(Update.userText) ?? .ignored
        case "tool_call":
            return toolCall(from: u).map(Update.toolCall) ?? .ignored
        case "tool_call_update":
            return toolCall(from: u).map(Update.toolCallUpdate) ?? .ignored
        case "plan":
            let entries = (u["entries"]?.arrayValue ?? []).compactMap { e -> PlanEntry? in
                guard let content = e["content"]?.stringValue else { return nil }
                return PlanEntry(content: content, status: e["status"]?.stringValue ?? "pending",
                                 priority: e["priority"]?.stringValue ?? "medium")
            }
            return .plan(entries)
        case "current_mode_update":
            return u["currentModeId"]?.stringValue.map(Update.modeChanged) ?? .ignored
        case "session_info_update":
            return u["title"]?.stringValue.map(Update.titleChanged) ?? .ignored
        case "config_option_update":
            let options = u["configOptions"]?.arrayValue ?? []
            func current(_ option: JSONValue?) -> String? { option?["currentValue"]?.stringValue ?? option?["value"]?.stringValue }
            let mode = current(options.first { $0["category"]?.stringValue == "mode" })
            let model = current(options.first(where: isModelOption))
            return mode == nil && model == nil ? .ignored : .configChanged(mode: mode, model: model)
        case "usage_update":
            let usage = ChatUsage(contextTokens: u["used"]?.intValue, contextSize: u["size"]?.intValue,
                                  costAmount: u[path: "cost", "amount"]?.doubleValue,
                                  costCurrency: u[path: "cost", "currency"]?.stringValue)
            return usage == ChatUsage() ? .ignored : .usage(usage)
        default:
            return .ignored
        }
    }

    // MARK: Permissions

    public static func permissionOptions(_ params: JSONValue) -> [PermissionOption] {
        (params["options"]?.arrayValue ?? []).compactMap { o in
            guard let id = o["optionId"]?.stringValue else { return nil }
            return PermissionOption(id: id, name: o["name"]?.stringValue ?? id, kind: o["kind"]?.stringValue ?? "allow_once")
        }
    }

    /// The reply to `session/request_permission`: the chosen option, or cancelled.
    public static func permissionResponse(optionID: String?) -> JSONValue {
        guard let optionID else { return ["outcome": ["outcome": "cancelled"]] }
        return ["outcome": ["outcome": "selected", "optionId": .string(optionID)]]
    }

    /// The absolute paths a tool call touches and the command it runs, for unattended policies.
    public static func toolFacts(toolCall t: JSONValue) -> (paths: [String], command: String?) {
        let input = t["rawInput"]
        var paths: [String] = []
        for key in ["file_path", "filePath", "path", "absolute_path", "absolutePath", "notebook_path", "source", "destination",
                    "old_path", "new_path", "oldPath", "newPath", "target", "dir_path", "dirPath", "directory", "dir", "cwd",
                    "workdir"] {
            if let value = input?[key]?.stringValue, !value.isEmpty { paths.append(Self.fileURLPath(value)) }
        }
        for key in ["paths", "file_paths", "files"] {
            for value in input?[key]?.stringArrayValue ?? [] where !value.isEmpty { paths.append(Self.fileURLPath(value)) }
        }
        if let uri = input?["uri"]?.stringValue, uri.hasPrefix("file://") { paths.append(Self.fileURLPath(uri)) }
        for location in t["locations"]?.arrayValue ?? [] {
            if let path = location["path"]?.stringValue { paths.append(path) }
        }
        for item in t["content"]?.arrayValue ?? [] where item["type"]?.stringValue == "diff" {
            if let path = item["path"]?.stringValue { paths.append(path) }
        }
        var command: String?
        if let c = input?["command"]?.stringValue {
            command = c
        } else if let parts = input?["command"]?.stringArrayValue, !parts.isEmpty {
            // Codex sends argv; `bash -lc "…"` carries the real command last.
            if parts.count >= 3, ["bash", "sh", "zsh", "/bin/bash", "/bin/sh", "/bin/zsh"].contains(parts[0]),
               ["-c", "-lc"].contains(parts[1]) {
                command = parts[2]
            } else {
                command = parts.joined(separator: " ")
            }
        } else if let c = input?["cmd"]?.stringValue {
            command = c
        }
        var seen = Set<String>()
        return (paths.filter { seen.insert($0).inserted }, command)
    }

    /// `file:///a/b` → `/a/b`; anything else unchanged.
    static func fileURLPath(_ value: String) -> String {
        guard value.hasPrefix("file://"), let url = URL(string: value), url.isFileURL else { return value }
        return url.path
    }

    /// The MCP server and tool a permission request is for, when the agent says so in
    /// structured form (Gemini's `_meta["gemini-cli"].mcp`).
    public static func mcpIdentity(toolCall t: JSONValue) -> (server: String, tool: String)? {
        guard let mcp = t[path: "_meta", "skydock", "mcp"] ?? t[path: "_meta", "gemini-cli", "mcp"] else { return nil }
        let server = mcp["serverName"]?.stringValue ?? mcp["server"]?.stringValue
        let tool = mcp["toolName"]?.stringValue ?? mcp["tool"]?.stringValue ?? mcp["name"]?.stringValue
        guard let server, let tool else { return nil }
        return (server, tool)
    }

    /// "Run: pytest tests/auth", "Edit: auth.py", "Use github.create_issue": what the agent wants
    /// to do, in a few words, with the longer form as detail.
    public static func permissionSummary(toolCall t: JSONValue) -> (action: String, detail: String?, kind: String?) {
        let kind = t["kind"]?.stringValue
        let title = t["title"]?.stringValue
        let input = t["rawInput"]
        func short(_ text: String, _ limit: Int = 90) -> String { Format.summarize(text, limit: limit) }
        func command() -> String? {
            if let c = input?["command"]?.stringValue { return c }
            if let parts = input?["command"]?.stringArrayValue, !parts.isEmpty { return parts.joined(separator: " ") }
            if let c = input?["cmd"]?.stringValue { return c }
            return nil
        }
        func path() -> String? {
            let p = input?["file_path"]?.stringValue ?? input?["path"]?.stringValue ?? input?["absolute_path"]?.stringValue
                ?? t["locations"]?.arrayValue?.first?["path"]?.stringValue
            return p.map { ($0 as NSString).lastPathComponent }
        }
        // Gemini puts MCP details in `_meta["gemini-cli"].mcp`; SkyDock's own chats in `_meta.skydock.mcp`.
        if let mcp = t[path: "_meta", "skydock", "mcp"] ?? t[path: "_meta", "gemini-cli", "mcp"] {
            let server = mcp["serverName"]?.stringValue ?? mcp["server"]?.stringValue
            let tool = mcp["toolName"]?.stringValue ?? mcp["tool"]?.stringValue ?? mcp["name"]?.stringValue
            if let server, let tool { return ("Use \(server).\(tool)", title, kind ?? "other") }
        }
        switch kind {
        case "execute":
            if let cmd = command() { return ("Run: " + short(cmd, 70), cmd.count > 70 ? cmd : nil, kind) }
        case "edit":
            if let p = path() { return ("Edit: " + p, title, kind) }
        case "delete":
            if let p = path() { return ("Delete: " + p, title, kind) }
        case "move":
            if let p = path() { return ("Move: " + p, title, kind) }
        case "read":
            if let p = path() { return ("Read: " + p, title, kind) }
        case "fetch":
            if let url = input?["url"]?.stringValue { return ("Fetch: " + short(url, 70), nil, kind) }
        default:
            break
        }
        // Claude's "Approve Plan": show the plan, not the JSON it arrives in.
        if let plan = input?["plan"]?.stringValue, !plan.isEmpty {
            let plain = plan.components(separatedBy: .newlines)
                .map { String($0.trimmingCharacters(in: .whitespaces).drop { "#>*-".contains($0) }).trimmingCharacters(in: .whitespaces) }
                .joined(separator: "\n")
            return (short(title ?? "Approve the plan"), short(plain, 200), kind)
        }
        if let title, !title.isEmpty { return (short(title), input.map { short($0.compactText, 200) }, kind) }
        if let cmd = command() { return ("Run: " + short(cmd, 70), nil, kind) }
        return ("Use a tool", nil, kind)
    }
}
