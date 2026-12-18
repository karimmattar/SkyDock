import Foundation
import SkyDockKit

/// Runs chats with a model through SkyDock's LLM gateway (transport `llm`): no folder, no
/// agent and no tools. Each turn sends the conversation so far to the gateway inside this
/// service, so these chats work whether or not the gateway's local address is turned on, and
/// they use the providers, keys, routes and limits set up for it.
final class LLMDriver: AgentDriver {
    let store: Store
    let gateway: GatewayService
    weak var sink: ChatEventSink?
    /// Turns that are answering, by chat id (state queue).
    private var running: [String: Task<String, Error>] = [:]
    /// What each chat has cost since the service started, in US dollars (state queue).
    private var spent: [String: Double] = [:]
    /// Most events a turn reads to rebuild the conversation.
    static let historyEvents = 4000

    init(store: Store, gateway: GatewayService) {
        self.store = store
        self.gateway = gateway
    }

    func prepare(_ chat: ChatSession) async throws -> ChatSession {
        var prepared = chat
        if prepared.model?.isEmpty ?? true { prepared.model = GatewayChat.defaultModel }
        return prepared
    }

    func prompt(_ chat: ChatSession, text: String, attachments: [ChatAttachment], context: String?) async throws -> String {
        let task = Task { try await self.answer(chat, text: text, attachments: attachments, context: context) }
        await DaemonQueue.run { self.running[chat.id] = task }
        defer { Task { await DaemonQueue.run { if self.running[chat.id] == task { self.running[chat.id] = nil } } } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func answer(_ chat: ChatSession, text: String, attachments: [ChatAttachment], context: String?) async throws -> String {
        let chatID = chat.id
        let model = chat.model.flatMap { $0.isEmpty ? nil : $0 } ?? GatewayChat.defaultModel
        // The prompt was recorded before the turn started: the history is everything before it.
        let events: [SessionEvent] = await DaemonQueue.run {
            var events = (try? self.store.recentEvents(sessionID: chatID, limit: Self.historyEvents)) ?? []
            if let last = events.lastIndex(where: { $0.kind == .userPrompt }) { events.removeSubrange(last...) }
            return events
        }
        let history = GatewayChat.history(events)
        let files = attachments.map(GatewayChat.read)
        // A fork that couldn't copy its history sends the conversation along instead.
        let messages = GatewayChat.messages(system: GatewayChat.systemPrompt(), history: history,
                                            context: history.isEmpty ? context : nil, prompt: text, attachments: files)
        let response = await gateway.engine.localChatCompletion(GatewayChat.request(model: model, messages: messages))
        guard response.status == 200 else {
            var body = Data()
            do {
                for try await piece in response.body {
                    body.append(piece)
                    if body.count > 65_536 { break }
                }
            } catch {}
            throw AgentError.protocolError(GatewayChat.errorMessage(status: response.status, body: body))
        }

        var parser = SSEStreamParser()
        var reader = GatewayChat.StreamReader()
        var finish: String?
        var usage: GatewayUsage?
        var failure: String?
        var sawText = false
        let isStream = (response.headers["content-type"] ?? "").contains("event-stream")

        func apply(_ deltas: [GatewayChat.Delta]) async {
            for delta in deltas {
                switch delta {
                case let .text(piece):
                    sawText = true
                    await emit(chatID, .agentText(piece))
                case let .reasoning(piece): await emit(chatID, .thought(piece))
                case let .usage(reported): usage = reported
                case let .finished(reason): finish = reason
                case let .failure(message): failure = message
                }
            }
        }

        if isStream {
            for try await piece in response.body {
                for event in try parser.feed(piece) { await apply(reader.read(event)) }
                if reader.done || failure != nil { break }
            }
            if !reader.done, failure == nil {
                for event in parser.finish() { await apply(reader.read(event)) }
            }
        } else {
            var body = Data()
            for try await piece in response.body { body.append(piece) }
            if let json = try? JSONParser.parse(String(decoding: body, as: UTF8.self)) {
                await apply(GatewayChat.deltas(fromCompletion: json))
            }
        }
        if Task.isCancelled { return "cancelled" }
        if let usage { await report(usage, chatID: chatID, provider: response.headers["x-skydock-provider"],
                                    model: response.headers["x-skydock-model"]) }
        if let failure { throw AgentError.protocolError(failure) }
        guard sawText else {
            throw AgentError.protocolError("\(GatewayChat.label(forModel: model)) sent an empty answer.")
        }
        return GatewayChat.stopReason(finish)
    }

    private func emit(_ chatID: String, _ update: ACP.Update) async {
        await DaemonQueue.run { self.sink?.chat(chatID, emitted: update) }
    }

    /// Tells the chat how much context its last turn used and what it has cost so far.
    private func report(_ usage: GatewayUsage, chatID: String, provider: String?, model: String?) async {
        let config = gateway.config
        let cost = provider.flatMap { config.provider($0) }.flatMap { provider in
            model.flatMap { provider.price(for: $0) }?.cost(input: usage.input, output: usage.output)
        }
        await DaemonQueue.run {
            var total: Double?
            if let cost {
                self.spent[chatID, default: 0] += cost
                total = self.spent[chatID]
            }
            self.sink?.chat(chatID, emitted: .usage(ChatUsage(contextTokens: usage.total, costAmount: total,
                                                              costCurrency: total == nil ? nil : "USD")))
        }
    }

    func cancel(_ chat: ChatSession) {
        running[chat.id]?.cancel()
    }

    func setMode(_ chat: ChatSession, mode: String) async throws {
        throw AgentError.invalid("Chats through the gateway have no permission modes: they can't run tools.")
    }

    /// The model is read at each turn, so switching needs nothing more than saving it.
    func setModel(_ chat: ChatSession, model: String) async throws {}

    func models(for chat: ChatSession) -> [AgentModelInfo] { GatewayChat.models(gateway.config) }

    /// The conversation lives in SkyDock's own history, which a fork copies.
    func fork(_ chat: ChatSession) async throws -> String? { nil }

    func delete(_ chat: ChatSession) async {
        await DaemonQueue.run { self.spent[chat.id] = nil }
    }

    func modes(for chat: ChatSession) -> [SessionModeInfo] { [] }

    func hasLiveSession(_ chatID: String) -> Bool { false }
}
