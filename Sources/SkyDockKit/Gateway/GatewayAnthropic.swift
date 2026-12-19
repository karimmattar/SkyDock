import Foundation

/// Speaks Anthropic's Messages API for clients that send OpenAI Chat Completions.
public enum GatewayAnthropic {
    public static let version = "2023-06-01"
    /// Anthropic needs `max_tokens`; this is used when the client didn't set one.
    public static let defaultMaxTokens = 4096

    public struct TranslationError: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    // MARK: Request

    /// An OpenAI Chat Completions request as an Anthropic Messages request for `model`.
    public static func request(from openAI: JSONValue, model: String) throws -> JSONValue {
        guard let messages = openAI["messages"]?.arrayValue else { throw TranslationError(description: "messages is required") }
        var system: [String] = []
        var turns: [(role: String, content: [JSONValue])] = []

        func append(_ role: String, _ blocks: [JSONValue]) {
            guard !blocks.isEmpty else { return }
            if let last = turns.last, last.role == role {
                turns[turns.count - 1].content.append(contentsOf: blocks)
            } else {
                turns.append((role, blocks))
            }
        }

        for message in messages {
            let role = message["role"]?.stringValue ?? "user"
            switch role {
            case "system", "developer":
                let text = plainText(message["content"])
                if !text.isEmpty { system.append(text) }
            case "assistant":
                var blocks = try contentBlocks(message["content"])
                for call in message["tool_calls"]?.arrayValue ?? [] {
                    guard let id = call["id"]?.stringValue, let name = call[path: "function", "name"]?.stringValue else { continue }
                    let arguments = call[path: "function", "arguments"]?.stringValue ?? "{}"
                    let input = (try? JSONParser.parse(arguments.isEmpty ? "{}" : arguments)) ?? ["_raw": .string(arguments)]
                    blocks.append(["type": "tool_use", "id": .string(id), "name": .string(name),
                                   "input": input.objectValue == nil ? ["value": input] : input])
                }
                append("assistant", blocks)
            case "tool", "function":
                let id = message["tool_call_id"]?.stringValue ?? message["name"]?.stringValue ?? "tool"
                append("user", [["type": "tool_result", "tool_use_id": .string(id), "content": .string(plainText(message["content"]))]])
            default:
                append("user", try contentBlocks(message["content"]))
            }
        }
        guard !turns.isEmpty else { throw TranslationError(description: "At least one user message is required") }

        var pairs: [(String, JSONValue?)] = [
            ("model", .string(model)),
            ("max_tokens", JSONValue(GatewayOpenAI.maxTokens(openAI) ?? defaultMaxTokens)),
        ]
        if !system.isEmpty { pairs.append(("system", .string(system.joined(separator: "\n\n")))) }
        pairs.append(("messages", .array(turns.map { ["role": .string($0.role), "content": .array($0.content)] })))
        if let temperature = openAI["temperature"]?.doubleValue { pairs.append(("temperature", JSONValue(min(1, max(0, temperature))))) }
        if let topP = openAI["top_p"] { pairs.append(("top_p", topP)) }
        switch openAI["stop"] {
        case let .string(stop)?: pairs.append(("stop_sequences", [.string(stop)]))
        case let .array(stops)?: pairs.append(("stop_sequences", .array(stops)))
        default: break
        }
        if openAI["stream"]?.boolValue == true { pairs.append(("stream", true)) }
        if let tools = openAI["tools"]?.arrayValue, !tools.isEmpty {
            pairs.append(("tools", .array(tools.compactMap { tool -> JSONValue? in
                guard let function = tool["function"], let name = function["name"]?.stringValue else { return nil }
                return .object(dropNils: [
                    ("name", .string(name)),
                    ("description", function["description"]),
                    ("input_schema", function["parameters"] ?? ["type": "object", "properties": [:]]),
                ])
            })))
            if let choice = toolChoice(openAI["tool_choice"], parallel: openAI["parallel_tool_calls"]?.boolValue) {
                pairs.append(("tool_choice", choice))
            }
        }
        if let user = openAI["user"]?.stringValue { pairs.append(("metadata", ["user_id": .string(user)])) }
        return .object(dropNils: pairs)
    }

