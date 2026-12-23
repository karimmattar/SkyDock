import Foundation

/// SkyDock's own chats through the gateway: chats with a model that need no folder and no
/// agent. Each turn sends the conversation so far as an OpenAI Chat Completions request to the
/// gateway (inside the agent service, without HTTP) and streams the answer back.
public enum GatewayChat {
    /// What a chat uses when the person didn't choose: every provider's default model, in order.
    public static let defaultModel = GatewayRouter.prefix + "auto"
    /// The most history a turn sends, in characters (about 75,000 tokens). Older turns go first.
    public static let historyLimit = 300_000
    /// The largest file a turn sends: images, and text files.
    public static let maxImageBytes = 5 * 1_048_576
    public static let maxTextBytes = 256 * 1024
    /// The longest answer a turn asks for, in tokens. Without a limit, OpenRouter sets aside a
    /// model's whole maximum output (often 131,072 tokens) from the person's credits before
    /// answering, and refuses with 402 when the balance can't cover that. 8,192 fits every
    /// provider's models (Groq refuses limits above a model's own) and is room for a long answer.
    public static let maxAnswerTokens = 8192

    // MARK: Names

    /// A short name for a gateway model: `Auto`, a route's name, or the model without its provider.
    public static func label(forModel id: String?) -> String {
        guard let id = id?.trimmingCharacters(in: .whitespaces), !id.isEmpty else { return "Auto" }
        if id.hasPrefix(GatewayRouter.prefix) {
            let name = String(id.dropFirst(GatewayRouter.prefix.count))
            switch name {
            case "auto": return "Auto"
            case "local": return "Local"
            default: return name
            }
        }
        if let slash = id.firstIndex(of: "/") {
            let rest = id[id.index(after: slash)...]
            if !rest.isEmpty { return String(rest) }
        }
        return id
    }

    /// The gateway provider a model goes to first, when SkyDock can tell.
    public static func firstProvider(forModel id: String?, in config: GatewayConfig) -> GatewayProvider? {
        guard let target = try? GatewayRouter.targets(for: id ?? defaultModel, in: config).first else { return nil }
        return config.provider(target.provider)
    }

    /// The agent family whose icon fits a model's provider (chats store one): Claude for
    /// Anthropic, Gemini for Google, and GPT for OpenAI and every other OpenAI-style provider.
    public static func family(forModel id: String?, in config: GatewayConfig) -> AgentProvider {
        switch firstProvider(forModel: id, in: config)?.preset {
        case "anthropic": return .claude
        case "google": return .gemini
        default: return .gpt
        }
    }

    /// The models a chat can switch to: routes, `Auto` and `Local`, then each provider's models.
    public static func models(_ config: GatewayConfig) -> [AgentModelInfo] {
        GatewayRouter.modelList(config).map { entry in
            let detail = entry.ownedBy == "skydock" ? "SkyDock" : (config.provider(entry.ownedBy)?.name ?? entry.ownedBy)
            return AgentModelInfo(id: entry.id, name: label(forModel: entry.id), detail: detail)
        }
    }

    // MARK: Building requests

    /// One earlier exchange.
    public struct Turn: Equatable, Sendable {
        public var user: String
        public var assistant: String

        public init(user: String, assistant: String) {
            self.user = user
            self.assistant = assistant
        }
    }

    /// The exchanges in a chat's events, oldest first. Turns without an answer (stopped or
    /// failed) are left out, so every user message has its answer. A message sent again for a
    /// new answer (`regenerate`) replaces the answer before it.
    /// The turns before the message being answered now (the last prompt). That prompt still
    /// counts: a new answer drops the answer it replaces.
    public static func history(beforeLastPrompt events: [SessionEvent]) -> [Turn] {
        guard let last = events.lastIndex(where: { $0.kind == .userPrompt }) else { return history(events) }
        // An open prompt adds no turn of its own.
        return history(Array(events[...last]))
    }

