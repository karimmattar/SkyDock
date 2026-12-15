import Foundation

/// AI coding agents SkyDock shows usage for and runs in the Agent Hub. The raw values are saved
/// (usage records, settings), so they never change; `cursor` through `generic` come from earlier
/// versions and stay decodable.
public enum AgentKind: String, Codable, CaseIterable, Sendable {
    case claude, codex, gemini, antigravity, cursor, aider, opencode, copilot, generic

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
        case .generic: return "Agent"
        }
    }
}
