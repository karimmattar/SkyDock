import Foundation

/// Serves clients that speak Google's Gemini API (`POST /v1beta/models/<model>:generateContent`,
/// `:streamGenerateContent?alt=sse` and `:countTokens`), such as Gemini CLI and Antigravity CLI
/// pointed at SkyDock with `GOOGLE_GEMINI_BASE_URL`. Every provider gets the request as Chat
/// Completions (and Claude, from there, in its own format); the answer comes back as Gemini
/// `GenerateContentResponse`s.
///
/// A base URL of `<origin>/model/<model>` (the model percent-encoded) sends every model the client
/// asks for to that one: these CLIs call several models of their own (a main one, and small ones
/// for routing and summaries) that SkyDock's providers may not list.
public enum GatewayGemini {
    public struct TranslationError: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    public enum Operation: String, CaseIterable, Sendable {
        case generate = "generateContent"
        case stream = "streamGenerateContent"
        case countTokens
    }

    /// A Gemini API call, read from its path.
    public struct Call: Equatable, Sendable {
        /// The model to route: the one the base URL names, else the one in the path.
        public var model: String
        public var operation: Operation
    }

    /// The base URL that makes a Gemini client use SkyDock at `origin` (`http://127.0.0.1:<port>`),
    /// sending every request to `model` when given.
    public static func baseURL(origin: String, model: String?) -> String {
        GatewayRouter.baseURL(origin: origin, model: model)
    }

    /// Reads `[/model/<model>]/v1beta/models/<model>:<operation>` (also `v1` and `v1alpha`).
    public static func parse(path: String) -> Call? {
        var rest = path
        var pinned: String?
        if let found = GatewayRouter.pinnedModel(in: path) {
            pinned = found.model
            rest = found.rest
        }
        for version in ["/v1beta/models/", "/v1/models/", "/v1alpha/models/"] where rest.hasPrefix(version) {
            let tail = rest.dropFirst(version.count)
            for operation in Operation.allCases where tail.hasSuffix(":" + operation.rawValue) {
                let named = String(tail.dropLast(operation.rawValue.count + 1))
                let model = pinned ?? named.removingPercentEncoding ?? named
                guard !model.isEmpty else { return nil }
                return Call(model: model, operation: operation)
            }
        }
        return nil
    }

    // MARK: Errors

    static func status(for code: Int) -> String {
        switch code {
        case 400, 413, 415: return "INVALID_ARGUMENT"
        case 401: return "UNAUTHENTICATED"
        case 402, 403: return "PERMISSION_DENIED"
        case 404: return "NOT_FOUND"
        case 405: return "UNIMPLEMENTED"
        case 429: return "RESOURCE_EXHAUSTED"
        case 503: return "UNAVAILABLE"
        case 504: return "DEADLINE_EXCEEDED"
        default: return "INTERNAL"
        }
    }

    public static func error(_ code: Int, _ message: String) -> JSONValue {
        ["error": ["code": JSONValue(code), "message": .string(message), "status": .string(status(for: code))]]
    }

    public static func errorResponse(_ code: Int, _ message: String, headers: [(String, String)] = []) -> HTTPResponse {
        var response = HTTPResponse.json(code, error(code, message))
        response.headers.append(contentsOf: headers)
        return response
    }

    // MARK: Requests

