import Foundation

// The agent hub's data model, shared by the daemon (`skydockd`), the app and the CLI. The
// daemon's SQLite database is the single source of truth for everything here.

/// The model providers SkyDock drives: Claude, GPT (Codex), Gemini (Gemini CLI) and
/// Antigravity (Antigravity CLI).
public enum AgentProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude, gpt, gemini, antigravity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .gpt: return "GPT"
        case .gemini: return "Gemini"
        case .antigravity: return "Antigravity"
        }
    }

    /// The agent that does the work, for settings and diagnostics.
    public var agentName: String {
        switch self {
        case .claude: return "Claude Agent"
        case .gpt: return "Codex"
        case .gemini: return "Gemini CLI"
        case .antigravity: return "Antigravity CLI"
        }
    }

    /// The agent family, for icons and colors.
    public var agentKind: AgentKind {
        switch self {
        case .claude: return .claude
        case .gpt: return .codex
        case .gemini: return .gemini
        case .antigravity: return .antigravity
        }
    }

    /// Accepts the names people type: `gpt`, `codex`, `openai`, `claude`, `anthropic`, `gemini`,
    /// `google`, `antigravity`, `agy`.
    public init?(loose value: String) {
        switch value.lowercased().trimmingCharacters(in: .whitespaces) {
        case "claude", "anthropic", "claude-code", "claudecode": self = .claude
        case "gpt", "codex", "openai", "chatgpt": self = .gpt
        case "gemini", "google", "gemini-cli": self = .gemini
        case "antigravity", "agy", "antigravity-cli": self = .antigravity
        default: return nil
        }
    }
}

/// How SkyDock talks to the agent: a local subprocess (ACP), a remote agent (A2A), or a model
/// through SkyDock's LLM gateway (`llm`: a chat with no folder and no tools).
public enum AgentTransport: String, Codable, CaseIterable, Sendable {
    case acp, a2a, llm
}

/// A chat's state, as the notch shows it.
public enum ChatStatus: String, Codable, CaseIterable, Sendable {
    case idle
    case running
    case awaitingApproval = "awaiting_approval"
    case error

    public var isActive: Bool { self == .running || self == .awaitingApproval }
}

/// Where an agent's sign-in comes from. People with both a subscription and an API key can
/// keep chats on the subscription and run automations on the key (or the other way round).
public enum AuthSource: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The API key saved in SkyDock when there is one, otherwise the agent's own sign-in.
    case auto
    /// Always the agent's own sign-in (your Claude, ChatGPT or Google plan); the key is never passed.
    case subscription
    /// Always the API key saved in SkyDock; nothing runs without one.
    case apiKey = "api_key"
    /// SkyDock's LLM gateway, with its routes, fallback and limits (agents that can use it).
    case gateway

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "API key if saved, else my sign-in"
        case .subscription: return "My subscription sign-in"
        case .apiKey: return "API key"
        case .gateway: return "SkyDock's models"
        }
    }

    /// The choices for a provider's agent: the gateway only for agents that can use it.
    public static func options(for provider: AgentProvider) -> [AuthSource] {
        ProviderCatalog.profile(for: provider).supportsGateway ? allCases : allCases.filter { $0 != .gateway }
    }
}

/// Who started a chat. Chats that agents start through SkyDock's MCP tools are marked so
/// that agents can only delete those, never yours.
public enum SessionOrigin: String, Codable, CaseIterable, Sendable {
    case user, automation, mcp, cli
}

public struct ChatSession: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var provider: AgentProvider
    public var transport: AgentTransport
    /// The provider's own session id (ACP) or context id (A2A).
    public var externalID: String?
    public var workspacePath: String
    public var permissionMode: String?
    /// The model the chat asked for, as the agent names it (nil: the agent's default).
    public var model: String?
    public var mcpProfileID: String?
    public var status: ChatStatus
    public var origin: SessionOrigin
    /// The chat this one was forked from, or the chat whose agent dispatched it.
    public var parentID: String?
    public var a2aAgentID: String?
    public var archived: Bool
    /// The latest line of the conversation, for lists.
    public var lastMessage: String?
    /// Why the chat stopped, when it failed.
    public var lastError: String?
    /// The person (or an automation) named the chat: titles the agent suggests don't replace it.
    public var customTitle: Bool
    /// The shared task this chat works on with others (set by handoffs), for task-scoped memory.
    public var taskID: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString.lowercased(), title: String, provider: AgentProvider,
                transport: AgentTransport = .acp, externalID: String? = nil, workspacePath: String,
                permissionMode: String? = nil, model: String? = nil, mcpProfileID: String? = nil,
                status: ChatStatus = .idle, origin: SessionOrigin = .user, parentID: String? = nil,
                a2aAgentID: String? = nil, archived: Bool = false, lastMessage: String? = nil,
                lastError: String? = nil, customTitle: Bool = false, taskID: String? = nil,
                createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.provider = provider
        self.transport = transport
        self.externalID = externalID
        self.workspacePath = workspacePath
        self.permissionMode = permissionMode
        self.model = model
        self.mcpProfileID = mcpProfileID
        self.status = status
        self.origin = origin
        self.parentID = parentID
        self.a2aAgentID = a2aAgentID
        self.archived = archived
        self.lastMessage = lastMessage
        self.lastError = lastError
        self.customTitle = customTitle
        self.taskID = taskID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// The folder's name, used to group chats by project. Chats without one are "No folder".
    public var projectName: String {
        guard hasFolder else { return Self.noFolder }
        let name = (workspacePath as NSString).lastPathComponent
        return name.isEmpty ? workspacePath : name
    }

    public static let noFolder = "No folder"

    /// Gateway chats work without a folder.
    public var hasFolder: Bool { transport != .llm && !workspacePath.isEmpty }

    /// Who answers, for titles and notices: the agent's name, or a gateway chat's model.
    public var agentName: String {
        transport == .llm ? GatewayChat.label(forModel: model) : provider.displayName
    }

    /// A title made from the first prompt: its first line, shortened.
    public static func title(fromPrompt prompt: String, limit: Int = 60) -> String {
        let firstLine = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "New chat" }
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// What happened in a chat, in order. Payloads are JSON objects; see `SessionEventPayload`.
public enum SessionEventKind: String, Codable, CaseIterable, Sendable {
    case userPrompt = "user_prompt"
    case textChunk = "text_chunk"
    case thoughtChunk = "thought_chunk"
    case toolCall = "tool_call"
    case toolResult = "tool_result"
    case plan
    case permissionRequest = "permission_req"
    case permissionResponse = "permission_res"
    case error
    case turnEnd = "turn_end"
    case info
}

