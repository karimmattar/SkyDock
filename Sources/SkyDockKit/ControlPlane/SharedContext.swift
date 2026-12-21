import Foundation

// Shared context: what lets Claude, GPT, Gemini and Antigravity work on one piece of work
// together without each one starting from scratch.
//
// * **Tasks** group the chats that work toward one goal (a handoff puts both chats in one).
// * **Memory** holds short notes (decisions, conventions, findings) in three scopes: global
//   (everywhere), workspace (one folder) and task (the chats of one task).
// * **Artifacts** pass longer deliverables (plans, reviews, logs) by reference.
// * **Handoffs** move a piece of work to another agent with a compact capsule instead of the
//   raw transcript.
//
// The daemon stores all of it in its SQLite database; agents reach it through SkyDock's MCP
// tools, which bind every call to the calling chat's folder and task.

/// How far a memory note reaches.
public enum MemoryScope: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Every chat, in every folder (your conventions and preferences).
    case global
    /// Every chat in one folder (architecture notes, quirks of the project).
    case workspace
    /// The chats of one task (a plan, what was tried, what's left).
    case task

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .global: return "Everywhere"
        case .workspace: return "This folder"
        case .task: return "This task"
        }
    }
}

/// A goal several chats work on, possibly with different providers.
public struct AgentTask: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable {
        case active, done, archived
    }

    public var id: String
    public var title: String
    public var workspacePath: String?
    public var status: Status
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = "tsk_" + UUID().uuidString.lowercased(), title: String, workspacePath: String? = nil,
                status: Status = .active, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.workspacePath = workspacePath
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// One note in shared memory. Keys are unique per scope; writing a key again makes a new
/// version, and deleting leaves a tombstone that can be restored.
public struct MemoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var scope: MemoryScope
    /// `global`, the folder's path, or the task's id.
    public var scopeID: String
    public var key: String
    public var content: String
    public var tags: [String]
    /// Who wrote it: a provider (`claude`, `gpt`…) or `user`.
    public var source: String
    public var sourceSessionID: String?
    /// Pinned notes are handed to agents up front (`skydock://workspace/pinned`).
    public var pinned: Bool
    public var version: Int
    public var deletedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = "mem_" + UUID().uuidString.lowercased(), scope: MemoryScope, scopeID: String, key: String,
                content: String, tags: [String] = [], source: String, sourceSessionID: String? = nil, pinned: Bool = false,
                version: Int = 1, deletedAt: Date? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.scope = scope
        self.scopeID = scopeID
        self.key = key
        self.content = content
        self.tags = tags
        self.source = source
        self.sourceSessionID = sourceSessionID
        self.pinned = pinned
        self.version = version
        self.deletedAt = deletedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public static let maxKeyLength = 120
    public static let maxContentBytes = 16 * 1024
    public static let maxTags = 12

    /// Checks a key, content and tags before they're stored.
    public static func validationError(key: String, content: String, tags: [String]) -> String? {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey.isEmpty { return "key is required" }
        if trimmedKey.count > maxKeyLength { return "key is longer than \(maxKeyLength) characters" }
        if trimmedKey.contains(where: \.isNewline) { return "key must be one line" }
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "content is required" }
        if content.utf8.count > maxContentBytes {
            return "content is over \(maxContentBytes / 1024) KB; save long text as an artifact instead"
        }
        if tags.count > maxTags { return "at most \(maxTags) tags" }
        return nil
    }
}

/// A deliverable one agent leaves for others: a plan, a review, a log, a spec.
public struct ArtifactRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// `workspace` or `task`.
    public var scope: MemoryScope
    public var scopeID: String
    public var name: String
    /// plan, diff, review, log, spec, note…
    public var kind: String
    public var mimeType: String
    /// One line, shown in lists and handoffs.
    public var summary: String
    public var sizeBytes: Int
    public var lineCount: Int
    public var sha256: String
    public var source: String
    public var sourceSessionID: String?
    public var createdAt: Date

    public init(id: String = "art_" + UUID().uuidString.lowercased(), scope: MemoryScope, scopeID: String, name: String,
                kind: String, mimeType: String = "text/markdown", summary: String, sizeBytes: Int, lineCount: Int,
                sha256: String, source: String, sourceSessionID: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.scope = scope
        self.scopeID = scopeID
        self.name = name
        self.kind = kind
        self.mimeType = mimeType
        self.summary = summary
        self.sizeBytes = sizeBytes
        self.lineCount = lineCount
        self.sha256 = sha256
        self.source = source
        self.sourceSessionID = sourceSessionID
        self.createdAt = createdAt
    }

    /// Bodies up to this size live in the database; bigger ones in a 0600 file beside it.
    public static let inlineLimit = 64 * 1024
    public static let maxBytes = 8 * 1_048_576
    public static let kinds = ["plan", "diff", "review", "log", "spec", "report", "note", "data"]
}

