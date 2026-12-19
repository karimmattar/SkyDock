import Foundation
import Testing
@testable import SkyDockKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A web MCP server, answering each POST with what `handle` says.
private final class FakeMCPServer: GatewayTransport, @unchecked Sendable {
    struct Answer {
        var status = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body = ""
    }

    private let lock = NSLock()
    private var seen: [GatewayUpstreamRequest] = []
    let handle: @Sendable (GatewayUpstreamRequest, JSONValue?) -> Answer

    init(handle: @escaping @Sendable (GatewayUpstreamRequest, JSONValue?) -> Answer) { self.handle = handle }

    var requests: [GatewayUpstreamRequest] { lock.lock(); defer { lock.unlock() }; return seen }

    private func record(_ request: GatewayUpstreamRequest) {
        lock.lock()
        seen.append(request)
        lock.unlock()
    }

    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        record(request)
        let json = try? JSONParser.parse(String(decoding: request.body, as: UTF8.self))
        let answer = handle(request, json)
        return GatewayUpstreamResponse(status: answer.status, headers: answer.headers, body: AsyncThrowingStream { continuation in
            continuation.yield(Data(answer.body.utf8))
            continuation.finish()
        })
    }

    static func result(_ id: JSONValue?, _ result: JSONValue) -> String {
        (["jsonrpc": "2.0", "id": id ?? .null, "result": result] as JSONValue).compactText
    }

    static func error(_ id: JSONValue?, code: Int, _ message: String) -> String {
        (["jsonrpc": "2.0", "id": id ?? .null, "error": ["code": JSONValue(code), "message": .string(message)]] as JSONValue).compactText
    }
}

private let weatherTool: JSONValue = [
    "name": "forecast", "title": "Forecast", "description": "The weather for a city",
    "inputSchema": ["$schema": "https://json-schema.org/draft/2020-12/schema", "type": "object",
                    "properties": ["city": ["type": "string"]], "required": ["city"]],
    "annotations": ["readOnlyHint": true],
]

struct MCPClientTests {
    @Test func speaksToEarlierServersOverHTTP() async throws {
        let server = FakeMCPServer { request, json in
            let id = json?["id"]
            switch json?["method"]?.stringValue {
            case "initialize":
                return .init(headers: ["Content-Type": "application/json", "Mcp-Session-Id": "s-1"],
                             body: FakeMCPServer.result(id, ["protocolVersion": "2025-06-18", "capabilities": ["tools": [:]],
                                                             "serverInfo": ["name": "weather", "version": "1"]]))
            case "notifications/initialized":
                return .init(status: 202, headers: [:], body: "")
            case "tools/list":
                // Two pages; the second as an event stream, after a notification.
                if json?[path: "params", "cursor"]?.stringValue == "p2" {
                    let events = "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\",\"params\":{}}\n\n"
                        + "event: message\ndata: " + FakeMCPServer.result(id, ["tools": [["name": "alerts", "inputSchema": ["type": "object"]]]])
                        + "\n\n"
                    return .init(headers: ["Content-Type": "text/event-stream"], body: events)
                }
                return .init(body: FakeMCPServer.result(id, ["tools": [weatherTool], "nextCursor": "p2"]))
            case "tools/call":
                let city = json?[path: "params", "arguments", "city"]?.stringValue ?? "?"
                return .init(body: FakeMCPServer.result(id, ["content": [["type": "text", "text": .string("Sunny in \(city)")],
                                                                         ["type": "image", "mimeType": "image/png", "data": "AA=="]]]))
            default:
                return .init(status: 400, body: FakeMCPServer.error(id, code: -32601, "nope"))
            }
        }
        let channel = MCPHTTPChannel(url: URL(string: "https://mcp.example/mcp")!,
                                     headers: [("Authorization", "Bearer t"), ("Accept", "text/plain")], transport: server)
        let client = MCPClient(name: "weather", channel: channel, clientVersion: "9.9")
        try await client.connect()
        #expect(client.protocolVersion == "2025-06-18")
        let tools = try await client.tools()
        #expect(tools.map(\.name) == ["forecast", "alerts"])
        #expect(tools.first?.readOnly == true && tools.first?.title == "Forecast")
        let result = try await client.call("forecast", arguments: ["city": "Cairo"])
        #expect(result == MCPToolResult(text: "Sunny in Cairo\n[image: image/png]", isError: false))

        let requests = server.requests
        #expect(requests.first?.header("mcp-session-id") == nil)
        #expect(requests.first?.header("authorization") == "Bearer t")
        // SkyDock's own headers win over the server's settings, and the session and version follow.
        #expect(requests.first?.header("accept") == "application/json, text/event-stream")
        #expect(requests.last?.header("mcp-session-id") == "s-1")
        #expect(requests.last?.header("mcp-protocol-version") == "2025-06-18")
        #expect(requests.last?.header("mcp-method") == nil)
        let initialize = try JSONParser.parse(String(decoding: requests[0].body, as: UTF8.self))
        #expect(initialize[path: "params", "clientInfo", "version"]?.stringValue == "9.9")
        #expect(initialize[path: "params", "protocolVersion"]?.stringValue == MCPClient.legacyVersion)
    }