public struct SessionEvent: Codable, Equatable, Identifiable, Sendable {
    public var id: Int64
    public var sessionID: String
    public var seq: Int
    public var kind: SessionEventKind
    public var payload: JSONValue
    public var ts: Date

    public init(id: Int64 = 0, sessionID: String, seq: Int, kind: SessionEventKind, payload: JSONValue, ts: Date = Date()) {
        self.id = id
        self.sessionID = sessionID
        self.seq = seq
        self.kind = kind
        self.payload = payload
        self.ts = ts
    }

    /// The event's text (prompts, answers, thoughts, errors), if it has one.
    public var text: String? { payload["text"]?.stringValue ?? payload["message"]?.stringValue }
}

// MARK: - Permissions

/// The person's answer to a permission request.
public enum PermissionDecision: String, Codable, CaseIterable, Sendable {
    case allowOnce = "allow_once"
    case allowSession = "allow_session"
    case deny
}

/// One of the choices an agent offers (ACP `PermissionOption`).
public struct PermissionOption: Codable, Equatable, Sendable {
    /// ACP option kinds: `allow_once`, `allow_always`, `reject_once`, `reject_always`.
    public var id: String
    public var name: String
    public var kind: String

    public init(id: String, name: String, kind: String) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

/// An agent asking to do something, waiting for an answer.
public struct PermissionRequest: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var sessionID: String
    public var provider: AgentProvider
    public var project: String
    /// What the agent wants to do, in a few words: `Run: pytest tests/auth`.
    public var action: String
    /// More detail (the full command, the file, the MCP server), when there is some.
    public var detail: String?
    /// ACP tool kind: read, edit, delete, move, search, execute, think, fetch, other.
    public var toolKind: String?
    public var toolCallID: String?
    public var options: [PermissionOption]
    /// For chats started by another agent through SkyDock's MCP tools: who asked.
    public var requestedBy: String?
    public var createdAt: Date

    public init(id: String = UUID().uuidString.lowercased(), sessionID: String, provider: AgentProvider, project: String,
                action: String, detail: String? = nil, toolKind: String? = nil, toolCallID: String? = nil,
                options: [PermissionOption], requestedBy: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.sessionID = sessionID
        self.provider = provider
        self.project = project
        self.action = action
        self.detail = detail
        self.toolKind = toolKind
        self.toolCallID = toolCallID
        self.options = options
        self.requestedBy = requestedBy
        self.createdAt = createdAt
    }

    /// The option that carries out `decision`, falling back sensibly when an agent offers
    /// fewer choices (no "always" option means Allow Session becomes Allow Once). Nil means
    /// the request should be answered as cancelled.
    public func option(for decision: PermissionDecision) -> PermissionOption? {
        func first(_ kinds: [String]) -> PermissionOption? {
            for kind in kinds { if let match = options.first(where: { $0.kind == kind }) { return match } }
            return nil
        }
        switch decision {
        case .allowOnce: return first(["allow_once", "allow_always"])
        case .allowSession: return first(["allow_always", "allow_once"])
        case .deny: return first(["reject_once", "reject_always"])
        }
    }
}

/// How unattended runs (automations, webhooks) answer permission requests. Unattended runs
/// also get worktree isolation and a hard timeout: these answers are not a sandbox.
public enum PermissionPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Refuse everything the agent asks for.
    case denyAll = "deny_all"
    /// Allow reading, searching and fetching; refuse edits and commands.
    case readOnly = "read_only"
    /// Allow reading and changing files (editing, deleting, moving) inside the run's own
    /// worktree, plus the commands and MCP servers on its allowlist; only with worktree isolation.
    case allowEditsInWorktree = "allow_edits_in_worktree"
    /// Ask in the notch; refuse if nobody answers within five minutes.
    case ask

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .denyAll: return "Refuse everything"
        case .readOnly: return "Read only"
        case .allowEditsInWorktree: return "Allow edits (in its own worktree)"
        case .ask: return "Ask me"
        }
    }

    /// The automatic answer for an unattended run, or nil when a person must be asked.
    ///
    /// Decided on what the request touches, not only its kind: agents edit files with their
    /// own tools, so a path outside the run's folder is refused even when edits are allowed.
    public func decision(for request: ToolRequestFacts) -> PermissionDecision? {
        let kind = request.kind ?? "other"
        let insideFolder = request.paths.allSatisfy { WorkspacePolicy.contains(root: request.workspace, path: $0) }
        /// Reading a file needs to name it: a read whose path SkyDock can't see could be anywhere.
        func readAllowed() -> Bool {
            switch kind {
            case "read": return !request.paths.isEmpty && insideFolder
            case "search", "fetch", "think": return insideFolder
            default: return false
            }
        }
        switch self {
        case .denyAll:
            return .deny
        case .ask:
            return nil
        case .readOnly:
            return readAllowed() ? .allowOnce : .deny
        case .allowEditsInWorktree:
            guard request.isolated else { return readAllowed() ? .allowOnce : .deny }
            switch kind {
            case "read", "search", "fetch", "think":
                return readAllowed() ? .allowOnce : .deny
            case "edit", "delete", "move":
                return !request.paths.isEmpty && insideFolder ? .allowOnce : .deny
            case "execute":
                guard let command = request.command else { return .deny }
                return ToolAllowlist.allowsCommand(command, allowlist: request.allowlist, workspace: request.workspace)
                    ? .allowOnce : .deny
            default:
                return ToolAllowlist.allowsMCPTool(title: request.title, server: request.mcpServer, allowlist: request.allowlist)
                    ? .allowOnce : .deny
            }
        }
    }
}