    static func toolChoice(_ value: JSONValue?, parallel: Bool?) -> JSONValue? {
        var choice: JSONValue?
        switch value {
        case let .string(mode)?:
            switch mode {
            case "required": choice = ["type": "any"]
            case "none": choice = ["type": "none"]
            default: choice = ["type": "auto"]
            }
        case let object?:
            if let name = object[path: "function", "name"]?.stringValue { choice = ["type": "tool", "name": .string(name)] }
        case nil:
            break
        }
        if parallel == false {
            choice = (choice ?? ["type": "auto"]).setting("disable_parallel_tool_use", to: true)
        }
        return choice
    }

    static func plainText(_ content: JSONValue?) -> String {
        switch content {
        case let .string(text)?: return text
        case let .array(parts)?: return parts.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        default: return ""
        }
    }

    static func contentBlocks(_ content: JSONValue?) throws -> [JSONValue] {
        switch content {
        case let .string(text)?:
            return text.isEmpty ? [] : [["type": "text", "text": .string(text)]]
        case let .array(parts)?:
            return try parts.compactMap { part -> JSONValue? in
                switch part["type"]?.stringValue {
                case "text":
                    guard let text = part["text"]?.stringValue, !text.isEmpty else { return nil }
                    return ["type": "text", "text": .string(text)]
                case "image_url":
                    guard let url = part[path: "image_url", "url"]?.stringValue ?? part["image_url"]?.stringValue else { return nil }
                    return try image(url)
                default:
                    return nil
                }
            }
        default:
            return []
        }
    }

    static func image(_ url: String) throws -> JSONValue {
        if url.hasPrefix("data:") {
            // data:<media type>;base64,<data>
            guard let comma = url.firstIndex(of: ","), url[..<comma].hasSuffix(";base64") else {
                throw TranslationError(description: "Images must be base64 data URLs or https URLs")
            }
            let mediaType = String(url[url.index(url.startIndex, offsetBy: 5)..<comma].dropLast(7))
            return ["type": "image", "source": ["type": "base64", "media_type": .string(mediaType),
                                                "data": .string(String(url[url.index(after: comma)...]))]]
        }
        guard url.lowercased().hasPrefix("https://") else { throw TranslationError(description: "Images must be base64 data URLs or https URLs") }
        return ["type": "image", "source": ["type": "url", "url": .string(url)]]
    }

    // MARK: Response

    public static func finishReason(_ stopReason: String?) -> JSONValue {
        switch stopReason {
        case "max_tokens"?: return "length"
        case "tool_use"?: return "tool_calls"
        case "refusal"?: return "content_filter"
        case nil: return .null
        default: return "stop"
        }
    }

    public static func usage(_ json: JSONValue?) -> GatewayUsage? {
        guard let usage = json, usage["input_tokens"] != nil || usage["output_tokens"] != nil else { return nil }
        let input = (usage["input_tokens"]?.intValue ?? 0) + (usage["cache_read_input_tokens"]?.intValue ?? 0)
            + (usage["cache_creation_input_tokens"]?.intValue ?? 0)
        return GatewayUsage(input: input, output: usage["output_tokens"]?.intValue ?? 0)
    }

    /// An Anthropic Messages response as an OpenAI chat completion.
    public static func completion(from message: JSONValue, created: Int) -> JSONValue {
        var text = ""
        var calls: [JSONValue] = []
        for block in message["content"]?.arrayValue ?? [] {
            switch block["type"]?.stringValue {
            case "text": text += block["text"]?.stringValue ?? ""
            case "tool_use":
                calls.append(["id": block["id"] ?? "", "type": "function",
                              "function": ["name": block["name"] ?? "", "arguments": .string((block["input"] ?? [:]).compactText)]])
            default: break
            }
        }
        let assistant: JSONValue = .object(dropNils: [
            ("role", "assistant"),
            ("content", text.isEmpty && !calls.isEmpty ? .null : .string(text)),
            ("tool_calls", calls.isEmpty ? nil : .array(calls)),
        ])
        return .object(dropNils: [
            ("id", .string(message["id"]?.stringValue ?? "chatcmpl-skydock")),
            ("object", "chat.completion"),
            ("created", JSONValue(created)),
            ("model", message["model"] ?? ""),
            ("choices", [["index": 0, "message": assistant, "finish_reason": finishReason(message["stop_reason"]?.stringValue)]]),
            ("usage", usage(message["usage"]).map(GatewayOpenAI.usageJSON)),
        ])
    }

