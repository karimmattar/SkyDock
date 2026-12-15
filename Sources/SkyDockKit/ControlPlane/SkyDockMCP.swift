import Foundation

/// Who is calling SkyDock's MCP tools. Each chat the daemon starts gets its own token, so a
/// call carries the chat it came from and an agent can't claim to be another chat.
public struct MCPCaller: Equatable, Sendable {
    /// The chat whose agent is calling, or nil for outside tools (`skydock mcp`, other apps).
    public var chatID: String?
    public var transport: String

    public init(chatID: String?, transport: String) {
        self.chatID = chatID
        self.transport = transport
    }
}

public struct MCPToolOutput: Equatable, Sendable {
    public var text: String
    public var structured: JSONValue?
    public var isError: Bool

    public init(text: String, structured: JSONValue? = nil, isError: Bool = false) {
        self.text = text
        self.structured = structured
        self.isError = isError
    }

    public static func failure(_ message: String) -> MCPToolOutput { MCPToolOutput(text: message, isError: true) }
}

/// Carries out SkyDock's tools (the daemon).
public protocol SkyDockMCPBackend: AnyObject {
    func callTool(_ name: String, arguments: JSONValue, caller: MCPCaller) async -> MCPToolOutput
}

/// SkyDock's own MCP server: tools that let any agent list and start chats, hand a task to
/// another provider, run an automation or show a card in the notch.
///
/// Speaks both MCP eras: the current revision (`2026-07-28`: no `initialize`, `server/discover`
/// instead, version in each request's `_meta`) and the earlier ones (`initialize`).
public enum SkyDockMCP {
    public static let currentVersion = "2026-07-28"
    public static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public static var supportedVersions: [String] { [currentVersion] + legacyVersions }

    public static let serverName = "skydock"
    public static let instructions = """
    SkyDock runs Claude, GPT (Codex) and Gemini agents on this Mac. Use skydock_dispatch_task to \
    hand a subtask or ask for a second opinion from another provider, skydock_list_chats and \
    skydock_get_chat to read other chats, and skydock_notify_island to show progress in the \
    MacBook notch.
    """

    public struct Tool: Sendable {
        public let name: String
        public let title: String
        public let description: String
        public let inputSchema: JSONValue
        public let readOnly: Bool
        public let destructive: Bool

        public var json: JSONValue {
            [
                "name": .string(name),
                "title": .string(title),
                "description": .string(description),
                "inputSchema": inputSchema,
                "annotations": [
                    "title": .string(title),
                    "readOnlyHint": .bool(readOnly),
                    "destructiveHint": .bool(destructive),
                    "idempotentHint": .bool(readOnly),
                    "openWorldHint": false,
                ],
            ]
        }

        public var requiredArguments: [String] { inputSchema["required"]?.stringArrayValue ?? [] }
    }

    static func schema(_ properties: [(String, JSONValue)], required: [String]) -> JSONValue {
        [
            "type": "object",
            "properties": .object(properties.map { (key: $0.0, value: $0.1) }),
            "required": .array(required.map(JSONValue.string)),
            "additionalProperties": false,
        ]
    }

    static let providerSchema: JSONValue = [
        "type": "string", "enum": ["claude", "gpt", "gemini", "antigravity"],
        "description": "Which provider's agent: claude, gpt (Codex), gemini (Gemini CLI) or antigravity (Antigravity CLI).",
    ]

