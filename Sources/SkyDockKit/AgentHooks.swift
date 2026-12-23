import Foundation

// Terminal sessions of coding agents (Claude Code, Codex, Gemini CLI, Cursor…), reported by the
// hooks SkyDock adds to their settings when the person turns them on in Settings → AI → Agents → Terminal.
// Each hook runs `skydock agent-hook <agent>`, which turns the agent's payload into an
// `AgentEvent` and sends it to the app.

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
/// * Claude Code, Qwen Code, Droid and Codex's hooks: JSON on stdin with `hook_event_name`,
///   `session_id`, `cwd`, …
/// * Gemini CLI: Claude-compatible hook JSON (`BeforeAgent`, `AfterAgent`, `BeforeTool`, …).
/// * Antigravity: camelCase JSON (`hookEventName`, `conversationId`, `toolCall`).
/// * Cursor: hook JSON on stdin (`beforeSubmitPrompt`, `preToolUse`, `stop`, …).
/// * Copilot CLI: camelCase JSON (`sessionId`, `toolName`); the event name comes from the
///   hook command (`--event agentStop`), since the payload may not carry it.
/// * Windsurf: `agent_action_name`, `trajectory_id` and `tool_info`.
/// * Codex before 0.124: `notify` program receives a JSON string as its last argument
///   (`{"type":"agent-turn-complete", ...}`).
public enum AgentHookParser {
    public static func parse(agent: AgentKind, payload: String, fallbackCWD: String? = nil,
                             eventName: String? = nil) -> AgentEvent? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        let json: JSONValue
        if trimmed.isEmpty {
            // Some events carry nothing worth sending; the event name alone is enough.
            guard eventName != nil else { return nil }
            json = .object([])
        } else {
            guard let parsed = try? JSONParser.parse(trimmed) else { return nil }
            json = parsed
        }
        return parse(agent: agent, json: json, fallbackCWD: fallbackCWD, eventName: eventName)
    }

    public static func parse(agent: AgentKind, json: JSONValue, fallbackCWD: String? = nil,
                             eventName fallbackEvent: String? = nil) -> AgentEvent? {
        let sessionKeys = ["session_id", "sessionId", "conversation_id", "conversationId", "trajectory_id",
                           "thread-id", "thread_id", "turn-id"]
        let session: String = sessionKeys.lazy.compactMap { json[$0]?.stringValue }.first ?? "default"
        let toolInfo = json["tool_info"]
        var cwd: String? = json["cwd"]?.stringValue
        if cwd == nil { cwd = json["workspace_roots"]?.arrayValue?.first?.stringValue }
        if cwd == nil { cwd = json["workspacePaths"]?.arrayValue?.first?.stringValue }
        if cwd == nil { cwd = toolInfo?["cwd"]?.stringValue }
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
            ?? json["agent_action_name"]?.stringValue ?? json["event"]?.stringValue ?? fallbackEvent else {
            return nil
        }
        let tool = json["tool_name"]?.stringValue ?? json["toolName"]?.stringValue ?? json["toolCall"]?["name"]?.stringValue
        let input = json["tool_input"] ?? json["toolInput"] ?? json["toolCall"]?["args"] ?? toolArgs(json["toolArgs"])
        let message = json["message"]?.stringValue

        switch normalize(eventName) {
        case "sessionstart":
            return AgentEvent(agent: agent, state: .idle, sessionID: session, cwd: cwd, message: "Session started")
        case "userpromptsubmit", "userpromptsubmitted", "beforeagent", "beforesubmitprompt", "beforemodel",
             "preinvocation", "preuserprompt":
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd, message: "Thinking…")
        case "pretooluse", "beforetool", "beforeshellexecution", "beforemcpexecution", "beforereadfile":
            let resolvedTool = tool ?? json["command"]?.stringValue.map { _ in "Shell" }
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd,
                              message: describeTool(resolvedTool, input: input), tool: resolvedTool)
        case "preruncommand":
            let command = toolInfo?["command_line"]?.stringValue
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd,
                              message: command.map { "$ " + summarize($0, limit: 48) } ?? "Running command", tool: "Shell")
        case "prewritecode":
            let file = toolInfo?["file_path"]?.stringValue.map { ($0 as NSString).lastPathComponent }
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd,
                              message: "Editing " + (file ?? "file"), tool: "Edit")
        case "prereadcode":
            let file = toolInfo?["file_path"]?.stringValue.map { ($0 as NSString).lastPathComponent }
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd,
                              message: "Reading " + (file ?? "file"), tool: "Read")
        case "premcptooluse":
            let server = toolInfo?["mcp_server_name"]?.stringValue ?? toolInfo?["mcp_tool_name"]?.stringValue
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd,
                              message: server.map { "Using " + $0 } ?? "Working…", tool: server)
        case "posttooluse":
            // Cowork's plugin listens after tools rather than before them.
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd,
                              message: tool == nil ? "Working…" : describeTool(tool, input: input), tool: tool)
        case "aftertool", "afterfileedit", "aftershellexecution", "aftermcpexecution", "aftermodel", "postinvocation":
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
        case "stop", "afteragent", "agentstop", "postcascaderesponse":
            if let failure = stopFailure(json) {
                return AgentEvent(agent: agent, state: .error, sessionID: session, cwd: cwd, message: failure)
            }
            let last = json["last_assistant_message"]?.stringValue.flatMap { $0.isEmpty ? nil : summarize($0) }
            return AgentEvent(agent: agent, state: .done, sessionID: session, cwd: cwd, message: last ?? "Finished")
        case "subagentstop":
            // Sub-agents finishing does not end the parent's turn.
            return AgentEvent(agent: agent, state: .working, sessionID: session, cwd: cwd, message: "Sub-agent finished")
        case "sessionend":
            return AgentEvent(agent: agent, state: .ended, sessionID: session, cwd: cwd)
        case "error", "stopfailure", "erroroccurred":
            let detail = message ?? json["error"]?["message"]?.stringValue ?? json["error"]?.stringValue
            return AgentEvent(agent: agent, state: .error, sessionID: session, cwd: cwd,
                              message: detail.map { summarize($0) } ?? "Error")
        default:
            return nil
        }
    }

    /// Why a turn ended badly, when the stop event says so: Cursor's `status`, or Antigravity's
    /// `error`.
    static func stopFailure(_ json: JSONValue) -> String? {
        if json["status"]?.stringValue == "error" { return "Stopped with an error" }
        if let error = json["error"]?.stringValue, !error.isEmpty { return summarize(error) }
        if let error = json["error"]?["message"]?.stringValue, !error.isEmpty { return summarize(error) }
        return nil
    }

    /// Copilot CLI sends a tool's arguments as a JSON string.
    static func toolArgs(_ value: JSONValue?) -> JSONValue? {
        guard let value else { return nil }
        if let text = value.stringValue { return try? JSONParser.parse(text) }
        return value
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
        guard var tool else { return "Working…" }
        // Claude's Cowork runs its file and shell tools through a `workspace` MCP server.
        let workspace = "mcp__workspace__"
        if tool.hasPrefix(workspace), tool.count > workspace.count { tool = String(tool.dropFirst(workspace.count)) }
        func file(_ key: String) -> String? {
            input?[key]?.stringValue.map { ($0 as NSString).lastPathComponent }
        }
        // Agents spell their tools differently (Claude's `Bash`, Copilot's `bash`, Droid's `Execute`).
        switch tool.lowercased() {
        case "bash", "shell", "run_shell_command", "execute", "run_command", "exec_command", "local_shell":
            if let cmd = input?["command"]?.stringValue ?? input?["CommandLine"]?.stringValue {
                return "$ " + summarize(cmd, limit: 48)
            }
            return "Running command"
        case "edit", "multiedit", "write", "create", "replace", "write_file", "write_to_file", "replace_file_content":
            return "Editing " + (file("file_path") ?? file("path") ?? file("TargetFile") ?? "file")
        case "apply_patch":
            return "Editing files"
        case "read", "view", "read_file", "view_file":
            return "Reading " + (file("file_path") ?? file("path") ?? file("AbsolutePath") ?? "file")
        case "grep", "glob", "search_file_content", "ls", "list_dir", "find_by_name", "grep_search":
            return "Searching…"
        case "webfetch", "websearch", "web_fetch", "google_web_search", "fetch", "read_url_content", "search_web":
            return "Browsing the web"
        case "task", "agent":
            return "Running sub-agent"
        case "todowrite":
            return "Planning"
        default:
            if tool.hasPrefix("mcp__") {
                let parts = tool.split(separator: "_", omittingEmptySubsequences: true)
                return "Using " + (parts.count >= 2 ? String(parts[1]) : tool)
            }
            if tool.hasPrefix("browser_") { return "Using the browser" }
            return "Using " + tool
        }
    }

    /// Single-line summary of possibly long, multi-line text.
    public static func summarize(_ text: String, limit: Int = 80) -> String {
        Format.summarize(text, limit: limit)
    }}
