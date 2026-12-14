import Foundation

/// AI coding agents SkyDock knows how to track.
public enum AgentKind: String, Codable, CaseIterable, Sendable {
    case claude, codex, gemini, cursor, aider, opencode, copilot, generic

    public init(loose value: String) {
        let v = value.lowercased()
        if v.contains("claude") { self = .claude }
        else if v.contains("codex") { self = .codex }
        else if v.contains("gemini") { self = .gemini }
        else if v.contains("cursor") { self = .cursor }
        else if v.contains("aider") { self = .aider }
        else if v.contains("opencode") { self = .opencode }
        else if v.contains("copilot") { self = .copilot }
        else { self = AgentKind(rawValue: v) ?? .generic }
    }

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .gemini: return "Gemini CLI"
        case .cursor: return "Cursor"
        case .aider: return "Aider"
        case .opencode: return "opencode"
        case .copilot: return "Copilot"
        case .generic: return "Agent"
        }
    }

    /// Executable names used to detect running sessions without hooks.
    public var processNames: [String] {
        switch self {
        case .claude: return ["claude"]
        case .codex: return ["codex"]
        case .gemini: return ["gemini"]
        case .cursor: return ["cursor-agent"]
        case .aider: return ["aider"]
        case .opencode: return ["opencode"]
        case .copilot: return ["copilot"]
        case .generic: return []
        }
    }
}

public enum AgentState: String, Codable, CaseIterable {
    /// Session exists but is not doing anything.
    case idle
    /// Thinking or running tools.
    case working
    /// Blocked on the human (permission prompt or waiting for input).
    case waiting
    /// Finished its turn.
    case done
    /// Failed.
    case error
    /// Session ended — remove it.
    case ended

    public var needsAttention: Bool { self == .waiting || self == .error }
}

/// A normalized agent event, independent of which agent produced it.
public struct AgentEvent: Equatable, Codable {
    public var agent: AgentKind
    public var state: AgentState
    public var sessionID: String
    public var cwd: String?
    public var message: String?
    public var tool: String?

    public init(agent: AgentKind, state: AgentState, sessionID: String, cwd: String? = nil,
                message: String? = nil, tool: String? = nil) {
        self.agent = agent
        self.state = state
        self.sessionID = sessionID
        self.cwd = cwd
        self.message = message
        self.tool = tool
    }

    /// Project name derived from the working directory.
    public var projectName: String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }

    public var ipcParams: [String: String] {
        var p: [String: String] = [
            "agent": agent.rawValue,
            "state": state.rawValue,
            "session": sessionID,
        ]
        if let cwd { p["cwd"] = cwd }
        if let message { p["message"] = message }
        if let tool { p["tool"] = tool }
        return p
    }

    public init?(ipcParams p: [String: String]) {
        guard let agentRaw = p["agent"], let stateRaw = p["state"], let state = AgentState(rawValue: stateRaw) else {
            return nil
        }
        self.init(agent: AgentKind(loose: agentRaw), state: state,
                  sessionID: p["session"].flatMap { $0.isEmpty ? nil : $0 } ?? "default",
                  cwd: p["cwd"], message: p["message"], tool: p["tool"])
    }
}

