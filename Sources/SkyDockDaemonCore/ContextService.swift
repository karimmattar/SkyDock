import Foundation
import SkyDockKit

/// Shared context in the daemon: what each chat can see and change of the notes and artifacts
/// agents share, tasks, and handoffs from one agent to another.
///
/// Every chat reaches three places: its task, its folder and the global notes. A chat an
/// automation runs in a temporary worktree reaches its automation's real folder, so what it
/// learns is there for the next run. State-queue only unless noted.
final class ContextService: @unchecked Sendable {
    let store: Store
    let bus: EventBus
    let sessions: SessionManager
    let environment: EnvironmentResolver

    init(store: Store, bus: EventBus, sessions: SessionManager, environment: EnvironmentResolver) {
        self.store = store
        self.bus = bus
        self.sessions = sessions
        self.environment = environment
    }

    // MARK: Reach

    /// What one caller can see: a chat's task and folder (plus global notes), or, for the
    /// person's own tools, any folder they name.
    struct Reach: Equatable {
        var chat: ChatSession?
        var taskID: String?
        var workspace: String?

        var isAgent: Bool { chat != nil }

        /// The places a read covers. `filter`: all, task, workspace or global.
        func places(_ filter: String? = nil) -> [Store.MemoryPlace] {
            var places: [Store.MemoryPlace] = []
            let wanted = filter ?? "all"
            if wanted == "all" || wanted == "task", let taskID { places.append(.init(.task, taskID)) }
            if wanted == "all" || wanted == "workspace", let workspace { places.append(.init(.workspace, workspace)) }
            if wanted == "all" || wanted == "global" { places.append(.global) }
            return places
        }
    }

    /// The folder a chat's notes belong to: its automation's folder for runs in a worktree.
    func memoryRoot(of chat: ChatSession) -> String {
        if chat.origin == .automation, let run = try? store.run(sessionID: chat.id),
           let automation = try? store.automation(id: run.automationID), run.worktreePath != nil {
            return WorkspacePolicy.resolved(automation.workspacePath)
        }
        return WorkspacePolicy.resolved(chat.workspacePath)
    }

    func reach(chatID: String?, workspace: String? = nil) -> Reach {
        if let chatID, let chat = try? store.session(id: chatID) {
            // A gateway chat has no folder, so no folder notes.
            return Reach(chat: chat, taskID: chat.taskID, workspace: chat.hasFolder ? memoryRoot(of: chat) : nil)
        }
        let folder = workspace?.trimmingCharacters(in: .whitespaces)
        return Reach(chat: nil, taskID: nil,
                     workspace: folder.flatMap { $0.hasPrefix("/") ? WorkspacePolicy.resolved($0) : nil })
    }

    /// Whether an agent's chat may see another chat: same task, same folder (or one inside it),
    /// or a chat it started or that started it.
    func isRelated(_ other: ChatSession, to caller: ChatSession) -> Bool {
        if other.id == caller.id { return true }
        if let task = caller.taskID, other.taskID == task { return true }
        if caller.hasFolder, other.hasFolder,
           WorkspacePolicy.contains(root: memoryRoot(of: caller), path: WorkspacePolicy.resolved(other.workspacePath)) { return true }
        return isDescendant(other.id, of: caller.id) || isDescendant(caller.id, of: other.id)
    }

    /// True when `chatID` was started (directly or through others) by `ancestorID`.
    func isDescendant(_ chatID: String, of ancestorID: String) -> Bool {
        var current = (try? store.session(id: chatID))?.parentID
        var seen = Set<String>()
        while let id = current, seen.insert(id).inserted, seen.count <= 16 {
            if id == ancestorID { return true }
            current = (try? store.session(id: id))?.parentID
        }
        return false
    }