/// What one agent hands to the next: compact (aimed at 500–1,500 tokens), built from facts
/// SkyDock already has (the conversation, the folder's git state, shared memory and artifacts)
/// rather than the raw transcript, so the next agent starts focused.
public struct HandoffCapsule: Codable, Equatable, Sendable {
    public struct Source: Codable, Equatable, Sendable {
        public var provider: AgentProvider
        public var sessionID: String
        public var title: String

        public init(provider: AgentProvider, sessionID: String, title: String) {
            self.provider = provider
            self.sessionID = sessionID
            self.title = title
        }
    }

    public struct WorkspaceState: Codable, Equatable, Sendable {
        public var root: String
        public var branch: String?
        /// `git diff --stat` lines: `src/auth.py | 12 +++--`.
        public var changedFiles: [String]
        /// The last command the agent ran and how it ended.
        public var lastCheck: String?

        public init(root: String, branch: String? = nil, changedFiles: [String] = [], lastCheck: String? = nil) {
            self.root = root
            self.branch = branch
            self.changedFiles = changedFiles
            self.lastCheck = lastCheck
        }
    }

    public struct Note: Codable, Equatable, Sendable {
        public var key: String
        public var content: String

        public init(key: String, content: String) {
            self.key = key
            self.content = content
        }
    }

    public struct ArtifactRef: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var kind: String
        public var summary: String

        public init(id: String, name: String, kind: String, summary: String) {
            self.id = id
            self.name = name
            self.kind = kind
            self.summary = summary
        }
    }

    public var handoffID: String
    public var taskID: String
    public var from: Source
    public var to: AgentProvider
    /// What the person set out to do (the conversation's first request).
    public var objective: String
    /// Where the conversation got to: the latest request and the agent's latest answer.
    public var latestRequest: String?
    public var latestAnswer: String?
    public var workspace: WorkspaceState
    public var notes: [Note]
    public var artifacts: [ArtifactRef]
    /// Errors and refused actions from the last turns.
    public var openIssues: [String]
    public var nextInstruction: String
    public var createdAt: Date

    public init(handoffID: String = "ho_" + UUID().uuidString.lowercased(), taskID: String, from: Source, to: AgentProvider,
                objective: String, latestRequest: String? = nil, latestAnswer: String? = nil, workspace: WorkspaceState,
                notes: [Note] = [], artifacts: [ArtifactRef] = [], openIssues: [String] = [], nextInstruction: String,
                createdAt: Date = Date()) {
        self.handoffID = handoffID
        self.taskID = taskID
        self.from = from
        self.to = to
        self.objective = objective
        self.latestRequest = latestRequest
        self.latestAnswer = latestAnswer
        self.workspace = workspace
        self.notes = notes
        self.artifacts = artifacts
        self.openIssues = openIssues
        self.nextInstruction = nextInstruction
        self.createdAt = createdAt
    }

    /// Size limits that keep a capsule within roughly 1,500 tokens.
    public enum Limits {
        public static let objective = 1_200
        public static let request = 800
        public static let answer = 2_400
        public static let note = 400
        public static let notes = 8
        public static let artifacts = 8
        public static let changedFiles = 20
        public static let issues = 4
        public static let instruction = 2_000
    }

    /// The capsule as the opening message of the next agent's chat.
    public func markdown() -> String {
        var lines: [String] = []
        lines.append("## SkyDock handoff (from \(from.provider.displayName))")
        lines.append("")
        lines.append("You're continuing work another agent started in this folder. What it did is summarized "
            + "below; you don't need to repeat it.")
        lines.append("")
        lines.append("**Objective:** " + Format.summarize(objective, limit: Limits.objective))
        if let latestRequest, !latestRequest.isEmpty, latestRequest != objective {
            lines.append("")
            lines.append("**Latest request:** " + Format.summarize(latestRequest, limit: Limits.request))
        }
        if let latestAnswer, !latestAnswer.isEmpty {
            lines.append("")
            lines.append("**Where it got to:**")
            lines.append(Self.quoted(Self.clip(latestAnswer, Limits.answer)))
        }
        lines.append("")
        var state = "**Workspace:** `\(workspace.root)`"
        if let branch = workspace.branch, !branch.isEmpty { state += " on branch `\(branch)`" }
        lines.append(state)
        if !workspace.changedFiles.isEmpty {
            lines.append("Changed files:")
            for file in workspace.changedFiles.prefix(Limits.changedFiles) { lines.append("- `\(file)`") }
            if workspace.changedFiles.count > Limits.changedFiles {
                lines.append("- … and \(workspace.changedFiles.count - Limits.changedFiles) more")
            }
        }
        if let lastCheck = workspace.lastCheck, !lastCheck.isEmpty {
            lines.append("Last command: " + Format.summarize(lastCheck, limit: 240))
        }
        if !notes.isEmpty {
            lines.append("")
            lines.append("**Shared notes:**")
            for note in notes.prefix(Limits.notes) {
                lines.append("- **\(note.key)**: " + Format.summarize(note.content, limit: Limits.note))
            }
        }
        if !artifacts.isEmpty {
            lines.append("")
            lines.append("**Artifacts** (read them with `skydock_artifact_get`):")
            for artifact in artifacts.prefix(Limits.artifacts) {
                lines.append("- `\(artifact.id)` \(artifact.name) (\(artifact.kind)): " + Format.summarize(artifact.summary, limit: 160))
            }
        }
        if !openIssues.isEmpty {
            lines.append("")
            lines.append("**Open issues:**")
            for issue in openIssues.prefix(Limits.issues) { lines.append("- " + Format.summarize(issue, limit: 300)) }
        }
        lines.append("")
        lines.append("Earlier chat: SkyDock chat `\(from.sessionID)` (\(from.title)). If SkyDock's tools are available, "
            + "`skydock_get_chat` reads it and `skydock_memory_search` finds shared notes; only use them if you need more.")
        lines.append("")
        lines.append("## Your task now")
        lines.append("")
        lines.append(Self.clip(nextInstruction, Limits.instruction))
        return lines.joined(separator: "\n")
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines) + " …"
    }

    static func quoted(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
    }
}

