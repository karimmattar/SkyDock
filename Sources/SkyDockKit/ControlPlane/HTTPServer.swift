import Dispatch
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct HTTPRequest: Sendable {
    public var method: String
    /// The path without the query string.
    public var path: String
    public var query: [String: String]
    /// Header names in lower case.
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) })
        self.body = body
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [(String, String)]
    public var body: Data

    public init(status: Int, headers: [(String, String)], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json(_ status: Int, _ value: JSONValue) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "application/json")], body: Data(value.compactText.utf8))
    }

    public static func text(_ status: Int, _ text: String) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")], body: Data(text.utf8))
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 202: return "Accepted"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 411: return "Length Required"
        case 413: return "Payload Too Large"
        case 415: return "Unsupported Media Type"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 501: return "Not Implemented"
        case 503: return "Service Unavailable"
        default: return "Status"
        }
    }

    public func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        var hasType = false
        for (name, value) in headers {
            // Header values never carry line breaks (response splitting).
            let clean = value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            head += "\(name): \(clean)\r\n"
            if name.lowercased() == "content-type" { hasType = true }
        }
        if !hasType, !body.isEmpty { head += "Content-Type: application/octet-stream\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }
}

/// Answers one request: either one whole response, or a streamed one (Server-Sent Events,
/// chunked). Exactly one of `send` or `startStream` takes effect; `finish` ends a stream.
public protocol HTTPResponseWriter: AnyObject {
    /// Sends a complete response and closes the connection.
    func send(_ response: HTTPResponse)
    /// Sends the status line and headers of a chunked response. False if the client is gone or
    /// an answer was already sent.
    @discardableResult func startStream(status: Int, headers: [(String, String)]) -> Bool
    /// Sends one chunk. False once the client has gone away: stop producing.
    @discardableResult func write(_ data: Data) -> Bool
    /// Ends the stream (or, before any answer, sends an empty 500) and closes the connection.
    func finish()
}

extension HTTPResponse {
    /// The head of a chunked response: no `Content-Length`; the body ends with a zero chunk.
    static func streamHead(status: Int, headers: [(String, String)]) -> Data {
        var head = "HTTP/1.1 \(status) \(reason(status))\r\n"
        for (name, value) in headers {
            let clean = value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            head += "\(name): \(clean)\r\n"
        }
        head += "Transfer-Encoding: chunked\r\n"
        head += "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        return Data(head.utf8)
    }

    /// One chunk of a chunked body.
    static func chunk(_ data: Data) -> Data {
        var out = Data(String(data.count, radix: 16).utf8)
        out.append(contentsOf: [13, 10])
        out.append(data)
        out.append(contentsOf: [13, 10])
        return out
    }

    static let lastChunk = Data("0\r\n\r\n".utf8)
}

public enum HTTPParseError: Error, Equatable {
    case malformed
    case headersTooLarge
    case bodyTooLarge
    case lengthRequired
    case unsupportedEncoding
    /// The whole request didn't arrive within the read deadline (a slow or stalled client).
    case timedOut
}

public enum HTTPRequestParser {
    public static let maxHeaderBytes = 32 * 1024

    /// Parses the request line and headers (everything before the blank line).
    public static func parseHead(_ text: String) throws -> (method: String, target: String, headers: [String: String]) {
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { throw HTTPParseError.malformed }
        let parts = requestLine.split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1."),
              parts[0].allSatisfy({ $0.isUppercase }) else { throw HTTPParseError.malformed }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { throw HTTPParseError.malformed }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty, !name.contains(" ") else { throw HTTPParseError.malformed }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { $0 + ", " + value } ?? value
        }
        return (String(parts[0]), String(parts[1]), headers)
    }

    /// Splits `/path?a=1&b=2` into a path and decoded query items.
    public static func splitTarget(_ target: String) -> (path: String, query: [String: String]) {
        guard let q = target.firstIndex(of: "?") else { return (target, [:]) }
        var query: [String: String] = [:]
        for pair in target[target.index(after: q)...].split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            let key = String(kv[0]).removingPercentEncoding ?? String(kv[0])
            let value = kv.count > 1 ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "") : ""
            query[key] = value
        }
        return (String(target[..<q]), query)
    }
}

