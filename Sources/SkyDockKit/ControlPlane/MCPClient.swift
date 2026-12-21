import Dispatch
import Foundation

// SkyDock as an MCP client: the side that lists and calls another server's tools. Agents bring
// their own clients; SkyDock needs one for chats with a model through the gateway, which have
// no agent to run tools for them.

/// A way to reach one MCP server: a program's stdin and stdout, or Streamable HTTP.
public protocol MCPClientChannel: AnyObject, Sendable {
    /// Sends a request and returns its result. Errors from the server arrive as `JSONRPCError`.
    func request(_ method: String, params: JSONValue, timeout: TimeInterval) async throws -> JSONValue
    func notify(_ method: String, params: JSONValue) async
    /// The protocol version both sides settled on, for transports that send it with each request.
    func settled(version: String, stateless: Bool)
    func close()
}

/// One tool a server offers.
public struct MCPToolInfo: Equatable, Sendable {
    public var name: String
    public var title: String?
    public var description: String?
    public var inputSchema: JSONValue
    /// The server says the tool only reads (`annotations.readOnlyHint`). A hint, not a promise.
    public var readOnly: Bool

    public init(name: String, title: String? = nil, description: String? = nil, inputSchema: JSONValue = [:], readOnly: Bool = false) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.readOnly = readOnly
    }

    init?(json: JSONValue) {
        guard let name = json["name"]?.stringValue, !name.isEmpty else { return nil }
        self.init(name: name, title: json["title"]?.stringValue ?? json[path: "annotations", "title"]?.stringValue,
                  description: json["description"]?.stringValue,
                  inputSchema: json["inputSchema"]?.objectValue != nil ? json["inputSchema"]! : ["type": "object"],
                  readOnly: json[path: "annotations", "readOnlyHint"]?.boolValue ?? false)
    }
}

/// What a tool call gave back, as text a model can read.
public struct MCPToolResult: Equatable, Sendable {
    public var text: String
    public var isError: Bool

    public init(text: String, isError: Bool) {
        self.text = text
        self.isError = isError
    }

    /// Text blocks as they are; pictures, sound and links as short stand-ins.
    public init(json: JSONValue) {
        if json["resultType"]?.stringValue == "input_required" {
            self.init(text: "The tool asked for more input, which SkyDock can't give it yet.", isError: true)
            return
        }
        var parts: [String] = []
        for block in json["content"]?.arrayValue ?? [] {
            switch block["type"]?.stringValue {
            case "text": if let text = block["text"]?.stringValue { parts.append(text) }
            case "image": parts.append("[image: \(block["mimeType"]?.stringValue ?? "picture")]")
            case "audio": parts.append("[audio: \(block["mimeType"]?.stringValue ?? "sound")]")
            case "resource_link":
                parts.append("[link: \(block["uri"]?.stringValue ?? "")\(block["name"]?.stringValue.map { " (\($0))" } ?? "")]")
            case "resource":
                if let text = block[path: "resource", "text"]?.stringValue { parts.append(text) }
                else if let uri = block[path: "resource", "uri"]?.stringValue { parts.append("[resource: \(uri)]") }
            default: break
            }
        }
        if parts.isEmpty, let structured = json["structuredContent"], structured != .null {
            parts.append(structured.compactText)
        }
        self.init(text: parts.joined(separator: "\n"), isError: json["isError"]?.boolValue ?? false)
    }
}

/// Talks to one MCP server: settles the protocol version, lists tools and calls them.
///
/// Speaks both eras of the protocol. It starts with `initialize` (every server from 2024 to
/// 2025 needs it, and later ones that keep older clients working answer it too); a server that
/// only speaks the stateless revision answers "method not found", and then `server/discover`
/// settles the version and each request carries it in `_meta`.
public final class MCPClient: @unchecked Sendable {
    public static let currentVersion = SkyDockMCP.currentVersion
    public static let legacyVersion = "2025-11-25"
    public static let connectTimeout: TimeInterval = 60
    public static let callTimeout: TimeInterval = 300
    /// Most pages of tools read from one server.
    static let maxPages = 10

    public let name: String
    let channel: MCPClientChannel
    let clientVersion: String
    private let lock = NSLock()
    private var version: String?
    private var stateless = false

    public init(name: String, channel: MCPClientChannel, clientVersion: String = SkyDockInfo.version) {
        self.name = name
        self.channel = channel
        self.clientVersion = clientVersion
    }

    var clientInfo: JSONValue { ["name": "skydock", "title": "SkyDock", "version": .string(clientVersion)] }

    /// The version settled on, once connected.
    public var protocolVersion: String? { lock.locked { version } }

