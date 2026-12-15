import Foundation

/// How SkyDock starts and signs in to each provider's ACP agent.
///
/// | Provider | Agent | Sign-in |
/// |---|---|---|
/// | Claude | `claude-agent-acp` (npm `@agentclientprotocol/claude-agent-acp`) | Claude Code's own login, or `ANTHROPIC_API_KEY` |
/// | GPT | `codex-acp` (npm `@agentclientprotocol/codex-acp`) | `codex login`, or an OpenAI API key (`api-key` method) |
/// | Gemini | `gemini --acp` (Gemini CLI) | a Gemini API key (`gemini-api-key` method) or Vertex AI |
/// | Antigravity | `agy acp` (Antigravity CLI) | `agy`'s own Google sign-in, or a Gemini API key |
public struct ProviderProfile: Sendable {
    public let provider: AgentProvider
    /// Commands to try, in order; the first whose program is found wins.
    public let candidates: [[String]]
    /// Used when the agent rejects the first form's flag (older Gemini CLIs: `--experimental-acp`).
    public let legacyCommand: [String]?
    /// Shown when nothing is installed.
    public let installHint: String
    /// Shown when the agent needs a sign-in SkyDock can't do for it.
    public let signInHint: String
    /// The Keychain secret holding the provider's API key (also the environment variable set).
    public let apiKeySecret: String
    /// Modes the agent is known to offer, used before a session exists. Agents report their own.
    public let knownModes: [SessionModeInfo]
    /// Modes that let the agent act without asking.
    public let unrestrictedModes: Set<String>

    /// Extra environment for the agent process.
    public func environment(apiKey: String?) -> [String: String] {
        guard let apiKey, !apiKey.isEmpty else { return [:] }
        switch provider {
        case .claude:
            return ["ANTHROPIC_API_KEY": apiKey]
        case .gpt:
            return ["OPENAI_API_KEY": apiKey, "CODEX_API_KEY": apiKey]
        case .gemini:
            // With a key, Gemini must not pick up a Google Cloud project and start a Vertex or
            // Google sign-in instead.
            return ["GEMINI_API_KEY": apiKey, "GOOGLE_CLOUD_PROJECT": ""]
        case .antigravity:
            // Only used when `agy` has no Google sign-in of its own.
            return ["GEMINI_API_KEY": apiKey]
        }
    }

    /// The method to pass to `authenticate`, or nil when SkyDock can't sign in for the person
    /// (terminal-only methods, browser logins).
    public func authMethod(from methods: [ACP.AuthMethod], hasAPIKey: Bool) -> String? {
        let usable = methods.filter { $0.type != "terminal" }
        guard hasAPIKey else { return nil }
        let preferred: [String]
        switch provider {
        case .gemini, .antigravity: preferred = ["gemini-api-key"]
        case .gpt: preferred = ["api-key", "openai-api-key"]
        case .claude: preferred = ["api-key", "anthropic-api-key"]
        }
        for id in preferred where usable.contains(where: { $0.id == id }) { return id }
        return usable.first { $0.id.lowercased().contains("api") && $0.id.lowercased().contains("key") }?.id
    }

    public func authenticateParams(methodID: String, apiKey: String?) -> JSONValue {
        var params: JSONValue = ["methodId": .string(methodID)]
        if provider == .gemini || provider == .antigravity, let apiKey, methodID == "gemini-api-key" {
            params = params.setting("_meta", to: ["api-key": .string(apiKey)])
        }
        return params
    }

    /// True when Gemini CLI says the personal Google sign-in it has can't be used any more
    /// ("This client is no longer supported for Gemini Code Assist for individuals…").
    public static func looksLikeRetiredSignIn(_ message: String) -> Bool {
        let s = message.lowercased()
        return s.contains("no longer supported") || s.contains("google_cloud_project")
    }

    /// True when the agent's error looks like its flag isn't known (an older CLI).
    public static func looksLikeUnknownFlag(_ stderr: String) -> Bool {
        let s = stderr.lowercased()
        return s.contains("unknown argument") || s.contains("unknown option") || s.contains("unrecognized option")
            || s.contains("unexpected argument")
    }
}

