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
                if let tools = item["tools"] { count += tools.compactText.count }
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

    /// A tool the client offered.
    public struct Tool: Equatable {
        /// Its own name, and the namespace it belongs to, as the client wrote them.
        public let name: String
        public let namespace: String?
        /// A custom (free-form) tool, called with one string instead of arguments.
        public let custom: Bool
        let declaration: JSONValue
    }

    /// The tools a Responses request offers, by the name the model sees. Codex 2.15 sends no
    /// top-level `tools` for most models: it declares them in `additional_tools` input items,
    /// grouped in namespaces (`functions`, `clock`, `collaboration`, MCP servers). A namespace's
    /// tools are offered as `namespace__name`, the `functions` namespace's (Codex's own) under
    /// their bare names, and calls go back with their name and namespace apart, as Codex
    /// expects. A later declaration of a name replaces an earlier one.
    public struct ToolMap: Equatable {
        public private(set) var order: [String] = []
        private var tools: [String: Tool] = [:]

        public init() {}

        public init(_ request: JSONValue) {
            for tool in request["tools"]?.arrayValue ?? [] { add(tool, namespace: nil) }
            for item in request["input"]?.arrayValue ?? [] where item["type"]?.stringValue == "additional_tools" {
                for tool in item["tools"]?.arrayValue ?? [] { add(tool, namespace: nil) }
            }
        }

        private mutating func add(_ tool: JSONValue, namespace: String?) {
            guard let name = tool["name"]?.stringValue, !name.isEmpty else { return }
            switch tool["type"]?.stringValue {
            case "namespace"? where namespace == nil:
                for member in tool["tools"]?.arrayValue ?? [] { add(member, namespace: name) }
            case let type? where type == "function" || type == "custom":
                let flat = Self.flatName(name, namespace: namespace)
                if tools[flat] == nil { order.append(flat) }
                tools[flat] = Tool(name: name, namespace: namespace, custom: type == "custom", declaration: tool)
            default:
                // OpenAI's own tools (web search, tool search and the like): other providers can't run them.
                return
            }
        }

        /// The name the model sees for a tool in a namespace.
        public static func flatName(_ name: String, namespace: String?) -> String {
            guard let namespace, !namespace.isEmpty, namespace != "functions" else { return name }
            return namespace + "__" + name
        }

        public subscript(flat: String) -> Tool? { tools[flat] }

        public var isEmpty: Bool { order.isEmpty }
    }

    /// A tool's JSON schema without the `"encrypted": true` marks Codex puts on some properties,
    /// which aren't JSON Schema and which Google refuses.
    static func plainSchema(_ schema: JSONValue) -> JSONValue {
        switch schema {
        case let .object(pairs):
            return .object(pairs.compactMap { pair in
                if pair.key == "encrypted", case .bool = pair.value { return nil }
                if pair.key == "properties", case let .object(properties) = pair.value {
                    return (key: pair.key, value: .object(properties.map { (key: $0.key, value: plainSchema($0.value)) }))
                }
                return (key: pair.key, value: plainSchema(pair.value))
            })
        case let .array(items):
            return .array(items.map(plainSchema))
        default:
            return schema
        }
    }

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
                guard let callID = item["call_id"]?.stringValue, let ownName = item["name"]?.stringValue else { continue }
                let name = ToolMap.flatName(ownName, namespace: item["namespace"]?.stringValue)
                let arguments: String
                if item["type"]?.stringValue == "custom_tool_call" {
                    arguments = (["input": .string(item["input"]?.stringValue ?? "")] as JSONValue).compactText
                } else {
                    arguments = item["arguments"]?.stringValue ?? "{}"
                }
                let (id, signature) = GatewayGemini.splitCallID(callID)
                pendingCalls.append(.object(dropNils: [
                    ("id", .string(id)), ("type", "function"),
                    ("function", ["name": .string(name), "arguments": .string(arguments)]),
                    ("extra_content", signature.map { ["google": ["thought_signature": .string($0)]] }),
                ]))
            case "function_call_output", "custom_tool_call_output":
                flushAssistant()
                guard let callID = item["call_id"]?.stringValue else { continue }
                messages.append(["role": "tool", "tool_call_id": .string(GatewayGemini.splitCallID(callID).id),
                                 "content": .string(textOf(item["output"]))])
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
        let map = ToolMap(request)
        let tools: [JSONValue] = map.order.compactMap { name in
            guard let tool = map[name] else { return nil }
            if tool.custom {
                let description = (tool.declaration["description"]?.stringValue ?? "")
                    + "\n\nPut the whole input in the `\(customInputKey)` string."
                return ["type": "function", "function": [
                    "name": .string(name), "description": .string(description),
                    "parameters": ["type": "object", "properties": ["input": ["type": "string"]], "required": ["input"]],
                ]]
            }
            let parameters = tool.declaration["parameters"].flatMap { $0 == .null ? nil : plainSchema($0) }
            return ["type": "function", "function": .object(dropNils: [
                ("name", .string(name)), ("description", tool.declaration["description"]),
                ("parameters", parameters ?? ["type": "object", "properties": [:]]),
            ])]
        }
        if !tools.isEmpty {
            pairs.append(("tools", .array(tools)))
            switch request["tool_choice"] {
            case let .string(mode)? where ["auto", "required", "none"].contains(mode): pairs.append(("tool_choice", .string(mode)))
            case let choice? where choice["name"]?.stringValue != nil:
                let name = ToolMap.flatName(choice["name"]!.stringValue!, namespace: choice["namespace"]?.stringValue)
                pairs.append(("tool_choice", ["type": "function", "function": ["name": .string(name)]]))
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

    /// The output item for a tool call, under the tool's own name and namespace.
    static func callItem(id: String, callID: String, name: String, arguments: String, tools: ToolMap) -> JSONValue {
        let tool = tools[name]
        let namespace = tool?.namespace.map(JSONValue.string)
        if tool?.custom == true {
            let input = (try? JSONParser.parse(arguments))?[customInputKey]?.stringValue ?? arguments
            return .object(dropNils: [("type", "custom_tool_call"), ("id", .string(id)), ("call_id", .string(callID)),
                                      ("name", .string(tool?.name ?? name)), ("namespace", namespace),
                                      ("input", .string(input)), ("status", "completed")])
        }
        return .object(dropNils: [("type", "function_call"), ("id", .string(id)), ("call_id", .string(callID)),
                                  ("name", .string(tool?.name ?? name)), ("namespace", namespace),
                                  ("arguments", .string(arguments)), ("status", "completed")])
    }

    static func messageItem(id: String, text: String, status: String = "completed") -> JSONValue {
        ["type": "message", "id": .string(id), "role": "assistant", "status": .string(status),
         "content": text.isEmpty && status != "completed" ? [] : [["type": "output_text", "text": .string(text), "annotations": []]]]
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
                                tools: ToolMap = ToolMap()) -> JSONValue {
        let message = completion["choices"]?.arrayValue?.first?["message"]
        var output: [JSONValue] = []
        if let text = message?["content"]?.stringValue, !text.isEmpty {
            output.append(messageItem(id: "msg_" + shortID(), text: text))
        }
        for call in message?["tool_calls"]?.arrayValue ?? [] {
            output.append(callItem(id: "fc_" + shortID(),
                                   callID: GatewayGemini.callID(call["id"]?.stringValue ?? "call_" + shortID(),
                                                                signature: GatewayGemini.signature(of: call)),
                                   name: call[path: "function", "name"]?.stringValue ?? "",
                                   arguments: call[path: "function", "arguments"]?.stringValue ?? "{}", tools: tools))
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
        private let tools: ToolMap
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

        public init(model: String, created: Int, tools: ToolMap = ToolMap()) {
            self.model = model
            self.created = created
            self.tools = tools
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
                                                     tools: tools)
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
                                 callID: GatewayGemini.callID(call["id"]?.stringValue ?? "call_" + GatewayResponses.shortID(),
                                                              signature: GatewayGemini.signature(of: call)),
                                 name: call[path: "function", "name"]?.stringValue ?? "", arguments: "")
                    nextIndex += 1
                    calls[key] = entry
                    callOrder.append(key)
                    var item = GatewayResponses.callItem(id: entry.id, callID: entry.callID, name: entry.name, arguments: "",
                                                         tools: tools)
                    item = item.setting("status", to: "in_progress")
                    events.append(event("response.output_item.added", [("output_index", JSONValue(entry.index)), ("item", item)]))
                }
                if let signature = GatewayGemini.signature(of: call), let entry = calls[key] {
                    // A signature after the call's first piece: it goes with the finished call.
                    calls[key]?.callID = GatewayGemini.callID(GatewayGemini.splitCallID(entry.callID).id, signature: signature)
                }
                if let arguments = call[path: "function", "arguments"]?.stringValue, !arguments.isEmpty, let entry = calls[key] {
                    calls[key]?.arguments += arguments
                    outputCharacters += arguments.count
                    if tools[entry.name]?.custom != true {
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