    public static func history(_ events: [SessionEvent]) -> [Turn] {
        var turns: [Turn] = []
        var user: String?
        var answer = ""
        var lastClosedAnswered = false
        func close() {
            if user != nil { lastClosedAnswered = false }
            if let user, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                turns.append(Turn(user: user, assistant: answer))
                lastClosedAnswered = true
            }
            user = nil
            answer = ""
        }
        for event in events {
            switch event.kind {
            case .userPrompt:
                close()
                if event.payload["regenerate"]?.boolValue == true, lastClosedAnswered {
                    turns.removeLast()
                    lastClosedAnswered = false
                }
                var text = event.payload["text"]?.stringValue ?? ""
                let names = (event.payload["attachments"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
                if !names.isEmpty { text += "\n\n(Attached: " + names.joined(separator: ", ") + ")" }
                user = text
            case .textChunk:
                if user != nil { answer += event.payload["text"]?.stringValue ?? "" }
            default:
                break
            }
        }
        close()
        return turns
    }

    /// A file sent with a prompt, as read from disk.
    public enum Attachment: Equatable, Sendable {
        case image(name: String, mimeType: String, data: Data)
        case text(name: String, content: String)
        /// Not sent; the reason says why.
        case skipped(name: String, reason: String)
    }

    /// Reads an attachment: images and text files up to their size limits.
    public static func read(_ attachment: ChatAttachment) -> Attachment {
        let url = URL(fileURLWithPath: attachment.path)
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue
        guard let size else { return .skipped(name: attachment.name, reason: "SkyDock couldn't read it") }
        if attachment.isImage {
            guard size <= maxImageBytes else { return .skipped(name: attachment.name, reason: "images over 5 MB aren't sent") }
            guard let data = try? Data(contentsOf: url) else { return .skipped(name: attachment.name, reason: "SkyDock couldn't read it") }
            return .image(name: attachment.name, mimeType: attachment.mimeType, data: data)
        }
        let type = attachment.mimeType
        guard type.hasPrefix("text/") || type == "application/json" else {
            return .skipped(name: attachment.name, reason: "only images and text files are sent to models")
        }
        guard size <= maxTextBytes else { return .skipped(name: attachment.name, reason: "text files over 256 KB aren't sent") }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            return .skipped(name: attachment.name, reason: "it isn't UTF-8 text")
        }
        return .text(name: attachment.name, content: text)
    }

    /// The system message: where the chat happens and today's date.
    public static func systemPrompt(now: Date = Date(), timeZone: TimeZone = .current, tools: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEEE, d MMMM yyyy"
        return "You are chatting with the person in SkyDock, an app on their Mac. Today is \(formatter.string(from: now)). "
            + "Answer in the person's language. Use Markdown where it helps: lists, tables and fenced code blocks."
            + (tools ? " You can call tools when they help; the person approves each call, and may decline it." : "")
    }