    @Test func speaksToStatelessServersOverHTTP() async throws {
        let server = FakeMCPServer { request, json in
            let id = json?["id"]
            switch json?["method"]?.stringValue {
            case "initialize":
                return .init(status: 404, body: FakeMCPServer.error(id, code: -32601, "Method not found: initialize"))
            case "server/discover":
                return .init(body: FakeMCPServer.result(id, ["resultType": "complete", "supportedVersions": ["2026-07-28"],
                                                             "capabilities": ["tools": [:]], "ttlMs": 1000, "cacheScope": "private"]))
            case "tools/list":
                return .init(body: FakeMCPServer.result(id, ["resultType": "complete", "tools": [weatherTool], "ttlMs": 1000,
                                                             "cacheScope": "private"]))
            case "tools/call":
                guard request.header("mcp-name") == "forecast" else {
                    return .init(status: 400, body: FakeMCPServer.error(id, code: -32020, "header mismatch"))
                }
                return .init(body: FakeMCPServer.result(id, ["resultType": "complete", "isError": true,
                                                             "content": [["type": "text", "text": "No such city"]]]))
            default:
                return .init(status: 404, body: FakeMCPServer.error(id, code: -32601, "nope"))
            }
        }
        let client = MCPClient(name: "weather", channel: MCPHTTPChannel(url: URL(string: "https://mcp.example/mcp")!, headers: [],
                                                                        transport: server))
        try await client.connect()
        #expect(client.protocolVersion == "2026-07-28")
        #expect(try await client.tools().map(\.name) == ["forecast"])
        let result = try await client.call("forecast", arguments: ["city": "Atlantis"])
        #expect(result == MCPToolResult(text: "No such city", isError: true))

        let call = try #require(server.requests.last)
        #expect(call.header("mcp-method") == "tools/call")
        #expect(call.header("mcp-protocol-version") == "2026-07-28")
        let body = try JSONParser.parse(String(decoding: call.body, as: UTF8.self))
        #expect(body[path: "params", "_meta", "io.modelcontextprotocol/protocolVersion"]?.stringValue == "2026-07-28")
        #expect(body[path: "params", "_meta", "io.modelcontextprotocol/clientInfo", "name"]?.stringValue == "skydock")
    }

    @Test func reportsServersThatRefuse() async throws {
        let server = FakeMCPServer { _, _ in .init(status: 401, headers: [:], body: "") }
        let client = MCPClient(name: "private", channel: MCPHTTPChannel(url: URL(string: "https://mcp.example/mcp")!, headers: [],
                                                                        transport: server))
        await #expect(throws: JSONRPCError.self) { try await client.connect() }
        do {
            try await client.connect()
        } catch let error as JSONRPCError {
            #expect(error.message.contains("refused SkyDock"))
        }
    }

    @Test func speaksToProgramsOverStdio() async throws {
        // The server's side of the two pipes, in this process.
        var toServer: [Int32] = [0, 0], toClient: [Int32] = [0, 0]
        #expect(pipe(&toServer) == 0 && pipe(&toClient) == 0)
        let serverPeer = JSONRPCPeer(readFD: toServer[0], writeFD: toClient[1], label: "fake-mcp")
        let pinged = Locked(false)
        serverPeer.onRequest = { method, params, reply in
            switch method {
            case "initialize":
                reply(.success(["protocolVersion": "2025-11-25", "capabilities": ["tools": [:]],
                                "serverInfo": ["name": "files", "version": "1"]]))
            case "tools/list":
                // Asks the client something first, as servers may.
                serverPeer.request("ping", params: nil, timeout: 5) { result in
                    if case .success = result { pinged.mutate { $0 = true } }
                    reply(.success(["tools": [["name": "read", "inputSchema": ["type": "object"]]]]))
                }
            case "tools/call":
                reply(.success(["content": [["type": "resource", "resource": ["uri": "file:///a", "text": "hello"]]]]))
            default:
                reply(.failure(.methodNotFound(method)))
            }
        }
        serverPeer.start()
        defer { serverPeer.close() }

        let closed = Locked(false)
        let clientPeer = JSONRPCPeer(readFD: toClient[0], writeFD: toServer[1], label: "client")
        let client = MCPClient(name: "files", channel: MCPPeerChannel(peer: clientPeer) { closed.mutate { $0 = true } })
        try await client.connect()
        #expect(client.protocolVersion == "2025-11-25")
        #expect(try await client.tools().map(\.name) == ["read"])
        #expect(pinged.value)
        #expect(try await client.call("read", arguments: [:]).text == "hello")
        client.close()
        #expect(closed.value)
    }

