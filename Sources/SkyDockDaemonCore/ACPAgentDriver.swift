import Foundation
import SkyDockKit

/// Runs chats on local agents over ACP: one warm agent per (provider, folder) from the pool,
/// one ACP session per chat. Routes what agents send back to the chat it belongs to.
final class ACPAgentDriver: AgentDriver, ACPConnectionDelegate, @unchecked Sendable {
    let pool: ProcessPool
    weak var sink: ChatEventSink?
    /// The MCP servers to hand a chat's agent (its profile, plus SkyDock's own tools). State queue.
    var mcpServers: ((ChatSession, ACP.AgentInfo) -> [ACP.ResolvedMCPServer])?

    struct Binding {
        let connection: ACPConnection
        var externalID: String
        var setup: ACP.SessionSetup
    }

    // State-queue only.
    private var bindings: [String: Binding] = [:]
    private var routes: [String: String] = [:]
    /// What `session/fork` answered (modes, models), until the fork's chat binds to the session.
    private var forkSetups: [String: ACP.SessionSetup] = [:]

    static let maxImageBytes = 10 * 1_048_576
    static let maxEmbeddedTextBytes = 512 * 1024

    init(pool: ProcessPool) {
        self.pool = pool
        pool.delegate = self
    }

    private static func routeKey(_ connection: ACPConnection, _ externalID: String) -> String {
        "\(connection.id)|\(externalID)"
    }

    private func bind(chatID: String, connection: ACPConnection, setup: ACP.SessionSetup, externalID: String) {
        if let old = bindings[chatID] { routes[Self.routeKey(old.connection, old.externalID)] = nil }
        bindings[chatID] = Binding(connection: connection, externalID: externalID, setup: setup)
        routes[Self.routeKey(connection, externalID)] = chatID
    }

    /// Busy agents aren't reaped: a turn is running or a permission is waiting.
    func isBusy(_ connection: ACPConnection) -> Bool {
        connection.activeTurns > 0
    }

    // MARK: AgentDriver

    func hasLiveSession(_ chatID: String) -> Bool {
        guard let binding = bindings[chatID] else { return false }
        return binding.connection.isAlive
    }

    func modes(for chat: ChatSession) -> [SessionModeInfo] {
        if let binding = bindings[chat.id], !binding.setup.modes.isEmpty { return binding.setup.modes }
        return ProviderCatalog.profile(for: chat.provider).knownModes
    }

    func models(for chat: ChatSession) -> [AgentModelInfo] {
        bindings[chat.id]?.setup.models ?? []
    }

    /// Automations' chats run in their own agent processes, which may sign in another way.
    static func purpose(of chat: ChatSession) -> AgentPurpose { chat.origin == .automation ? .automation : .chat }

    func prepare(_ chat: ChatSession) async throws -> ChatSession {
        let existing = await DaemonQueue.run { self.bindings[chat.id] }
        if let existing, existing.connection.isAlive { return chat }

        let connection = try await pool.connection(provider: chat.provider, workspace: chat.workspacePath,
                                                   purpose: Self.purpose(of: chat))
        let servers = await DaemonQueue.run { self.mcpServers?(chat, connection.info) ?? [] }
        var updated = chat
        var setup: ACP.SessionSetup?

        if let externalID = chat.externalID {
            let known = await DaemonQueue.run { connection.sessions.contains(externalID) }
            if known {
                // A fork made on this agent, or a chat it already has open. A fork's own answer
                // says which model and mode it started in: some agents (Codex) start forks on
                // their configured default rather than the original's model.
                setup = await DaemonQueue.run { self.forkSetups.removeValue(forKey: Self.routeKey(connection, externalID)) }
                    ?? ACP.SessionSetup(sessionID: externalID)
            } else if connection.canReattach {
                setup = try? await connection.reattach(sessionID: externalID, mcpServers: servers)
            }
        }
        if setup == nil {
            setup = try await connection.newSession(mcpServers: servers)
        }
        guard let setup, let externalID = setup.sessionID else { throw AgentError.protocolError("No session id") }
        updated.externalID = externalID

        await DaemonQueue.run {
            self.bind(chatID: chat.id, connection: connection, setup: setup, externalID: externalID)
        }

        // Put the chat in the mode it asked for, if the agent offers it; otherwise record the agent's.
        if let wanted = chat.permissionMode, wanted != setup.currentModeID,
           setup.modes.isEmpty || setup.modes.contains(where: { $0.id == wanted }) {
            do {
                try await connection.setMode(sessionID: externalID, modeID: wanted, configOptionID: setup.modeConfigOptionID)
                await DaemonQueue.run { self.bindings[chat.id]?.setup.currentModeID = wanted }
            } catch {
                await DaemonQueue.run {
                    self.sink?.chat(chat.id, noted: .info, payload: [
                        "message": .string("\(chat.provider.agentName) didn't switch to “\(wanted)”; it stays in its current mode."),
                    ])
                }
                updated.permissionMode = setup.currentModeID ?? chat.permissionMode
            }
        } else if chat.permissionMode == nil {
            updated.permissionMode = setup.currentModeID
        }

        // Likewise the model: the chat's choice when the agent offers it, else the agent's own.
        if let wanted = chat.model, wanted != setup.currentModelID, !setup.models.isEmpty {
            if setup.models.contains(where: { $0.id == wanted }) {
                do {
                    try await connection.setModel(sessionID: externalID, modelID: wanted, configOptionID: setup.modelConfigOptionID)
                    await DaemonQueue.run { self.bindings[chat.id]?.setup.currentModelID = wanted }
                } catch {
                    await noteModelKept(chat, wanted: wanted, current: setup.currentModelID, models: setup.models)
                    updated.model = setup.currentModelID
                }
            } else {
                await noteModelKept(chat, wanted: wanted, current: setup.currentModelID, models: setup.models)
                updated.model = setup.currentModelID
            }
        } else if chat.model == nil {
            updated.model = setup.currentModelID
        }
        return updated
    }