    /// The `messages` of a turn: the system message, as much history as fits in `limit`
    /// characters (newest kept), and the new prompt with its files. `context` is a conversation
    /// from elsewhere (a fork without history), sent ahead of the prompt.
    public static func messages(system: String?, history: [Turn], context: String? = nil, prompt: String,
                                attachments: [Attachment] = [], limit: Int = historyLimit) -> [JSONValue] {
        var text = prompt
        if let context, !context.isEmpty {
            text = "(Earlier in this conversation:)\n\(context)\n\n(Now:)\n\(prompt)"
        }
        var images: [JSONValue] = []
        var skipped: [String] = []
        for attachment in attachments {
            switch attachment {
            case let .image(_, mimeType, data):
                images.append(["type": "image_url",
                               "image_url": ["url": .string("data:\(mimeType);base64,\(data.base64EncodedString())")]])
            case let .text(name, content):
                let safeName = name.replacingOccurrences(of: "\"", with: "'")
                text += "\n\n<file name=\"\(safeName)\">\n\(content)\n</file>"
            case let .skipped(name, reason):
                skipped.append("\(name) (\(reason))")
            }
        }
        if !skipped.isEmpty { text += "\n\n(Attached but not sent: " + skipped.joined(separator: "; ") + ")" }

        var budget = max(0, limit - text.count - (system?.count ?? 0))
        var kept: [Turn] = []
        for turn in history.reversed() {
            let size = turn.user.count + turn.assistant.count
            guard size <= budget else { break }
            budget -= size
            kept.insert(turn, at: 0)
        }

        var messages: [JSONValue] = []
        if let system, !system.isEmpty { messages.append(["role": "system", "content": .string(system)]) }
        for turn in kept {
            messages.append(["role": "user", "content": .string(turn.user)])
            messages.append(["role": "assistant", "content": .string(turn.assistant)])
        }
        if images.isEmpty {
            messages.append(["role": "user", "content": .string(text)])
        } else {
            messages.append(["role": "user", "content": .array([["type": "text", "text": .string(text)]] + images)])
        }
        return messages
    }

    /// A streaming Chat Completions request that asks for usage at the end, with answers up to
    /// `maxAnswerTokens` long.
    public static func request(model: String, messages: [JSONValue], tools: [JSONValue] = []) -> JSONValue {
        var request: JSONValue = ["model": .string(model), "messages": .array(messages), "stream": true,
                                  "stream_options": ["include_usage": true], "max_tokens": JSONValue(maxAnswerTokens)]
        if !tools.isEmpty {
            request = request.setting("tools", to: .array(tools)).setting("tool_choice", to: "auto")
        }
        return request
    }

    // MARK: Reading answers

    /// What an answer brought.
    public enum Delta: Equatable, Sendable {
        case text(String)
        /// Reasoning some models stream before their answer (`reasoning_content`, `reasoning`).
        case reasoning(String)
        case usage(GatewayUsage)
        case finished(reason: String)
        case failure(String)
        /// A piece of a tool call: the first piece names it, later ones add to its arguments.
        case toolCall(index: Int, id: String?, name: String?, arguments: String)
    }

    /// Reads the gateway's streamed chunks.
    public struct StreamReader {
        public private(set) var done = false
        public private(set) var sawText = false

        public init() {}

        public mutating func read(_ event: SSEEvent) -> [Delta] {
            if event.data == "[DONE]" {
                done = true
                return []
            }
            guard let chunk = try? JSONParser.parse(event.data) else { return [] }
            let deltas = GatewayChat.deltas(fromChunk: chunk)
            if deltas.contains(where: { if case .text = $0 { return true } else { return false } }) { sawText = true }
            return deltas
        }
    }

    static func deltas(fromChunk chunk: JSONValue) -> [Delta] {
        if let error = chunk["error"], error != .null {
            return [.failure(error["message"]?.stringValue ?? error.stringValue ?? "The model stopped with an error")]
        }
        var deltas: [Delta] = []
        if let choice = chunk["choices"]?.arrayValue?.first {
            let delta = choice["delta"] ?? choice["message"]
            if let reasoning = delta?["reasoning_content"]?.stringValue ?? delta?["reasoning"]?.stringValue, !reasoning.isEmpty {
                deltas.append(.reasoning(reasoning))
            }
            if let text = delta?["content"]?.stringValue, !text.isEmpty { deltas.append(.text(text)) }
            for (position, call) in (delta?["tool_calls"]?.arrayValue ?? []).enumerated() {
                deltas.append(.toolCall(index: call["index"]?.intValue ?? position, id: call["id"]?.stringValue,
                                        name: call[path: "function", "name"]?.stringValue,
                                        arguments: call[path: "function", "arguments"]?.stringValue ?? ""))
            }
            if let reason = choice["finish_reason"]?.stringValue { deltas.append(.finished(reason: reason)) }
        }
        if let usage = GatewayOpenAI.usage(chunk["usage"]) { deltas.append(.usage(usage)) }
        return deltas
    }