    @Test func offersToolsToTheModelUnderSafeNames() throws {
        let forecast = try #require(MCPToolInfo(json: weatherTool))
        let (tools, leftOut) = GatewayChatTools.tools(from: [
            (name: "weather.io", tools: [forecast, MCPToolInfo(name: "get forecast!")]),
            (name: "weather_io", tools: [forecast]),
        ])
        #expect(leftOut == 0)
        #expect(tools.map(\.name) == ["weather_io__forecast", "weather_io__get_forecast_", "weather_io__forecast_2"])
        #expect(tools[0].title == "weather.io.forecast" && tools[2].server == "weather_io")
        let definition = tools[0].definition
        #expect(definition["type"]?.stringValue == "function")
        #expect(definition[path: "function", "description"]?.stringValue == "Forecast: The weather for a city")
        #expect(definition[path: "function", "parameters", "$schema"] == nil)
        #expect(definition[path: "function", "parameters", "required"] == ["city"])

        let long = GatewayChatTools.tools(from: [(name: String(repeating: "s", count: 70), tools: [forecast, forecast])]).tools
        #expect(long.allSatisfy { $0.name.count <= 64 } && Set(long.map(\.name)).count == 2)

        let many = (0..<130).map { MCPToolInfo(name: "t\($0)") }
        let capped = GatewayChatTools.tools(from: [(name: "big", tools: many)])
        #expect(capped.tools.count == GatewayChatTools.maxTools && capped.leftOut == 2)
    }

    @Test func putsStreamedToolCallsTogether() {
        var reader = GatewayChat.StreamReader()
        var collector = GatewayChatTools.CallCollector()
        let chunks = [
            #"{"choices":[{"delta":{"content":"Let me check.","tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"weather_io__forecast","arguments":""}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"city\":"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"name":"files__read","arguments":"{}"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"Cairo\"}"}}]},"finish_reason":"tool_calls"}]}"#,
        ]
        var text = ""
        for chunk in chunks {
            for delta in reader.read(SSEEvent(data: chunk)) {
                switch delta {
                case let .toolCall(index, id, name, arguments): collector.add(index: index, id: id, name: name, arguments: arguments)
                case let .text(piece): text += piece
                default: break
                }
            }
        }
        #expect(text == "Let me check.")
        let calls = collector.calls
        #expect(calls == [GatewayChatTools.Call(id: "call_a", name: "weather_io__forecast", arguments: #"{"city":"Cairo"}"#),
                          GatewayChatTools.Call(id: "call_2", name: "files__read", arguments: "{}")])
        #expect(calls[0].input == ["city": "Cairo"])
        #expect(GatewayChatTools.Call(id: "x", name: "y", arguments: "not json").input == nil)
        #expect(GatewayChatTools.Call(id: "x", name: "y", arguments: "").input == [:])

        let assistant = GatewayChatTools.assistantMessage(text: "", calls: calls)
        #expect(assistant["content"] == .null)
        #expect(assistant["tool_calls"]?.arrayValue?.count == 2)
        #expect(assistant["tool_calls"]?.arrayValue?.first?[path: "function", "arguments"]?.stringValue == #"{"city":"Cairo"}"#)
        let result = GatewayChatTools.resultMessage(callID: "call_a", text: String(repeating: "x", count: 50_000))
        #expect(result["role"]?.stringValue == "tool" && result["tool_call_id"]?.stringValue == "call_a")
        #expect((result["content"]?.stringValue?.count ?? 0) < 41_000)

        let request = GatewayChat.request(model: "m", messages: [], tools: [GatewayChatTools.Tool(name: "a__b", server: "a",
                                                                                                    info: MCPToolInfo(name: "b")).definition])
        #expect(request["tool_choice"]?.stringValue == "auto" && request["tools"]?.arrayValue?.count == 1)
        #expect(GatewayChat.request(model: "m", messages: [])["tools"] == nil)
        #expect(GatewayChat.systemPrompt(tools: true).contains("approves each call"))
        #expect(!GatewayChat.systemPrompt().contains("tools"))
    }

    @Test func namesSkyDockChatToolCallsInApprovals() {
        let toolCall: JSONValue = ["toolCallId": "t1", "title": "weather.forecast", "kind": "other", "rawInput": ["city": "Cairo"],
                                   "_meta": ["skydock": ["mcp": ["serverName": "weather", "toolName": "forecast"]]]]
        #expect(ACP.mcpIdentity(toolCall: toolCall)?.server == "weather")
        #expect(ACP.permissionSummary(toolCall: toolCall).action == "Use weather.forecast")
    }
}
