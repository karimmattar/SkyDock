import Foundation

/// Serves clients that speak Anthropic's Messages API (`POST /v1/messages`), such as Claude Code
/// with `ANTHROPIC_BASE_URL`. An Anthropic provider gets the request as it came (only the model
/// changes); any other provider gets it as Chat Completions, and its answer comes back as an
/// Anthropic message.
public extension GatewayAnthropic {
    // MARK: Errors

    /// Anthropic's error type for a gateway error type.
    static func errorType(status: Int, openAIType: String) -> String {
        switch openAIType {
        case "invalid_request_error": return status == 404 ? "not_found_error" : status == 413 ? "request_too_large" : "invalid_request_error"
        case "authentication_error", "permission_error", "rate_limit_error": return openAIType
        default: return status == 529 || status == 503 ? "overloaded_error" : "api_error"
        }
    }

    static func error(_ message: String, type: String) -> JSONValue {
        ["type": "error", "error": ["type": .string(type), "message": .string(message)]]
    }

    // MARK: Requests

    /// Characters of text in a Messages request (system, messages and tool definitions), for a
    /// rough token count.
    static func promptCharacters(_ request: JSONValue) -> Int {
        var count = blockCharacters(request["system"])
        for message in request["messages"]?.arrayValue ?? [] { count += blockCharacters(message["content"]) }
        if let tools = request["tools"] { count += tools.compactText.count }
        return count
    }

    private static func blockCharacters(_ content: JSONValue?) -> Int {
        switch content {
        case let .string(text)?: return text.count
        case let .array(blocks)?:
            return blocks.reduce(0) { count, block in
                switch block["type"]?.stringValue {
                case "text": return count + (block["text"]?.stringValue?.count ?? 0)
                case "tool_use": return count + (block["input"]?.compactText.count ?? 0)
                case "tool_result": return count + blockCharacters(block["content"])
                case "thinking": return count + (block["thinking"]?.stringValue?.count ?? 0)
                default: return count
                }
            }
        default: return 0
        }
    }

    /// A Messages request as a Chat Completions request (the model is set later, per provider).
    /// Thinking blocks are left out: other providers can't read them.
    static func openAIRequest(from request: JSONValue) throws -> JSONValue {
        guard let messages = request["messages"]?.arrayValue else { throw TranslationError(description: "messages is required") }
        var out: [JSONValue] = []
        let system = systemText(request["system"])
        if !system.isEmpty { out.append(["role": "system", "content": .string(system)]) }

        for message in messages {
            let role = message["role"]?.stringValue ?? "user"
            let blocks: [JSONValue]
            switch message["content"] {
            case let .string(text)?: blocks = [["type": "text", "text": .string(text)]]
            case let .array(array)?: blocks = array
            default: blocks = []
            }
            if role == "assistant" {
                var text = ""
                var calls: [JSONValue] = []
                for block in blocks {
                    switch block["type"]?.stringValue {
                    case "text": text += block["text"]?.stringValue ?? ""
                    case "tool_use":
                        guard let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else { continue }
                        calls.append(["id": .string(id), "type": "function",
                                      "function": ["name": .string(name), "arguments": .string((block["input"] ?? [:]).compactText)]])
                    default: continue
                    }
                }
                guard !text.isEmpty || !calls.isEmpty else { continue }
                out.append(.object(dropNils: [
                    ("role", "assistant"),
                    ("content", text.isEmpty ? .null : .string(text)),
                    ("tool_calls", calls.isEmpty ? nil : .array(calls)),
                ]))
                continue
            }
            // A user turn: tool results first (they answer the previous assistant turn), then
            // the rest as one user message.
            var parts: [JSONValue] = []
            for block in blocks {
                switch block["type"]?.stringValue {
                case "tool_result":
                    let id = block["tool_use_id"]?.stringValue ?? "tool"
                    var content = systemText(block["content"])
                    if block["is_error"]?.boolValue == true { content = "Error: " + content }
                    out.append(["role": "tool", "tool_call_id": .string(id), "content": .string(content)])
                case "text":
                    if let text = block["text"]?.stringValue, !text.isEmpty { parts.append(["type": "text", "text": .string(text)]) }
                case "image":
                    parts.append(try imagePart(block["source"]))
                case "document":
                    guard block[path: "source", "type"]?.stringValue == "text", let text = block[path: "source", "data"]?.stringValue else {
                        throw TranslationError(description: "Only Claude models can read PDF documents; pick a Claude model for this request")
                    }
                    parts.append(["type": "text", "text": .string(text)])
                default:
                    continue
                }
            }
            guard !parts.isEmpty else { continue }
            if parts.allSatisfy({ $0["type"]?.stringValue == "text" }) {
                out.append(["role": "user", "content": .string(parts.compactMap { $0["text"]?.stringValue }.joined(separator: "\n\n"))])
            } else {
                out.append(["role": "user", "content": .array(parts)])
            }
        }
        guard out.contains(where: { $0["role"]?.stringValue != "system" }) else {
            throw TranslationError(description: "At least one message is required")
        }

        var pairs: [(String, JSONValue?)] = [("messages", .array(out))]
        if let maxTokens = request["max_tokens"]?.intValue { pairs.append(("max_tokens", JSONValue(maxTokens))) }
        if let temperature = request["temperature"] { pairs.append(("temperature", temperature)) }
        if let topP = request["top_p"] { pairs.append(("top_p", topP)) }
        if let stops = request["stop_sequences"]?.arrayValue, !stops.isEmpty { pairs.append(("stop", .array(stops))) }
        if request["stream"]?.boolValue == true { pairs.append(("stream", true)) }
        let tools: [JSONValue] = (request["tools"]?.arrayValue ?? []).compactMap { tool in
            // Anthropic's own server tools (web search and the like) have a `type`; only Claude runs those.
            if let type = tool["type"]?.stringValue, type != "custom" { return nil }
            guard let name = tool["name"]?.stringValue else { return nil }
            return ["type": "function", "function": .object(dropNils: [
                ("name", .string(name)),
                ("description", tool["description"]),
                ("parameters", tool["input_schema"] ?? ["type": "object", "properties": [:]]),
            ])]
        }
        if !tools.isEmpty {
            pairs.append(("tools", .array(tools)))
            switch request[path: "tool_choice", "type"]?.stringValue {
            case "any"?: pairs.append(("tool_choice", "required"))
            case "none"?: pairs.append(("tool_choice", "none"))
            case "tool"?:
                if let name = request[path: "tool_choice", "name"]?.stringValue {
                    pairs.append(("tool_choice", ["type": "function", "function": ["name": .string(name)]]))
                }
            default: break
            }
            if request[path: "tool_choice", "disable_parallel_tool_use"]?.boolValue == true {
                pairs.append(("parallel_tool_calls", false))
            }
        }
        if let user = request[path: "metadata", "user_id"]?.stringValue { pairs.append(("user", .string(String(user.prefix(256))))) }
        return .object(dropNils: pairs)
    }