/// What an agent's permission request touches, for unattended policies.
public struct ToolRequestFacts: Equatable, Sendable {
    public var kind: String?
    /// Absolute paths it reads or changes (from its locations and input).
    public var paths: [String]
    /// The shell command, for `execute`.
    public var command: String?
    public var title: String?
    /// The MCP server a tool call belongs to, when the agent says so in structured form.
    public var mcpServer: String?
    /// The run's folder (its worktree).
    public var workspace: String
    public var isolated: Bool
    public var allowlist: [String]

    public init(kind: String?, paths: [String] = [], command: String? = nil, title: String? = nil, mcpServer: String? = nil,
                workspace: String, isolated: Bool, allowlist: [String] = []) {
        self.kind = kind
        self.paths = paths
        self.command = command
        self.title = title
        self.mcpServer = mcpServer
        self.workspace = workspace
        self.isolated = isolated
        self.allowlist = allowlist
    }
}

/// An automation's tool allowlist: commands (`npm test`, `swift build`, `pytest`) and MCP
/// servers (`mcp:github`, or `mcp:*` for all of the run's servers).
///
/// A command matches when its first words are exactly an entry's words. The rest may add
/// arguments, but never anything the shell would expand or chain (`$`, backticks, `;`, `|`,
/// redirections, backslashes, `~`), nor a path that leaves the run's folder (`..`, or an
/// absolute path outside it, also as `--flag=/path`).
public enum ToolAllowlist {
    /// Characters that chain, redirect, substitute or escape; a command with any is never matched.
    static let shellControl = [";", "&", "|", "`", "$", ">", "<", "\\", "\n", "\r", "\u{0}"]

    /// Splits a command into words the way a shell would for simple cases: spaces separate,
    /// quotes group. Nil when quotes don't balance.
    static func words(_ command: String) -> [String]? {
        var words: [String] = []
        var current = ""
        var quote: Character?
        var inWord = false
        for character in command {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
                continue
            }
            if character == "'" || character == "\"" {
                quote = character
                inWord = true
            } else if character == " " || character == "\t" {
                if inWord { words.append(current) }
                current = ""
                inWord = false
            } else {
                current.append(character)
                inWord = true
            }
        }
        guard quote == nil else { return nil }
        if inWord { words.append(current) }
        return words
    }

    /// True when an argument stays inside `workspace`: no `..` steps, no home-folder shortcut,
    /// and absolute paths (also after `=`) only inside it.
    static func argumentStaysInside(_ argument: String, workspace: String?) -> Bool {
        var candidates = [argument]
        if let equals = argument.firstIndex(of: "=") { candidates.append(String(argument[argument.index(after: equals)...])) }
        for value in candidates {
            if value.hasPrefix("~") { return false }
            let parts = value.split(separator: "/", omittingEmptySubsequences: false)
            if parts.contains("..") { return false }
            if value.hasPrefix("/") {
                guard let workspace, WorkspacePolicy.contains(root: workspace, path: value) else { return false }
            }
        }
        return true
    }

    public static func allowsCommand(_ command: String, allowlist: [String], workspace: String? = nil) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !shellControl.contains(where: { trimmed.contains($0) }),
              let words = words(trimmed), !words.isEmpty else { return false }
        return allowlist.contains { entry in
            let prefix = entry.trimmingCharacters(in: .whitespaces)
            guard !prefix.isEmpty, !prefix.hasPrefix("mcp:"), let entryWords = Self.words(prefix), !entryWords.isEmpty,
                  words.count >= entryWords.count, Array(words.prefix(entryWords.count)) == entryWords else { return false }
            return words.dropFirst(entryWords.count).allSatisfy { argumentStaysInside($0, workspace: workspace) }
        }
    }

    /// MCP tool calls are titled `mcp__server__tool` (Claude), `server.tool` or `Use server.tool`
    /// (Codex, Gemini); Gemini also names the server in its metadata. Only the start of the
    /// title counts, so a tool named after another server can't borrow its permission.
    public static func allowsMCPTool(title: String?, server: String? = nil, allowlist: [String]) -> Bool {
        let servers = allowlist.compactMap { $0.hasPrefix("mcp:") ? String($0.dropFirst(4)).lowercased() : nil }
        guard !servers.isEmpty else { return false }
        if servers.contains("*") { return true }
        if let server = server?.lowercased() { return servers.contains(server) }
        guard let named = mcpServer(fromTitle: title) else { return false }
        return servers.contains(named)
    }

    /// The server a tool call's title names, in any of the agents' styles.
    public static func mcpServer(fromTitle title: String?) -> String? {
        guard var text = title?.lowercased().trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if text.hasPrefix("mcp__") {
            let rest = text.dropFirst(5)
            guard let end = rest.range(of: "__") else { return nil }
            let name = String(rest[..<end.lowerBound])
            return name.isEmpty ? nil : name
        }
        if text.hasPrefix("use ") { text = String(text.dropFirst(4)) }
        guard let dot = text.firstIndex(of: "."), dot != text.startIndex else { return nil }
        let name = String(text[..<dot])
        return name.allSatisfy({ $0.isLetter || $0.isNumber || "_-".contains($0) }) ? name : nil
    }

    /// SkyDock's own tools that only read, which never need a person's approval.
    public static let skyDockReadOnlyTools: Set<String> = [
        "skydock_list_chats", "skydock_get_chat", "skydock_memory_search", "skydock_memory_list", "skydock_artifact_get",
        "skydock_artifact_list",
    ]

    /// True when a permission request is for one of SkyDock's own read-only tools, as the
    /// agent names it: `mcp__skydock__skydock_list_chats`, `skydock.skydock_get_chat`, or
    /// Gemini's metadata naming the server `skydock`.
    public static func isSkyDockReadOnly(title: String?, server: String?, tool: String?) -> Bool {
        if let server, let tool {
            return server.lowercased() == "skydock" && skyDockReadOnlyTools.contains(tool)
        }
        guard let title = title?.trimmingCharacters(in: .whitespaces) else { return false }
        for prefix in ["mcp__skydock__", "skydock.", "Use skydock.", "use skydock."] where title.hasPrefix(prefix) {
            let rest = String(title.dropFirst(prefix.count))
            let tool = rest.split(whereSeparator: { $0 == " " || $0 == "(" }).first.map(String.init) ?? rest
            return skyDockReadOnlyTools.contains(tool)
        }
        return false
    }
}