    public static let tools: [Tool] = [
        Tool(name: "skydock_list_chats", title: "List SkyDock chats",
             description: "Lists chats across Claude, GPT and Gemini, newest first, with their status and folder.",
             inputSchema: schema([
                ("query", ["type": "string", "description": "Only chats whose title or folder contains this."]),
                ("provider", providerSchema),
                ("limit", ["type": "integer", "minimum": 1, "maximum": 100, "description": "At most this many (default 20)."]),
             ], required: []),
             readOnly: true, destructive: false),
        Tool(name: "skydock_get_chat", title: "Read a SkyDock chat",
             description: "Returns a chat's status and its recent messages and tool calls.",
             inputSchema: schema([
                ("chat_id", ["type": "string"]),
                ("max_events", ["type": "integer", "minimum": 1, "maximum": 200, "description": "Most recent events to include (default 40)."]),
             ], required: ["chat_id"]),
             readOnly: true, destructive: false),
        Tool(name: "skydock_create_chat", title: "Start a SkyDock chat",
             description: "Starts a new chat with a provider in a folder, optionally sending a first prompt. Returns at once; use skydock_get_chat to follow it.",
             inputSchema: schema([
                ("provider", providerSchema),
                ("workspace_path", ["type": "string", "description": "Absolute path of the folder to work in."]),
                ("prompt", ["type": "string"]),
                ("title", ["type": "string"]),
                ("permission_mode", ["type": "string", "description": "A mode id. Never allows more than your own chat."]),
                ("model", ["type": "string", "description": "A model id as the agent names it, e.g. sonnet. Leave out for the default."]),
             ], required: ["provider", "workspace_path"]),
             readOnly: false, destructive: false),
        Tool(name: "skydock_delete_chat", title: "Delete a SkyDock chat",
             description: "Deletes a chat that was started through these tools. Chats people started can't be deleted here.",
             inputSchema: schema([("chat_id", ["type": "string"])], required: ["chat_id"]),
             readOnly: false, destructive: true),
        Tool(name: "skydock_dispatch_task", title: "Hand a task to another agent",
             description: "Sends a task to Claude, GPT or Gemini in a new chat, for a subtask or a second opinion. With wait_seconds, waits for the answer and returns it.",
             inputSchema: schema([
                ("provider", providerSchema),
                ("prompt", ["type": "string"]),
                ("workspace_path", ["type": "string", "description": "Absolute folder path; defaults to your own chat's folder."]),
                ("permission_mode", ["type": "string", "description": "A mode id. Never allows more than your own chat."]),
                ("model", ["type": "string", "description": "A model id as the agent names it, e.g. sonnet. Leave out for the default."]),
                ("wait_seconds", ["type": "integer", "minimum": 0, "maximum": 600, "description": "Wait this long for the answer (0 returns at once)."]),
             ], required: ["provider", "prompt"]),
             readOnly: false, destructive: false),
        Tool(name: "skydock_run_automation", title: "Run a SkyDock automation",
             description: "Starts one of SkyDock's automations now, by id or name, optionally with input for its {{input}} placeholder.",
             inputSchema: schema([
                ("automation", ["type": "string", "description": "The automation's id or exact name."]),
                ("input", ["type": "string"]),
             ], required: ["automation"]),
             readOnly: false, destructive: false),
        Tool(name: "skydock_notify_island", title: "Show a card in the notch",
             description: "Shows a short notification in the MacBook notch, for progress or a heads-up.",
             inputSchema: schema([
                ("title", ["type": "string", "maxLength": 80]),
                ("body", ["type": "string", "maxLength": 200]),
                ("style", ["type": "string", "enum": ["info", "success", "warning", "error"]]),
             ], required: ["title"]),
             readOnly: false, destructive: false),
    ]

    public static func tool(named name: String) -> Tool? { tools.first { $0.name == name } }

    /// The protocol version a request declares (current era: in `_meta`).
    public static func declaredVersion(_ message: JSONValue) -> String? {
        message[path: "params", "_meta", "io.modelcontextprotocol/protocolVersion"]?.stringValue
    }

    static func serverInfo(version: String) -> JSONValue {
        ["name": .string(serverName), "title": "SkyDock", "version": .string(version)]
    }

    /// Answers one MCP message. Returns nil for notifications and replies (no answer is sent).
    public static func handle(_ message: JSONValue, caller: MCPCaller, backend: SkyDockMCPBackend,
                              appVersion: String) async -> JSONValue? {
        guard let parsed = JSONRPCMessage.parse(message) else {
            return JSONRPCMessage.errorResponse(id: nil, error: JSONRPCError(code: JSONRPCError.invalidRequestCode,
                                                                             message: "Not a JSON-RPC message")).json
        }
        guard case let .request(id, method, params) = parsed else { return nil }
        let result = await answer(method: method, params: params ?? [:], caller: caller, backend: backend,
                                  appVersion: appVersion)
        switch result {
        case let .success(value): return JSONRPCMessage.response(id: id, result: value).json
        case let .failure(error): return JSONRPCMessage.errorResponse(id: id, error: error).json
        }
    }

    static func answer(method: String, params: JSONValue, caller: MCPCaller, backend: SkyDockMCPBackend,
                       appVersion: String) async -> Result<JSONValue, JSONRPCError> {
        switch method {
        case "initialize":
            let requested = params["protocolVersion"]?.stringValue ?? legacyVersions[0]
            let version = legacyVersions.contains(requested) ? requested : legacyVersions[0]
            return .success([
                "protocolVersion": .string(version),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": serverInfo(version: appVersion),
                "instructions": .string(instructions),
            ])
        case "server/discover":
            return .success([
                "resultType": "complete",
                "supportedVersions": .array(supportedVersions.map(JSONValue.string)),
                "capabilities": ["tools": [:]],
                "instructions": .string(instructions),
                "_meta": ["serverInfo": serverInfo(version: appVersion)],
                "ttlMs": 3_600_000,
                "cacheScope": "private",
            ])
        case "ping":
            return .success([:])
        case "tools/list":
            return .success([
                "resultType": "complete",
                "tools": .array(tools.map(\.json)),
                "ttlMs": 3_600_000,
                "cacheScope": "private",
            ])
        case "tools/call":
            guard let name = params["name"]?.stringValue, let tool = tool(named: name) else {
                return .failure(.invalidParams("Unknown tool: \(params["name"]?.stringValue ?? "")"))
            }
            let arguments = params["arguments"] ?? [:]
            guard arguments.objectValue != nil else { return .failure(.invalidParams("arguments must be an object")) }
            for key in tool.requiredArguments {
                let value = arguments[key]
                let missing: Bool
                if let s = value?.stringValue { missing = s.trimmingCharacters(in: .whitespaces).isEmpty }
                else { missing = value == nil || value?.isNull == true }
                if missing {
                    return .success(toolResult(.failure("Missing required argument: \(key)")))
                }
            }
            let output = await backend.callTool(name, arguments: arguments, caller: caller)
            return .success(toolResult(output))
        default:
            return .failure(.methodNotFound(method))
        }
    }

