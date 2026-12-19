import Foundation
import SkyDockKit

/// Follows a redirect only within the same site and never from https to http: requests carry
/// the agent's token, which must not follow a redirect elsewhere.
final class SameSiteRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let from = task.originalRequest?.url, let to = request.url,
              from.host?.lowercased() == to.host?.lowercased(),
              !(from.scheme?.lowercased() == "https" && to.scheme?.lowercased() != "https") else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Talks to remote or containerized agents over A2A (JSON-RPC over HTTPS): reads Agent Cards,
/// sends messages, streams or polls tasks, cancels them. Speaks 1.0 and falls back to 0.3.
final class A2AClient: @unchecked Sendable {
    struct RemoteError: Error, CustomStringConvertible {
        let description: String
        var code: Int?
    }

    let session: URLSession
    private let counterLock = NSLock()
    private var counter = 0

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 300
            configuration.timeoutIntervalForResource = 6 * 3600
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.httpShouldSetCookies = false
            self.session = URLSession(configuration: configuration, delegate: SameSiteRedirects(), delegateQueue: nil)
        }
    }

    static func authorizationValue(_ secret: String?) -> String? {
        guard let secret = secret?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty else { return nil }
        return secret.contains(" ") ? secret : "Bearer \(secret)"
    }

    /// Reads the Agent Card at `input` (a card URL or the agent's base URL).
    func fetchCard(_ input: String, authorization: String?) async throws -> A2A.AgentCard {
        var lastError = "No Agent Card found at \(input)"
        for url in A2A.cardURLs(for: input) {
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    lastError = "\(url.absoluteString) answered \((response as? HTTPURLResponse)?.statusCode ?? 0)"
                    continue
                }
                guard let json = try? JSONParser.parse(String(decoding: data, as: UTF8.self)),
                      let card = A2A.parseCard(json, cardURL: url) else {
                    lastError = "\(url.absoluteString) isn't an Agent Card"
                    continue
                }
                if let problem = A2A.endpointProblem(card.endpointURL, cardURL: url) {
                    throw RemoteError(description: problem)
                }
                return card
            } catch let error as RemoteError {
                throw error
            } catch {
                lastError = "\(url.absoluteString): \(error.localizedDescription)"
            }
        }
        throw RemoteError(description: lastError)
    }

    private func nextID() -> Int {
        counterLock.lock()
        defer { counterLock.unlock() }
        counter += 1
        return counter
    }

    private func request(_ endpoint: URL, method: String, params: JSONValue, dialect: A2A.Dialect, authorization: String?,
                         streaming: Bool) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(streaming ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        for (name, value) in dialect.headers { request.setValue(value, forHTTPHeaderField: name) }
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        let body: JSONValue = ["jsonrpc": "2.0", "id": JSONValue(nextID()), "method": .string(method), "params": params]
        request.httpBody = Data(body.compactText.utf8)
        return request
    }

    static func unwrap(_ json: JSONValue) throws -> JSONValue {
        if let error = json["error"], error.objectValue != nil {
            throw RemoteError(description: error["message"]?.stringValue ?? "The agent returned an error",
                              code: error["code"]?.intValue)
        }
        return json["result"] ?? .null
    }

    /// One JSON-RPC call; returns its result.
    func call(_ endpoint: URL, method: String, params: JSONValue, dialect: A2A.Dialect,
              authorization: String?) async throws -> JSONValue {
        let (data, response) = try await session.data(for: request(endpoint, method: method, params: params, dialect: dialect,
                                                                   authorization: authorization, streaming: false))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let json = try? JSONParser.parse(String(decoding: data, as: UTF8.self)) else {
            throw RemoteError(description: "The agent answered \(status) without JSON-RPC", code: status == 404 ? -32601 : nil)
        }
        return try Self.unwrap(json)
    }

    /// A streaming call: hands each event's result to `onEvent` until the stream ends.
    func stream(_ endpoint: URL, method: String, params: JSONValue, dialect: A2A.Dialect, authorization: String?,
                onEvent: (JSONValue) async throws -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: request(endpoint, method: method, params: params, dialect: dialect,
                                                                     authorization: authorization, streaming: true))
        let http = response as? HTTPURLResponse
        let type = http?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if !type.contains("text/event-stream") {
            // Not a stream after all (an error, or a server that answered at once).
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            guard let json = try? JSONParser.parse(String(decoding: data, as: UTF8.self)) else {
                throw RemoteError(description: "The agent answered \(http?.statusCode ?? 0) without a stream")
            }
            try await onEvent(try Self.unwrap(json))
            return
        }
        var parser = SSEParser()
        for try await line in bytes.lines {
            if let payload = parser.feed(line), let json = try? JSONParser.parse(payload) {
                try await onEvent(try Self.unwrap(json))
            }
            // `lines` drops empty lines, so end each event on the next `data:` boundary too.
            if line.hasPrefix("data:"), let payload = parser.feed(""), let json = try? JSONParser.parse(payload) {
                try await onEvent(try Self.unwrap(json))
            }
        }
        if let payload = parser.finish(), let json = try? JSONParser.parse(payload) {
            try await onEvent(try Self.unwrap(json))
        }
    }
}

