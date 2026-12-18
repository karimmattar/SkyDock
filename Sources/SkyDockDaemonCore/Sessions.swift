import Foundation
import SkyDockKit

// MARK: - Event bus

/// Pushes `event` notifications to every subscribed app or CLI connection.
final class EventBus: @unchecked Sendable {
    private let lock = NSLock()
    private var subscribers: [ObjectIdentifier: JSONRPCPeer] = [:]

    func subscribe(_ peer: JSONRPCPeer) {
        lock.lock()
        subscribers[ObjectIdentifier(peer)] = peer
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        subscribers = subscribers.filter { !$0.value.isClosed }
        return subscribers.count
    }

    func publish(_ type: String, _ payload: JSONValue = [:]) {
        lock.lock()
        subscribers = subscribers.filter { !$0.value.isClosed }
        let peers = Array(subscribers.values)
        lock.unlock()
        let params = payload.setting("type", to: .string(type))
        for peer in peers { peer.notify("event", params: params) }
    }
}

// MARK: - Permissions

/// Permission requests waiting for an answer. State-queue only.
final class PermissionBroker: @unchecked Sendable {
    struct Pending {
        let request: PermissionRequest
        let reply: (JSONValue) -> Void
        let timeout: DispatchWorkItem?
    }

    private(set) var pending: [String: Pending] = [:]

    var requests: [PermissionRequest] { pending.values.map(\.request).sorted { $0.createdAt < $1.createdAt } }

    func add(_ request: PermissionRequest, timeout: TimeInterval?, onTimeout: @escaping () -> Void, reply: @escaping (JSONValue) -> Void) {
        var item: DispatchWorkItem?
        if let timeout {
            let work = DispatchWorkItem(block: onTimeout)
            item = work
            DaemonQueue.state.asyncAfter(deadline: .now() + timeout, execute: work)
        }
        pending[request.id] = Pending(request: request, reply: reply, timeout: item)
    }

    /// Answers a request. Returns it, or nil if it was already answered.
    @discardableResult
    func resolve(_ id: String, decision: PermissionDecision?) -> PermissionRequest? {
        guard let entry = pending.removeValue(forKey: id) else { return nil }
        entry.timeout?.cancel()
        let optionID = decision.flatMap { entry.request.option(for: $0)?.id }
        entry.reply(ACP.permissionResponse(optionID: optionID))
        return entry.request
    }

    /// Answers every request of a chat as cancelled (after `session/cancel`, ACP requires it).
    func cancelAll(chatID: String) -> [PermissionRequest] {
        let ids = pending.values.filter { $0.request.sessionID == chatID }.map(\.request.id)
        return ids.compactMap { resolve($0, decision: nil) }
    }

    func hasPending(chatID: String) -> Bool { pending.values.contains { $0.request.sessionID == chatID } }
}

// MARK: - Drivers

/// What a driver reports while a turn runs. Called on the state queue.
protocol ChatEventSink: AnyObject {
    func chat(_ chatID: String, emitted update: ACP.Update)
    func chat(_ chatID: String, requestsPermission params: JSONValue, reply: @escaping (JSONValue) -> Void)
    func chat(_ chatID: String, noted kind: SessionEventKind, payload: JSONValue)
}

/// One way of running a chat: ACP (local agents) or A2A (remote agents).
protocol AgentDriver: AnyObject {
    /// Makes sure the provider has the chat's session (starting or reattaching it).
    func prepare(_ chat: ChatSession) async throws -> ChatSession
    /// Runs one turn and returns its stop reason.
    func prompt(_ chat: ChatSession, text: String, attachments: [ChatAttachment], context: String?) async throws -> String
    func cancel(_ chat: ChatSession)
    func setMode(_ chat: ChatSession, mode: String) async throws
    /// Switches the chat's live session to `model`. Does nothing when no session is open.
    func setModel(_ chat: ChatSession, model: String) async throws
    func models(for chat: ChatSession) -> [AgentModelInfo]
    /// Forks on the provider's side. Returns the new external id, or nil when unsupported.
    func fork(_ chat: ChatSession) async throws -> String?
    /// Forgets the chat on the provider's side (best effort).
    func delete(_ chat: ChatSession) async
    func modes(for chat: ChatSession) -> [SessionModeInfo]
    func hasLiveSession(_ chatID: String) -> Bool
    /// Stops a chat that ignored `cancel` (hard timeouts): ends its agent if need be.
    func forceStop(_ chat: ChatSession)
}