public enum ProviderCatalog {
    public static func profile(for provider: AgentProvider) -> ProviderProfile {
        switch provider {
        case .claude:
            return ProviderProfile(
                provider: .claude,
                candidates: [["claude-agent-acp"], ["claude-code-acp"]],
                legacyCommand: nil,
                installHint: "npm install -g @agentclientprotocol/claude-agent-acp",
                signInHint: "Open Terminal, run claude and sign in, or save an Anthropic API key in SkyDock.",
                apiKeySecret: "ANTHROPIC_API_KEY",
                knownModes: [
                    SessionModeInfo(id: "default", name: "Ask first", detail: "Asks before edits and commands"),
                    SessionModeInfo(id: "acceptEdits", name: "Accept edits", detail: "Edits files without asking"),
                    SessionModeInfo(id: "plan", name: "Plan only", detail: "Reads and plans, changes nothing"),
                    SessionModeInfo(id: "auto", name: "Auto", detail: "Decides when to ask"),
                    SessionModeInfo(id: "bypassPermissions", name: "Bypass permissions",
                                    detail: "Never asks", isUnrestricted: true),
                ],
                unrestrictedModes: ["bypassPermissions"])
        case .gpt:
            return ProviderProfile(
                provider: .gpt,
                candidates: [["codex-acp"]],
                legacyCommand: nil,
                installHint: "npm install -g @agentclientprotocol/codex-acp",
                signInHint: "Open Terminal and run codex login, or save an OpenAI API key in SkyDock.",
                apiKeySecret: "OPENAI_API_KEY",
                knownModes: [
                    SessionModeInfo(id: "read-only", name: "Read only", detail: "Reads files, changes nothing"),
                    SessionModeInfo(id: "workspace-write", name: "Workspace write", detail: "Edits inside the folder"),
                    SessionModeInfo(id: "agent", name: "Auto review", detail: "Works on its own, asks when unsure"),
                    SessionModeInfo(id: "agent-full-access", name: "Full access",
                                    detail: "Edits and runs anything", isUnrestricted: true),
                ],
                unrestrictedModes: ["agent-full-access"])
        case .gemini:
            return ProviderProfile(
                provider: .gemini,
                candidates: [["gemini", "--acp"]],
                legacyCommand: ["gemini", "--experimental-acp"],
                installHint: "npm install -g @google/gemini-cli",
                signInHint: "Save a Gemini API key (from Google AI Studio) in SkyDock. Gemini CLI no longer "
                    + "takes a personal Google sign-in; for that, use Antigravity.",
                apiKeySecret: "GEMINI_API_KEY",
                knownModes: [
                    SessionModeInfo(id: "default", name: "Ask first", detail: "Asks before edits and commands"),
                    SessionModeInfo(id: "autoEdit", name: "Auto edit", detail: "Edits files without asking"),
                    SessionModeInfo(id: "plan", name: "Plan only", detail: "Reads and plans, changes nothing"),
                    SessionModeInfo(id: "yolo", name: "YOLO", detail: "Never asks", isUnrestricted: true),
                ],
                unrestrictedModes: ["yolo"])
        case .antigravity:
            return ProviderProfile(
                provider: .antigravity,
                candidates: [["agy", "acp"]],
                legacyCommand: nil,
                installHint: "curl -fsSL https://antigravity.google/cli/install.sh | bash",
                signInHint: "Open Terminal, run agy and sign in with Google, or save a Gemini API key in SkyDock.",
                apiKeySecret: "GEMINI_API_KEY",
                knownModes: [
                    SessionModeInfo(id: "default", name: "Ask first", detail: "Asks before edits and commands"),
                    SessionModeInfo(id: "accept-edits", name: "Accept edits", detail: "Edits files without asking"),
                    SessionModeInfo(id: "plan", name: "Plan only", detail: "Reads and plans, changes nothing"),
                    SessionModeInfo(id: "auto", name: "Auto", detail: "Decides when to ask"),
                ],
                unrestrictedModes: [])
        }
    }

    /// Ranks modes from most to least careful, so a dispatched chat never gets a mode that
    /// allows more than the chat that asked for it.
    public static func permissiveness(of mode: String?, provider: AgentProvider) -> Int {
        guard let mode else { return 0 }
        let order: [String]
        switch provider {
        case .claude: order = ["plan", "default", "acceptEdits", "auto", "dontAsk", "bypassPermissions"]
        case .gpt: order = ["read-only", "workspace-write", "agent", "agent-full-access"]
        case .gemini: order = ["plan", "default", "autoEdit", "yolo"]
        case .antigravity: order = ["plan", "default", "accept-edits", "auto"]
        }
        return order.firstIndex(of: mode) ?? 1
    }

    /// The careful default mode of each provider.
    public static func defaultMode(for provider: AgentProvider) -> String {
        switch provider {
        case .claude: return "default"
        case .gpt: return "read-only"
        case .gemini, .antigravity: return "default"
        }
    }

    /// The most a dispatched chat on `provider` may get when the asking chat runs in `parentMode`
    /// on `parentProvider`: the requested mode if it allows no more, otherwise the safe default.
    public static func capMode(_ requested: String?, provider: AgentProvider, parentMode: String?,
                               parentProvider: AgentProvider?) -> String {
        let fallback = defaultMode(for: provider)
        guard let requested else { return fallback }
        let profile = profile(for: provider)
        if profile.unrestrictedModes.contains(requested) {
            // Never more than "ask first" unless the asking chat itself runs unrestricted.
            guard let parentProvider, let parentMode,
                  ProviderCatalog.profile(for: parentProvider).unrestrictedModes.contains(parentMode) else { return fallback }
            return requested
        }
        guard let parentProvider else {
            // Outside tools (no asking chat): any mode that still asks.
            return requested
        }
        let parentRank = permissiveness(of: parentMode, provider: parentProvider)
        let parentScale = max(1, permissivenessScale(parentProvider))
        let requestedRank = permissiveness(of: requested, provider: provider)
        let requestedScale = max(1, permissivenessScale(provider))
        // Compare on a common 0…1 scale.
        return Double(requestedRank) / Double(requestedScale) <= Double(parentRank) / Double(parentScale) ? requested : fallback
    }

    static func permissivenessScale(_ provider: AgentProvider) -> Int {
        switch provider {
        case .claude: return 5
        case .gpt: return 3
        case .gemini: return 3
        case .antigravity: return 3
        }
    }
}