// MARK: - Providers

/// Whether a provider is ready to use, as found by the daemon's check.
public struct ProviderStatus: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Found and answered the ACP handshake.
        case ready
        /// Found, but not checked yet.
        case found
        /// The adapter (or CLI) isn't installed.
        case missing
        /// Found, but needs a sign-in or an API key.
        case needsAuth = "needs_auth"
        /// Found, but the handshake failed.
        case failed
    }

    public var provider: AgentProvider
    public var state: State
    /// The command SkyDock runs, as resolved on this Mac.
    public var command: [String]
    public var version: String?
    public var protocolVersion: Int?
    public var authMethods: [String]
    public var hasAPIKey: Bool
    public var modes: [SessionModeInfo]
    /// The models the agent offered in its last check, and the one it starts chats with.
    public var models: [AgentModelInfo]
    public var currentModel: String?
    /// Which program runs, and SkyDock's own install of it.
    public var adapter: AdapterStatus?
    public var detail: String?
    public var installHint: String
    public var checkedAt: Date?
    /// Whether SkyDock can open Terminal to sign in with the provider's own account.
    public var canSignInInTerminal: Bool

    public var id: String { provider.rawValue }

    public init(provider: AgentProvider, state: State, command: [String] = [], version: String? = nil,
                protocolVersion: Int? = nil, authMethods: [String] = [], hasAPIKey: Bool = false,
                modes: [SessionModeInfo] = [], models: [AgentModelInfo] = [], currentModel: String? = nil,
                adapter: AdapterStatus? = nil, detail: String? = nil, installHint: String, checkedAt: Date? = nil,
                canSignInInTerminal: Bool = false) {
        self.provider = provider
        self.state = state
        self.command = command
        self.version = version
        self.protocolVersion = protocolVersion
        self.authMethods = authMethods
        self.hasAPIKey = hasAPIKey
        self.modes = modes
        self.models = models
        self.currentModel = currentModel
        self.adapter = adapter
        self.detail = detail
        self.installHint = installHint
        self.checkedAt = checkedAt
        self.canSignInInTerminal = canSignInInTerminal
    }
}

/// A model an agent offers (an ACP config option of category "model", or its older `models`).
public struct AgentModelInfo: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var detail: String?

    public init(id: String, name: String, detail: String? = nil) {
        self.id = id
        self.name = name
        self.detail = detail
    }

    /// The model's name when it's in `models`, else its id.
    public static func name(of id: String?, in models: [AgentModelInfo]) -> String? {
        guard let id else { return nil }
        return models.first { $0.id == id }?.name ?? id
    }
}

/// A session mode an agent offers (ACP `SessionMode`): how much it may do without asking.
public struct SessionModeInfo: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var detail: String?
    /// Modes that let the agent act without asking (bypass, yolo, full access).
    public var isUnrestricted: Bool

    public init(id: String, name: String, detail: String? = nil, isUnrestricted: Bool = false) {
        self.id = id
        self.name = name
        self.detail = detail
        self.isUnrestricted = isUnrestricted
    }
}

/// Per-provider settings kept by the daemon.
public struct ProviderSettings: Codable, Equatable, Sendable {
    public var provider: AgentProvider
    /// Replaces the detected adapter: an absolute path, then its arguments.
    public var customCommand: [String]?
    public var defaultMode: String?
    /// The model new chats start with (nil: the agent's own default).
    public var defaultModel: String?
    /// Where chats you start get their sign-in.
    public var chatAuth: AuthSource
    /// Where automations (unattended runs) get theirs.
    public var automationAuth: AuthSource
    /// With the gateway: the gateway model (a route such as `skydock/smart`, or
    /// `provider/model`) every model the agent asks for goes to. Nil: the agent's own model
    /// names, which go to every provider that lists them.
    public var gatewayModel: String?