    public func connect(timeout: TimeInterval = MCPClient.connectTimeout) async throws {
        do {
            let result = try await channel.request("initialize", params: [
                "protocolVersion": .string(Self.legacyVersion),
                "capabilities": [:],
                "clientInfo": clientInfo,
            ], timeout: timeout)
            let settled = result["protocolVersion"]?.stringValue ?? Self.legacyVersion
            lock.locked { version = settled }
            channel.settled(version: settled, stateless: false)
            await channel.notify("notifications/initialized", params: [:])
        } catch let error as JSONRPCError where error.code == JSONRPCError.methodNotFoundCode {
            let result = try await channel.request("server/discover", params: meta(version: Self.currentVersion), timeout: timeout)
            let supported = result["supportedVersions"]?.stringArrayValue ?? []
            guard supported.contains(Self.currentVersion) else {
                throw JSONRPCError(code: -32022, message: "\(name) speaks MCP \(supported.joined(separator: ", ")), which SkyDock doesn't.")
            }
            lock.locked {
                version = Self.currentVersion
                stateless = true
            }
            channel.settled(version: Self.currentVersion, stateless: true)
        }
    }

    /// The fields every request carries in the stateless revision.
    private func meta(version: String) -> JSONValue {
        ["_meta": [
            "io.modelcontextprotocol/protocolVersion": .string(version),
            "io.modelcontextprotocol/clientCapabilities": [:],
            "io.modelcontextprotocol/clientInfo": clientInfo,
        ]]
    }

    private func params(_ base: JSONValue) -> JSONValue {
        let (settled, isStateless) = lock.locked { (version, stateless) }
        guard isStateless, let settled else { return base }
        return base.setting("_meta", to: meta(version: settled)["_meta"]!)
    }

    public func tools() async throws -> [MCPToolInfo] {
        var tools: [MCPToolInfo] = []
        var cursor: String?
        for _ in 0..<Self.maxPages {
            var base: JSONValue = [:]
            if let cursor { base = base.setting("cursor", to: .string(cursor)) }
            let result = try await channel.request("tools/list", params: params(base), timeout: Self.connectTimeout)
            tools += (result["tools"]?.arrayValue ?? []).compactMap(MCPToolInfo.init(json:))
            guard let next = result["nextCursor"]?.stringValue, !next.isEmpty, next != cursor else { break }
            cursor = next
        }
        return tools
    }

    public func call(_ tool: String, arguments: JSONValue, timeout: TimeInterval = MCPClient.callTimeout) async throws -> MCPToolResult {
        let result = try await channel.request("tools/call", params: params(["name": .string(tool), "arguments": arguments]),
                                               timeout: timeout)
        return MCPToolResult(json: result)
    }

    public func close() { channel.close() }
}

// MARK: - stdio

/// A server started as a program: JSON-RPC lines on its stdin and stdout.
public final class MCPPeerChannel: MCPClientChannel, @unchecked Sendable {
    let peer: JSONRPCPeer
    private let onClose: () -> Void

    /// `peer` is set up here and started; `onClose` stops the program.
    public init(peer: JSONRPCPeer, onClose: @escaping () -> Void = {}) {
        self.peer = peer
        self.onClose = onClose
        // Requests from the server: SkyDock offers no roots, sampling or questions.
        peer.onRequest = { method, _, reply in
            if method == "ping" { reply(.success([:])) } else { reply(.failure(.methodNotFound(method))) }
        }
        peer.onNotification = { _, _ in }
        peer.onUnparsableLine = { _ in }
        peer.start()
    }

    public func request(_ method: String, params: JSONValue, timeout: TimeInterval) async throws -> JSONValue {
        try await peer.call(method, params: params, timeout: timeout)
    }

    public func notify(_ method: String, params: JSONValue) async { peer.notify(method, params: params) }

    public func settled(version: String, stateless: Bool) {}

    public func close() {
        peer.close()
        onClose()
    }
}

// MARK: - Streamable HTTP

/// A server at a web address (MCP Streamable HTTP): each message is a POST, answered with JSON
/// or with an event stream that carries the reply.
public final class MCPHTTPChannel: MCPClientChannel, @unchecked Sendable {
    public let url: URL
    let headers: [(String, String)]
    let transport: GatewayTransport
    private let lock = NSLock()
    private var sessionID: String?
    private var version: String?
    private var stateless = false
    private var nextID: Int64 = 1

    public init(url: URL, headers: [(String, String)], transport: GatewayTransport) {
        self.url = url
        self.headers = headers
        self.transport = transport
    }

    public func settled(version: String, stateless: Bool) {
        lock.locked {
            self.version = version
            self.stateless = stateless
        }
    }

