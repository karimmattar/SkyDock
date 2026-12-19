import Foundation
import SkyDockKit

/// Runs chats with a model through SkyDock's LLM gateway (transport `llm`): no folder and no
/// agent. A chat may use the tools of an MCP profile chosen for it: SkyDock runs the servers,
/// offers their tools to the model and asks the person before each call. Each turn sends the
/// conversation so far to the gateway inside this service, so these chats work whether or not the gateway's local address is turned on, and
/// they use the providers, keys, routes and limits set up for it.
final class LLMDriver: AgentDriver {
    let store: Store
    let gateway: GatewayService
    /// Starts the MCP servers of chats that use tools.
    let tools: ChatToolService?
    weak var sink: ChatEventSink?
    /// Tools the person allowed for the rest of a chat, by chat id (state queue).
    private var alwaysAllowed: [String: Set<String>] = [:]
    /// Chats waiting for a tool call to finish (state queue).
    private var callingTool: Set<String> = []
    /// Turns that are answering, by chat id (state queue).
    private var running: [String: Task<String, Error>] = [:]
    /// What each chat has cost since the service started, in US dollars (state queue).
    private var spent: [String: Double] = [:]
    /// Most events a turn reads to rebuild the conversation.
    static let historyEvents = 4000

    init(store: Store, gateway: GatewayService, tools: ChatToolService? = nil) {
        self.store = store
        self.gateway = gateway
        self.tools = tools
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
            (try? self.store.recentEvents(sessionID: chatID, limit: Self.historyEvents)) ?? []
        }
        let history = GatewayChat.history(beforeLastPrompt: events)
        let files = attachments.map(GatewayChat.read)

        // The chat's tools: its profile's MCP servers, started on the first turn that needs them.
        let opened = await tools?.toolbox(for: chat)
        if let opened, opened.fresh {
            for problem in opened.box.problems { await note(chatID, problem) }
        }
        let toolbox = opened.flatMap { $0.box.tools.isEmpty ? nil : $0.box }
        let definitions = toolbox?.tools.map(\.definition) ?? []