    public init(provider: AgentProvider, customCommand: [String]? = nil, defaultMode: String? = nil,
                defaultModel: String? = nil, chatAuth: AuthSource = .auto, automationAuth: AuthSource = .auto,
                gatewayModel: String? = nil) {
        self.provider = provider
        self.customCommand = customCommand
        self.defaultMode = defaultMode
        self.defaultModel = defaultModel
        self.chatAuth = chatAuth
        self.automationAuth = automationAuth
        self.gatewayModel = gatewayModel
    }

    /// True when chats or automations go through the gateway.
    public var usesGateway: Bool { chatAuth == .gateway || automationAuth == .gateway }
}

// MARK: - MCP

public enum MCPServerTransport: String, Codable, CaseIterable, Sendable {
    case stdio, http
}

/// A tool server registered once in SkyDock and handed to every agent that uses its profile.
public struct MCPServerConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var transport: MCPServerTransport
    /// stdio: the program and its arguments.
    public var command: String?
    public var args: [String]
    /// Plain environment variables (stdio).
    public var env: [String: String]
    /// Environment variables whose values live in the Keychain: name → secret name.
    public var secretEnv: [String: String]
    /// http: the endpoint.
    public var url: String?
    public var headers: [String: String]
    /// Headers whose values live in the Keychain: header → secret name.
    public var secretHeaders: [String: String]
    public var enabled: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString.lowercased(), name: String, transport: MCPServerTransport,
                command: String? = nil, args: [String] = [], env: [String: String] = [:],
                secretEnv: [String: String] = [:], url: String? = nil, headers: [String: String] = [:],
                secretHeaders: [String: String] = [:], enabled: Bool = true,
                createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.transport = transport
        self.command = command
        self.args = args
        self.env = env
        self.secretEnv = secretEnv
        self.url = url
        self.headers = headers
        self.secretHeaders = secretHeaders
        self.enabled = enabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Checks what can be checked without running it.
    public func validationError() -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Give the server a name." }
        if trimmed.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) == nil {
            return "Use letters, digits, dots, dashes or underscores in the name."
        }
        for secret in Array(secretEnv.values) + Array(secretHeaders.values) where !Self.isUserSecretName(secret) {
            return "Secrets for MCP servers must be ones you saved yourself (named user.<name>); “\(secret)” isn't."
        }
        switch transport {
        case .stdio:
            if (command ?? "").trimmingCharacters(in: .whitespaces).isEmpty { return "Enter the command that starts the server." }
        case .http:
            guard let url, let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), parsed.host != nil else {
                return "Enter the server's http(s) address."
            }
        }
        return nil
    }

    /// Keychain names people choose for their own secrets: `user.<letters, digits, . _ ->`.
    /// SkyDock's own tokens and the providers' API keys are never handed to MCP servers.
    public static func isUserSecretName(_ name: String) -> Bool {
        name.range(of: "^user\\.[A-Za-z0-9_.-]{1,64}$", options: .regularExpression) != nil
    }
}

/// A named set of MCP servers ("Coding Default", "DB Read-Only").
public struct MCPProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var serverIDs: [String]
    /// Also give agents SkyDock's own tools (list chats, dispatch tasks, notify the notch).
    public var includeSkyDockTools: Bool
    public var isDefault: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString.lowercased(), name: String, serverIDs: [String] = [],
                includeSkyDockTools: Bool = true, isDefault: Bool = false,
                createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.serverIDs = serverIDs
        self.includeSkyDockTools = includeSkyDockTools
        self.isDefault = isDefault
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Automations

public enum AutomationTrigger: String, Codable, CaseIterable, Identifiable, Sendable {
    case manual, cron, hotkey, fsevent, webhook

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .manual: return "Only when I run it"
        case .cron: return "On a schedule"
        case .hotkey: return "With a keyboard shortcut"
        case .fsevent: return "When files change"
        case .webhook: return "From a web request"
        }
    }
}

public enum IsolationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// A temporary Git worktree, removed afterwards unless the run changed something.
    case worktree
    /// The folder itself.
    case none

    public var id: String { rawValue }
}