extension AgentDriver {
    func forceStop(_ chat: ChatSession) { cancel(chat) }
    func models(for chat: ChatSession) -> [AgentModelInfo] { [] }
    func setModel(_ chat: ChatSession, model: String) async throws {
        throw AgentError.invalid("This agent chooses its own model.")
    }
}

// MARK: - Session manager

/// Chats: creating, prompting, cancelling, forking, resuming and deleting them, recording
/// what happens as `SessionEvent`s and telling the app. State-queue only unless noted.
public final class SessionManager: ChatEventSink, @unchecked Sendable {
    let store: Store
    let bus: EventBus
    let broker = PermissionBroker()
    let sleep: SleepGuard
    var drivers: [AgentTransport: AgentDriver] = [:]

    /// Per-chat state that isn't stored.
    struct Runtime {
        var turnActive = false
        var cancelRequested = false
        var text = ""
        var thought = ""
        var flushScheduled = false
        var nextSeq: Int
        /// Text of the whole turn so far, for summaries and waiters.
        var turnText = ""
        /// A tool ran since the last text: the next text is a new message.
        var turnTextBreak = false
        var lastAnswer: String?
        /// How the last turn ended, for a wait that starts after it did.
        var lastResult: TurnResult?
        /// Context sent with the next prompt (a fork or reattach the provider couldn't do).
        var pendingContext: String?
        /// Unattended chats answer permissions themselves.
        var policy: PermissionPolicy?
        var isolated = false
        var allowlist: [String] = []
        var waiters: [(TurnResult) -> Void] = []
        /// What the agent last reported spending (ACP `usage_update`).
        var usage: ChatUsage?
    }

    public struct TurnResult: Equatable, Sendable {
        public var stopReason: String
        public var answer: String?
        public var error: String?
    }

    private(set) var runtimes: [String: Runtime] = [:]
    /// Called when a chat's turn finishes (automations use it).
    var onTurnFinished: ((String, TurnResult) -> Void)?
    /// Called when an agent reports what a chat has cost (automation budgets use it).
    var onUsage: ((String, ChatUsage) -> Void)?
    /// Set while the service stops: the agents it stops end their turns with an error, and
    /// that isn't the agent's fault. State queue.
    private(set) var isShuttingDown = false
    static let interruptedMessage = "SkyDock's agent service restarted while this chat was working. Send the prompt again to continue."

    init(store: Store, bus: EventBus, sleep: SleepGuard) {
        self.store = store
        self.bus = bus
        self.sleep = sleep
    }

    // MARK: Runtime helpers

    func runtime(_ chatID: String) -> Runtime {
        if let existing = runtimes[chatID] { return existing }
        let next = ((try? store.maxSeq(sessionID: chatID)) ?? -1) + 1
        let runtime = Runtime(nextSeq: next)
        runtimes[chatID] = runtime
        return runtime
    }

    func update(_ chatID: String, _ change: (inout Runtime) -> Void) {
        var r = runtime(chatID)
        change(&r)
        runtimes[chatID] = r
    }

    var runningCount: Int { runtimes.values.filter(\.turnActive).count }

    /// Answer and thought text streamed but not saved yet (for a client that joins mid-turn).
    func liveText(_ chatID: String) -> (text: String, thought: String) {
        (runtimes[chatID]?.text ?? "", runtimes[chatID]?.thought ?? "")
    }

    func isTurnActive(_ chatID: String) -> Bool { runtimes[chatID]?.turnActive ?? false }

    /// True for chats an automation runs: nobody watches them, so their permissions follow a policy.
    func isUnattended(_ chatID: String) -> Bool { runtimes[chatID]?.policy != nil }

    func usage(_ chatID: String) -> ChatUsage? { runtimes[chatID]?.usage }

    // MARK: Events