    /// A whole (not streamed) answer, for a gateway that answered at once.
    public static func deltas(fromCompletion json: JSONValue) -> [Delta] { deltas(fromChunk: json) }

    /// What to tell the person when the gateway refused or failed.
    public static func errorMessage(status: Int, body: Data) -> String {
        let detail = GatewayOpenAI.errorMessage(body).map { String($0.prefix(600)) }
        switch status {
        case 404 where detail == nil: return "There's no model by that name. Choose another model."
        case 402:
            // The provider's own words say how much it can afford; add what the person can do.
            var message = (detail ?? "The provider needs more credits for this model.")
                + "\n\nAdd credits to that account, or choose another model."
            if detail?.lowercased().contains("openrouter") == true {
                message += " On OpenRouter, models whose names end in “:free” need no credits."
            }
            return message
        default: return detail ?? "The model's provider answered \(status)."
        }
    }

    /// The stop reason a turn reports: `max_tokens` when the answer ran out of room.
    public static func stopReason(_ finish: String?) -> String {
        finish == "length" ? "max_tokens" : "end_turn"
    }
}

// MARK: - Calling the engine directly

extension GatewayEngine {
    /// Runs a Chat Completions request inside SkyDock, for its own chats: no socket, and no
    /// token, Host or Origin checks (the caller is the agent service itself). Returns once the
    /// answer's status is known; the body streams as the provider answers. Stop reading (or
    /// cancel the task reading it) to stop the provider.
    public func localChatCompletion(_ body: JSONValue) async -> GatewayUpstreamResponse {
        let writer = LocalResponseWriter()
        let head: (Int, [String: String]) = await withCheckedContinuation { continuation in
            writer.onHead = { status, headers in continuation.resume(returning: (status, headers)) }
            let output = GatewayOutput(writer)
            Task { await self.respondLocally(body: body, output: output) }
        }
        return GatewayUpstreamResponse(status: head.0, headers: head.1, body: writer.body)
    }
}

/// Hands what the engine writes to an in-process reader.
final class LocalResponseWriter: HTTPResponseWriter, @unchecked Sendable {
    let body: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let lock = NSLock()
    /// Called once, with the status and headers (names in lower case).
    var onHead: ((Int, [String: String]) -> Void)?
    private var headSent = false
    private var gone = false
    private var finished = false

    init() {
        (body, continuation) = AsyncThrowingStream.makeStream(of: Data.self, throwing: Error.self)
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.locked { self.gone = true }
        }
    }

    private func sendHead(_ status: Int, _ headers: [(String, String)]) -> Bool {
        let callback: ((Int, [String: String]) -> Void)? = lock.locked {
            guard !headSent else { return nil }
            headSent = true
            let handler = onHead
            onHead = nil
            return handler
        }
        guard let callback else { return false }
        var names: [String: String] = [:]
        for (name, value) in headers { names[name.lowercased()] = value }
        callback(status, names)
        return true
    }

    func send(_ response: HTTPResponse) {
        guard sendHead(response.status, response.headers) else { return }
        if !response.body.isEmpty { continuation.yield(response.body) }
        finish()
    }

    @discardableResult func startStream(status: Int, headers: [(String, String)]) -> Bool {
        guard sendHead(status, headers) else { return false }
        return !lock.locked { gone }
    }

    @discardableResult func write(_ data: Data) -> Bool {
        guard !lock.locked({ gone || finished }) else { return false }
        continuation.yield(data)
        return true
    }

    func finish() {
        _ = sendHead(500, [])
        let first: Bool = lock.locked {
            defer { finished = true }
            return !finished
        }
        if first { continuation.finish() }
    }

    deinit { finish() }
}

private extension NSLock {
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