/// Translates the hook payloads of different agents into `AgentEvent`s.
///
/// * Claude Code: hook JSON on stdin with `hook_event_name`, `session_id`, `cwd`, …
/// * Gemini CLI: Claude-compatible hook JSON (`BeforeAgent`, `AfterAgent`, `BeforeTool`, …).
/// * Cursor: hook JSON on stdin (`beforeSubmitPrompt`, `afterFileEdit`, `stop`, …).
/// * Codex: `notify` program receives a JSON string as its last argument
///   (`{"type":"agent-turn-complete", ...}`).
public enum AgentHookParser {
    public static func parse(agent: AgentKind, payload: String, fallbackCWD: String? = nil) -> AgentEvent? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let json = try? JSONParser.parse(trimmed) else {
            return nil
        }
        return parse(agent: agent, json: json, fallbackCWD: fallbackCWD)
    }

    public static func parse(agent: AgentKind, json: JSONValue, fallbackCWD: String? = nil) -> AgentEvent? {
        let sessionKeys = ["session_id", "sessionId", "conversation_id", "thread-id", "thread_id", "turn-id"]
        let session: String = sessionKeys.lazy.compactMap { json[$0]?.stringValue }.first ?? "default"
        var cwd: String? = json["cwd"]?.stringValue
        if cwd == nil { cwd = json["workspace_roots"]?.arrayValue?.first?.stringValue }
        if cwd == nil { cwd = fallbackCWD }

        // Codex `notify` payload.
        if let type = json["type"]?.stringValue {
            switch type {
            case "agent-turn-complete":
                let message = json["last-assistant-message"]?.stringValue
                return AgentEvent(agent: agent, state: .done, sessionID: session, cwd: cwd,
                                  message: message.map { summarize($0) } ?? "Turn complete")
            case "approval-requested", "exec-approval-request", "apply-patch-approval-request":
                return AgentEvent(agent: agent, state: .waiting, sessionID: session, cwd: cwd,
                                  message: "Needs your approval")
            default:
                break
            }
        }

        guard let eventName = json["hook_event_name"]?.stringValue ?? json["hookEventName"]?.stringValue
            ?? json["event"]?.stringValue else {
            return nil
        }
        let tool = json["tool_name"]?.stringValue ?? json["toolName"]?.stringValue
        let message = json["message"]?.stringValue

        switch normalize(eventName) {
        case "sessionstart":
            return AgentEvent(agent: agent, state: .idle, sessionID: session, cwd: cwd, message: "Session started")
        case "userpromptsubmit", "beforeagent", "beforesubmitprompt", "beforemodel":
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd, message: "Thinking…")
        case "pretooluse", "beforetool", "beforeshellexecution", "beforemcpexecution", "beforereadfile":
            let resolvedTool = tool ?? json["command"]?.stringValue.map { _ in "Shell" }
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd,
                              message: describeTool(resolvedTool, input: json["tool_input"] ?? json["toolInput"]),
                              tool: resolvedTool)
        case "posttooluse", "aftertool", "afterfileedit", "aftershellexecution", "aftermcpexecution", "aftermodel":
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd,
                              message: "Working…", tool: tool)
        case "precompact", "precompress":
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd, message: "Compacting context…")
        case "notification":
            let type = json["notification_type"]?.stringValue ?? json["notificationType"]?.stringValue
            return AgentEvent(agent: agent, state: .waiting, sessionID: session, cwd: cwd,
                              message: notificationMessage(message: message, type: type))
        case "permissionrequest":
            return AgentEvent(agent: agent, state: .waiting, sessionID: session, cwd: cwd,
                              message: tool.map { "Allow \($0)?" } ?? "Needs permission", tool: tool)
        case "stop", "afteragent":
            return AgentEvent(agent: agent, state: .done, sessionID: session, cwd: cwd, message: "Finished")
        case "subagentstop":
            // Sub-agents finishing does not end the parent's turn.
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd, message: "Sub-agent finished")
        case "sessionend":
            return AgentEvent(agent: agent, state: .ended, sessionID: session, cwd: cwd)
        case "error", "stopfailure":
            return AgentEvent(agent: agent, state: .error, sessionID: session, cwd: cwd, message: message ?? "Error")
        default:
            return nil
        }
    }

    static func normalize(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter }
    }

    static func notificationMessage(message: String?, type: String?) -> String {
        if let type {
            switch type {
            case "permission_prompt": return message.map { summarize($0) } ?? "Needs permission"
            case "idle_prompt": return "Waiting for your input"
            default: break
            }
        }
        guard let message, !message.isEmpty else { return "Needs your attention" }
        if message.lowercased().contains("waiting for your input") { return "Waiting for your input" }
        return summarize(message)
    }

    static func describeTool(_ tool: String?, input: JSONValue?) -> String {
        guard let tool else { return "Working…" }
        func file(_ key: String) -> String? {
            input?[key]?.stringValue.map { ($0 as NSString).lastPathComponent }
        }
        switch tool {
        case "Bash", "Shell", "run_shell_command":
            if let cmd = input?["command"]?.stringValue {
                return "$ " + summarize(cmd, limit: 48)
            }
            return "Running command"
        case "Edit", "MultiEdit", "Write", "replace", "write_file":
            return "Editing " + (file("file_path") ?? file("path") ?? "file")
        case "Read", "read_file":
            return "Reading " + (file("file_path") ?? file("path") ?? "file")
        case "Grep", "Glob", "search_file_content", "glob":
            return "Searching…"
        case "WebFetch", "WebSearch", "web_fetch", "google_web_search":
            return "Browsing the web"
        case "Task", "Agent":
            return "Running sub-agent"
        case "TodoWrite":
            return "Planning"
        default:
            if tool.hasPrefix("mcp__") {
                let parts = tool.split(separator: "_", omittingEmptySubsequences: true)
                return "Using " + (parts.count >= 2 ? String(parts[1]) : tool)
            }
            return "Using " + tool
        }
    }

    /// Single-line summary of possibly long, multi-line text.
    public static func summarize(_ text: String, limit: Int = 80) -> String {
        let oneLine = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard oneLine.count > limit else { return oneLine }
        return String(oneLine.prefix(limit - 1)) + "…"
    }
}