        // A fork that couldn't copy its history sends the conversation along instead.
        var messages = GatewayChat.messages(system: GatewayChat.systemPrompt(tools: toolbox != nil), history: history,
                                            context: history.isEmpty ? context : nil, prompt: text, attachments: files)
        var answered = false
        var rounds = 0
        while true {
            let round = try await ask(chatID: chatID, model: model, messages: messages, tools: definitions)
            if Task.isCancelled { return "cancelled" }
            answered = answered || !round.text.isEmpty
            guard let toolbox, !round.calls.isEmpty else {
                guard answered || rounds > 0 else {
                    if round.finish == "length" {
                        // Reasoning models can spend the whole limit thinking before they answer.
                        throw AgentError.protocolError("\(GatewayChat.label(forModel: model)) reached the "
                            + "\(GatewayChat.maxAnswerTokens)-token limit before it answered. "
                            + "Ask for something shorter, or choose another model.")
                    }
                    throw AgentError.protocolError("\(GatewayChat.label(forModel: model)) sent an empty answer.")
                }
                return GatewayChat.stopReason(round.finish)
            }
            rounds += 1
            if rounds > GatewayChatTools.maxRounds {
                await note(chatID, "Stopped after \(GatewayChatTools.maxRounds) rounds of tool calls. Send a message to let it carry on.")
                return "max_turn_requests"
            }
            messages.append(GatewayChatTools.assistantMessage(text: round.text, calls: round.calls))
            for call in round.calls {
                let result = await run(call, chatID: chatID, toolbox: toolbox)
                if Task.isCancelled { return "cancelled" }
                messages.append(GatewayChatTools.resultMessage(callID: call.id, text: result))
            }
        }
    }

    /// What one request to the model brought: its text (already shown), the tools it wants to call.
    private struct Round {
        var text = ""
        var calls: [GatewayChatTools.Call] = []
        var finish: String?
    }

    /// Sends the conversation to the model once and streams its answer into the chat.
    private func ask(chatID: String, model: String, messages: [JSONValue], tools: [JSONValue]) async throws -> Round {
        let response = await gateway.engine.localChatCompletion(GatewayChat.request(model: model, messages: messages, tools: tools))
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
        var round = Round()
        var collector = GatewayChatTools.CallCollector()
        var usage: GatewayUsage?
        var failure: String?
        let isStream = (response.headers["content-type"] ?? "").contains("event-stream")

        func apply(_ deltas: [GatewayChat.Delta]) async {
            for delta in deltas {
                switch delta {
                case let .text(piece):
                    round.text += piece
                    await emit(chatID, .agentText(piece))
                case let .reasoning(piece): await emit(chatID, .thought(piece))
                case let .usage(reported): usage = reported
                case let .finished(reason): round.finish = reason
                case let .failure(message): failure = message
                case let .toolCall(index, id, name, arguments):
                    collector.add(index: index, id: id, name: name, arguments: arguments)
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
        if Task.isCancelled { return round }
        if let usage { await report(usage, chatID: chatID, provider: response.headers["x-skydock-provider"],
                                    model: response.headers["x-skydock-model"]) }
        if let failure { throw AgentError.protocolError(failure) }
        // Tools only count when they were offered (a model may make one up).
        round.calls = tools.isEmpty ? [] : collector.calls
        return round
    }

    /// Runs one tool call once the person allows it. Returns what the model is told.
    private func run(_ call: GatewayChatTools.Call, chatID: String, toolbox: ChatToolService.Toolbox) async -> String {
        let id = "tool_" + String(UUID().uuidString.lowercased().prefix(12))
        guard let tool = toolbox.tool(named: call.name), let client = toolbox.clients[tool.server] else {
            await emit(chatID, .toolCall(ACP.ToolCall(id: id, title: call.name, kind: "other", status: "failed",
                                                      output: "No tool by that name.")))
            return "There's no tool named \(call.name). Use one of the tools offered."
        }
        guard let input = call.input else {
            await emit(chatID, .toolCall(ACP.ToolCall(id: id, title: tool.title, kind: "other", status: "failed",
                                                      output: "The model sent arguments that aren't JSON.")))
            return "The arguments weren't a JSON object. Call the tool again with valid JSON arguments."
        }
        var shown = ACP.ToolCall(id: id, title: tool.title, kind: "other", status: "pending", rawInput: input)
        await emit(chatID, .toolCall(shown))

        let allowed = await DaemonQueue.run { self.alwaysAllowed[chatID]?.contains(tool.title) ?? false }
        if !allowed {
            let answer = await askPermission(chatID: chatID, id: id, tool: tool, input: input) ?? "cancelled"
            switch answer {
            case "allow_always":
                await DaemonQueue.run { self.alwaysAllowed[chatID, default: []].insert(tool.title) }
            case "allow_once":
                break
            default:
                shown.status = "failed"
                shown.output = "Declined."
                await emit(chatID, .toolCallUpdate(shown))
                return GatewayChatTools.declined
            }
        }
        if Task.isCancelled {
            shown.status = "failed"
            await emit(chatID, .toolCallUpdate(shown))
            return ""
        }
        shown.status = "in_progress"
        await emit(chatID, .toolCallUpdate(shown))
        let text: String
        await DaemonQueue.run { _ = self.callingTool.insert(chatID) }
        defer { Task { await DaemonQueue.run { _ = self.callingTool.remove(chatID) } } }
        do {
            let result = try await client.call(tool.info.name, arguments: input)
            shown.status = result.isError ? "failed" : "completed"
            shown.output = result.text.count > Self.shownOutput ? String(result.text.prefix(Self.shownOutput)) + "…" : result.text
            text = result.isError ? "The tool failed: \(result.text)" : result.text
        } catch {
            let reason = ChatToolService.describe(error)
            shown.status = "failed"
            shown.output = reason
            text = "The tool couldn't run: \(reason)"
        }
        await emit(chatID, .toolCallUpdate(shown))
        return text
    }

    /// Most characters of a tool's answer kept in the chat's history (the model gets more).
    static let shownOutput = 4000

    /// Asks the person, as agents do: allow once, always (for this tool in this chat) or decline.
    /// Returns the option chosen, or nil when the turn was stopped.
    private func askPermission(chatID: String, id: String, tool: GatewayChatTools.Tool, input: JSONValue) async -> String? {
        let params: JSONValue = [
            "sessionId": .string(chatID),
            "toolCall": [
                "toolCallId": .string(id), "title": .string(tool.title), "kind": "other", "rawInput": input,
                "_meta": ["skydock": ["mcp": ["serverName": .string(tool.server), "toolName": .string(tool.info.name)]]],
            ],
            "options": [
                ["optionId": "allow_once", "name": "Allow", "kind": "allow_once"],
                ["optionId": "allow_always", "name": .string("Always Allow \(tool.title)"), "kind": "allow_always"],
                ["optionId": "reject_once", "name": "Don't Allow", "kind": "reject_once"],
            ],
        ]
        let reply: JSONValue = await withCheckedContinuation { continuation in
            DaemonQueue.state.async {
                guard let sink = self.sink else {
                    continuation.resume(returning: ACP.permissionResponse(optionID: nil))
                    return
                }
                let once = OnceFlag()
                sink.chat(chatID, requestsPermission: params) { answer in
                    if once.claim() { continuation.resume(returning: answer) }
                }
            }
        }
        guard reply[path: "outcome", "outcome"]?.stringValue == "selected" else { return nil }
        return reply[path: "outcome", "optionId"]?.stringValue
    }

    private func note(_ chatID: String, _ message: String) async {
        await DaemonQueue.run { self.sink?.chat(chatID, noted: .info, payload: ["message": .string(message)]) }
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
        // A program's tool call doesn't stop when asked: closing its servers ends the call
        // (they start again on the next turn).
        if callingTool.contains(chat.id) { tools?.close(chatID: chat.id) }
    }

    func setMode(_ chat: ChatSession, mode: String) async throws {
        throw AgentError.invalid("Chats through the gateway have no permission modes: they ask before each tool call.")
    }

    /// The model is read at each turn, so switching needs nothing more than saving it.
    func setModel(_ chat: ChatSession, model: String) async throws {}

    func models(for chat: ChatSession) -> [AgentModelInfo] { GatewayChat.models(gateway.config) }

    /// The conversation lives in SkyDock's own history, which a fork copies.
    func fork(_ chat: ChatSession) async throws -> String? { nil }

    func delete(_ chat: ChatSession) async {
        await DaemonQueue.run {
            self.spent[chat.id] = nil
            self.alwaysAllowed[chat.id] = nil
        }
        tools?.close(chatID: chat.id)
    }

    func modes(for chat: ChatSession) -> [SessionModeInfo] { [] }

    func hasLiveSession(_ chatID: String) -> Bool { false }
}