/// What an agent reported spending in a chat, when it reports it (ACP `usage_update`).
public struct ChatUsage: Codable, Equatable, Sendable {
    /// Tokens in the context window now, and its size.
    public var contextTokens: Int?
    public var contextSize: Int?
    /// What the chat has cost so far, as the agent reports it.
    public var costAmount: Double?
    public var costCurrency: String?

    public init(contextTokens: Int? = nil, contextSize: Int? = nil, costAmount: Double? = nil, costCurrency: String? = nil) {
        self.contextTokens = contextTokens
        self.contextSize = contextSize
        self.costAmount = costAmount
        self.costCurrency = costCurrency
    }

    /// The cost in US dollars, when the agent reports one in dollars.
    public var costUSD: Double? {
        guard let costAmount, (costCurrency ?? "USD").uppercased() == "USD" else { return nil }
        return costAmount
    }
}

/// Spots credentials in text agents want to share (notes, artifacts): shared context reaches
/// every agent, so a key pasted into it would leak to all of them. Matches well-known token
/// shapes only, so ordinary code and prose pass.
public enum SecretScanner {
    static let patterns: [String] = [
        "sk-ant-[A-Za-z0-9_-]{20,}",                       // Anthropic
        "\\bsk-(proj-|svcacct-)?[A-Za-z0-9_-]{32,}",        // OpenAI
        "\\bAIza[0-9A-Za-z_-]{35}\\b",                      // Google API key
        "\\bgh[pousr]_[A-Za-z0-9]{36,}",                    // GitHub
        "\\bgithub_pat_[A-Za-z0-9_]{40,}",
        "\\bglpat-[A-Za-z0-9_-]{20,}",                      // GitLab
        "\\bxox[abprs]-[A-Za-z0-9-]{10,}",                  // Slack
        "\\b(AKIA|ASIA)[0-9A-Z]{16}\\b",                    // AWS access key id
        "-----BEGIN ([A-Z]+ )?PRIVATE KEY-----",
        "\\bsd[cw]_[A-Za-z0-9_-]{30,}",                     // SkyDock's own tokens
    ]

    static let regexes: [NSRegularExpression] = patterns.compactMap { try? NSRegularExpression(pattern: $0) }

    public static func looksSecret(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return regexes.contains { $0.firstMatch(in: text, range: range) != nil }
    }
}
