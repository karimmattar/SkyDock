import Foundation

/// AI coding agents SkyDock shows usage for, follows in the terminal (through the hooks the
/// person turns on in Settings → AI → Agents → Terminal) and runs in the Agent Hub. The raw values are saved
/// (usage records, settings, hook commands), so they never change.
public enum AgentKind: String, Codable, CaseIterable, Sendable {
    case claude, codex, gemini, antigravity, cursor, aider, opencode, copilot, windsurf, qwen, droid, generic

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .gemini: return "Gemini CLI"
        case .antigravity: return "Antigravity"
        case .cursor: return "Cursor"
        case .aider: return "Aider"
        case .opencode: return "opencode"
        case .copilot: return "Copilot"
        case .windsurf: return "Windsurf"
        case .qwen: return "Qwen Code"
        case .droid: return "Droid"
        case .generic: return "Agent"
        }
    }
}

extension AgentKind {
    /// An agent from a loosely written name, as hooks and scripts pass it (`Claude Code`,
    /// `cursor-agent`). Anything unknown is `generic`.
    public init(loose value: String) {
        let v = value.lowercased()
        if v.contains("claude") { self = .claude }
        else if v.contains("codex") { self = .codex }
        else if v.contains("gemini") { self = .gemini }
        else if v.contains("antigravity") || v == "agy" { self = .antigravity }
        else if v.contains("cursor") { self = .cursor }
        else if v.contains("aider") { self = .aider }
        else if v.contains("opencode") { self = .opencode }
        else if v.contains("copilot") { self = .copilot }
        else if v.contains("windsurf") || v.contains("cascade") || v.contains("devin") { self = .windsurf }
        else if v.contains("qwen") { self = .qwen }
        else if v.contains("droid") || v.contains("factory") { self = .droid }
        else { self = AgentKind(rawValue: v) ?? .generic }
    }

    /// Executable names used to notice sessions running in a terminal without hooks.
    public var processNames: [String] {
        switch self {
        case .claude: return ["claude"]
        case .codex: return ["codex"]
        case .gemini: return ["gemini"]
        case .antigravity: return ["agy"]
        case .cursor: return ["cursor-agent"]
        case .aider: return ["aider"]
        case .opencode: return ["opencode"]
        case .copilot: return ["copilot"]
        case .windsurf: return []
        case .qwen: return ["qwen"]
        case .droid: return ["droid"]
        case .generic: return []
        }
    }

    /// The agents whose settings SkyDock can add its hooks to.
    /// Terminal agents first, then editors and apps; `HookTarget.all` says where each hook goes.
    public static let hookable: [AgentKind] = [.claude, .codex, .gemini, .copilot, .qwen, .droid,
                                               .antigravity, .cursor, .windsurf]
}