/// A small HTTP/1.1 server for SkyDock's MCP endpoint, webhooks and A2A server.
///
/// One request per connection (`Connection: close`), bodies only with `Content-Length`,
/// bounded header and body sizes, a deadline for the whole request (so a client that trickles
/// bytes can't hold a slot), a send timeout, and a cap on concurrent connections. Its sockets
/// are close-on-exec, so agents the daemon starts never inherit them. It binds the address
/// it's given; the MCP endpoint always uses 127.0.0.1.
public final class HTTPServer: @unchecked Sendable {
    public typealias Handler = (HTTPRequest, @escaping (HTTPResponse) -> Void) -> Void
    /// A handler that may stream its answer.
    public typealias StreamingHandler = (HTTPRequest, HTTPResponseWriter) -> Void

    public let host: String
    public private(set) var port: UInt16
    public let maxBodyBytes: Int
    public let readTimeout: Double
    private let handler: StreamingHandler
    private let slots: DispatchSemaphore
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private let acceptQueue = DispatchQueue(label: "app.skydock.http.accept")
    private let clientQueue = DispatchQueue(label: "app.skydock.http.client", attributes: .concurrent)

    public convenience init(host: String = "127.0.0.1", port: UInt16, maxBodyBytes: Int = 4 * 1_048_576, readTimeout: Double = 10,
                            maxConnections: Int = 32, handler: @escaping Handler) {
        self.init(host: host, port: port, maxBodyBytes: maxBodyBytes, readTimeout: readTimeout, maxConnections: maxConnections,
                  streamingHandler: { request, writer in handler(request) { writer.send($0) } })
    }

    public init(host: String = "127.0.0.1", port: UInt16, maxBodyBytes: Int = 4 * 1_048_576, readTimeout: Double = 10,
                maxConnections: Int = 32, streamingHandler: @escaping StreamingHandler) {
        self.host = host
        self.port = port
        self.maxBodyBytes = maxBodyBytes
        self.readTimeout = readTimeout
        self.handler = streamingHandler
        self.slots = DispatchSemaphore(value: max(1, maxConnections))
    }

    deinit { stop() }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return source != nil
    }

    /// Binds and listens. With port 0 the system picks one; `port` then holds it.
    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard source == nil else { return }
        #if os(Linux)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw UnixSocketError.socketFailed(errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            close(fd)
            throw UnixSocketError.bindFailed(EINVAL)
        }
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let e = errno
            close(fd)
            throw UnixSocketError.bindFailed(e)
        }
        guard listen(fd, 64) == 0 else {
            let e = errno
            close(fd)
            throw UnixSocketError.listenFailed(e)
        }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        port = UInt16(bigEndian: actual.sin_port)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptPending(on: fd) }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }

    public func stop() {
        lock.lock()
        let source = self.source
        self.source = nil
        lock.unlock()
        source?.cancel()
    }

    private func acceptPending(on listenFD: Int32) {
        while true {
            let client = accept(listenFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            UnixSocket.disableSigPipe(client)
            Self.setSendTimeout(client, seconds: 5)
            guard slots.wait(timeout: .now()) == .success else {
                // Answer off the accept queue: a client that doesn't read must not stall it.
                clientQueue.async {
                    Self.setSendTimeout(client, seconds: 0.2)
                    _ = JSONRPCPeer.writeAll(client, HTTPResponse.text(503, "Busy").serialized())
                    close(client)
                }
                continue
            }
            clientQueue.async { [self] in serve(client) }
        }
    }

    static func setSendTimeout(_ fd: Int32, seconds: Double) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: suseconds_t((seconds - Double(Int(seconds))) * 1_000_000))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private func serve(_ fd: Int32) {
        // The response is written, the socket closed and the slot given back exactly once,
        // whatever the handler does.
        let writer = SocketResponseWriter(fd: fd, slots: slots)
        let finish: (HTTPResponse) -> Void = { writer.send($0) }
        do {
            let request = try readRequest(fd, deadline: Date().addingTimeInterval(readTimeout))
            handler(request, writer)
        } catch let error as HTTPParseError {
            let status: Int
            switch error {
            case .headersTooLarge: status = 431
            case .bodyTooLarge: status = 413
            case .lengthRequired: status = 411
            case .unsupportedEncoding: status = 501
            case .malformed: status = 400
            case .timedOut: status = 408
            }
            finish(.text(status, HTTPResponse.reason(status)))
        } catch {
            writer.abandon()
        }
    }

    /// Reads with a receive timeout that shrinks to what's left of `deadline`, so the whole
    /// request must arrive in time, not just each piece of it.
    private func receive(_ fd: Int32, into buffer: inout [UInt8], max count: Int, deadline: Date) throws -> Int {
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { throw HTTPParseError.timedOut }
            UnixSocket.setTimeout(fd, seconds: max(0.05, left))
            let n = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, min($0.count, count), 0) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { throw HTTPParseError.timedOut }
                throw HTTPParseError.malformed
            }
            guard n > 0 else { throw HTTPParseError.malformed }
            return n
        }
    }

    private func readRequest(_ fd: Int32, deadline: Date) throws -> HTTPRequest {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let separator = Data([13, 10, 13, 10])
        var headEnd: Range<Data.Index>?
        while headEnd == nil {
            let n = try receive(fd, into: &buffer, max: buffer.count, deadline: deadline)
            data.append(contentsOf: buffer[0..<n])
            headEnd = data.range(of: separator)
            if headEnd == nil, data.count > HTTPRequestParser.maxHeaderBytes { throw HTTPParseError.headersTooLarge }
        }
        guard let end = headEnd, end.lowerBound <= HTTPRequestParser.maxHeaderBytes else { throw HTTPParseError.headersTooLarge }
        let head = try HTTPRequestParser.parseHead(String(decoding: data[..<end.lowerBound], as: UTF8.self))
        if let encoding = head.headers["transfer-encoding"], encoding.lowercased() != "identity" {
            throw HTTPParseError.unsupportedEncoding
        }
        var body = Data(data[end.upperBound...])
        let length: Int
        if let declared = head.headers["content-length"] {
            guard let value = Int(declared), value >= 0 else { throw HTTPParseError.malformed }
            length = value
        } else {
            guard ["GET", "HEAD", "DELETE", "OPTIONS"].contains(head.method) || body.isEmpty else { throw HTTPParseError.lengthRequired }
            if head.method == "POST" || head.method == "PUT" { throw HTTPParseError.lengthRequired }
            length = 0
        }
        guard length <= maxBodyBytes else { throw HTTPParseError.bodyTooLarge }
        while body.count < length {
            let n = try receive(fd, into: &buffer, max: length - body.count, deadline: deadline)
            body.append(contentsOf: buffer[0..<n])
        }
        if body.count > length { body = body.prefix(length) }
        let target = HTTPRequestParser.splitTarget(head.target)
        return HTTPRequest(method: head.method, path: target.path, query: target.query, headers: head.headers, body: body)
    }
}

