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
    /// What to run in Terminal to sign in with the provider's own account, when the agent
    /// doesn't say (agents that offer an ACP terminal sign-in name their own command).
    public let signInCommand: [String]?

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

    /// True when the agent can run through SkyDock's gateway: Claude Code speaks Anthropic's
    /// Messages API, Codex the Responses API, and Gemini CLI and Antigravity Google's Gemini API,
    /// all of which the gateway serves.
    public var supportsGateway: Bool { true }

    /// The gateway model the agent uses when none is picked: Claude Code's and Codex's own model
    /// names go to the providers that list them, but Gemini CLI and Antigravity also call
    /// internal models of their own (`…-customtools`, small helpers) that no provider lists, so
    /// they go to Auto.
    public var defaultGatewayModel: String? {
        switch provider {
        case .claude, .gpt: return nil
        case .gemini, .antigravity: return GatewayChat.defaultModel
        }
    }

    /// The name of the "no gateway model picked" choice in menus.
    public var ownGatewayModelsTitle: String {
        defaultGatewayModel == nil ? "\(provider.agentName)'s own models" : "Auto (each provider's default model)"
    }

    /// What the agent needs to send its model requests to SkyDock's gateway.
    public struct GatewayLaunch: Equatable, Sendable {
        public var environment: [String: String]
        /// Added to the agent's command.
        public var arguments: [String]
        /// The key the agent signs in with (Gemini CLI and Antigravity take the gateway's token
        /// as their Gemini API key).
        public var apiKey: String?
        /// The ACP `authenticate` request to send straight after the handshake, when the agent
        /// offers its method: Codex's `gateway` sign-in, Gemini CLI's API key (so neither falls
        /// back to a sign-in of its own). Agents that don't offer it rely on the rest.
        public var signIn: JSONValue?
        /// Antigravity's settings for these runs: a settings file of its own, in
        /// `~/.gemini/antigravity-cli/<antigravitySettingsFolder>/`.
        public var writesAntigravitySettings = false
    }

    /// The folder (under Antigravity's own) whose settings Antigravity reads when it runs on
    /// SkyDock's models (`agy acp --cli_dir_name <folder>`). Its conversations stay shared.
    public static let antigravitySettingsFolder = "skydock-models"

    /// Antigravity's settings for runs on SkyDock's models: the person's own settings, with the
    /// Gemini API (and so `GOOGLE_GEMINI_BASE_URL`) as its model provider.
    public static func antigravitySettings(from own: JSONValue?) -> JSONValue {
        let base = own?.objectValue != nil ? own! : [:]
        return base.setting("modelProvider", to: "gemini")
    }

    /// The environment variable Codex reads the gateway key from.
    public static let codexGatewayKeyVariable = "SKYDOCK_GATEWAY_KEY"

    /// How to send the agent's model requests to SkyDock's gateway at `origin`
    /// (`http://127.0.0.1:<port>`), or nil when the agent can't use it. With `model`, every
    /// model the agent asks for (its default and each family it switches to) is that one.
    public func gatewayLaunch(origin: String, token: String, model: String?) -> GatewayLaunch? {
        let model = model?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        switch provider {
        case .claude:
            var env = ["ANTHROPIC_BASE_URL": origin, "ANTHROPIC_AUTH_TOKEN": token]
            if let model {
                for name in ["ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL",
                             "ANTHROPIC_DEFAULT_HAIKU_MODEL"] {
                    env[name] = model
                }
            }
            return GatewayLaunch(environment: env, arguments: [])
        case .gpt:
            // codex-acp takes Codex's `-c key=value` settings (values in TOML): a model provider
            // for the gateway, which speaks the Responses API.
            // The base URL names the model: Codex asks for its own model names whatever it's told.
            func toml(_ text: String) -> String { JSONValue.string(text).compactText }
            let base = GatewayRouter.baseURL(origin: origin, model: model) + "/v1"
            let settings = [
                "model_provider=\(toml("skydock"))",
                "model_providers.skydock.name=\(toml("SkyDock gateway"))",
                "model_providers.skydock.base_url=\(toml(base))",
                "model_providers.skydock.env_key=\(toml(Self.codexGatewayKeyVariable))",
                "model_providers.skydock.wire_api=\(toml("responses"))",
            ]
            // codex-acp 2.15 asks for a ChatGPT or API key sign-in unless it's signed in to a gateway.
            let signIn: JSONValue = ["methodId": "gateway", "_meta": ["gateway": [
                "baseUrl": .string(base), "providerName": "SkyDock", "headers": ["Authorization": .string("Bearer \(token)")],
            ]]]
            return GatewayLaunch(environment: [Self.codexGatewayKeyVariable: token],
                                 arguments: settings.flatMap { ["-c", $0] }, signIn: signIn)
        case .gemini, .antigravity:
            // Both read `GOOGLE_GEMINI_BASE_URL` and sign in with a Gemini API key (SkyDock's
            // token). The base URL names the model, so their internal models go there too.
            let env = ["GOOGLE_GEMINI_BASE_URL": GatewayRouter.baseURL(origin: origin, model: model ?? defaultGatewayModel),
                       "GEMINI_API_KEY": token, "GOOGLE_CLOUD_PROJECT": "", "GOOGLE_GENAI_USE_VERTEXAI": "false"]
            if provider == .antigravity {
                // `agy acp` reads its settings from the folder `--cli_dir_name` names.
                return GatewayLaunch(environment: env, arguments: ["--cli_dir_name", Self.antigravitySettingsFolder],
                                     apiKey: token, writesAntigravitySettings: true)
            }
            return GatewayLaunch(environment: env, arguments: [], apiKey: token,
                                 signIn: authenticateParams(methodID: "gemini-api-key", apiKey: token))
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
                unrestrictedModes: ["bypassPermissions"],
                signInCommand: ["claude", "/login"])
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
                unrestrictedModes: ["agent-full-access"],
                signInCommand: ["codex", "login"])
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
                unrestrictedModes: ["yolo"],
                signInCommand: nil)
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
                unrestrictedModes: [],
                signInCommand: ["agy"])
        }
    }

    /// Ranks modes from most to least careful, so a dispatched chat never gets a mode that
    /// allows more than the chat that asked for it.
    public static func permissiveness(of mode: String?, provider: AgentProvider) -> Int {
        guard let mode else { return 0 }
        let order: [String]
        switch provider {
        // `dontAsk` refuses whatever isn't allowed in advance, so it sits with the careful modes.
        case .claude: order = ["plan", "dontAsk", "default", "acceptEdits", "auto", "bypassPermissions"]
        case .gpt: order = ["read-only", "workspace-write", "agent", "agent-full-access"]
        case .gemini: order = ["plan", "default", "autoEdit", "yolo"]
        case .antigravity: order = ["plan", "default", "accept-edits", "auto"]
        }
        return order.firstIndex(of: mode) ?? 1
    }

    /// True when `mode` lets the provider's agent act without asking.
    public static func isUnrestricted(_ mode: String?, provider: AgentProvider) -> Bool {
        guard let mode else { return false }
        return profile(for: provider).unrestrictedModes.contains(mode)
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

// MARK: - Refused models

/// Some agents answer a turn they can't run with ordinary text, not an error: Codex replies
/// "The 'x' model is not supported when using Codex with a ChatGPT account." and ends the turn
/// normally when the account's plan doesn't include the model its config names. Left alone, the
/// chat looks fine and an automation's run counts as a success. This spots those answers, so
/// the turn fails with a message that says what to do.
public enum ModelRefusal {
    /// Longer answers are real replies that happen to talk about models.
    static let maximumLength = 600

    // Each pattern captures the model's name.
    private static let patterns: [NSRegularExpression] = [
        // Codex: The 'gpt-x' model is not supported when using Codex with a ChatGPT account.
        #"the\s+['"`‘“]?([\w.:/-]+)['"`’”]?\s+model\s+is\s+not\s+supported"#,
        // OpenAI: The model `gpt-x` does not exist or you do not have access to it.
        #"the\s+model\s+['"`‘“]?([\w.:/-]+)['"`’”]?\s+does\s+not\s+exist"#,
        // Claude Code: There's an issue with the selected model (claude-x). It may not exist…
        #"issue\s+with\s+the\s+selected\s+model\s+\(([^)\s]+)\)"#,
        // Gemini: models/gemini-x is not found for API version v1beta…
        #"models/([\w.-]+)\s+is\s+not\s+found"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// The model a turn's whole answer says the agent can't use, or nil when it isn't such an answer.
    public static func model(in answer: String) -> String? {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maximumLength else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for pattern in patterns {
            if let match = pattern.firstMatch(in: text, range: range),
               let name = Range(match.range(at: 1), in: text) {
                return String(text[name])
            }
        }
        return nil
    }

    /// What the chat says instead: which model was refused and the two ways to pick another.
    public static func message(provider: AgentProvider, model: String) -> String {
        "\(provider.agentName) can't use the model “\(model)” with this account. "
            + "Choose another model for this chat from the model menu, or set the one new chats start with "
            + "in Settings → AI → Agents (or run: skydock providers model \(provider.rawValue) <model>)."
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