public struct Automation: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var provider: AgentProvider
    public var transport: AgentTransport
    public var a2aAgentID: String?
    public var workspacePath: String
    /// The prompt, with placeholders such as `{{date}}`, `{{input}}` and `{{changed_files}}`.
    public var promptTemplate: String
    public var trigger: AutomationTrigger
    /// cron: `{"expression": "0 9 * * 1-5"}`; fsevent: `{"path": "...", "debounce": 2,
    /// "cooldown": 30}`; hotkey: `{"keyCode": 17, "modifiers": 6400}`; webhook: `{}`.
    public var triggerConfig: JSONValue
    public var mcpProfileID: String?
    public var permissionMode: String?
    /// The model runs use (nil: the provider's default model in SkyDock, else the agent's own).
    public var model: String?
    public var permissionPolicy: PermissionPolicy
    /// Commands and MCP servers an unattended run may use (see `ToolAllowlist`).
    public var allowedTools: [String]
    public var isolation: IsolationMode
    public var timeoutSeconds: Int
    public var enabled: Bool
    /// Offered to other agents through SkyDock's A2A server.
    public var exposed: Bool
    /// Stops a run once the agent reports spending more than this, in US dollars (nil: no cap).
    /// Only agents that report their cost can be held to it.
    public var maxCostUSD: Double?
    public var lastRunAt: Date?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString.lowercased(), name: String, provider: AgentProvider,
                transport: AgentTransport = .acp, a2aAgentID: String? = nil, workspacePath: String,
                promptTemplate: String, trigger: AutomationTrigger = .manual, triggerConfig: JSONValue = [:],
                mcpProfileID: String? = nil, permissionMode: String? = nil, model: String? = nil,
                permissionPolicy: PermissionPolicy = .readOnly, allowedTools: [String] = [],
                isolation: IsolationMode = .worktree,
                timeoutSeconds: Int = 900, enabled: Bool = true, exposed: Bool = false, maxCostUSD: Double? = nil,
                lastRunAt: Date? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.provider = provider
        self.transport = transport
        self.a2aAgentID = a2aAgentID
        self.workspacePath = workspacePath
        self.promptTemplate = promptTemplate
        self.trigger = trigger
        self.triggerConfig = triggerConfig
        self.mcpProfileID = mcpProfileID
        self.permissionMode = permissionMode
        self.model = model
        self.permissionPolicy = permissionPolicy
        self.allowedTools = allowedTools
        self.isolation = isolation
        self.timeoutSeconds = timeoutSeconds
        self.enabled = enabled
        self.exposed = exposed
        self.maxCostUSD = maxCostUSD
        self.lastRunAt = lastRunAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public static let minimumTimeout = 30
    public static let maximumTimeout = 6 * 3600

    /// Checks the parts that don't need the file system.
    public func validationError() -> String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the automation a name." }
        if promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write the prompt to send." }
        if transport == .acp, !workspacePath.hasPrefix("/") { return "Choose the folder it works in." }
        if transport == .a2a, a2aAgentID == nil { return "Choose the remote agent to send it to." }
        if timeoutSeconds < Self.minimumTimeout || timeoutSeconds > Self.maximumTimeout {
            return "Choose a time limit between 30 seconds and 6 hours."
        }
        if permissionPolicy == .allowEditsInWorktree, isolation != .worktree {
            return "Allowing edits needs worktree isolation."
        }
        if transport == .acp, let mode = permissionMode, ProviderCatalog.isUnrestricted(mode, provider: provider) {
            return "Automations can't use the “\(mode)” mode: it lets the agent act without asking, so the run's "
                + "permission policy couldn't protect your files. Choose a mode that asks."
        }
        if let maxCostUSD, !(maxCostUSD > 0 && maxCostUSD <= 10_000) {
            return "Choose a spending cap above $0, or none."
        }
        switch trigger {
        case .cron:
            guard let expression = triggerConfig["expression"]?.stringValue else { return "Enter a schedule." }
            do { _ = try CronSchedule(expression) } catch { return "\(error)" }
        case .fsevent:
            guard let path = triggerConfig["path"]?.stringValue, path.hasPrefix("/") else { return "Choose the folder to watch." }
        case .hotkey:
            guard triggerConfig["keyCode"]?.intValue != nil, triggerConfig["modifiers"]?.intValue != nil else {
                return "Record a keyboard shortcut."
            }
        case .manual, .webhook:
            break
        }
        return nil
    }
}

public struct AutomationRun: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable {
        case queued, running, succeeded, failed
        case timedOut = "timed_out"
        case cancelled, skipped

        public var isFinished: Bool { self != .queued && self != .running }
    }

    public var id: String
    public var automationID: String
    public var sessionID: String?
    /// What started it: manual, cron, hotkey, fsevent, webhook, mcp, a2a.
    public var trigger: String
    public var status: Status
    public var startedAt: Date
    public var finishedAt: Date?
    /// The agent's last answer, shortened.
    public var summary: String?
    /// Kept when the run changed files in its worktree.
    public var worktreePath: String?
    public var error: String?

    public init(id: String = UUID().uuidString.lowercased(), automationID: String, sessionID: String? = nil,
                trigger: String, status: Status = .queued, startedAt: Date = Date(), finishedAt: Date? = nil,
                summary: String? = nil, worktreePath: String? = nil, error: String? = nil) {
        self.id = id
        self.automationID = automationID
        self.sessionID = sessionID
        self.trigger = trigger
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.summary = summary
        self.worktreePath = worktreePath
        self.error = error
    }
}

// MARK: - Remote agents (A2A)

public struct A2AAgentRecord: Codable, Equatable, Identifiable, Sendable {
    /// The secrets a remote agent's token may come from: its own (`a2a.<id>`) or one of the
    /// person's (`user.<name>`), never a provider's API key or SkyDock's own tokens.
    public static func isAllowedSecretName(_ name: String, agentID: String) -> Bool {
        name == "a2a.\(agentID)" || MCPServerConfig.isUserSecretName(name)
    }