/// Writes one connection's answer: a whole response, or a chunked stream. The socket is closed
/// and the connection slot given back exactly once, however the handler ends.
final class SocketResponseWriter: HTTPResponseWriter, @unchecked Sendable {
    private let fd: Int32
    private let slots: DispatchSemaphore
    private let lock = NSLock()
    private enum State { case waiting, streaming, closed }
    private var state = State.waiting

    init(fd: Int32, slots: DispatchSemaphore) {
        self.fd = fd
        self.slots = slots
    }

    // A handler that drops the writer without answering still frees the connection.
    deinit { finish() }

    func send(_ response: HTTPResponse) {
        lock.lock()
        defer { lock.unlock() }
        guard state == .waiting else { return }
        _ = JSONRPCPeer.writeAll(fd, response.serialized())
        closeLocked()
    }

    func startStream(status: Int, headers: [(String, String)]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard state == .waiting else { return false }
        state = .streaming
        // A slow reader gets longer than a whole answer would, but not forever.
        HTTPServer.setSendTimeout(fd, seconds: 30)
        guard JSONRPCPeer.writeAll(fd, HTTPResponse.streamHead(status: status, headers: headers)) else {
            closeLocked()
            return false
        }
        return true
    }

    func write(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard state == .streaming else { return false }
        guard !data.isEmpty else { return true }
        guard JSONRPCPeer.writeAll(fd, HTTPResponse.chunk(data)) else {
            closeLocked()
            return false
        }
        return true
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        switch state {
        case .waiting:
            _ = JSONRPCPeer.writeAll(fd, HTTPResponse.text(500, "No answer").serialized())
            closeLocked()
        case .streaming:
            _ = JSONRPCPeer.writeAll(fd, HTTPResponse.lastChunk)
            closeLocked()
        case .closed:
            break
        }
    }

    /// Closes without answering (the request couldn't be read).
    func abandon() {
        lock.lock()
        defer { lock.unlock() }
        guard state != .closed else { return }
        closeLocked()
    }

    private func closeLocked() {
        state = .closed
        close(fd)
        slots.signal()
    }
}