/// Runs chats on remote agents over A2A. A chat's external id is the A2A context id; a task
/// that stops for input is continued by the next prompt.
final class A2ADriver: AgentDriver, @unchecked Sendable {
    let store: Store
    let secrets: SecretStore
    let client: A2AClient
    weak var sink: ChatEventSink?

    /// State-queue only.
    private var openTasks: [String: String] = [:]          // chat id → task waiting for input
    private var runningTasks: [String: String] = [:]       // chat id → task id

    static let pollInterval: UInt64 = 2_000_000_000

    init(store: Store, secrets: SecretStore, client: A2AClient = A2AClient()) {
        self.store = store
        self.secrets = secrets
        self.client = client
    }

    func hasLiveSession(_ chatID: String) -> Bool { false }
    func modes(for chat: ChatSession) -> [SessionModeInfo] { [] }
    func setMode(_ chat: ChatSession, mode: String) async throws {}
    func fork(_ chat: ChatSession) async throws -> String? { nil }
    func delete(_ chat: ChatSession) async {
        await DaemonQueue.run {
            self.openTasks[chat.id] = nil
            self.runningTasks[chat.id] = nil
        }
    }

    /// The agent's own token: only `a2a.<its id>` or one of the person's `user.*` secrets, never
    /// a provider's API key or SkyDock's tokens, whatever the record says.
    func authorization(for record: A2AAgentRecord) -> String? {
        guard let name = record.authSecretName, A2AAgentRecord.isAllowedSecretName(name, agentID: record.id) else { return nil }
        return A2AClient.authorizationValue(secrets.secret(name))
    }

    private func record(for chat: ChatSession) throws -> A2AAgentRecord {
        guard let id = chat.a2aAgentID, let record = try store.a2aAgent(id: id) else {
            throw AgentError.notFound("The remote agent for this chat")
        }
        guard record.enabled else { throw AgentError.invalid("“\(record.name)” is turned off in Settings → AI → Agents → Remote agents.") }
        return record
    }

    /// Reads the agent's card again and stores what it says.
    func refresh(_ record: A2AAgentRecord) async throws -> A2AAgentRecord {
        let authorization = self.authorization(for: record)
        let card: A2A.AgentCard
        do {
            card = try await client.fetchCard(record.cardURL, authorization: authorization)
        } catch {
            throw AgentError.startFailed("Couldn't read “\(record.name)”'s Agent Card: \(error)")
        }
        var updated = record
        updated.endpointURL = card.endpointURL
        updated.protocolVersion = card.dialect == .v1 ? "1.0" : "0.3"
        updated.streaming = card.streaming
        updated.description = card.description
        updated.skills = card.skills.map(\.name)
        if updated.name.trimmingCharacters(in: .whitespaces).isEmpty { updated.name = card.name }
        updated.updatedAt = Date()
        try await DaemonQueue.run { try self.store.saveA2AAgent(updated) }
        return updated
    }

    func prepare(_ chat: ChatSession) async throws -> ChatSession {
        let record = try await DaemonQueue.run { try self.record(for: chat) }
        if record.endpointURL == nil { _ = try await refresh(record) }
        return chat
    }