    /// Gives a chat a task when it has none (named after the chat), and returns the task's id.
    @discardableResult
    func ensureTask(for chatID: String) throws -> String {
        guard var chat = try store.session(id: chatID) else { throw AgentError.notFound("That chat") }
        if let taskID = chat.taskID, try store.task(id: taskID) != nil { return taskID }
        let task = AgentTask(title: chat.title, workspacePath: chat.hasFolder ? memoryRoot(of: chat) : nil)
        try store.saveTask(task)
        chat.taskID = task.id
        sessions.save(chat, touch: false)
        return task.id
    }

    func published(_ area: String, scope: Store.MemoryPlace? = nil) {
        bus.publish(DaemonEventType.contextUpdated, .object(dropNils: [
            ("area", .string(area)), ("scope", scope.map { .string($0.scope.rawValue) }),
            ("scopeID", scope.map { .string($0.scopeID) }),
        ]))
    }

    // MARK: Writing

    enum Writer {
        /// The person, in the app or the CLI: any scope.
        case person
        /// Outside MCP tools (the main token): the person's own, any scope.
        case outsideTool
        /// A chat's agent: its task or its folder; an automation's chat, only its own task.
        case agent(chatID: String)
    }

    /// Where a write lands, after checking the writer may write there.
    func place(for scope: MemoryScope, writer: Writer, reach: Reach, allowGlobal: Bool = true) throws -> Store.MemoryPlace {
        switch writer {
        case .person, .outsideTool:
            switch scope {
            case .global:
                guard allowGlobal else { throw AgentError.invalid("Artifacts belong to a folder or a task.") }
                return .global
            case .workspace:
                guard let workspace = reach.workspace else { throw AgentError.invalid("Give the folder (workspace_path) to save it for.") }
                return .init(.workspace, workspace)
            case .task:
                guard let taskID = reach.taskID else { throw AgentError.invalid("There's no task to save it for.") }
                return .init(.task, taskID)
            }
        case let .agent(chatID):
            let unattended = sessions.isUnattended(chatID)
            switch scope {
            case .global:
                throw AgentError.invalid("Agents can't change global notes; only the person can. Use task or workspace scope.")
            case .workspace where unattended:
                throw AgentError.invalid("Automation runs save notes and artifacts for their own run (task scope) only.")
            case .workspace:
                guard let workspace = reach.workspace else { throw AgentError.invalid("This chat has no folder.") }
                return .init(.workspace, workspace)
            case .task:
                return .init(.task, try reach.taskID ?? ensureTask(for: chatID))
            }
        }
    }

    func source(of writer: Writer) -> (name: String, sessionID: String?) {
        switch writer {
        case .person: return ("user", nil)
        case .outsideTool: return ("tool", nil)
        case let .agent(chatID):
            return ((try? store.session(id: chatID))?.provider.rawValue ?? "agent", chatID)
        }
    }

    // MARK: Resources

    func resources(for reach: Reach) -> [MCPResource] {
        var list = [MCPResource(uri: "skydock://workspace/pinned", name: "pinned-notes", title: "Pinned notes",
                                description: "Notes the person pinned for this task, this folder and everywhere, and the latest notes for this folder. Read before starting work.")]
        if reach.taskID != nil {
            list.append(MCPResource(uri: "skydock://task/current", name: "current-task", title: "This task",
                                    description: "The task this chat belongs to: its chats, handoffs and artifacts."))
        }
        return list
    }

    func readResource(_ uri: String, reach: Reach) -> String? {
        switch uri {
        case "skydock://workspace/pinned": return pinnedMarkdown(reach)
        case "skydock://task/current": return reach.taskID.flatMap { taskMarkdown($0) }
        default: return nil
        }
    }

    func pinnedMarkdown(_ reach: Reach) -> String {
        let places = reach.places()
        let pinned = (try? store.memoryEntries(in: places, pinnedOnly: true, limit: 40)) ?? []
        var lines = ["# Pinned notes", ""]
        if pinned.isEmpty { lines.append("_None yet._") }
        for note in pinned {
            lines.append("- **\(note.key)** (\(note.scope.title.lowercased())): \(note.content)")
        }
        let pinnedIDs = Set(pinned.map(\.id))
        let recent = ((try? store.memoryEntries(in: reach.places("all").filter { $0.scope != .global }, limit: 15)) ?? [])
            .filter { !pinnedIDs.contains($0.id) }
        if !recent.isEmpty {
            lines += ["", "# Latest notes", "", "Read one in full with skydock_memory_search.", ""]
            for note in recent.prefix(10) {
                lines.append("- **\(note.key)** (\(note.scope.title.lowercased()), v\(note.version)): "
                             + Format.summarize(note.content, limit: 160))
            }
        }
        return lines.joined(separator: "\n")
    }