    static func toolResult(_ output: MCPToolOutput) -> JSONValue {
        var result: JSONValue = [
            "resultType": "complete",
            "content": [["type": "text", "text": .string(output.text)]],
            "isError": .bool(output.isError),
        ]
        if let structured = output.structured { result = result.setting("structuredContent", to: structured) }
        return result
    }
}

// MARK: - Streamable HTTP endpoint

/// SkyDock's MCP server over Streamable HTTP: `POST /mcp` on 127.0.0.1, with a bearer token.
public enum MCPHTTPEndpoint {
    /// Answers one HTTP request. `authenticate` maps a bearer token to its caller, or nil.
    public static func handle(_ request: HTTPRequest, port: UInt16, authenticate: (String) -> MCPCaller?,
                              backend: SkyDockMCPBackend, appVersion: String) async -> HTTPResponse {
        guard request.method == "POST" else {
            return HTTPResponse(status: 405, headers: [("Allow", "POST")], body: Data())
        }
        if let origin = request.header("origin"), !isLocalOrigin(origin, port: port) {
            return .json(403, jsonRPCError(-32600, "Origin not allowed"))
        }
        guard let token = bearerToken(request.header("authorization")), let caller = authenticate(token) else {
            return HTTPResponse(status: 401, headers: [("WWW-Authenticate", "Bearer"), ("Content-Type", "application/json")],
                                body: Data(jsonRPCError(-32600, "A valid SkyDock token is required").compactText.utf8))
        }
        if let type = request.header("content-type"), !type.lowercased().hasPrefix("application/json") {
            return .json(415, jsonRPCError(-32600, "Send application/json"))
        }
        guard let json = try? JSONParser.parse(String(decoding: request.body, as: UTF8.self)) else {
            return .json(400, jsonRPCError(JSONRPCError.parseErrorCode, "Invalid JSON"))
        }
        guard let message = JSONRPCMessage.parse(json) else {
            return .json(400, jsonRPCError(JSONRPCError.invalidRequestCode, "Not a JSON-RPC message (batches aren't supported)"))
        }
        guard case let .request(_, method, _) = message else {
            return HTTPResponse(status: 202, headers: [], body: Data())   // notifications and replies
        }
        if method != "initialize" {
            let declared = SkyDockMCP.declaredVersion(json)
            let headerVersion = request.header("mcp-protocol-version")
            if let requested = headerVersion ?? declared, !SkyDockMCP.supportedVersions.contains(requested) {
                return .json(400, jsonRPCError(-32022, "Unsupported protocol version",
                                               data: ["supported": .array(SkyDockMCP.supportedVersions.map(JSONValue.string)),
                                                      "requested": .string(requested)]))
            }
            if declared == SkyDockMCP.currentVersion {
                // The current revision routes on headers; they must agree with the body.
                if headerVersion != declared || request.header("mcp-method") != method {
                    return .json(400, jsonRPCError(-32020, "MCP-Protocol-Version and Mcp-Method headers must match the request"))
                }
                if method == "tools/call", request.header("mcp-name") != json[path: "params", "name"]?.stringValue {
                    return .json(400, jsonRPCError(-32020, "Mcp-Name header must match the tool"))
                }
            }
        }
        guard let reply = await SkyDockMCP.handle(json, caller: caller, backend: backend, appVersion: appVersion) else {
            return HTTPResponse(status: 202, headers: [], body: Data())
        }
        if reply["error"]?["code"]?.intValue == JSONRPCError.methodNotFoundCode {
            return .json(404, reply)
        }
        return .json(200, reply)
    }

    static func jsonRPCError(_ code: Int, _ message: String, data: JSONValue? = nil) -> JSONValue {
        JSONRPCMessage.errorResponse(id: nil, error: JSONRPCError(code: code, message: message, data: data)).json
    }

    public static func bearerToken(_ header: String?) -> String? {
        guard let header else { return nil }
        let parts = header.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = parts[1].trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    /// Browsers send `Origin`; only pages served from this machine's loopback may call (local
    /// tools such as MCP inspectors), which stops DNS-rebinding pages. Calls still need the token.
    public static func isLocalOrigin(_ origin: String, port: UInt16) -> Bool {
        guard let url = URL(string: origin), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased() else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    /// Compares secrets in constant time, so the answer's timing doesn't leak how much matched.
    public static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<max(x.count, y.count) {
            diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0)
        }
        return diff == 0
    }
}
