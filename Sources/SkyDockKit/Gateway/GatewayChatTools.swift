import Foundation

/// Tools for chats with a model through the gateway: the MCP servers of the chat's profile,
/// offered to the model as functions, each call approved by the person before it runs.
public enum GatewayChatTools {
    /// Most tools offered at once (OpenAI's limit).
    public static let maxTools = 128
    /// Most rounds of tool calls in one turn, so a model can't loop forever.
    public static let maxRounds = 25
    /// Most characters of a tool's answer sent to the model.
    public static let maxResultCharacters = 40_000

    /// One tool as the model sees it.
    public struct Tool: Equatable, Sendable {
        /// What the model calls it: `server__tool`, letters, digits, `_` and `-`, at most 64.
        public var name: String
        public var server: String
        public var info: MCPToolInfo

        public init(name: String, server: String, info: MCPToolInfo) {
            self.name = name
            self.server = server
            self.info = info
        }

        /// "github.create_issue": how SkyDock shows it.
        public var title: String { "\(server).\(info.name)" }

        public var definition: JSONValue {
            var parameters = info.inputSchema.objectValue != nil ? info.inputSchema : ["type": "object"]
            parameters = parameters.removing("$schema")
            if parameters["type"] == nil { parameters = parameters.setting("type", to: "object") }
            var function: JSONValue = ["name": .string(name), "parameters": parameters]
            let about = [info.title, info.description].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
            if !about.isEmpty { function = function.setting("description", to: .string(String(about.prefix(1024)))) }
            return ["type": "function", "function": function]
        }
    }

    /// Names the tools of each server for the model, keeping them apart when two servers have a
    /// tool of the same name. Returns the tools and how many were left out (over `maxTools`).
    public static func tools(from servers: [(name: String, tools: [MCPToolInfo])]) -> (tools: [Tool], leftOut: Int) {
        var result: [Tool] = []
        var taken = Set<String>()
        var leftOut = 0
        for server in servers {
            for info in server.tools {
                guard result.count < maxTools else {
                    leftOut += 1
                    continue
                }
                let name = uniqueName(server: server.name, tool: info.name, taken: taken)
                taken.insert(name)
                result.append(Tool(name: name, server: server.name, info: info))
            }
        }
        return (result, leftOut)
    }

    static func clean(_ text: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let mapped = String(text.map { allowed.contains($0) ? $0 : "_" })
        return mapped.isEmpty ? "tool" : mapped
    }

    static func uniqueName(server: String, tool: String, taken: Set<String>) -> String {
        let base = String((clean(server) + "__" + clean(tool)).prefix(64))
        if !taken.contains(base) { return base }
        var number = 2
        while true {
            let suffix = "_\(number)"
            let candidate = String(base.prefix(64 - suffix.count)) + suffix
            if !taken.contains(candidate) { return candidate }
            number += 1
        }
    }

    /// A call the model asked for, put together from the pieces it streamed.
    public struct Call: Equatable, Sendable {
        public var id: String
        public var name: String
        public var arguments: String

        public init(id: String, name: String, arguments: String) {
            self.id = id
            self.name = name
            self.arguments = arguments
        }

        /// The arguments as an object; nil when they aren't JSON.
        public var input: JSONValue? {
            let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return [:] }
            guard let json = try? JSONParser.parse(trimmed), json.objectValue != nil else { return nil }
            return json
        }
    }

    /// Collects the pieces of tool calls in a streamed answer.
    public struct CallCollector: Sendable {
        private var byIndex: [Int: Call] = [:]
        private var order: [Int] = []

        public init() {}

        public mutating func add(index: Int, id: String?, name: String?, arguments: String) {
            if byIndex[index] == nil {
                byIndex[index] = Call(id: "", name: "", arguments: "")
                order.append(index)
            }
            if let id, !id.isEmpty { byIndex[index]?.id = id }
            // The name comes with the first piece; some providers repeat it later.
            if let name, !name.isEmpty, byIndex[index]?.name.isEmpty == true { byIndex[index]?.name = name }
            byIndex[index]?.arguments += arguments
        }

        /// The calls in the order they began; calls without an id get one.
        public var calls: [Call] {
            order.enumerated().compactMap { position, index in
                guard var call = byIndex[index], !call.name.isEmpty else { return nil }
                if call.id.isEmpty { call.id = "call_\(position + 1)" }
                return call
            }
        }

        public var isEmpty: Bool { calls.isEmpty }
    }

    /// The assistant's message that asked for the calls, for the next request.
    public static func assistantMessage(text: String, calls: [Call]) -> JSONValue {
        .object(dropNils: [
            ("role", "assistant"),
            ("content", text.isEmpty ? .null : .string(text)),
            ("tool_calls", .array(calls.map { call in
                ["id": .string(call.id), "type": "function",
                 "function": ["name": .string(call.name), "arguments": .string(call.arguments.isEmpty ? "{}" : call.arguments)]]
            })),
        ])
    }

    /// A tool's answer, for the next request (cut to `maxResultCharacters`).
    public static func resultMessage(callID: String, text: String) -> JSONValue {
        var content = text
        if content.count > maxResultCharacters {
            content = String(content.prefix(maxResultCharacters)) + "\n…(cut: the tool's answer was longer than SkyDock sends)"
        }
        return ["role": "tool", "tool_call_id": .string(callID), "content": .string(content.isEmpty ? "(no output)" : content)]
    }

    /// What the model is told when the person declines a call.
    public static let declined = "The person declined this tool call. Don't try it again unless they ask; carry on without it."
}