    private func noteModelKept(_ chat: ChatSession, wanted: String, current: String?, models: [AgentModelInfo]) async {
        let now = AgentModelInfo.name(of: current, in: models).map { " and stays on \($0)" } ?? ""
        await DaemonQueue.run {
            self.sink?.chat(chat.id, noted: .info, payload: [
                "message": .string("\(chat.provider.agentName) didn't switch to the model “\(wanted)”\(now)."),
            ])
        }
    }

    func prompt(_ chat: ChatSession, text: String, attachments: [ChatAttachment], context: String?) async throws -> String {
        guard let binding = await DaemonQueue.run({ self.bindings[chat.id] }) else {
            throw AgentError.protocolError("The chat isn't connected to its agent")
        }
        let connection = binding.connection
        let blocks = Self.promptBlocks(text: text, attachments: attachments, context: context, agent: connection.info,
                                       workspace: chat.workspacePath)
        await DaemonQueue.run {
            connection.activeTurns += 1
            connection.lastActivity = Date()
            for attachment in attachments where !WorkspacePolicy.contains(root: chat.workspacePath, path: attachment.path) {
                connection.allowReading(attachment.path, sessionID: binding.externalID)
            }
        }
        defer {
            DaemonQueue.state.async {
                connection.activeTurns -= 1
                connection.lastActivity = Date()
            }
        }
        do {
            return try await connection.prompt(sessionID: binding.externalID, blocks: blocks)
        } catch {
            if !connection.isAlive {
                let tail = connection.process.stderrTail.split(separator: "\n").suffix(3)
                    .joined(separator: " ").trimmingCharacters(in: .whitespaces)
                throw AgentError.startFailed("\(chat.provider.agentName) stopped unexpectedly" + (tail.isEmpty ? "." : ": \(tail)"))
            }
            throw error
        }
    }