    public var id: String
    public var name: String
    /// Where the Agent Card is (or the agent's base URL).
    public var cardURL: String
    /// The JSON-RPC endpoint read from the card.
    public var endpointURL: String?
    /// Which model family the agent runs, for icons and grouping.
    public var provider: AgentProvider
    /// Keychain secret holding the `Authorization` header value, if the agent needs one.
    public var authSecretName: String?
    public var protocolVersion: String?
    public var description: String?
    public var skills: [String]
    public var streaming: Bool
    public var enabled: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString.lowercased(), name: String, cardURL: String, endpointURL: String? = nil,
                provider: AgentProvider, authSecretName: String? = nil, protocolVersion: String? = nil,
                description: String? = nil, skills: [String] = [], streaming: Bool = false, enabled: Bool = true,
                createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.cardURL = cardURL
        self.endpointURL = endpointURL
        self.provider = provider
        self.authSecretName = authSecretName
        self.protocolVersion = protocolVersion
        self.description = description
        self.skills = skills
        self.streaming = streaming
        self.enabled = enabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Daemon status

public struct DaemonStatus: Codable, Equatable, Sendable {
    public var version: String
    public var build: String
    public var protocolVersion: Int
    public var pid: Int32
    public var startedAt: Date
    public var runningChats: Int
    public var waitingChats: Int
    public var agentProcesses: Int
    public var preventingSleep: Bool
    public var mcpURL: String?
    public var a2aServerURL: String?
    public var databasePath: String
    /// The LLM gateway's base URL while it runs.
    public var gatewayURL: String?

    public init(version: String, build: String, protocolVersion: Int, pid: Int32, startedAt: Date,
                runningChats: Int, waitingChats: Int, agentProcesses: Int, preventingSleep: Bool,
                mcpURL: String?, a2aServerURL: String?, databasePath: String, gatewayURL: String? = nil) {
        self.version = version
        self.build = build
        self.protocolVersion = protocolVersion
        self.pid = pid
        self.startedAt = startedAt
        self.runningChats = runningChats
        self.waitingChats = waitingChats
        self.agentProcesses = agentProcesses
        self.preventingSleep = preventingSleep
        self.mcpURL = mcpURL
        self.a2aServerURL = a2aServerURL
        self.databasePath = databasePath
        self.gatewayURL = gatewayURL
    }
}

// MARK: - Attachments

/// A file or folder sent with a prompt (dropped on the notch or added in the chat window).
public struct ChatAttachment: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var name: String

    public init(path: String, name: String? = nil) {
        self.path = path
        self.name = name ?? (path as NSString).lastPathComponent
    }

    /// The MIME type guessed from the extension.
    public var mimeType: String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "pdf": return "application/pdf"
        case "json": return "application/json"
        case "md", "markdown": return "text/markdown"
        case "html", "htm": return "text/html"
        case "csv": return "text/csv"
        case "swift", "py", "js", "ts", "tsx", "jsx", "go", "rs", "rb", "java", "kt", "c", "h", "m", "cpp", "sh", "zsh",
             "yml", "yaml", "toml", "txt", "log", "xml", "sql", "css", "scss", "ini", "conf", "env", "diff", "patch":
            return "text/plain"
        default: return "application/octet-stream"
        }
    }

    public var isImage: Bool { ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(mimeType) }
}

// MARK: - Lenient decoding

// Records sent by the app, the CLI or a script may leave out what has a sensible default (a new
// id, timestamps, flags). Encoding is unchanged.

extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, default fallback: @autoclosure () -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback()
    }
}

private func newID() -> String { UUID().uuidString.lowercased() }

// Fields added after 2.0 decode with defaults, so an app and a service from different builds
// still understand each other while one of them restarts.
extension ChatSession {
    enum CodingKeys: String, CodingKey {
        case id, title, provider, transport, externalID, workspacePath, permissionMode, model, mcpProfileID, status
        case origin, parentID, a2aAgentID, archived, lastMessage, lastError, customTitle, taskID, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), title: try c.value(.title, default: "Chat"),
                  provider: try c.decode(AgentProvider.self, forKey: .provider),
                  transport: try c.value(.transport, default: .acp),
                  externalID: try c.decodeIfPresent(String.self, forKey: .externalID),
                  workspacePath: try c.value(.workspacePath, default: ""),
                  permissionMode: try c.decodeIfPresent(String.self, forKey: .permissionMode),
                  model: try c.decodeIfPresent(String.self, forKey: .model),
                  mcpProfileID: try c.decodeIfPresent(String.self, forKey: .mcpProfileID),
                  status: try c.value(.status, default: .idle), origin: try c.value(.origin, default: .user),
                  parentID: try c.decodeIfPresent(String.self, forKey: .parentID),
                  a2aAgentID: try c.decodeIfPresent(String.self, forKey: .a2aAgentID),
                  archived: try c.value(.archived, default: false),
                  lastMessage: try c.decodeIfPresent(String.self, forKey: .lastMessage),
                  lastError: try c.decodeIfPresent(String.self, forKey: .lastError),
                  customTitle: try c.value(.customTitle, default: false),
                  taskID: try c.decodeIfPresent(String.self, forKey: .taskID),
                  createdAt: try c.value(.createdAt, default: Date()), updatedAt: try c.value(.updatedAt, default: Date()))
    }
}

extension ProviderStatus {
    enum CodingKeys: String, CodingKey {
        case provider, state, command, version, protocolVersion, authMethods, hasAPIKey, modes, models, currentModel
        case adapter, detail, installHint, checkedAt, canSignInInTerminal
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(provider: try c.decode(AgentProvider.self, forKey: .provider), state: try c.decode(State.self, forKey: .state),
                  command: try c.value(.command, default: []), version: try c.decodeIfPresent(String.self, forKey: .version),
                  protocolVersion: try c.decodeIfPresent(Int.self, forKey: .protocolVersion),
                  authMethods: try c.value(.authMethods, default: []), hasAPIKey: try c.value(.hasAPIKey, default: false),
                  modes: try c.value(.modes, default: []), models: try c.value(.models, default: []),
                  currentModel: try c.decodeIfPresent(String.self, forKey: .currentModel),
                  adapter: try c.decodeIfPresent(AdapterStatus.self, forKey: .adapter),
                  detail: try c.decodeIfPresent(String.self, forKey: .detail),
                  installHint: try c.value(.installHint, default: ""),
                  checkedAt: try c.decodeIfPresent(Date.self, forKey: .checkedAt),
                  canSignInInTerminal: try c.value(.canSignInInTerminal, default: false))
    }
}