    // MARK: Streaming

    /// Turns Anthropic stream events into OpenAI `chat.completion.chunk`s.
    public struct StreamTranslator {
        public private(set) var usage: GatewayUsage?
        public private(set) var finished = false
        private var id = "chatcmpl-skydock"
        private var model = ""
        private let created: Int
        private var toolIndexes: [Int: Int] = [:]

        public init(created: Int) { self.created = created }

        public enum Output: Equatable {
            case chunk(JSONValue)
            /// The provider reported an error mid-stream.
            case error(String)
        }

        public mutating func translate(_ event: SSEEvent) -> [Output] {
            guard let json = try? JSONParser.parse(event.data) else { return [] }
            switch json["type"]?.stringValue ?? event.event {
            case "message_start":
                id = json[path: "message", "id"]?.stringValue ?? id
                model = json[path: "message", "model"]?.stringValue ?? model
                usage = GatewayAnthropic.usage(json[path: "message", "usage"])
                return [.chunk(chunk(["role": "assistant", "content": ""]))]
            case "content_block_start":
                guard json[path: "content_block", "type"]?.stringValue == "tool_use", let index = json["index"]?.intValue else { return [] }
                let toolIndex = toolIndexes.count
                toolIndexes[index] = toolIndex
                return [.chunk(chunk(["tool_calls": [[
                    "index": JSONValue(toolIndex), "id": json[path: "content_block", "id"] ?? "", "type": "function",
                    "function": ["name": json[path: "content_block", "name"] ?? "", "arguments": ""],
                ]]]))]
            case "content_block_delta":
                switch json[path: "delta", "type"]?.stringValue {
                case "text_delta":
                    guard let text = json[path: "delta", "text"]?.stringValue else { return [] }
                    return [.chunk(chunk(["content": .string(text)]))]
                case "input_json_delta":
                    guard let index = json["index"]?.intValue, let toolIndex = toolIndexes[index],
                          let partial = json[path: "delta", "partial_json"]?.stringValue else { return [] }
                    return [.chunk(chunk(["tool_calls": [["index": JSONValue(toolIndex), "function": ["arguments": .string(partial)]]]]))]
                default:
                    return []
                }
            case "message_delta":
                if let delta = GatewayAnthropic.usage(json["usage"]) {
                    // `message_delta` carries the final output count (and, lately, input counts too).
                    let input = json[path: "usage", "input_tokens"] == nil ? (usage?.input ?? 0) : delta.input
                    usage = GatewayUsage(input: input, output: delta.output)
                }
                return [.chunk(chunk([:], finish: GatewayAnthropic.finishReason(json[path: "delta", "stop_reason"]?.stringValue)))]
            case "message_stop":
                finished = true
                return []
            case "error":
                return [.error(json[path: "error", "message"]?.stringValue ?? "The provider stopped with an error")]
            default:
                return []
            }
        }

        /// A last chunk with only `usage`, as OpenAI sends when asked for it.
        public func usageChunk() -> JSONValue? {
            guard let usage else { return nil }
            return ["id": .string(id), "object": "chat.completion.chunk", "created": JSONValue(created), "model": .string(model),
                    "choices": [], "usage": GatewayOpenAI.usageJSON(usage)]
        }

        private func chunk(_ delta: JSONValue, finish: JSONValue = .null) -> JSONValue {
            ["id": .string(id), "object": "chat.completion.chunk", "created": JSONValue(created), "model": .string(model),
             "choices": [["index": 0, "delta": delta, "finish_reason": finish]]]
        }
    }
}