    /// The prompt's content blocks: earlier context (when the provider lost the conversation),
    /// the text, then each attachment as the richest block the agent accepts.
    static func promptBlocks(text: String, attachments: [ChatAttachment], context: String?, agent: ACP.AgentInfo,
                             workspace: String) -> [JSONValue] {
        var blocks: [JSONValue] = []
        if let context, !context.isEmpty {
            blocks.append(ACP.textBlock("""
            (SkyDock: this continues an earlier conversation the agent no longer has. Here it is for context.)

            \(context)

            (End of the earlier conversation.)
            """))
        }
        if !text.isEmpty { blocks.append(ACP.textBlock(text)) }
        let manager = FileManager.default
        for attachment in attachments {
            let url = URL(fileURLWithPath: attachment.path)
            let uri = url.absoluteString
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: attachment.path, isDirectory: &isDirectory) else { continue }
            let size = (try? manager.attributesOfItem(atPath: attachment.path)[.size] as? Int64) ?? nil
            if isDirectory.boolValue {
                blocks.append(ACP.resourceLinkBlock(uri: uri, name: attachment.name, mimeType: "inode/directory", size: nil))
                continue
            }
            if attachment.isImage, agent.promptImage, (size ?? 0) <= Int64(maxImageBytes),
               let data = manager.contents(atPath: attachment.path) {
                blocks.append(ACP.imageBlock(base64: data.base64EncodedString(), mimeType: attachment.mimeType, uri: uri))
                continue
            }
            if agent.promptEmbeddedContext, (size ?? 0) <= Int64(maxEmbeddedTextBytes),
               let data = manager.contents(atPath: attachment.path), let content = String(data: data, encoding: .utf8),
               !content.contains("\u{0}") {
                blocks.append(ACP.resourceBlock(uri: uri, text: content, mimeType: attachment.mimeType))
                continue
            }
            // Every ACP agent takes links; it reads the file itself (SkyDock allows that read).
            blocks.append(ACP.resourceLinkBlock(uri: uri, name: attachment.name, mimeType: attachment.mimeType, size: size))
        }
        return blocks
    }

    func cancel(_ chat: ChatSession) {
        guard let binding = bindings[chat.id] else { return }
        binding.connection.cancel(sessionID: binding.externalID)
    }

    /// Stops the agent process serving the chat (and so every chat on it): only for hard
    /// timeouts, after `cancel` was ignored.
    func forceStop(_ chat: ChatSession) {
        guard let binding = bindings[chat.id] else { return }
        binding.connection.shutdown()
    }

    func setMode(_ chat: ChatSession, mode: String) async throws {
        guard let binding = await DaemonQueue.run({ self.bindings[chat.id] }) else { return }
        if !binding.setup.modes.isEmpty, !binding.setup.modes.contains(where: { $0.id == mode }) {
            let modes = binding.setup.modes.map(\.id).joined(separator: ", ")
            throw AgentError.invalid("\(chat.provider.agentName) doesn't have a “\(mode)” mode. Its modes: \(modes).")
        }
        do {
            try await binding.connection.setMode(sessionID: binding.externalID, modeID: mode,
                                                 configOptionID: binding.setup.modeConfigOptionID)
        } catch {
            throw AgentError.protocolError("\(chat.provider.agentName) didn't switch modes: \(error)")
        }
        await DaemonQueue.run { self.bindings[chat.id]?.setup.currentModeID = mode }
    }

    func setModel(_ chat: ChatSession, model: String) async throws {
        guard let binding = await DaemonQueue.run({ self.bindings[chat.id] }) else { return }
        if !binding.setup.models.isEmpty, !binding.setup.models.contains(where: { $0.id == model }) {
            throw AgentError.invalid("\(chat.provider.agentName) doesn't offer the model “\(model)”.")
        }
        do {
            try await binding.connection.setModel(sessionID: binding.externalID, modelID: model,
                                                  configOptionID: binding.setup.modelConfigOptionID)
        } catch {
            throw AgentError.protocolError("\(chat.provider.agentName) didn't switch models: \(error)")
        }
        await DaemonQueue.run { self.bindings[chat.id]?.setup.currentModelID = model }
    }

    func fork(_ chat: ChatSession) async throws -> String? {
        let prepared = try await prepare(chat)
        guard let binding = await DaemonQueue.run({ self.bindings[prepared.id] }), binding.connection.info.canFork else {
            return nil
        }
        let servers = await DaemonQueue.run { self.mcpServers?(chat, binding.connection.info) ?? [] }
        let setup = try await binding.connection.fork(sessionID: binding.externalID, mcpServers: servers)
        if let id = setup.sessionID {
            await DaemonQueue.run { self.forkSetups[Self.routeKey(binding.connection, id)] = setup }
        }
        return setup.sessionID
    }

    func delete(_ chat: ChatSession) async {
        let binding = await DaemonQueue.run { () -> Binding? in
            let binding = self.bindings.removeValue(forKey: chat.id)
            if let binding { self.routes[Self.routeKey(binding.connection, binding.externalID)] = nil }
            return binding
        }
        guard let externalID = chat.externalID ?? binding?.externalID else { return }
        if let binding, binding.connection.isAlive {
            await binding.connection.delete(sessionID: externalID)
            return
        }
        // Only start an agent to delete when it can actually delete (closing is pointless then).
        guard let connection = try? await pool.connection(provider: chat.provider, workspace: chat.workspacePath,
                                                          purpose: Self.purpose(of: chat)),
              connection.info.canDelete else { return }
        await connection.delete(sessionID: externalID)
    }

    // MARK: ACPConnectionDelegate (state queue)

    func connection(_ connection: ACPConnection, didSend update: ACP.Update, sessionID: String) {
        guard let chatID = routes[Self.routeKey(connection, sessionID)] else { return }
        if case let .modeChanged(mode) = update { bindings[chatID]?.setup.currentModeID = mode }
        sink?.chat(chatID, emitted: update)
    }

    func connection(_ connection: ACPConnection, requestsPermission params: JSONValue, sessionID: String,
                    reply: @escaping (JSONValue) -> Void) {
        guard let chatID = routes[Self.routeKey(connection, sessionID)], let sink else {
            reply(ACP.permissionResponse(optionID: nil))
            return
        }
        sink.chat(chatID, requestsPermission: params, reply: reply)
    }

    func connectionDidClose(_ connection: ACPConnection, stderr: String) {
        pool.remove(connection)
        forkSetups = forkSetups.filter { !$0.key.hasPrefix("\(connection.id)|") }
        for (chatID, binding) in bindings where binding.connection === connection {
            bindings[chatID] = nil
            routes[Self.routeKey(connection, binding.externalID)] = nil
        }
    }
}
