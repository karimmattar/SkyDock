import Foundation
import SkyDockKit

/// The socket API for shared context (memory, artifacts) and handoffs: the person's side, so
/// every scope is open to it.
extension Daemon {
    /// Memory and artifact requests (state queue).
    func handleContext(_ method: String, _ params: JSONValue) throws -> JSONValue {
        let chatID = params["chatId"]?.stringValue
        var reach = context.reach(chatID: chatID, workspace: params["workspacePath"]?.stringValue)
        if chatID != nil, reach.chat == nil { throw AgentError.notFound("That chat") }
        if reach.taskID == nil, let taskID = params["taskId"]?.stringValue, try store.task(id: taskID) != nil {
            reach.taskID = taskID
        }
        let everything = chatID == nil && reach.workspace == nil && reach.taskID == nil
        let scopeFilter = params["scope"]?.stringValue
        let limit = min(1000, max(1, params["limit"]?.intValue ?? 300))

        switch method {
        case DaemonMethod.memoryList:
            let query = params["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let includeDeleted = params["includeDeleted"]?.boolValue ?? false
            let pinnedOnly = params["pinnedOnly"]?.boolValue ?? false
            var entries: [MemoryEntry]
            if everything {
                entries = query.isEmpty ? try store.allMemoryEntries(includeDeleted: includeDeleted, limit: limit)
                    : try store.searchAllMemory(query, limit: limit)
                if let scopeFilter, let scope = MemoryScope(rawValue: scopeFilter) { entries = entries.filter { $0.scope == scope } }
            } else if query.isEmpty {
                entries = try store.memoryEntries(in: reach.places(scopeFilter), includeDeleted: includeDeleted,
                                                  pinnedOnly: pinnedOnly, limit: limit)
            } else {
                entries = try store.searchMemory(query, in: reach.places(scopeFilter), limit: limit)
            }
            if pinnedOnly { entries = entries.filter(\.pinned) }
            return ["entries": try JSONValue(encoding: entries)]

        case DaemonMethod.memoryWrite:
            guard let scope = MemoryScope(rawValue: params["scope"]?.stringValue ?? "") else {
                throw AgentError.invalid("scope must be global, workspace or task")
            }
            if scope == .task, reach.taskID == nil, let chatID { reach.taskID = try context.ensureTask(for: chatID) }
            let place = try context.place(for: scope, writer: .person, reach: reach)
            let expected = params["expectedVersion"]?.intValue
            let entry = try store.writeMemory(place: place, key: params["key"]?.stringValue ?? "",
                                              content: params["content"]?.stringValue ?? "",
                                              tags: params["tags"]?.stringArrayValue ?? [], source: "user",
                                              pinned: params["pinned"]?.boolValue, expectedVersion: expected)
            context.published("memory", scope: place)
            return ["entry": try JSONValue(encoding: entry)]

        case DaemonMethod.memoryDelete:
            let id = try params.requiredString("id")
            guard let entry = try store.memoryEntry(id: id) else { throw AgentError.notFound("That note") }
            if params["restore"]?.boolValue == true {
                try store.restoreMemory(id: id)
            } else {
                try store.deleteMemory(id: id)
            }
            context.published("memory", scope: .init(entry.scope, entry.scopeID))
            return ["ok": true]

        case DaemonMethod.memoryPin:
            let id = try params.requiredString("id")
            guard let entry = try store.memoryEntry(id: id) else { throw AgentError.notFound("That note") }
            try store.pinMemory(id: id, pinned: params["pinned"]?.boolValue ?? true)
            context.published("memory", scope: .init(entry.scope, entry.scopeID))
            return ["ok": true]

        case DaemonMethod.artifactsList:
            var places = reach.places(scopeFilter).filter { $0.scope != .global }
            if everything {
                places = try store.tasks(limit: 200).map { Store.MemoryPlace(.task, $0.id) }
                    + Set(try store.sessions(includeArchived: true, limit: 1000).map { context.memoryRoot(of: $0) })
                    .sorted().map { Store.MemoryPlace(.workspace, $0) }
            }
            return ["artifacts": try JSONValue(encoding: try store.artifacts(in: places, limit: limit))]

        case DaemonMethod.artifactsGet:
            let id = try params.requiredString("id")
            guard let record = try store.artifact(id: id) else { throw AgentError.notFound("That artifact") }
            let body = try store.artifactBody(id: id) ?? ""
            let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
            let offset = max(0, params["offsetLines"]?.intValue ?? 0)
            let count = min(20_000, max(1, params["maxLines"]?.intValue ?? 5_000))
            let end = min(lines.count, offset + count)
            let content = offset < lines.count ? lines[offset..<end].joined(separator: "\n") : ""
            return .object(dropNils: [
                ("artifact", try JSONValue(encoding: record)), ("content", .string(content)),
                ("nextOffset", end < lines.count ? JSONValue(end) : nil),
            ])

        case DaemonMethod.artifactsDelete:
            let id = try params.requiredString("id")
            guard let record = try store.artifact(id: id) else { throw AgentError.notFound("That artifact") }
            try store.deleteArtifact(id: id)
            context.published("artifacts", scope: .init(record.scope, record.scopeID))
            return ["ok": true]

        default:
            throw JSONRPCError.methodNotFound(method)
        }
    }

    /// Hands a chat's work to another agent: builds a capsule (what was asked, where it got to,
    /// the folder's git state, shared notes and artifacts, open issues) and starts a new chat
    /// with it, in the same task so both share notes. With `preview`, only builds the capsule.
    func handoff(_ params: JSONValue) async throws -> JSONValue {
        let id = try params.requiredString("id")
        guard let target = params["to"]?.stringValue.flatMap(AgentProvider.init(loose:)) else {
            throw AgentError.invalid("to must be claude, gpt, gemini or antigravity")
        }
        let instruction = params["instruction"]?.stringValue ?? ""
        let preview = params["preview"]?.boolValue ?? false
        let (facts, taskID): (ContextService.HandoffFacts, String) = try await DaemonQueue.run {
            guard let chat = try self.store.session(id: id) else { throw AgentError.notFound("That chat") }
            guard !self.sessions.isTurnActive(id) else {
                throw AgentError.invalid("\(chat.provider.displayName) is still working. Stop it or wait for it to finish first.")
            }
            // A preview doesn't create a task; the capsule shows a placeholder id.
            let taskID = preview ? (chat.taskID ?? "new") : try self.context.ensureTask(for: id)
            return (try self.context.handoffFacts(chatID: id, taskID: taskID), taskID)
        }
        let environment = self.environment.environment()
        let capsule = await ContextService.capsule(facts, taskID: taskID, to: target, instruction: instruction,
                                                   environment: environment)
        let markdown = capsule.markdown()
        if preview {
            return ["capsule": try JSONValue(encoding: capsule), "markdown": .string(markdown)]
        }
        let mode = params["mode"]?.stringValue
        let model = params["model"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let created: ChatSession = try await DaemonQueue.run {
            let source = facts.source
            let settings = try? self.store.providerSettings(target)
            let defaultMode = settings?.defaultMode ?? ProviderCatalog.defaultMode(for: target)
            let title = Format.summarize("\(source.title) → \(target.displayName)", limit: 80)
            let chat = ChatSession(title: title, provider: target, transport: .acp, workspacePath: source.workspacePath,
                                   permissionMode: mode ?? defaultMode,
                                   model: model.flatMap { $0.isEmpty ? nil : $0 } ?? settings?.defaultModel,
                                   mcpProfileID: source.mcpProfileID, origin: .user, parentID: source.id,
                                   customTitle: true, taskID: taskID)
            let created = try self.sessions.create(chat)
            try self.store.saveHandoff(capsule, toSessionID: created.id)
            try self.sessions.startTurn(chatID: created.id, text: markdown, attachments: [], meta: [
                "handoff": .object(dropNils: [
                    ("id", .string(capsule.handoffID)), ("fromSession", .string(source.id)),
                    ("fromProvider", .string(source.provider.rawValue)), ("fromTitle", .string(source.title)),
                    ("objective", .string(capsule.objective)), ("instruction", .string(capsule.nextInstruction)),
                ]),
            ])
            self.sessions.chat(source.id, noted: .info, payload: [
                "message": .string("Handed off to \(target.displayName) in “\(created.title)”."),
                "handoffTo": .string(created.id), "handoffId": .string(capsule.handoffID),
            ])
            self.context.published("handoff", scope: .init(.task, taskID))
            return try self.store.session(id: created.id) ?? created
        }
        return ["session": try JSONValue(encoding: created), "capsule": try JSONValue(encoding: capsule),
                "markdown": .string(markdown)]
    }
}