    func prompt(_ chat: ChatSession, text: String, attachments: [ChatAttachment], context: String?) async throws -> String {
        var record = try await DaemonQueue.run { try self.record(for: chat) }
        if record.endpointURL == nil { record = try await refresh(record) }
        guard let endpoint = record.endpointURL.flatMap(URL.init(string:)) else {
            throw AgentError.startFailed("“\(record.name)” has no address")
        }
        // Checked again here: the address could have been saved before SkyDock checked cards.
        if let cardURL = A2A.cardURLs(for: record.cardURL).first,
           let problem = A2A.endpointProblem(endpoint.absoluteString, cardURL: cardURL) {
            throw AgentError.startFailed(problem)
        }
        let authorization = self.authorization(for: record)
        var message = text
        if let context, !context.isEmpty {
            message = "(Earlier in this conversation:)\n\(context)\n\n(Now:)\n\(text)"
        }
        if !attachments.isEmpty {
            // Remote agents can't read this Mac's files; name them so the person knows.
            message += "\n\n(Attached on the Mac, not sent: " + attachments.map(\.name).joined(separator: ", ") + ")"
        }
        let pendingTask = await DaemonQueue.run { self.openTasks.removeValue(forKey: chat.id) }
        var dialect = A2A.Dialect(protocolVersion: record.protocolVersion)

        func send(_ dialect: A2A.Dialect) async throws -> String {
            let params = A2A.sendParams(message: A2A.userMessage(text: message, contextID: chat.externalID, taskID: pendingTask,
                                                                 dialect: dialect),
                                        blocking: false, dialect: dialect)
            var tracker = Tracker(chatID: chat.id)
            if record.streaming {
                try await client.stream(endpoint, method: dialect.sendStreamingMessage, params: params, dialect: dialect,
                                        authorization: authorization) { result in
                    try await self.handle(result, tracker: &tracker)
                }
            } else {
                let result = try await client.call(endpoint, method: dialect.sendMessage, params: params, dialect: dialect,
                                                   authorization: authorization)
                try await handle(result, tracker: &tracker)
            }
            // Poll until the task finishes or needs input (non-streaming servers, or a stream that ended early).
            while let taskID = tracker.taskID, !tracker.state.isTerminal, !tracker.state.isInterrupted, !Task.isCancelled {
                try await Task.sleep(nanoseconds: Self.pollInterval)
                let cancelled = await DaemonQueue.run { self.runningTasks[chat.id] == nil }
                if cancelled { return "cancelled" }
                let result = try await client.call(endpoint, method: dialect.getTask, params: A2A.taskIDParams(taskID),
                                                   dialect: dialect, authorization: authorization)
                try await handle(["task": result], tracker: &tracker)
            }
            return try await finish(tracker, chat: chat)
        }

        do {
            return try await send(dialect)
        } catch let error as A2AClient.RemoteError where error.code == JSONRPCError.methodNotFoundCode {
            // The agent speaks the other version: remember it and try once more.
            dialect = dialect.other
            record.protocolVersion = dialect == .v1 ? "1.0" : "0.3"
            let updated = record
            try? await DaemonQueue.run { try self.store.saveA2AAgent(updated) }
            return try await send(dialect)
        } catch let error as A2AClient.RemoteError {
            throw AgentError.protocolError("\(record.name): \(error.description)")
        } catch let error as URLError {
            throw AgentError.startFailed("Couldn't reach \(record.name): \(error.localizedDescription)")
        }
    }

    /// What the turn has seen so far.
    struct Tracker {
        let chatID: String
        var taskID: String?
        var contextID: String?
        var state: A2A.TaskState = .submitted
        var statusText: String?
        /// Text already shown per artifact, so updates add only what's new.
        var artifactText: [String: String] = [:]
        var sawMessage = false
    }

    private func emit(_ chatID: String, _ update: ACP.Update) async {
        await DaemonQueue.run { self.sink?.chat(chatID, emitted: update) }
    }