    /// Text of a `systemInstruction`: a string, or content with text parts.
    static func systemText(_ value: JSONValue?) -> String? {
        switch value {
        case let .string(text)?: return text
        case let content?:
            let text = (content["parts"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n\n")
            return text.isEmpty ? nil : text
        default: return nil
        }
    }

    /// A Gemini schema (`OBJECT`, `STRING`…) as JSON Schema (`object`, `string`…).
    static func jsonSchema(_ schema: JSONValue) -> JSONValue {
        switch schema {
        case let .object(pairs):
            return .object(pairs.map { pair in
                if pair.key == "type", let type = pair.value.stringValue { return (key: pair.key, value: .string(type.lowercased())) }
                return (key: pair.key, value: jsonSchema(pair.value))
            })
        case let .array(items):
            return .array(items.map(jsonSchema))
        default:
            return schema
        }
    }

    /// The text a function's result becomes: its `output` or `content` when it's text, else its JSON.
    static func resultText(_ response: JSONValue?) -> String {
        guard let response else { return "{}" }
        if let text = response["output"]?.stringValue ?? response["content"]?.stringValue { return text }
        return response.compactText
    }

    /// A Gemini request as a Chat Completions request (the model is set later, per provider).
    /// Thoughts and Google's own tools (search, code execution) are left out. A thought signature
    /// on a call goes along in `extra_content`, as Google's OpenAI-compatible API wants it back.
    public static func chatRequest(from request: JSONValue, stream: Bool) throws -> JSONValue {
        var messages: [JSONValue] = []
        if let system = systemText(request["systemInstruction"] ?? request["system_instruction"]), !system.isEmpty {
            messages.append(["role": "system", "content": .string(system)])
        }
        // Calls without ids are answered in order, by name.
        var waiting: [String: [String]] = [:]
        var counter = 0
        func toolMessage(_ response: JSONValue) -> JSONValue {
            let name = response["name"]?.stringValue ?? ""
            var id = response["id"]?.stringValue
            if let given = id, let index = waiting[name]?.firstIndex(of: given) {
                waiting[name]?.remove(at: index)
            } else if id == nil, let first = waiting[name]?.first {
                id = first
                waiting[name]?.removeFirst()
            }
            return ["role": "tool", "tool_call_id": .string(id ?? "call_\(name)"), "content": .string(resultText(response["response"]))]
        }

        for content in request["contents"]?.arrayValue ?? [] {
            let parts = content["parts"]?.arrayValue ?? []
            if content["role"]?.stringValue == "model" {
                var text = ""
                var calls: [JSONValue] = []
                // Antigravity sends a tool's result in a model turn, not the person's.
                var results: [JSONValue] = []
                for part in parts where part["thought"]?.boolValue != true {
                    if let response = part["functionResponse"] ?? part["function_response"] {
                        results.append(response)
                        continue
                    }
                    if let piece = part["text"]?.stringValue { text += piece }
                    guard let call = part["functionCall"] ?? part["function_call"] else { continue }
                    counter += 1
                    let name = call["name"]?.stringValue ?? ""
                    let id = call["id"]?.stringValue ?? "call_\(counter)"
                    waiting[name, default: []].append(id)
                    var item: JSONValue = ["id": .string(id), "type": "function",
                                           "function": ["name": .string(name), "arguments": .string((call["args"] ?? [:]).compactText)]]
                    if let signature = (part["thoughtSignature"] ?? part["thought_signature"])?.stringValue {
                        item = item.setting("extra_content", to: ["google": ["thought_signature": .string(signature)]])
                    }
                    calls.append(item)
                }
                if !text.isEmpty || !calls.isEmpty {
                    messages.append(.object(dropNils: [
                        ("role", "assistant"),
                        ("content", text.isEmpty ? .null : .string(text)),
                        ("tool_calls", calls.isEmpty ? nil : .array(calls)),
                    ]))
                }
                messages += results.map(toolMessage)
                continue
            }
            // The person's turn (or a `function` turn): results become tool messages, the rest one message.
            var out: [JSONValue] = []
            for part in parts where part["thought"]?.boolValue != true {
                if let response = part["functionResponse"] ?? part["function_response"] {
                    messages.append(toolMessage(response))
                    continue
                }
                if let text = part["text"]?.stringValue, !text.isEmpty {
                    out.append(["type": "text", "text": .string(text)])
                }
                if let inline = part["inlineData"] ?? part["inline_data"],
                   let mime = (inline["mimeType"] ?? inline["mime_type"])?.stringValue, let data = inline["data"]?.stringValue {
                    if mime.hasPrefix("image/") {
                        out.append(["type": "image_url", "image_url": ["url": .string("data:\(mime);base64,\(data)")]])
                    } else if mime.hasPrefix("text/") || mime == "application/json",
                              let decoded = Data(base64Encoded: data).flatMap({ String(data: $0, encoding: .utf8) }) {
                        out.append(["type": "text", "text": .string(decoded)])
                    } else {
                        out.append(["type": "text", "text": .string("[A \(mime) file that SkyDock's models can't read]")])
                    }
                }
                if let file = part["fileData"] ?? part["file_data"], let uri = (file["fileUri"] ?? file["file_uri"])?.stringValue {
                    out.append(["type": "text", "text": .string("[File: \(uri)]")])
                }
            }
            guard !out.isEmpty else { continue }
            if out.allSatisfy({ $0["type"]?.stringValue == "text" }) {
                messages.append(["role": "user", "content": .string(out.compactMap { $0["text"]?.stringValue }.joined(separator: "\n\n"))])
            } else {
                messages.append(["role": "user", "content": .array(out)])
            }
        }
        guard messages.contains(where: { $0["role"]?.stringValue != "system" }) else {
            throw TranslationError(description: "contents is required")
        }

        var pairs: [(String, JSONValue?)] = [("messages", .array(messages))]
        let config = request["generationConfig"] ?? request["generation_config"] ?? [:]
        if let maxTokens = (config["maxOutputTokens"] ?? config["max_output_tokens"])?.intValue {
            pairs.append(("max_tokens", JSONValue(maxTokens)))
        }
        if let temperature = config["temperature"] { pairs.append(("temperature", temperature)) }
        if let topP = config["topP"] ?? config["top_p"] { pairs.append(("top_p", topP)) }
        if let stop = (config["stopSequences"] ?? config["stop_sequences"])?.arrayValue, !stop.isEmpty {
            pairs.append(("stop", .array(stop)))
        }
        if (config["responseMimeType"] ?? config["response_mime_type"])?.stringValue == "application/json" {
            if let schema = config["responseJsonSchema"] ?? config["response_json_schema"]
                ?? (config["responseSchema"] ?? config["response_schema"]).map(jsonSchema) {
                pairs.append(("response_format", ["type": "json_schema", "json_schema": ["name": "response", "schema": schema]]))
            } else {
                pairs.append(("response_format", ["type": "json_object"]))
            }
        }
        if stream { pairs.append(("stream", true)) }

        var tools: [JSONValue] = []
        for tool in request["tools"]?.arrayValue ?? [] {
            for declaration in (tool["functionDeclarations"] ?? tool["function_declarations"])?.arrayValue ?? [] {
                guard let name = declaration["name"]?.stringValue else { continue }
                let parameters = declaration["parametersJsonSchema"] ?? declaration["parameters_json_schema"]
                    ?? declaration["parameters"].map(jsonSchema) ?? ["type": "object", "properties": [:]]
                tools.append(["type": "function", "function": .object(dropNils: [
                    ("name", .string(name)), ("description", declaration["description"]), ("parameters", parameters),
                ])])
            }
        }
        if !tools.isEmpty {
            pairs.append(("tools", .array(tools)))
            let calling = request[path: "toolConfig", "functionCallingConfig"] ?? request[path: "tool_config", "function_calling_config"]
            switch calling?["mode"]?.stringValue?.uppercased() {
            case "ANY"?:
                if let only = calling?["allowedFunctionNames"]?.arrayValue, only.count == 1, let name = only[0].stringValue {
                    pairs.append(("tool_choice", ["type": "function", "function": ["name": .string(name)]]))
                } else {
                    pairs.append(("tool_choice", "required"))
                }
            case "NONE"?: pairs.append(("tool_choice", "none"))
            case "AUTO"?: pairs.append(("tool_choice", "auto"))
            default: break
            }
        }
        return .object(dropNils: pairs)
    }

    /// Characters of text in a Gemini request (or a `countTokens` body), for a rough count.
    public static func promptCharacters(_ request: JSONValue) -> Int {
        let inner = request["generateContentRequest"] ?? request
        guard let chat = try? chatRequest(from: inner, stream: false) else { return 0 }
        return GatewayOpenAI.promptCharacters(chat)
    }

    /// Takes thought signatures out of a Chat Completions request, for providers other than Google.
    public static func withoutSignatures(_ request: JSONValue) -> JSONValue {
        guard let messages = request["messages"]?.arrayValue,
              messages.contains(where: { $0["tool_calls"]?.arrayValue?.contains { $0["extra_content"] != nil } == true }) else {
            return request
        }
        return request.setting("messages", to: .array(messages.map { message in
            guard let calls = message["tool_calls"]?.arrayValue else { return message }
            return message.setting("tool_calls", to: .array(calls.map { $0.removing("extra_content") }))
        }))
    }

    /// What Google takes in place of a signature it gave and the client lost. Its documentation
    /// calls it a last resort that may make answers worse, so the real signature goes along
    /// whenever SkyDock has it.
    static let skippedSignature = "skip_thought_signature_validator"

    /// Gives Google a signature on the first call of every step that lacks one. Gemini 3 models
    /// refuse a conversation whose tool calls lost theirs ("Function call is missing a
    /// thought_signature"), which is what happens to any client that keeps only the call.
    public static func withSignatures(_ request: JSONValue) -> JSONValue {
        guard let messages = request["messages"]?.arrayValue,
              messages.contains(where: { $0["tool_calls"]?.arrayValue?.first.map { signature(of: $0) == nil } == true }) else {
            return request
        }
        return request.setting("messages", to: .array(messages.map { message in
            guard var calls = message["tool_calls"]?.arrayValue, let first = calls.first, signature(of: first) == nil else { return message }
            calls[0] = first.setting("extra_content", to: ["google": ["thought_signature": .string(skippedSignature)]])
            return message.setting("tool_calls", to: .array(calls))
        }))
    }

    /// Marks a call id that carries a thought signature, for clients that keep only the id
    /// (Codex): the signature comes back with the call, and reaches Google again.
    static let signatureMark = "__ts_"

    /// A call id with its signature in it (base64url, which any id takes).
    public static func callID(_ id: String, signature: String?) -> String {
        guard let signature, !signature.isEmpty, !id.contains(signatureMark) else { return id }
        let safe = signature.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return id + signatureMark + safe
    }

    /// A call id as sent to the provider, and the signature it carried.
    public static func splitCallID(_ id: String) -> (id: String, signature: String?) {
        guard let range = id.range(of: signatureMark) else { return (id, nil) }
        var signature = String(id[range.upperBound...]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while signature.count % 4 != 0 { signature += "=" }
        return (String(id[..<range.lowerBound]), signature)
    }

    // MARK: Answers

    public static func usageJSON(_ usage: GatewayUsage) -> JSONValue {
        ["promptTokenCount": JSONValue(usage.input), "candidatesTokenCount": JSONValue(usage.output),
         "totalTokenCount": JSONValue(usage.total)]
    }

    static func finishReason(_ reason: String?) -> String {
        switch reason {
        case "length"?: return "MAX_TOKENS"
        case "content_filter"?: return "SAFETY"
        default: return "STOP"
        }
    }

    static func signature(of call: JSONValue) -> String? {
        call[path: "extra_content", "google", "thought_signature"]?.stringValue
    }

    static func callPart(id: String, name: String, arguments: String, signature: String?) -> JSONValue {
        let args = (try? JSONParser.parse(arguments)).flatMap { $0.objectValue != nil ? $0 : nil } ?? [:]
        return .object(dropNils: [
            ("functionCall", ["name": .string(name), "args": args, "id": .string(id)]),
            ("thoughtSignature", signature.map(JSONValue.string)),
        ])
    }

    static func answer(id: String, model: String, parts: [JSONValue], finishReason: String?, usage: GatewayUsage?) -> JSONValue {
        let candidate = JSONValue.object(dropNils: [
            ("content", parts.isEmpty ? nil : ["role": "model", "parts": .array(parts)]),
            ("finishReason", finishReason.map(JSONValue.string)),
            ("index", 0),
        ])
        return .object(dropNils: [
            ("candidates", [candidate]),
            ("usageMetadata", usage.map(usageJSON)),
            ("modelVersion", .string(model)),
            ("responseId", .string(id)),
        ])
    }

    static func newID() -> String { "resp_" + GatewayResponses.shortID() }

    /// A chat completion as a Gemini answer.
    public static func response(fromCompletion completion: JSONValue, model: String, usage: GatewayUsage) -> JSONValue {
        let choice = completion["choices"]?.arrayValue?.first
        let message = choice?["message"]
        var parts: [JSONValue] = []
        if let text = message?["content"]?.stringValue, !text.isEmpty { parts.append(["text": .string(text)]) }
        for call in message?["tool_calls"]?.arrayValue ?? [] {
            parts.append(callPart(id: call["id"]?.stringValue ?? "call_" + GatewayResponses.shortID(),
                                  name: call[path: "function", "name"]?.stringValue ?? "",
                                  arguments: call[path: "function", "arguments"]?.stringValue ?? "{}",
                                  signature: signature(of: call)))
        }
        if parts.isEmpty { parts.append(["text": ""]) }
        return answer(id: newID(), model: model, parts: parts,
                      finishReason: finishReason(choice?["finish_reason"]?.stringValue), usage: usage)
    }

    // MARK: Streaming

    /// Turns OpenAI `chat.completion.chunk`s into Gemini stream answers (`data:` events). Text
    /// goes as it comes; a tool call goes whole once its arguments are in, as Gemini sends them.
    public struct ChunkTranslator {
        private let id = GatewayGemini.newID()
        private let model: String
        private var calls: [Int: (id: String, name: String, arguments: String, signature: String?)] = [:]
        private var order: [Int] = []
        private var stop: String?

        public init(model: String) {
            self.model = model
        }

        private func event(_ parts: [JSONValue], finishReason: String? = nil, usage: GatewayUsage? = nil) -> SSEEvent {
            SSEEvent.data(GatewayGemini.answer(id: id, model: model, parts: parts, finishReason: finishReason, usage: usage))
        }

        public mutating func translate(_ chunk: JSONValue) -> [SSEEvent] {
            guard let choice = chunk["choices"]?.arrayValue?.first else { return [] }
            var events: [SSEEvent] = []
            if let text = choice[path: "delta", "content"]?.stringValue, !text.isEmpty {
                events.append(event([["text": .string(text)]]))
            }
            for call in choice[path: "delta", "tool_calls"]?.arrayValue ?? [] {
                let key = call["index"]?.intValue ?? 0
                if calls[key] == nil {
                    calls[key] = (call["id"]?.stringValue ?? "call_" + GatewayResponses.shortID(),
                                  call[path: "function", "name"]?.stringValue ?? "", "", nil)
                    order.append(key)
                }
                if let name = call[path: "function", "name"]?.stringValue, !name.isEmpty, calls[key]?.name.isEmpty == true {
                    calls[key]?.name = name
                }
                if let arguments = call[path: "function", "arguments"]?.stringValue { calls[key]?.arguments += arguments }
                if let signature = GatewayGemini.signature(of: call) { calls[key]?.signature = signature }
            }
            if let reason = choice["finish_reason"]?.stringValue { stop = reason }
            return events
        }

        /// Whether tool calls are waiting for `finish`: an answer that is only tool calls sends
        /// nothing before then, and is still an answer.
        public var holdsCalls: Bool { !order.isEmpty }

        /// The last answer: the tool calls, why it stopped, and the counts.
        public mutating func finish(usage: GatewayUsage) -> [SSEEvent] {
            let parts = order.compactMap { key in
                calls[key].map { GatewayGemini.callPart(id: $0.id, name: $0.name, arguments: $0.arguments.isEmpty ? "{}" : $0.arguments,
                                                        signature: $0.signature) }
            }
            calls = [:]
            order = []
            return [event(parts, finishReason: GatewayGemini.finishReason(stop), usage: usage)]
        }

        /// An error event, for a stream that broke off.
        public func failed(_ message: String) -> [SSEEvent] {
            [SSEEvent.data(GatewayGemini.error(500, message))]
        }
    }
}