    @discardableResult
    func record(_ chatID: String, _ kind: SessionEventKind, _ payload: JSONValue) -> SessionEvent? {
        var seq = 0
        update(chatID) { r in
            seq = r.nextSeq
            r.nextSeq += 1
        }
        guard let event = try? store.appendEvent(SessionEvent(sessionID: chatID, seq: seq, kind: kind, payload: payload)) else {
            return nil
        }
        bus.publish(DaemonEventType.sessionEvent, ["event": (try? JSONValue(encoding: event)) ?? [:]])
        return event
    }

    /// Saves the streamed answer and thought text as one event each.
    func flush(_ chatID: String) {
        guard let r = runtimes[chatID] else { return }
        if !r.thought.isEmpty {
            record(chatID, .thoughtChunk, ["text": .string(r.thought)])
        }
        if !r.text.isEmpty {
            record(chatID, .textChunk, ["text": .string(r.text)])
            if var chat = try? store.session(id: chatID) {
                chat.lastMessage = Format.summarize(r.text, limit: 140)
                save(chat, touch: true)
            }
        }
        update(chatID) { r in
            r.text = ""
            r.thought = ""
            r.flushScheduled = false
        }
    }

    private func scheduleFlush(_ chatID: String) {
        guard !(runtimes[chatID]?.flushScheduled ?? false) else { return }
        update(chatID) { $0.flushScheduled = true }
        DaemonQueue.state.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.flush(chatID) }
    }

    func save(_ chat: ChatSession, touch: Bool = true) {
        var chat = chat
        if touch { chat.updatedAt = Date() }
        try? store.saveSession(chat)
        bus.publish(DaemonEventType.sessionUpdated, ["session": (try? JSONValue(encoding: chat)) ?? [:]])
    }

    func setStatus(_ chatID: String, _ status: ChatStatus, error: String? = nil) {
        guard var chat = try? store.session(id: chatID) else { return }
        guard chat.status != status || error != nil else { return }
        chat.status = status
        if status == .error { chat.lastError = error } else if status == .running { chat.lastError = nil }
        save(chat)
    }

    // MARK: ChatEventSink

    func chat(_ chatID: String, emitted update: ACP.Update) {
        switch update {
        case let .agentText(text):
            self.update(chatID) { r in
                r.text += text
                // Keep messages on either side of a tool call apart ("…the fix.\n\nFixed add()").
                if r.turnTextBreak, !r.turnText.isEmpty, !r.turnText.hasSuffix("\n\n") { r.turnText += "\n\n" }
                r.turnTextBreak = false
                r.turnText += text
            }
            bus.publish(DaemonEventType.sessionDelta, ["sessionID": .string(chatID), "kind": "text", "text": .string(text)])
            if (runtimes[chatID]?.text.utf8.count ?? 0) > 16_384 { flush(chatID) } else { scheduleFlush(chatID) }
        case let .thought(text):
            self.update(chatID) { $0.thought += text }
            bus.publish(DaemonEventType.sessionDelta, ["sessionID": .string(chatID), "kind": "thought", "text": .string(text)])
            scheduleFlush(chatID)
        case .userText:
            break // Prompts are recorded when sent.
        case let .toolCall(call):
            flush(chatID)
            self.update(chatID) { $0.turnTextBreak = true }
            record(chatID, .toolCall, call.json)
        case let .toolCallUpdate(call):
            if call.status == "completed" || call.status == "failed" {
                flush(chatID)
                record(chatID, .toolResult, call.json)
            } else {
                bus.publish(DaemonEventType.sessionDelta, ["sessionID": .string(chatID), "kind": "tool", "tool": call.json])
            }
        case let .plan(entries):
            flush(chatID)
            record(chatID, .plan, ["entries": .array(entries.map {
                ["content": .string($0.content), "status": .string($0.status), "priority": .string($0.priority)]
            })])
        case let .modeChanged(mode):
            if var chat = try? store.session(id: chatID), chat.permissionMode != mode {
                chat.permissionMode = mode
                save(chat, touch: false)
            }
        case let .configChanged(mode, model):
            if var chat = try? store.session(id: chatID),
               (mode != nil && chat.permissionMode != mode) || (model != nil && chat.model != model) {
                chat.permissionMode = mode ?? chat.permissionMode
                chat.model = model ?? chat.model
                save(chat, touch: false)
            }
        case let .titleChanged(title):
            // A name the person gave the chat stays; the agent's suggestion only replaces its own.
            if var chat = try? store.session(id: chatID), !chat.customTitle, !title.isEmpty, chat.title != title {
                chat.title = Format.summarize(title, limit: 80)
                save(chat, touch: false)
            }
        case let .usage(usage):
            // Agents send totals; keep what each report leaves out from the last one.
            var merged = runtimes[chatID]?.usage ?? ChatUsage()
            merged.contextTokens = usage.contextTokens ?? merged.contextTokens
            merged.contextSize = usage.contextSize ?? merged.contextSize
            merged.costAmount = usage.costAmount ?? merged.costAmount
            merged.costCurrency = usage.costCurrency ?? merged.costCurrency
            guard merged != runtimes[chatID]?.usage else { return }
            self.update(chatID) { $0.usage = merged }
            bus.publish(DaemonEventType.sessionUsage, ["sessionID": .string(chatID),
                                                       "usage": (try? JSONValue(encoding: merged)) ?? [:]])
            onUsage?(chatID, merged)
        case .ignored:
            break
        }
    }

    func chat(_ chatID: String, noted kind: SessionEventKind, payload: JSONValue) {
        flush(chatID)
        record(chatID, kind, payload)
    }

    func chat(_ chatID: String, requestsPermission params: JSONValue, reply: @escaping (JSONValue) -> Void) {
        guard let chat = try? store.session(id: chatID) else {
            reply(ACP.permissionResponse(optionID: nil))
            return
        }
        flush(chatID)
        let toolCall = params["toolCall"] ?? [:]
        let summary = ACP.permissionSummary(toolCall: toolCall)
        let request = PermissionRequest(sessionID: chatID, provider: chat.provider, project: chat.projectName,
                                        action: summary.action, detail: summary.detail, toolKind: summary.kind,
                                        toolCallID: toolCall["toolCallId"]?.stringValue,
                                        options: ACP.permissionOptions(params), requestedBy: requester(of: chat))
        let requestJSON = (try? JSONValue(encoding: request)) ?? [:]
        record(chatID, .permissionRequest, requestJSON)

        let runtime = self.runtime(chatID)
        let touched = ACP.toolFacts(toolCall: toolCall)
        let identity = ACP.mcpIdentity(toolCall: toolCall)
        let title = toolCall["title"]?.stringValue ?? request.action
        // SkyDock's own read-only tools (listing chats, reading memory and artifacts) only read
        // what SkyDock already scopes to this chat's folder and task: asking about each would
        // make agents stop using shared context. Anything that writes still asks.
        if ToolAllowlist.isSkyDockReadOnly(title: title, server: identity?.server, tool: identity?.tool),
           let option = request.option(for: .allowOnce) {
            reply(ACP.permissionResponse(optionID: option.id))
            record(chatID, .permissionResponse, ["requestId": .string(request.id), "decision": .string(PermissionDecision.allowOnce.rawValue),
                                                 "decidedBy": "skydock"])
            return
        }
        let facts = ToolRequestFacts(kind: request.toolKind, paths: touched.paths, command: touched.command,
                                     title: title, mcpServer: identity?.server, workspace: chat.workspacePath,
                                     isolated: runtime.isolated, allowlist: runtime.allowlist)
        if let policy = runtime.policy, let decision = policy.decision(for: facts) {
            let option = request.option(for: decision)
            reply(ACP.permissionResponse(optionID: option?.id))
            record(chatID, .permissionResponse, ["requestId": .string(request.id), "decision": .string(decision.rawValue),
                                                 "decidedBy": "policy", "policy": .string(policy.rawValue)])
            return
        }
        // People get five minutes to answer unattended runs; chats wait as long as needed.
        let timeout: TimeInterval? = runtime.policy == nil ? nil : 300
        broker.add(request, timeout: timeout, onTimeout: { [weak self] in
            self?.resolvePermission(request.id, decision: .deny, decidedBy: "timeout")
        }, reply: reply)
        setStatus(chatID, .awaitingApproval)
        bus.publish(DaemonEventType.permissionRequested, ["request": requestJSON])
    }

    /// "Claude (api-core)" when another agent started this chat through SkyDock's tools.
    func requester(of chat: ChatSession) -> String? {
        guard chat.origin == .mcp else { return nil }
        guard let parentID = chat.parentID, let parent = try? store.session(id: parentID) else { return "Another agent" }
        return "\(parent.agentName) (\(parent.projectName))"
    }

    @discardableResult
    func resolvePermission(_ requestID: String, decision: PermissionDecision, decidedBy: String = "user") -> Bool {
        guard let request = broker.resolve(requestID, decision: decision) else { return false }
        record(request.sessionID, .permissionResponse, ["requestId": .string(request.id), "decision": .string(decision.rawValue),
                                                        "decidedBy": .string(decidedBy)])
        if !broker.hasPending(chatID: request.sessionID) {
            setStatus(request.sessionID, isTurnActive(request.sessionID) ? .running : .idle)
        }
        bus.publish(DaemonEventType.permissionResolved, ["requestId": .string(request.id), "sessionID": .string(request.sessionID),
                                                         "decision": .string(decision.rawValue)])
        return true
    }

    // MARK: Operations (state queue)

    func driver(for chat: ChatSession) throws -> AgentDriver {
        guard let driver = drivers[chat.transport] else { throw AgentError.invalid("No driver for \(chat.transport.rawValue)") }
        return driver
    }

    /// Creates a chat (and, with a prompt, starts its first turn).
    func create(_ chat: ChatSession) throws -> ChatSession {
        if chat.transport == .acp {
            var isDirectory: ObjCBool = false
            guard chat.workspacePath.hasPrefix("/"),
                  FileManager.default.fileExists(atPath: chat.workspacePath, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw AgentError.invalid("Choose an existing folder for the chat (\(chat.workspacePath) isn't one).")
            }
        }
        try store.saveSession(chat)
        bus.publish(DaemonEventType.sessionUpdated, ["session": (try? JSONValue(encoding: chat)) ?? [:]])
        return chat
    }

    /// Starts a turn and returns at once; the turn runs on its own. Throws if one is running.
    /// `meta` is added to the recorded prompt (a handoff marks its capsule this way).
    func startTurn(chatID: String, text: String, attachments: [ChatAttachment], meta: JSONValue? = nil) throws {
        guard var chat = try store.session(id: chatID) else { throw AgentError.notFound("That chat") }
        guard !isTurnActive(chatID) else { throw AgentError.busy }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { throw AgentError.invalid("Write a prompt first.") }
        let driver = try driver(for: chat)
        // A chat's first message in a project folder carries the project's instructions (the
        // agent gets them; the transcript shows the message as written).
        var firstTurn = false
        update(chatID) { r in firstTurn = r.nextSeq == 0 }
        let preamble = firstTurn && chat.hasFolder ? (try? store.project(path: chat.workspacePath))?.promptPreamble : nil
        let sent = preamble.map { trimmed.isEmpty ? $0 : $0 + "\n\n" + trimmed } ?? trimmed
        update(chatID) { r in
            r.turnActive = true
            r.cancelRequested = false
            r.turnText = ""
            r.turnTextBreak = false
        }
        var prompt: JSONValue = [
            "text": .string(trimmed),
            "attachments": .array(attachments.map { ["path": .string($0.path), "name": .string($0.name)] }),
        ]
        if let meta, case let .object(fields) = meta {
            for (key, value) in fields where key != "text" && key != "attachments" { prompt = prompt.setting(key, to: value) }
        }
        record(chatID, .userPrompt, prompt)
        if chat.title == "New chat" || chat.title.isEmpty {
            chat.title = ChatSession.title(fromPrompt: trimmed)
        }
        chat.status = .running
        chat.lastError = nil
        chat.archived = false
        save(chat)
        sleep.acquire()
        let context = runtimes[chatID]?.pendingContext
        update(chatID) { $0.pendingContext = nil }

        let previousExternalID = chat.externalID

        Task { [weak self] in
            var stopReason = "end_turn"
            var failure: String?
            do {
                let prepared = try await driver.prepare(chat)
                var context = context
                if let self {
                    let lostSession = previousExternalID != nil && prepared.externalID != previousExternalID
                    context = await DaemonQueue.run { () -> String? in
                        self.adopt(prepared)
                        // The provider forgot the conversation: send it along as context.
                        return context ?? (lostSession ? self.transcript(chatID: chatID, droppingLastPrompt: true) : nil)
                    }
                }
                let cancelled = await DaemonQueue.run { self?.runtimes[chatID]?.cancelRequested ?? true }
                if !cancelled {
                    stopReason = try await driver.prompt(prepared, text: sent, attachments: attachments, context: context)
                }
            } catch {
                failure = (error as? AgentError)?.description ?? "\(error)"
            }
            await DaemonQueue.run { self?.finishTurn(chatID, stopReason: stopReason, failure: failure) }
        }
    }

    /// Stores what a driver learned while preparing a chat (its session id and mode).
    func adopt(_ prepared: ChatSession) {
        guard var stored = try? store.session(id: prepared.id) else { return }
        guard stored.externalID != prepared.externalID || stored.permissionMode != prepared.permissionMode
                || stored.model != prepared.model else { return }
        stored.externalID = prepared.externalID
        stored.permissionMode = prepared.permissionMode
        stored.model = prepared.model
        save(stored, touch: false)
    }

    /// The service is stopping (state queue, before the agents are). Saves what each working
    /// chat's agent streamed so far and says in its transcript why the turn ended. Its status
    /// stays "running" for the next start to set (`markInterruptedSessions`), and the turn's
    /// own ending, the agent's last words as it was stopped, is dropped.
    func shutDown() {
        isShuttingDown = true
        for (chatID, runtime) in runtimes where runtime.turnActive {
            flush(chatID)
            record(chatID, .error, ["message": .string(Self.interruptedMessage)])
            record(chatID, .turnEnd, ["stopReason": "error"])
        }
    }

    private func finishTurn(_ chatID: String, stopReason: String, failure: String?) {
        guard !isShuttingDown else { return }
        flush(chatID)
        let cancelled = runtimes[chatID]?.cancelRequested ?? false
        var failure = failure
        // An agent that can't use its model may say so as a normal answer: fail the turn instead.
        if failure == nil, !cancelled, let answer = runtimes[chatID]?.turnText,
           let model = ModelRefusal.model(in: answer), let chat = try? store.session(id: chatID) {
            failure = ModelRefusal.message(provider: chat.provider, model: model)
        }
        let reason = cancelled ? "cancelled" : stopReason
        if let failure, !cancelled {
            record(chatID, .error, ["message": .string(failure)])
        }
        record(chatID, .turnEnd, ["stopReason": .string(failure != nil && !cancelled ? "error" : reason)])
        for request in broker.cancelAll(chatID: chatID) {
            bus.publish(DaemonEventType.permissionResolved, ["requestId": .string(request.id), "sessionID": .string(chatID),
                                                             "decision": "cancelled"])
        }
        let answer = runtimes[chatID]?.turnText
        let result = TurnResult(stopReason: failure != nil && !cancelled ? "error" : reason,
                                answer: answer?.isEmpty == false ? answer : nil, error: cancelled ? nil : failure)
        var waiters: [(TurnResult) -> Void] = []
        update(chatID) { r in
            r.turnActive = false
            r.lastAnswer = answer?.isEmpty == false ? answer : r.lastAnswer
            r.lastResult = result
            waiters = r.waiters
            r.waiters.removeAll()
        }
        sleep.release()
        if let failure, !cancelled {
            setStatus(chatID, .error, error: failure)
        } else {
            setStatus(chatID, .idle)
        }
        if let chat = try? store.session(id: chatID) {
            let body = [chat.projectName, failure ?? answer.map { Format.summarize($0, limit: 100) }]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            let title: String
            let style: String
            if cancelled { title = "\(chat.agentName) stopped"; style = "info" }
            else if failure != nil { title = "\(chat.agentName) hit an error"; style = "error" }
            else { title = "\(chat.agentName) finished"; style = "success" }
            bus.publish(DaemonEventType.toast, ["sessionID": .string(chatID), "title": .string(title), "body": .string(body),
                                                "style": .string(style), "origin": .string(chat.origin.rawValue)])
        }
        waiters.forEach { $0(result) }
        onTurnFinished?(chatID, result)
    }

    func cancel(chatID: String) throws {
        guard let chat = try store.session(id: chatID) else { throw AgentError.notFound("That chat") }
        guard isTurnActive(chatID) else { return }
        update(chatID) { $0.cancelRequested = true }
        try driver(for: chat).cancel(chat)
        for request in broker.cancelAll(chatID: chatID) {
            bus.publish(DaemonEventType.permissionResolved, ["requestId": .string(request.id), "sessionID": .string(chatID),
                                                             "decision": "cancelled"])
        }
    }

    /// Ends a turn that didn't stop when cancelled (its agent is stopped).
    func forceStop(chatID: String) {
        guard isTurnActive(chatID), let chat = try? store.session(id: chatID), let driver = drivers[chat.transport] else { return }
        update(chatID) { $0.cancelRequested = true }
        driver.forceStop(chat)
    }

    /// Waits for the current turn to end. With none running it returns at once: how the last turn
    /// ended (a fast turn, or one that failed to start, can end before the caller starts waiting),
    /// or "idle" when this run of the service hasn't finished one.
    func waitForTurn(chatID: String, timeout: TimeInterval) async -> TurnResult? {
        await withCheckedContinuation { (continuation: CheckedContinuation<TurnResult?, Never>) in
            DaemonQueue.state.async {
                guard self.isTurnActive(chatID) else {
                    let runtime = self.runtimes[chatID]
                    continuation.resume(returning: runtime?.lastResult
                                        ?? TurnResult(stopReason: "idle", answer: runtime?.lastAnswer, error: nil))
                    return
                }
                let once = OnceFlag()
                self.update(chatID) { r in
                    r.waiters.append { result in if once.claim() { continuation.resume(returning: result) } }
                }
                DaemonQueue.state.asyncAfter(deadline: .now() + max(0, timeout)) {
                    if once.claim() { continuation.resume(returning: nil) }
                }
            }
        }
    }

    /// Deletes a chat: stops it, removes its record and events, then asks the provider to forget
    /// it too (in the background; providers without deletion keep their copy).
    func delete(chatID: String) throws {
        guard let chat = try store.session(id: chatID) else { throw AgentError.notFound("That chat") }
        if isTurnActive(chatID) { try? cancel(chatID: chatID) }
        try store.deleteSession(id: chatID)
        runtimes[chatID] = nil
        bus.publish(DaemonEventType.sessionDeleted, ["id": .string(chatID)])
        if let driver = drivers[chat.transport] {
            Task { await driver.delete(chat) }
        }
    }

    func archive(chatID: String, archived: Bool) throws {
        guard var chat = try store.session(id: chatID) else { throw AgentError.notFound("That chat") }
        chat.archived = archived
        save(chat, touch: false)
    }

    func rename(chatID: String, title: String) throws {
        guard var chat = try store.session(id: chatID) else { throw AgentError.notFound("That chat") }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AgentError.invalid("Enter a name for the chat.") }
        chat.title = Format.summarize(trimmed, limit: 80)
        chat.customTitle = true
        save(chat, touch: false)
    }

    /// A copy of the chat that continues separately. Uses the provider's fork when it has one;
    /// otherwise the new chat starts fresh with the conversation so far as context. A fork the
    /// person asks for is theirs (`origin` user) even when an agent started the original.
    func fork(chatID: String, origin: SessionOrigin = .user) async throws -> ChatSession {
        let source: ChatSession = try await DaemonQueue.run {
            guard let chat = try self.store.session(id: chatID) else { throw AgentError.notFound("That chat") }
            return chat
        }
        let driver = try await DaemonQueue.run { try self.driver(for: source) }
        var externalID: String?
        if source.externalID != nil {
            externalID = try? await driver.fork(source)
        }
        return try await DaemonQueue.run {
            var copy = ChatSession(title: "Fork of " + source.title, provider: source.provider, transport: source.transport,
                                   externalID: externalID, workspacePath: source.workspacePath,
                                   permissionMode: source.permissionMode, model: source.model,
                                   mcpProfileID: source.mcpProfileID,
                                   origin: origin, parentID: source.id,
                                   a2aAgentID: source.a2aAgentID, lastMessage: source.lastMessage,
                                   customTitle: source.customTitle, taskID: source.taskID)
            copy.title = Format.summarize(copy.title, limit: 80)
            try self.store.saveSession(copy)
            try self.store.copyEvents(from: source.id, to: copy.id)
            self.runtimes[copy.id] = nil
            if externalID == nil {
                self.update(copy.id) { $0.pendingContext = self.transcript(chatID: source.id) }
            }
            self.record(copy.id, .info, ["message": .string("Forked from “\(source.title)”")])
            self.save(copy)
            return copy
        }
    }

    /// Reconnects a chat to its provider session (after a restart), without sending anything.
    func resume(chatID: String) async throws -> ChatSession {
        let chat: ChatSession = try await DaemonQueue.run {
            guard let chat = try self.store.session(id: chatID) else { throw AgentError.notFound("That chat") }
            return chat
        }
        let driver = try await DaemonQueue.run { try self.driver(for: chat) }
        let prepared = try await driver.prepare(chat)
        return await DaemonQueue.run {
            var updated = prepared
            if updated.status == .error { updated.status = .idle }
            updated.lastError = nil
            self.save(updated)
            return updated
        }
    }

    func setModel(chatID: String, model: String) async throws {
        let wanted = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { throw AgentError.invalid("Choose a model.") }
        let chat: ChatSession = try await DaemonQueue.run {
            guard let chat = try self.store.session(id: chatID) else { throw AgentError.notFound("That chat") }
            return chat
        }
        guard chat.transport != .a2a else { throw AgentError.invalid("Remote agents choose their own model.") }
        let driver = try await DaemonQueue.run { try self.driver(for: chat) }
        if driver.hasLiveSession(chatID) {
            try await driver.setModel(chat, model: wanted)
        }
        // Without a live session, the model is applied when the chat next opens one.
        await DaemonQueue.run {
            if var stored = try? self.store.session(id: chatID) {
                stored.model = wanted
                self.save(stored, touch: false)
            }
        }
    }

    func setMode(chatID: String, mode: String) async throws {
        let chat: ChatSession = try await DaemonQueue.run {
            guard let chat = try self.store.session(id: chatID) else { throw AgentError.notFound("That chat") }
            return chat
        }
        let driver = try await DaemonQueue.run { try self.driver(for: chat) }
        if driver.hasLiveSession(chatID) {
            try await driver.setMode(chat, mode: mode)
        }
        await DaemonQueue.run {
            if var stored = try? self.store.session(id: chatID) {
                stored.permissionMode = mode
                self.save(stored, touch: false)
            }
        }
    }

    /// The conversation as plain text, for a provider that can't fork or reattach.
    func transcript(chatID: String, droppingLastPrompt: Bool = false, limit: Int = 24_000) -> String? {
        guard var events = try? store.recentEvents(sessionID: chatID, limit: 200) else { return nil }
        if droppingLastPrompt, let last = events.lastIndex(where: { $0.kind == .userPrompt }) {
            events.removeSubrange(last...)
        }
        var lines: [String] = []
        for event in events {
            switch event.kind {
            case .userPrompt: if let t = event.text, !t.isEmpty { lines.append("User: " + t) }
            case .textChunk: if let t = event.text, !t.isEmpty { lines.append("Assistant: " + t) }
            case .toolCall: if let t = event.payload["title"]?.stringValue { lines.append("(tool: \(t))") }
            default: break
            }
        }
        guard !lines.isEmpty else { return nil }
        var text = lines.joined(separator: "\n\n")
        if text.count > limit { text = "…" + String(text.suffix(limit)) }
        return text
    }

    /// Marks a chat as unattended: permissions are answered by `policy`.
    func setUnattended(chatID: String, policy: PermissionPolicy, isolated: Bool, allowlist: [String] = []) {
        update(chatID) { r in
            r.policy = policy
            r.isolated = isolated
            r.allowlist = allowlist
        }
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}

/// A value shared between threads, behind a lock.
final class SyncBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value { lock.locked { stored } }

    func mutate(_ change: (inout Value) -> Void) { lock.locked { change(&stored) } }
}