extension ProviderSettings {
    enum CodingKeys: String, CodingKey {
        case provider, customCommand, defaultMode, defaultModel, chatAuth, automationAuth, gatewayModel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(provider: try c.decode(AgentProvider.self, forKey: .provider),
                  customCommand: try c.decodeIfPresent([String].self, forKey: .customCommand),
                  defaultMode: try c.decodeIfPresent(String.self, forKey: .defaultMode),
                  defaultModel: try c.decodeIfPresent(String.self, forKey: .defaultModel),
                  chatAuth: try c.value(.chatAuth, default: .auto), automationAuth: try c.value(.automationAuth, default: .auto),
                  gatewayModel: try c.decodeIfPresent(String.self, forKey: .gatewayModel))
    }
}

extension Automation {
    enum CodingKeys: String, CodingKey {
        case id, name, provider, transport, a2aAgentID, workspacePath, promptTemplate, trigger, triggerConfig, mcpProfileID
        case permissionMode, model, permissionPolicy, allowedTools, isolation, timeoutSeconds, enabled, exposed, lastRunAt
        case createdAt, updatedAt, maxCostUSD
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.value(.id, default: newID()), name: try c.decode(String.self, forKey: .name),
                  provider: try c.decode(AgentProvider.self, forKey: .provider),
                  transport: try c.value(.transport, default: .acp),
                  a2aAgentID: try c.decodeIfPresent(String.self, forKey: .a2aAgentID),
                  workspacePath: try c.value(.workspacePath, default: ""),
                  promptTemplate: try c.decode(String.self, forKey: .promptTemplate),
                  trigger: try c.value(.trigger, default: .manual), triggerConfig: try c.value(.triggerConfig, default: [:]),
                  mcpProfileID: try c.decodeIfPresent(String.self, forKey: .mcpProfileID),
                  permissionMode: try c.decodeIfPresent(String.self, forKey: .permissionMode),
                  model: try c.decodeIfPresent(String.self, forKey: .model).flatMap { $0.isEmpty ? nil : $0 },
                  permissionPolicy: try c.value(.permissionPolicy, default: .readOnly),
                  allowedTools: try c.value(.allowedTools, default: []),
                  isolation: try c.value(.isolation, default: .worktree), timeoutSeconds: try c.value(.timeoutSeconds, default: 900),
                  enabled: try c.value(.enabled, default: true), exposed: try c.value(.exposed, default: false),
                  maxCostUSD: try c.decodeIfPresent(Double.self, forKey: .maxCostUSD).flatMap { $0 > 0 ? $0 : nil },
                  lastRunAt: try c.decodeIfPresent(Date.self, forKey: .lastRunAt),
                  createdAt: try c.value(.createdAt, default: Date()), updatedAt: try c.value(.updatedAt, default: Date()))
    }
}

extension MCPServerConfig {
    enum CodingKeys: String, CodingKey {
        case id, name, transport, command, args, env, secretEnv, url, headers, secretHeaders, enabled, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.value(.id, default: newID()), name: try c.decode(String.self, forKey: .name),
                  transport: try c.value(.transport, default: .stdio), command: try c.decodeIfPresent(String.self, forKey: .command),
                  args: try c.value(.args, default: []), env: try c.value(.env, default: [:]),
                  secretEnv: try c.value(.secretEnv, default: [:]), url: try c.decodeIfPresent(String.self, forKey: .url),
                  headers: try c.value(.headers, default: [:]), secretHeaders: try c.value(.secretHeaders, default: [:]),
                  enabled: try c.value(.enabled, default: true), createdAt: try c.value(.createdAt, default: Date()),
                  updatedAt: try c.value(.updatedAt, default: Date()))
    }
}

extension MCPProfile {
    enum CodingKeys: String, CodingKey {
        case id, name, serverIDs, includeSkyDockTools, isDefault, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.value(.id, default: newID()), name: try c.decode(String.self, forKey: .name),
                  serverIDs: try c.value(.serverIDs, default: []), includeSkyDockTools: try c.value(.includeSkyDockTools, default: true),
                  isDefault: try c.value(.isDefault, default: false), createdAt: try c.value(.createdAt, default: Date()),
                  updatedAt: try c.value(.updatedAt, default: Date()))
    }
}

extension A2AAgentRecord {
    enum CodingKeys: String, CodingKey {
        case id, name, cardURL, endpointURL, provider, authSecretName, protocolVersion, description, skills, streaming
        case enabled, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.value(.id, default: newID()), name: try c.value(.name, default: ""),
                  cardURL: try c.decode(String.self, forKey: .cardURL),
                  endpointURL: try c.decodeIfPresent(String.self, forKey: .endpointURL),
                  provider: try c.value(.provider, default: .claude),
                  authSecretName: try c.decodeIfPresent(String.self, forKey: .authSecretName),
                  protocolVersion: try c.decodeIfPresent(String.self, forKey: .protocolVersion),
                  description: try c.decodeIfPresent(String.self, forKey: .description), skills: try c.value(.skills, default: []),
                  streaming: try c.value(.streaming, default: false), enabled: try c.value(.enabled, default: true),
                  createdAt: try c.value(.createdAt, default: Date()), updatedAt: try c.value(.updatedAt, default: Date()))
    }
}