    private func requestHeaders(method: String, params: JSONValue) -> [(String, String)] {
        let (session, settled, isStateless) = lock.locked { (sessionID, version, stateless) }
        var result = headers.filter { !Self.reserved.contains($0.0.lowercased()) }
        result += [("Content-Type", "application/json"), ("Accept", "application/json, text/event-stream")]
        if let settled { result.append(("MCP-Protocol-Version", settled)) }
        if let session { result.append(("Mcp-Session-Id", session)) }
        if isStateless {
            // The stateless revision routes on these, and checks them against the body.
            result.append(("Mcp-Method", method))
            if method == "tools/call", let name = params["name"]?.stringValue { result.append(("Mcp-Name", name)) }
        }
        return result
    }

    /// Headers SkyDock sets itself, which a server's settings can't replace.
    static let reserved: Set<String> = ["content-type", "accept", "mcp-protocol-version", "mcp-session-id", "mcp-method", "mcp-name",
                                        "content-length", "host"]

    public func request(_ method: String, params: JSONValue, timeout: TimeInterval) async throws -> JSONValue {
        let id = lock.locked { () -> Int64 in
            defer { nextID += 1 }
            return nextID
        }
        let message = JSONRPCMessage.request(id: .int(id), method: method, params: params).json
        let response = try await transport.send(GatewayUpstreamRequest(
            url: url, headers: requestHeaders(method: method, params: params), body: Data(message.compactText.utf8), timeout: timeout))
        if method == "initialize", let session = response.headers["mcp-session-id"], !session.isEmpty {
            lock.locked { sessionID = session }
        }
        let type = response.headers["content-type"]?.lowercased() ?? ""
        var body = Data()
        var parser = SSEStreamParser()
        let streams = type.contains("text/event-stream")
        for try await piece in response.body {
            if streams {
                for event in try parser.feed(piece) {
                    if let reply = try Self.reply(in: event.data, id: id) { return reply }
                }
            } else {
                body.append(piece)
                if body.count > 32 * 1_048_576 { throw JSONRPCError(code: JSONRPCError.internalErrorCode, message: "The answer was too big.") }
            }
        }
        if streams {
            for event in parser.finish() {
                if let reply = try Self.reply(in: event.data, id: id) { return reply }
            }
            throw JSONRPCError(code: JSONRPCError.internalErrorCode, message: "The server's stream ended without an answer.")
        }
        let text = String(decoding: body, as: UTF8.self)
        if let reply = try Self.reply(in: text, id: id) { return reply }
        switch response.status {
        case 404 where method == "initialize" || method == "server/discover":
            throw JSONRPCError.methodNotFound(method)
        case 401, 403:
            throw JSONRPCError(code: JSONRPCError.internalErrorCode,
                               message: "The server refused SkyDock (HTTP \(response.status)). Check its headers and secrets.")
        default:
            let detail = Format.summarize(text.trimmingCharacters(in: .whitespacesAndNewlines), limit: 200)
            throw JSONRPCError(code: JSONRPCError.internalErrorCode,
                               message: "The server answered HTTP \(response.status)\(detail.isEmpty ? "" : ": \(detail)")")
        }
    }

    /// The reply to request `id` in a JSON text, if that's what it is.
    static func reply(in text: String, id: Int64) throws -> JSONValue? {
        guard let json = try? JSONParser.parse(text), let message = JSONRPCMessage.parse(json) else { return nil }
        switch message {
        case let .response(replyID, result) where replyID == .int(id): return result
        case let .errorResponse(replyID, error) where replyID == .int(id) || replyID == nil: throw error
        default: return nil
        }
    }

    public func notify(_ method: String, params: JSONValue) async {
        let message = JSONRPCMessage.notification(method: method, params: params).json
        guard let response = try? await transport.send(GatewayUpstreamRequest(
            url: url, headers: requestHeaders(method: method, params: params), body: Data(message.compactText.utf8), timeout: 15)) else { return }
        do { for try await _ in response.body {} } catch {}
    }

    /// Ends the server's session, when it gave one.
    public func close() {
        guard let session = lock.locked({ sessionID }) else { return }
        lock.locked { sessionID = nil }
        var closing = headers.filter { !Self.reserved.contains($0.0.lowercased()) }
        closing.append(("Mcp-Session-Id", session))
        if let version = lock.locked({ version }) { closing.append(("MCP-Protocol-Version", version)) }
        let request = GatewayUpstreamRequest(method: "DELETE", url: url, headers: closing, timeout: 5)
        let transport = self.transport
        Task.detached {
            guard let response = try? await transport.send(request) else { return }
            do { for try await _ in response.body {} } catch {}
        }
    }
}

private extension NSLock {
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