    /// `system` (a string or text blocks), or a tool result's content, as plain text.
    static func systemText(_ value: JSONValue?) -> String {
        switch value {
        case let .string(text)?: return text
        case let .array(blocks)?:
            return blocks.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }.joined(separator: "\n\n")
        default: return ""
        }
    }

    private static func imagePart(_ source: JSONValue?) throws -> JSONValue {
        switch source?["type"]?.stringValue {
        case "base64":
            guard let type = source?["media_type"]?.stringValue, let data = source?["data"]?.stringValue else { break }
            return ["type": "image_url", "image_url": ["url": .string("data:\(type);base64,\(data)")]]
        case "url":
            guard let url = source?["url"]?.stringValue else { break }
            return ["type": "image_url", "image_url": ["url": .string(url)]]
        default: break
        }
        throw TranslationError(description: "Images must be base64 data or a URL")
    }

    // MARK: Answers

    static func stopReason(_ finishReason: String?) -> JSONValue {
        switch finishReason {
        case "length"?: return "max_tokens"
        case "tool_calls"?, "function_call"?: return "tool_use"
        case "content_filter"?: return "refusal"
        case nil: return .null
        default: return "end_turn"
        }
    }

    static func usageJSON(_ usage: GatewayUsage) -> JSONValue {
        ["input_tokens": JSONValue(usage.input), "output_tokens": JSONValue(usage.output)]
    }

    /// Tool-call arguments as an object (a provider can send broken JSON).
    static func toolInput(_ arguments: String) -> JSONValue {
        let parsed = try? JSONParser.parse(arguments.isEmpty ? "{}" : arguments)
        guard let parsed else { return ["_raw": .string(arguments)] }
        return parsed.objectValue == nil ? ["value": parsed] : parsed
    }

    /// A chat completion as an Anthropic message.
    static func message(fromCompletion completion: JSONValue, model: String, usage: GatewayUsage) -> JSONValue {
        let choice = completion["choices"]?.arrayValue?.first
        var content: [JSONValue] = []
        if let text = choice?[path: "message", "content"]?.stringValue, !text.isEmpty {
            content.append(["type": "text", "text": .string(text)])
        }
        for call in choice?[path: "message", "tool_calls"]?.arrayValue ?? [] {
            content.append(["type": "tool_use", "id": .string(call["id"]?.stringValue ?? "toolu_" + shortID()),
                            "name": call[path: "function", "name"] ?? "",
                            "input": toolInput(call[path: "function", "arguments"]?.stringValue ?? "")])
        }
        return ["id": .string(messageID(completion["id"]?.stringValue)), "type": "message", "role": "assistant",
                "model": .string(model), "content": .array(content),
                "stop_reason": stopReason(choice?["finish_reason"]?.stringValue), "stop_sequence": .null,
                "usage": usageJSON(usage)]
    }

    private static func shortID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24))
    }

    private static func messageID(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return "msg_" + shortID() }
        return id.hasPrefix("msg_") ? id : "msg_" + id
    }

    // MARK: Streaming

    /// Turns OpenAI `chat.completion.chunk`s into Anthropic stream events.
    struct ChunkTranslator {
        public private(set) var usage: GatewayUsage?
        public private(set) var finished = false
        /// Characters of text and tool arguments seen, for a rough count.
        public private(set) var outputCharacters = 0
        private let model: String
        private let inputEstimate: Int
        private var started = false
        private var nextIndex = 0
        /// The open content block: its index, and the OpenAI tool index for a tool call.
        private var open: (index: Int, tool: Int?)?
        private var toolBlocks: [Int: Int] = [:]
        private var stop: String?

        public init(model: String, inputEstimate: Int) {
            self.model = model
            self.inputEstimate = inputEstimate
        }

        private static func event(_ name: String, _ json: JSONValue) -> SSEEvent {
            SSEEvent(event: name, data: json.compactText)
        }

        private mutating func close() -> [SSEEvent] {
            guard let block = open else { return [] }
            open = nil
            return [Self.event("content_block_stop", ["type": "content_block_stop", "index": JSONValue(block.index)])]
        }

        private mutating func begin(_ block: JSONValue, tool: Int?) -> [SSEEvent] {
            var events = close()
            open = (nextIndex, tool)
            if let tool { toolBlocks[tool] = nextIndex }
            events.append(Self.event("content_block_start", ["type": "content_block_start", "index": JSONValue(nextIndex),
                                                              "content_block": block]))
            nextIndex += 1
            return events
        }

        /// The events for one chunk. `[DONE]` and error chunks are the caller's.
        public mutating func translate(_ chunk: JSONValue) -> [SSEEvent] {
            var events: [SSEEvent] = []
            if let reported = GatewayOpenAI.usage(chunk["usage"]) { usage = reported }
            if !started {
                started = true
                let id = messageID(chunk["id"]?.stringValue)
                events.append(Self.event("message_start", ["type": "message_start", "message": [
                    "id": .string(id), "type": "message", "role": "assistant", "model": .string(model), "content": [],
                    "stop_reason": .null, "stop_sequence": .null,
                    "usage": ["input_tokens": JSONValue(inputEstimate), "output_tokens": 0],
                ]]))
            }
            guard let choice = chunk["choices"]?.arrayValue?.first else { return events }
            if let text = choice[path: "delta", "content"]?.stringValue, !text.isEmpty {
                if open == nil || open?.tool != nil {
                    events += begin(["type": "text", "text": ""], tool: nil)
                }
                outputCharacters += text.count
                events.append(Self.event("content_block_delta", ["type": "content_block_delta", "index": JSONValue(open!.index),
                                                                  "delta": ["type": "text_delta", "text": .string(text)]]))
            }
            for call in choice[path: "delta", "tool_calls"]?.arrayValue ?? [] {
                let tool = call["index"]?.intValue ?? 0
                if toolBlocks[tool] == nil {
                    let id = call["id"]?.stringValue ?? "toolu_" + shortID()
                    events += begin(["type": "tool_use", "id": .string(id), "name": call[path: "function", "name"] ?? "",
                                     "input": [:]], tool: tool)
                }
                if let arguments = call[path: "function", "arguments"]?.stringValue, !arguments.isEmpty, let index = toolBlocks[tool] {
                    outputCharacters += arguments.count
                    events.append(Self.event("content_block_delta", ["type": "content_block_delta", "index": JSONValue(index),
                                                                      "delta": ["type": "input_json_delta", "partial_json": .string(arguments)]]))
                }
            }
            if let reason = choice["finish_reason"]?.stringValue { stop = reason }
            return events
        }

        /// The closing events, with the output count (reported, or SkyDock's estimate).
        public mutating func finish(outputTokens: Int) -> [SSEEvent] {
            guard started, !finished else { return [] }
            finished = true
            var events = close()
            events.append(Self.event("message_delta", ["type": "message_delta",
                                                       "delta": ["stop_reason": stopReason(stop ?? "stop"), "stop_sequence": .null],
                                                       "usage": ["output_tokens": JSONValue(outputTokens)]]))
            events.append(Self.event("message_stop", ["type": "message_stop"]))
            return events
        }
    }
}
