import Foundation

/// Token counts from an answer.
public struct GatewayUsage: Equatable, Sendable {
    public var input: Int
    public var output: Int
    /// True when SkyDock counted roughly (about four characters a token) because the provider
    /// didn't say.
    public var estimated: Bool

    public init(input: Int, output: Int, estimated: Bool = false) {
        self.input = input
        self.output = output
        self.estimated = estimated
    }

    public var total: Int { input + output }
}

/// Pieces of the OpenAI Chat Completions format the gateway reads and writes.
public enum GatewayOpenAI {
    public static func error(_ message: String, type: String, code: String? = nil) -> JSONValue {
        ["error": .object(dropNils: [("message", .string(message)), ("type", .string(type)), ("code", code.map(JSONValue.string))])]
    }

    public static func errorResponse(_ status: Int, _ message: String, type: String, code: String? = nil,
                                     headers: [(String, String)] = []) -> HTTPResponse {
        var response = HTTPResponse.json(status, error(message, type: type, code: code))
        response.headers.append(contentsOf: headers)
        return response
    }

    /// `usage` of a completion or a final stream chunk.
    public static func usage(_ json: JSONValue?) -> GatewayUsage? {
        guard let usage = json, let input = usage["prompt_tokens"]?.intValue else { return nil }
        let output = usage["completion_tokens"]?.intValue ?? max(0, (usage["total_tokens"]?.intValue ?? input) - input)
        return GatewayUsage(input: input, output: output)
    }

    public static func usageJSON(_ usage: GatewayUsage) -> JSONValue {
        ["prompt_tokens": JSONValue(usage.input), "completion_tokens": JSONValue(usage.output),
         "total_tokens": JSONValue(usage.total)]
    }

    /// A rough token count: about four characters a token.
    public static func estimateTokens(characters: Int) -> Int {
        characters <= 0 ? 0 : max(1, (characters + 3) / 4)
    }

    /// Characters of text in a request's messages (and tool definitions), for a rough count.
    public static func promptCharacters(_ request: JSONValue) -> Int {
        var count = 0
        for message in request["messages"]?.arrayValue ?? [] {
            count += textCharacters(message["content"])
            for call in message["tool_calls"]?.arrayValue ?? [] {
                count += (call[path: "function", "arguments"]?.stringValue ?? "").count
            }
        }
        if let tools = request["tools"] { count += tools.compactText.count }
        return count
    }

    static func textCharacters(_ content: JSONValue?) -> Int {
        switch content {
        case let .string(text)?: return text.count
        case let .array(parts)?: return parts.reduce(0) { $0 + ($1["text"]?.stringValue?.count ?? 0) }
        default: return 0
        }
    }

    /// Characters a completion produced (text and tool-call arguments).
    public static func completionCharacters(_ response: JSONValue) -> Int {
        var count = 0
        for choice in response["choices"]?.arrayValue ?? [] {
            count += textCharacters(choice[path: "message", "content"])
            for call in choice[path: "message", "tool_calls"]?.arrayValue ?? [] {
                count += (call[path: "function", "arguments"]?.stringValue ?? "").count
            }
        }
        return count
    }

    /// Characters in one stream chunk's deltas.
    public static func deltaCharacters(_ chunk: JSONValue) -> Int {
        var count = 0
        for choice in chunk["choices"]?.arrayValue ?? [] {
            count += choice[path: "delta", "content"]?.stringValue?.count ?? 0
            for call in choice[path: "delta", "tool_calls"]?.arrayValue ?? [] {
                count += (call[path: "function", "arguments"]?.stringValue ?? "").count
            }
        }
        return count
    }

    /// The token limit a request asked for, if any.
    public static func maxTokens(_ request: JSONValue) -> Int? {
        request["max_completion_tokens"]?.intValue ?? request["max_tokens"]?.intValue
    }

    /// A provider's error message from its error body, in either format.
    public static func errorMessage(_ body: Data) -> String? {
        guard let json = try? JSONParser.parse(String(decoding: body.prefix(65_536), as: UTF8.self)) else { return nil }
        if let message = json[path: "error", "message"]?.stringValue { return message }
        if let message = json["message"]?.stringValue { return message }
        if let message = json["error"]?.stringValue { return message }
        if let first = json.arrayValue?.first, let message = first[path: "error", "message"]?.stringValue { return message }
        return nil
    }
}
