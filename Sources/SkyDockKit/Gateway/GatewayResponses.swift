import Foundation

/// Serves clients that speak OpenAI's Responses API (`POST /v1/responses`), such as Codex. OpenAI
/// gets the request as it came (only the model changes); any other provider gets it as Chat
/// Completions (and Claude, from there, in its own format), and the answer comes back as a
/// Responses object or Responses stream events.
public enum GatewayResponses {
    public struct TranslationError: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    static func shortID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24))
    }

    // MARK: Requests

    /// Characters of text in a Responses request, for a rough token count.
    public static func promptCharacters(_ request: JSONValue) -> Int {
        var count = request["instructions"]?.stringValue?.count ?? 0
        switch request["input"] {
        case let .string(text)?: count += text.count
        case let .array(items)?:
            for item in items {
                count += textOf(item["content"]).count
                count += item["arguments"]?.stringValue?.count ?? 0
                count += item["input"]?.stringValue?.count ?? 0
                count += textOf(item["output"]).count
            }
        default: break
        }
        if let tools = request["tools"] { count += tools.compactText.count }
        return count
    }

    /// Text of a content value: a string, or parts with `text`.
    static func textOf(_ content: JSONValue?) -> String {
        switch content {
        case let .string(text)?: return text
        case let .array(parts)?: return parts.compactMap { $0["text"]?.stringValue }.joined(separator: "\n\n")
        default: return ""
        }
    }

    /// Custom (free-form) tools become functions with one string argument.
    static let customInputKey = "input"

    /// A Responses request as a Chat Completions request (the model is set later, per provider).
    /// Reasoning items and OpenAI's own tools (web search and the like) are left out.
    public static func chatRequest(from request: JSONValue) throws -> JSONValue {
        var messages: [JSONValue] = []
        if let instructions = request["instructions"]?.stringValue, !instructions.isEmpty {
            messages.append(["role": "system", "content": .string(instructions)])
        }
        let items: [JSONValue]
        switch request["input"] {
        case let .string(text)?: items = [["role": "user", "content": .string(text)]]
        case let .array(array)?: items = array
        default: throw TranslationError(description: "input is required")
        }

        // Calls in a row belong to one assistant message.
        var pendingCalls: [JSONValue] = []
        var pendingText: String?
        func flushAssistant() {
            guard !pendingCalls.isEmpty || pendingText != nil else { return }
            messages.append(.object(dropNils: [
                ("role", "assistant"),
                ("content", pendingText.map(JSONValue.string) ?? .null),
                ("tool_calls", pendingCalls.isEmpty ? nil : .array(pendingCalls)),
            ]))
            pendingCalls = []
            pendingText = nil
        }

        for item in items {
            switch item["type"]?.stringValue ?? (item["role"] != nil ? "message" : "") {
            case "message":
                let role = item["role"]?.stringValue ?? "user"
                if role == "assistant" {
                    let text = textOf(item["content"])
                    if !pendingCalls.isEmpty { flushAssistant() }
                    pendingText = (pendingText.map { $0 + "\n\n" } ?? "") + text
                    continue
                }
                flushAssistant()
                switch role {
                case "system", "developer":
                    let text = textOf(item["content"])
                    if !text.isEmpty { messages.append(["role": "system", "content": .string(text)]) }
                default:
                    if let content = try userContent(item["content"]) { messages.append(["role": "user", "content": content]) }
                }
            case "function_call", "custom_tool_call":
                guard let callID = item["call_id"]?.stringValue, let name = item["name"]?.stringValue else { continue }
                let arguments: String
                if item["type"]?.stringValue == "custom_tool_call" {
                    arguments = (["input": .string(item["input"]?.stringValue ?? "")] as JSONValue).compactText
                } else {
                    arguments = item["arguments"]?.stringValue ?? "{}"
                }
                pendingCalls.append(["id": .string(callID), "type": "function",
                                     "function": ["name": .string(name), "arguments": .string(arguments)]])
            case "function_call_output", "custom_tool_call_output":
                flushAssistant()
                guard let callID = item["call_id"]?.stringValue else { continue }
                messages.append(["role": "tool", "tool_call_id": .string(callID), "content": .string(textOf(item["output"]))])
            default:
                // Reasoning, OpenAI's own tool calls and anything newer: other providers can't read them.
                continue
            }
        }
        flushAssistant()
        guard messages.contains(where: { $0["role"]?.stringValue != "system" }) else {
            throw TranslationError(description: "At least one input message is required")
        }

        var pairs: [(String, JSONValue?)] = [("messages", .array(messages))]
        if let maxTokens = request["max_output_tokens"]?.intValue { pairs.append(("max_tokens", JSONValue(maxTokens))) }
        if let temperature = request["temperature"] { pairs.append(("temperature", temperature)) }
        if let topP = request["top_p"] { pairs.append(("top_p", topP)) }
        if request["stream"]?.boolValue == true { pairs.append(("stream", true)) }
        let tools: [JSONValue] = (request["tools"]?.arrayValue ?? []).compactMap { tool in
            guard let name = tool["name"]?.stringValue else { return nil }
            switch tool["type"]?.stringValue {
            case "function"?:
                return ["type": "function", "function": .object(dropNils: [
                    ("name", .string(name)), ("description", tool["description"]),
                    ("parameters", tool["parameters"] ?? ["type": "object", "properties": [:]]),
                ])]
            case "custom"?:
                let description = (tool["description"]?.stringValue ?? "")
                    + "\n\nPut the whole input in the `\(customInputKey)` string."
                return ["type": "function", "function": [
                    "name": .string(name), "description": .string(description),
                    "parameters": ["type": "object", "properties": ["input": ["type": "string"]], "required": ["input"]],
                ]]
            default:
                return nil
            }
        }
        if !tools.isEmpty {
            pairs.append(("tools", .array(tools)))
            switch request["tool_choice"] {
            case let .string(mode)? where ["auto", "required", "none"].contains(mode): pairs.append(("tool_choice", .string(mode)))
            case let choice? where choice["name"]?.stringValue != nil:
                pairs.append(("tool_choice", ["type": "function", "function": ["name": choice["name"]!]]))
            default: break
            }
            if let parallel = request["parallel_tool_calls"]?.boolValue { pairs.append(("parallel_tool_calls", .bool(parallel))) }
        }
        if let user = request["user"]?.stringValue { pairs.append(("user", .string(user))) }
        return .object(dropNils: pairs)
    }

    private static func userContent(_ content: JSONValue?) throws -> JSONValue? {
        switch content {
        case let .string(text)?: return text.isEmpty ? nil : .string(text)
        case let .array(parts)?:
            var out: [JSONValue] = []
            for part in parts {
                switch part["type"]?.stringValue {
                case "input_text"?, "output_text"?, "text"?:
                    if let text = part["text"]?.stringValue, !text.isEmpty { out.append(["type": "text", "text": .string(text)]) }
                case "input_image"?:
                    guard let url = part["image_url"]?.stringValue else {
                        throw TranslationError(description: "Images need an image_url (a data URL or https)")
                    }
                    out.append(["type": "image_url", "image_url": ["url": .string(url)]])
                case "input_file"?:
                    throw TranslationError(description: "Only OpenAI models can read files; pick an OpenAI model for this request")
                default:
                    continue
                }
            }
            guard !out.isEmpty else { return nil }
            if out.allSatisfy({ $0["type"]?.stringValue == "text" }) {
                return .string(out.compactMap { $0["text"]?.stringValue }.joined(separator: "\n\n"))
            }
            return .array(out)
        default:
            return nil
        }
    }

    // MARK: Answers

    public static func usageJSON(_ usage: GatewayUsage) -> JSONValue {
        ["input_tokens": JSONValue(usage.input), "output_tokens": JSONValue(usage.output), "total_tokens": JSONValue(usage.total)]
    }

    /// Usage from a Responses object.
    public static func usage(_ json: JSONValue?) -> GatewayUsage? {
        guard let usage = json, let input = usage["input_tokens"]?.intValue else { return nil }
        return GatewayUsage(input: input, output: usage["output_tokens"]?.intValue ?? 0)
    }

    /// The output item for a tool call. `custom` names the tools the client sent as custom ones.
    static func callItem(id: String, callID: String, name: String, arguments: String, custom: Set<String>) -> JSONValue {
        if custom.contains(name) {
            let input = (try? JSONParser.parse(arguments))?[customInputKey]?.stringValue ?? arguments
            return ["type": "custom_tool_call", "id": .string(id), "call_id": .string(callID), "name": .string(name),
                    "input": .string(input), "status": "completed"]
        }
        return ["type": "function_call", "id": .string(id), "call_id": .string(callID), "name": .string(name),
                "arguments": .string(arguments), "status": "completed"]
    }

    static func messageItem(id: String, text: String, status: String = "completed") -> JSONValue {
        ["type": "message", "id": .string(id), "role": "assistant", "status": .string(status),
         "content": text.isEmpty && status != "completed" ? [] : [["type": "output_text", "text": .string(text), "annotations": []]]]
    }

    /// The names of the request's custom (free-form) tools.
    public static func customTools(_ request: JSONValue) -> Set<String> {
        Set((request["tools"]?.arrayValue ?? []).compactMap { $0["type"]?.stringValue == "custom" ? $0["name"]?.stringValue : nil })
    }

    static func responseObject(id: String, model: String, created: Int, status: String, output: [JSONValue],
                               usage: GatewayUsage?) -> JSONValue {
        .object(dropNils: [
            ("id", .string(id)), ("object", "response"), ("created_at", JSONValue(created)), ("status", .string(status)),
            ("model", .string(model)), ("output", .array(output)), ("usage", usage.map(usageJSON)),
        ])
    }

    /// A chat completion as a Responses object.
    public static func response(fromCompletion completion: JSONValue, model: String, usage: GatewayUsage, created: Int,
                                customTools: Set<String> = []) -> JSONValue {
        let message = completion["choices"]?.arrayValue?.first?["message"]
        var output: [JSONValue] = []
        if let text = message?["content"]?.stringValue, !text.isEmpty {
            output.append(messageItem(id: "msg_" + shortID(), text: text))
        }
        for call in message?["tool_calls"]?.arrayValue ?? [] {
            output.append(callItem(id: "fc_" + shortID(), callID: call["id"]?.stringValue ?? "call_" + shortID(),
                                   name: call[path: "function", "name"]?.stringValue ?? "",
                                   arguments: call[path: "function", "arguments"]?.stringValue ?? "{}", custom: customTools))
        }
        let finish = completion["choices"]?.arrayValue?.first?["finish_reason"]?.stringValue
        return responseObject(id: "resp_" + shortID(), model: model, created: created,
                              status: finish == "length" ? "incomplete" : "completed", output: output, usage: usage)
    }

    // MARK: Streaming

    /// Turns OpenAI `chat.completion.chunk`s into Responses stream events.
    public struct ChunkTranslator {
        public private(set) var outputCharacters = 0
        private let id = "resp_" + GatewayResponses.shortID()
        private let model: String
        private let created: Int
        private let custom: Set<String>
        private var sequence = 0
        private var started = false
        private var stop: String?
        /// Finished output items, in order.
        private var output: [JSONValue] = []
        /// The message being written: its id, output index and text.
        private var message: (id: String, index: Int, text: String)?
        /// Tool calls being written, by their chunk index.
        private var calls: [Int: (id: String, index: Int, callID: String, name: String, arguments: String)] = [:]
        private var callOrder: [Int] = []
        private var nextIndex = 0

        public init(model: String, created: Int, customTools: Set<String> = []) {
            self.model = model
            self.created = created
            custom = customTools
        }

        private mutating func event(_ type: String, _ fields: [(String, JSONValue)]) -> SSEEvent {
            defer { sequence += 1 }
            let head: [(String, JSONValue?)] = [("type", .string(type)), ("sequence_number", JSONValue(sequence))]
            let json = JSONValue.object(dropNils: head + fields.map { ($0.0, Optional($0.1)) })
            return SSEEvent(event: type, data: json.compactText)
        }

        private func object(_ status: String, usage: GatewayUsage? = nil, output: [JSONValue] = []) -> JSONValue {
            GatewayResponses.responseObject(id: id, model: model, created: created, status: status, output: output, usage: usage)
        }

        private mutating func closeMessage() -> [SSEEvent] {
            guard let open = message else { return [] }
            message = nil
            let item = GatewayResponses.messageItem(id: open.id, text: open.text)
            output.append(item)
            return [
                event("response.output_text.done", [("item_id", .string(open.id)), ("output_index", JSONValue(open.index)),
                                                    ("content_index", 0), ("text", .string(open.text))]),
                event("response.output_item.done", [("output_index", JSONValue(open.index)), ("item", item)]),
            ]
        }

        private mutating func closeCalls() -> [SSEEvent] {
            var events: [SSEEvent] = []
            for key in callOrder {
                guard let call = calls[key] else { continue }
                let item = GatewayResponses.callItem(id: call.id, callID: call.callID, name: call.name, arguments: call.arguments,
                                                     custom: custom)
                if item["type"]?.stringValue == "function_call" {
                    events.append(event("response.function_call_arguments.done", [
                        ("item_id", .string(call.id)), ("output_index", JSONValue(call.index)), ("arguments", .string(call.arguments)),
                    ]))
                }
                events.append(event("response.output_item.done", [("output_index", JSONValue(call.index)), ("item", item)]))
                output.append(item)
            }
            calls = [:]
            callOrder = []
            return events
        }

        public mutating func translate(_ chunk: JSONValue) -> [SSEEvent] {
            var events: [SSEEvent] = []
            if !started {
                started = true
                events.append(event("response.created", [("response", object("in_progress"))]))
                events.append(event("response.in_progress", [("response", object("in_progress"))]))
            }
            guard let choice = chunk["choices"]?.arrayValue?.first else { return events }
            if let text = choice[path: "delta", "content"]?.stringValue, !text.isEmpty {
                if message == nil {
                    events += closeCalls()
                    let id = "msg_" + GatewayResponses.shortID()
                    message = (id, nextIndex, "")
                    nextIndex += 1
                    events.append(event("response.output_item.added", [
                        ("output_index", JSONValue(message!.index)),
                        ("item", GatewayResponses.messageItem(id: id, text: "", status: "in_progress")),
                    ]))
                    events.append(event("response.content_part.added", [
                        ("item_id", .string(id)), ("output_index", JSONValue(message!.index)), ("content_index", 0),
                        ("part", ["type": "output_text", "text": "", "annotations": []]),
                    ]))
                }
                message!.text += text
                outputCharacters += text.count
                events.append(event("response.output_text.delta", [
                    ("item_id", .string(message!.id)), ("output_index", JSONValue(message!.index)), ("content_index", 0),
                    ("delta", .string(text)),
                ]))
            }
            for call in choice[path: "delta", "tool_calls"]?.arrayValue ?? [] {
                let key = call["index"]?.intValue ?? 0
                if calls[key] == nil {
                    events += closeMessage()
                    let entry = (id: "fc_" + GatewayResponses.shortID(), index: nextIndex,
                                 callID: call["id"]?.stringValue ?? "call_" + GatewayResponses.shortID(),
                                 name: call[path: "function", "name"]?.stringValue ?? "", arguments: "")
                    nextIndex += 1
                    calls[key] = entry
                    callOrder.append(key)
                    var item = GatewayResponses.callItem(id: entry.id, callID: entry.callID, name: entry.name, arguments: "",
                                                         custom: custom)
                    item = item.setting("status", to: "in_progress")
                    events.append(event("response.output_item.added", [("output_index", JSONValue(entry.index)), ("item", item)]))
                }
                if let arguments = call[path: "function", "arguments"]?.stringValue, !arguments.isEmpty, let entry = calls[key] {
                    calls[key]?.arguments += arguments
                    outputCharacters += arguments.count
                    if !custom.contains(entry.name) {
                        events.append(event("response.function_call_arguments.delta", [
                            ("item_id", .string(entry.id)), ("output_index", JSONValue(entry.index)), ("delta", .string(arguments)),
                        ]))
                    }
                }
            }
            if let reason = choice["finish_reason"]?.stringValue { stop = reason }
            return events
        }

        /// The closing events: the last items and `response.completed` (or `incomplete` when the
        /// answer hit its token limit).
        public mutating func finish(usage: GatewayUsage) -> [SSEEvent] {
            guard started else { return [] }
            var events = closeMessage() + closeCalls()
            let status = stop == "length" ? "incomplete" : "completed"
            events.append(event("response.\(status)", [("response", object(status, usage: usage, output: output))]))
            return events
        }

        /// `response.failed`, for a stream that broke off.
        public mutating func failed(_ message: String) -> [SSEEvent] {
            let failed = object("failed").setting("error", to: ["code": "server_error", "message": .string(message)])
            return [event("response.failed", [("response", failed)])]
        }
    }
}