    private func handle(_ result: JSONValue, tracker: inout Tracker) async throws {
        guard let event = A2A.parseEvent(result) else { return }
        switch event {
        case let .message(text, contextID, taskID):
            tracker.contextID = contextID ?? tracker.contextID
            tracker.taskID = taskID ?? tracker.taskID
            tracker.sawMessage = true
            if tracker.taskID == nil { tracker.state = .completed }
            if !text.isEmpty { await emit(tracker.chatID, .agentText(text)) }
        case let .task(snapshot):
            tracker.taskID = snapshot.id
            tracker.contextID = snapshot.contextID ?? tracker.contextID
            for artifact in snapshot.artifacts {
                await show(artifact: artifact.id, text: artifact.text, append: false, tracker: &tracker)
            }
            await status(snapshot.state, text: snapshot.statusText, tracker: &tracker)
        case let .status(taskID, contextID, state, text):
            tracker.taskID = taskID
            tracker.contextID = contextID ?? tracker.contextID
            await status(state, text: text, tracker: &tracker)
        case let .artifact(taskID, artifactID, text, append):
            tracker.taskID = taskID
            await show(artifact: artifactID, text: text, append: append, tracker: &tracker)
        }
        if let taskID = tracker.taskID {
            let chatID = tracker.chatID
            await DaemonQueue.run { self.runningTasks[chatID] = taskID }
        }
    }

    private func show(artifact id: String, text: String, append: Bool, tracker: inout Tracker) async {
        let previous = tracker.artifactText[id] ?? ""
        let full = append ? previous + text : text
        tracker.artifactText[id] = full
        let addition = full.hasPrefix(previous) ? String(full.dropFirst(previous.count)) : "\n" + full
        if !addition.isEmpty { await emit(tracker.chatID, .agentText(addition)) }
    }

    private func status(_ state: A2A.TaskState, text: String?, tracker: inout Tracker) async {
        tracker.state = state
        guard let text, !text.isEmpty, text != tracker.statusText else { return }
        tracker.statusText = text
        // Progress while working; the agent's words once it stops.
        if state.isTerminal || state.isInterrupted {
            await emit(tracker.chatID, .agentText(text))
        } else {
            await emit(tracker.chatID, .thought(text + "\n"))
        }
    }

    private func finish(_ tracker: Tracker, chat: ChatSession) async throws -> String {
        let chatID = chat.id
        let cancelled = await DaemonQueue.run { () -> Bool in
            // `cancel` takes the task off the running list.
            let cancelled = tracker.taskID != nil && self.runningTasks[chatID] == nil
            self.runningTasks[chatID] = nil
            if tracker.state.isInterrupted, let taskID = tracker.taskID { self.openTasks[chatID] = taskID }
            // The context id is the chat's id on the agent's side.
            if let contextID = tracker.contextID, var stored = try? self.store.session(id: chatID), stored.externalID != contextID {
                stored.externalID = contextID
                try? self.store.saveSession(stored)
            }
            return cancelled
        }
        switch tracker.state {
        case .completed, .inputRequired: return "end_turn"
        case .canceled: return "cancelled"
        case .authRequired: throw AgentError.needsSignIn(provider: chat.provider, hint: "The remote agent asked for authorization.")
        case .failed, .rejected:
            throw AgentError.protocolError(tracker.statusText ?? "The remote agent couldn't do the task (\(tracker.state.rawValue)).")
        default:
            if cancelled { return "cancelled" }
            if tracker.sawMessage { return "end_turn" }
            throw AgentError.protocolError("The remote agent stopped without an answer.")
        }
    }

    func cancel(_ chat: ChatSession) {
        guard let taskID = runningTasks.removeValue(forKey: chat.id) else { return }
        guard let record = try? record(for: chat), let endpoint = record.endpointURL.flatMap(URL.init(string:)) else { return }
        let authorization = self.authorization(for: record)
        let dialect = A2A.Dialect(protocolVersion: record.protocolVersion)
        let client = self.client
        Task {
            _ = try? await client.call(endpoint, method: dialect.cancelTask, params: A2A.taskIDParams(taskID), dialect: dialect,
                                       authorization: authorization)
        }
    }
}