    func taskMarkdown(_ taskID: String) -> String? {
        guard let task = try? store.task(id: taskID) else { return nil }
        var lines = ["# Task: \(task.title)", ""]
        if let folder = task.workspacePath { lines.append("Folder: `\(folder)`") }
        let chats = (try? store.sessions(taskID: taskID)) ?? []
        if !chats.isEmpty {
            lines += ["", "## Chats", ""]
            for chat in chats {
                lines.append("- `\(chat.id)` \(chat.agentName): \(chat.title) (\(chat.status.rawValue))")
            }
        }
        let handoffs = (try? store.handoffs(taskID: taskID)) ?? []
        if !handoffs.isEmpty {
            lines += ["", "## Handoffs", ""]
            for handoff in handoffs {
                lines.append("- \(handoff.from.provider.displayName) → \(handoff.to.displayName): "
                             + Format.summarize(handoff.nextInstruction, limit: 160))
            }
        }
        let artifacts = (try? store.artifacts(in: [.init(.task, taskID)], limit: 30)) ?? []
        if !artifacts.isEmpty {
            lines += ["", "## Artifacts", ""]
            for artifact in artifacts {
                lines.append("- `\(artifact.id)` \(artifact.name) (\(artifact.kind), \(artifact.lineCount) lines): \(artifact.summary)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Handoffs

    /// The facts a capsule is built from that need the state queue.
    struct HandoffFacts {
        var source: ChatSession
        var objective: String
        var latestRequest: String?
        var latestAnswer: String?
        var lastCheck: String?
        var openIssues: [String]
        var notes: [HandoffCapsule.Note]
        var artifacts: [HandoffCapsule.ArtifactRef]
        var root: String
    }

    /// Reads what a handoff needs from the chat's events and shared context (state queue).
    func handoffFacts(chatID: String, taskID: String) throws -> HandoffFacts {
        guard let source = try store.session(id: chatID) else { throw AgentError.notFound("That chat") }
        let first = try store.events(sessionID: chatID, afterSeq: -1, limit: 40)
        let events = try store.recentEvents(sessionID: chatID, limit: 400)
        func request(_ event: SessionEvent) -> String? {
            // A chat that began with a handoff: its objective and instruction, not the capsule.
            if let handoff = event.payload["handoff"] {
                return handoff["instruction"]?.stringValue ?? event.text
            }
            return event.text
        }
        let opening = first.first { $0.kind == .userPrompt }
        let objective = opening?.payload[path: "handoff", "objective"]?.stringValue
            ?? opening.flatMap(request) ?? source.title
        let lastPromptIndex = events.lastIndex { $0.kind == .userPrompt }
        let latestRequest = lastPromptIndex.flatMap { request(events[$0]) }
        let sinceLastPrompt = lastPromptIndex.map { Array(events[($0 + 1)...]) } ?? events
        var answer = sinceLastPrompt.filter { $0.kind == .textChunk }.compactMap(\.text).joined()
        if answer.isEmpty {
            answer = sessions.runtimes[chatID]?.lastAnswer
                ?? events.last { $0.kind == .textChunk }?.text ?? ""
        }

        var lastCheck: String?
        var results: [String: String] = [:]
        for event in events where event.kind == .toolResult {
            if let id = event.payload["toolCallId"]?.stringValue { results[id] = event.payload["status"]?.stringValue }
        }
        if let call = events.last(where: { $0.kind == .toolCall && $0.payload["kind"]?.stringValue == "execute" }) {
            let title = call.payload["title"]?.stringValue ?? "a command"
            let status = call.payload["toolCallId"]?.stringValue.flatMap { results[$0] }
            lastCheck = status.map { "\(title) (\($0))" } ?? title
        }

        var issues: [String] = []
        var actions: [String: String] = [:]
        for event in sinceLastPrompt {
            switch event.kind {
            case .error:
                if let message = event.payload["message"]?.stringValue { issues.append(message) }
            case .permissionRequest:
                if let id = event.payload["id"]?.stringValue { actions[id] = event.payload["action"]?.stringValue }
            case .permissionResponse:
                if event.payload["decision"]?.stringValue == PermissionDecision.deny.rawValue,
                   let id = event.payload["requestId"]?.stringValue {
                    issues.append("Not allowed: " + (actions[id] ?? "an action"))
                }
            default:
                break
            }
        }

        let root = memoryRoot(of: source)
        let places: [Store.MemoryPlace] = [.init(.task, taskID), .init(.workspace, root)]
        let pinned = (try? store.memoryEntries(in: places, pinnedOnly: true, limit: 8)) ?? []
        let recent = (try? store.memoryEntries(in: places, limit: 12)) ?? []
        var seen = Set<String>()
        let notes = (pinned + recent).filter { seen.insert($0.id).inserted }.prefix(HandoffCapsule.Limits.notes)
            .map { HandoffCapsule.Note(key: $0.key, content: $0.content) }
        let artifacts = ((try? store.artifacts(in: places, limit: HandoffCapsule.Limits.artifacts)) ?? [])
            .map { HandoffCapsule.ArtifactRef(id: $0.id, name: $0.name, kind: $0.kind, summary: $0.summary) }

        return HandoffFacts(source: source, objective: objective, latestRequest: latestRequest,
                            latestAnswer: answer.isEmpty ? nil : answer, lastCheck: lastCheck,
                            openIssues: Array(issues.suffix(HandoffCapsule.Limits.issues)), notes: Array(notes),
                            artifacts: artifacts, root: root)
    }

    /// Builds the capsule (off the state queue: it asks git about the folder).
    static func capsule(_ facts: HandoffFacts, taskID: String, to provider: AgentProvider, instruction: String,
                        environment: [String: String]) async -> HandoffCapsule {
        let folder = facts.source.workspacePath
        var branch: String?
        var changed: [String] = []
        let inside = await AutomationEngine.git(["rev-parse", "--is-inside-work-tree"], in: folder, environment: environment,
                                                timeout: 10)
        if inside.status == 0 {
            let head = await AutomationEngine.git(["rev-parse", "--abbrev-ref", "HEAD"], in: folder, environment: environment,
                                                  timeout: 10)
            if head.status == 0 { branch = head.output.trimmingCharacters(in: .whitespacesAndNewlines) }
            let stat = await AutomationEngine.git(["diff", "--stat=120", "HEAD", "--", "."], in: folder,
                                                  environment: environment, timeout: 15)
            if stat.status == 0 {
                // Drop the "N files changed" total: the list says it.
                changed = stat.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { $0.contains("|") }
            }
            let untracked = await AutomationEngine.git(["ls-files", "--others", "--exclude-standard", "--", "."], in: folder,
                                                       environment: environment, timeout: 15)
            if untracked.status == 0 {
                changed += untracked.output.split(separator: "\n").prefix(40).map { "\($0) (new)" }
            }
        }
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        return HandoffCapsule(taskID: taskID,
                              from: .init(provider: facts.source.provider, sessionID: facts.source.id, title: facts.source.title),
                              to: provider, objective: facts.objective, latestRequest: facts.latestRequest,
                              latestAnswer: facts.latestAnswer,
                              workspace: .init(root: folder, branch: branch, changedFiles: changed, lastCheck: facts.lastCheck),
                              notes: facts.notes, artifacts: facts.artifacts, openIssues: facts.openIssues,
                              nextInstruction: trimmed.isEmpty ? "Review the work so far and continue it." : trimmed)
    }
}
