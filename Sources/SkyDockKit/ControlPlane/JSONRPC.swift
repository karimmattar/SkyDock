import Dispatch
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// JSON-RPC 2.0, as used by every protocol SkyDock's agent hub speaks: ACP with local agents
// (over their stdin and stdout), the daemon's own socket protocol, MCP, and A2A. Messages are
// framed one per line (newline-delimited JSON): compact JSON never contains a raw newline.

/// A request id: JSON-RPC allows numbers and strings.
public enum JSONRPCID: Hashable, CustomStringConvertible {
    case int(Int64)
    case string(String)

    public var json: JSONValue {
        switch self {
        case let .int(i): return JSONValue(i)
        case let .string(s): return .string(s)
        }
    }

    public init?(json: JSONValue) {
        if let i = json.int64Value { self = .int(i) }
        else if let s = json.stringValue { self = .string(s) }
        else { return nil }
    }

    public var description: String {
        switch self {
        case let .int(i): return String(i)
        case let .string(s): return s
        }
    }
}

public struct JSONRPCError: Error, Equatable, CustomStringConvertible {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    // Standard codes.
    public static let parseErrorCode = -32700
    public static let invalidRequestCode = -32600
    public static let methodNotFoundCode = -32601
    public static let invalidParamsCode = -32602
    public static let internalErrorCode = -32603
    /// ACP: the agent needs `authenticate` before it can create sessions.
    public static let authRequiredCode = -32000
    /// ACP: a resource (session, file) wasn't found.
    public static let resourceNotFoundCode = -32002
    // Local codes: never sent by a peer, produced when the connection fails.
    public static let transportClosedCode = -32098
    public static let timeoutCode = -32097

    public static func methodNotFound(_ method: String) -> JSONRPCError {
        JSONRPCError(code: methodNotFoundCode, message: "Method not found: \(method)")
    }
    public static func invalidParams(_ message: String) -> JSONRPCError {
        JSONRPCError(code: invalidParamsCode, message: message)
    }
    public static func internalError(_ message: String) -> JSONRPCError {
        JSONRPCError(code: internalErrorCode, message: message)
    }
    public static let transportClosed = JSONRPCError(code: transportClosedCode, message: "Connection closed")
    public static let timedOut = JSONRPCError(code: timeoutCode, message: "Timed out waiting for a reply")

    public var isMethodNotFound: Bool { code == Self.methodNotFoundCode }

    public var json: JSONValue {
        .object(dropNils: [("code", JSONValue(code)), ("message", .string(message)), ("data", data)])
    }

    public init?(json: JSONValue) {
        guard let code = json["code"]?.intValue else { return nil }
        self.init(code: code, message: json["message"]?.stringValue ?? "Error \(code)", data: json["data"])
    }

    public var description: String {
        if let detail = data?["message"]?.stringValue ?? data?.stringValue, !detail.isEmpty, detail != message {
            return "\(message) (\(detail))"
        }
        return message
    }
}

public enum JSONRPCMessage: Equatable {
    case request(id: JSONRPCID, method: String, params: JSONValue?)
    case notification(method: String, params: JSONValue?)
    case response(id: JSONRPCID, result: JSONValue)
    case errorResponse(id: JSONRPCID?, error: JSONRPCError)

    /// Recognizes a JSON-RPC 2.0 message, or returns nil for anything else.
    public static func parse(_ json: JSONValue) -> JSONRPCMessage? {
        guard json.objectValue != nil else { return nil }
        if let method = json["method"]?.stringValue {
            let params = json["params"]
            if let rawID = json["id"], !rawID.isNull, let id = JSONRPCID(json: rawID) {
                return .request(id: id, method: method, params: params)
            }
            return .notification(method: method, params: params)
        }
        let id = json["id"].flatMap(JSONRPCID.init(json:))
        if let errorJSON = json["error"], let error = JSONRPCError(json: errorJSON) {
            return .errorResponse(id: id, error: error)
        }
        if let id, let result = json["result"] {
            return .response(id: id, result: result)
        }
        return nil
    }

    /// The message's id (nil for notifications and id-less errors).
    public var id: JSONRPCID? {
        switch self {
        case let .request(id, _, _), let .response(id, _): return id
        case let .errorResponse(id, _): return id
        case .notification: return nil
        }
    }

    public var json: JSONValue {
        switch self {
        case let .request(id, method, params):
            return .object(dropNils: [("jsonrpc", "2.0"), ("id", id.json), ("method", .string(method)), ("params", params)])
        case let .notification(method, params):
            return .object(dropNils: [("jsonrpc", "2.0"), ("method", .string(method)), ("params", params)])
        case let .response(id, result):
            return ["jsonrpc": "2.0", "id": id.json, "result": result]
        case let .errorResponse(id, error):
            return ["jsonrpc": "2.0", "id": id?.json ?? .null, "error": error.json]
        }
    }
}

// MARK: - Reading parameters

extension JSONValue {
    /// A required string parameter; throws `invalidParams` when it's missing or empty.
    public func requiredString(_ key: String) throws -> String {
        guard let value = self[key]?.stringValue, !value.isEmpty else {
            throw JSONRPCError.invalidParams("Missing \(key)")
        }
        return value
    }

    /// A string parameter, nil when missing, null or empty.
    public func optionalString(_ key: String) -> String? {
        guard let value = self[key]?.stringValue, !value.isEmpty else { return nil }
        return value
    }
}

// MARK: - Peer

/// One end of a JSON-RPC connection over a pair of file descriptors (a socket, or a child
/// process's stdout and stdin). Both sides may send requests and notifications.
///
/// * Incoming requests, notifications and replies are handled one at a time, in arrival
///   order, on `handlerQueue`. Order matters: an ACP agent streams `session/update`s and then
///   answers `session/prompt`, and the updates must be seen first.
/// * Writes go through a serial queue, so callers never block on a slow reader. A peer that
///   stops reading is disconnected once `maxQueuedBytes` are waiting.
/// * Lines longer than `maxLineBytes` are dropped (reported through `onUnparsableLine`).
public final class JSONRPCPeer: @unchecked Sendable {
    public typealias Reply = (Result<JSONValue, JSONRPCError>) -> Void

    /// Handles a request from the other side. Call `reply` exactly once, from any thread.
    public var onRequest: ((_ method: String, _ params: JSONValue?, _ reply: @escaping Reply) -> Void)?
    public var onNotification: ((_ method: String, _ params: JSONValue?) -> Void)?
    /// Called once, on `handlerQueue`, when the connection ends.
    public var onClose: (() -> Void)?
    /// Lines that aren't JSON-RPC (some agents print logs to stdout).
    public var onUnparsableLine: ((String) -> Void)?

    public let label: String
    public let handlerQueue: DispatchQueue
    public let maxLineBytes: Int
    public let maxQueuedBytes: Int

    private let readFD: Int32
    private let writeFD: Int32
    private let writeQueue: DispatchQueue
    private let lock = NSLock()
    private var pending: [JSONRPCID: PendingCall] = [:]
    private var nextID: Int64 = 1
    private var closed = false
    private var started = false
    private var queuedBytes = 0
    /// Only touched on `writeQueue`.
    private var descriptorsClosed = false

    private struct PendingCall {
        let method: String
        let reply: Reply
        let timeout: DispatchWorkItem?
    }

    public init(readFD: Int32, writeFD: Int32, label: String, handlerQueue: DispatchQueue? = nil,
                maxLineBytes: Int = 16 * 1_048_576, maxQueuedBytes: Int = 64 * 1_048_576) {
        self.readFD = readFD
        self.writeFD = writeFD
        self.label = label
        self.handlerQueue = handlerQueue ?? DispatchQueue(label: "app.skydock.rpc.\(label)")
        self.writeQueue = DispatchQueue(label: "app.skydock.rpc.\(label).write")
        self.maxLineBytes = maxLineBytes
        self.maxQueuedBytes = maxQueuedBytes
        #if canImport(Darwin)
        // A child that quits before reading (a command that isn't a server) breaks the pipe.
        // The write then fails with EPIPE and closes the connection, instead of a SIGPIPE
        // ending this process when it hasn't chosen to ignore them.
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        #endif
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    /// Starts reading. Set the handlers first.
    public func start() {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        lock.unlock()
        let thread = Thread { [self] in readLoop() }
        thread.name = "SkyDock RPC \(label)"
        thread.stackSize = 1 << 20
        thread.start()
    }

    // MARK: Sending

    public func notify(_ method: String, params: JSONValue? = nil) {
        write(JSONRPCMessage.notification(method: method, params: params).json)
    }

    public func request(_ method: String, params: JSONValue? = nil, timeout: TimeInterval? = nil,
                        completion: @escaping Reply) {
        lock.lock()
        if closed {
            lock.unlock()
            handlerQueue.async { completion(.failure(.transportClosed)) }
            return
        }
        let id = JSONRPCID.int(nextID)
        nextID += 1
        var timeoutItem: DispatchWorkItem?
        if let timeout {
            let item = DispatchWorkItem { [weak self] in self?.complete(id, with: .failure(.timedOut)) }
            timeoutItem = item
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: item)
        }
        pending[id] = PendingCall(method: method, reply: completion, timeout: timeoutItem)
        lock.unlock()
        write(JSONRPCMessage.request(id: id, method: method, params: params).json)
    }

    /// Sends a request and waits for its result.
    public func call(_ method: String, params: JSONValue? = nil, timeout: TimeInterval? = nil) async throws -> JSONValue {
        try await withCheckedThrowingContinuation { continuation in
            request(method, params: params, timeout: timeout) { result in
                continuation.resume(with: result.mapError { $0 as Error })
            }
        }
    }

    /// Blocking variant for command-line tools. Never call it on `handlerQueue`.
    public func callSync(_ method: String, params: JSONValue? = nil, timeout: TimeInterval = 30) throws -> JSONValue {
        let done = DispatchSemaphore(value: 0)
        var outcome: Result<JSONValue, JSONRPCError> = .failure(.timedOut)
        request(method, params: params, timeout: timeout) { result in
            outcome = result
            done.signal()
        }
        if done.wait(timeout: .now() + timeout + 1) == .timedOut { throw JSONRPCError.timedOut }
        return try outcome.get()
    }

    private func respond(to id: JSONRPCID, with result: Result<JSONValue, JSONRPCError>) {
        switch result {
        case let .success(value): write(JSONRPCMessage.response(id: id, result: value).json)
        case let .failure(error): write(JSONRPCMessage.errorResponse(id: id, error: error).json)
        }
    }

    private func write(_ json: JSONValue) {
        let data = Data((json.compactText + "\n").utf8)
        lock.lock()
        if closed { lock.unlock(); return }
        queuedBytes += data.count
        let overflow = queuedBytes > maxQueuedBytes
        lock.unlock()
        if overflow {
            close()
            return
        }
        writeQueue.async { [self] in
            defer {
                lock.lock()
                queuedBytes -= data.count
                lock.unlock()
            }
            guard !descriptorsClosed else { return }
            if !Self.writeAll(writeFD, data) { close() }
        }
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                #if canImport(Darwin)
                let n = Darwin.write(fd, base + offset, raw.count - offset)
                #else
                let n = Glibc.write(fd, base + offset, raw.count - offset)
                #endif
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        // A non-blocking descriptor that's full: wait until the other side reads
                        // (up to 30 s) instead of spinning on the CPU.
                        var ready = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        let polled = poll(&ready, 1, 30_000)
                        if polled > 0 || (polled < 0 && errno == EINTR) { continue }
                    }
                    return false
                }
                offset += n
            }
            return true
        }
    }

    // MARK: Closing

    /// Ends the connection: pending calls fail with `transportClosed`, and the descriptors are
    /// shut down so the reader and the other side both see the end.
    public func close() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        let calls = pending
        pending.removeAll()
        lock.unlock()
        for call in calls.values { call.timeout?.cancel() }
        handlerQueue.async {
            for call in calls.values { call.reply(.failure(.transportClosed)) }
        }
        // Wakes the reader: shutdown() works on sockets; for pipes, closing our write end lets
        // the child see EOF, and its exit ends our read.
        _ = shutdown(readFD, Int32(SHUT_RDWR))
        writeQueue.async { [self] in
            guard !descriptorsClosed else { return }
            if writeFD != readFD {
                descriptorsClosed = true
                _ = closeFD(writeFD)
            }
        }
    }

    private func closeFD(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        return Darwin.close(fd)
        #else
        return Glibc.close(fd)
        #endif
    }

    // MARK: Reading

    private func readLoop() {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var line = [UInt8]()
        var discarding = false
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                #if canImport(Darwin)
                return Darwin.read(readFD, raw.baseAddress, raw.count)
                #else
                return Glibc.read(readFD, raw.baseAddress, raw.count)
                #endif
            }
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            var start = 0
            while start < count {
                if let newline = buffer[start..<count].firstIndex(of: 0x0A) {
                    if !discarding {
                        line.append(contentsOf: buffer[start..<newline])
                        deliver(line)
                    }
                    line.removeAll(keepingCapacity: true)
                    discarding = false
                    start = newline + 1
                } else {
                    if !discarding {
                        line.append(contentsOf: buffer[start..<count])
                        if line.count > maxLineBytes {
                            discarding = true
                            line.removeAll()
                            let label = self.label
                            handlerQueue.async { [weak self] in
                                self?.onUnparsableLine?("[\(label)] dropped a message larger than the limit")
                            }
                        }
                    }
                    start = count
                }
            }
        }
        if !line.isEmpty, !discarding { deliver(line) }
        finishReading()
    }

    private func finishReading() {
        lock.lock()
        let wasClosed = closed
        closed = true
        let calls = pending
        pending.removeAll()
        lock.unlock()
        for call in calls.values { call.timeout?.cancel() }
        writeQueue.sync {
            if !descriptorsClosed {
                descriptorsClosed = true
                _ = closeFD(readFD)
                if writeFD != readFD { _ = closeFD(writeFD) }
            } else if writeFD != readFD {
                _ = closeFD(readFD)
            }
        }
        _ = wasClosed
        handlerQueue.async { [self] in
            for call in calls.values { call.reply(.failure(.transportClosed)) }
            onClose?()
            // Break reference cycles through the handlers once the connection is over.
            onRequest = nil
            onNotification = nil
            onClose = nil
        }
    }

    private func deliver(_ bytes: [UInt8]) {
        var slice = bytes[...]
        while let last = slice.last, last == 0x0D || last == 0x20 || last == 0x09 { slice = slice.dropLast() }
        guard !slice.isEmpty else { return }
        let text = String(decoding: slice, as: UTF8.self)
        guard let json = try? JSONParser.parse(text), let message = JSONRPCMessage.parse(json) else {
            handlerQueue.async { [weak self] in self?.onUnparsableLine?(text) }
            return
        }
        handlerQueue.async { [weak self] in self?.handle(message) }
    }

    private func handle(_ message: JSONRPCMessage) {
        switch message {
        case let .request(id, method, params):
            guard let onRequest else {
                respond(to: id, with: .failure(.methodNotFound(method)))
                return
            }
            let once = ReplyOnce()
            onRequest(method, params) { [weak self] result in
                guard once.claim() else { return }
                self?.respond(to: id, with: result)
            }
        case let .notification(method, params):
            onNotification?(method, params)
        case let .response(id, result):
            complete(id, with: .success(result))
        case let .errorResponse(id, error):
            if let id { complete(id, with: .failure(error)) }
        }
    }

    private func complete(_ id: JSONRPCID, with result: Result<JSONValue, JSONRPCError>) {
        lock.lock()
        let call = pending.removeValue(forKey: id)
        lock.unlock()
        guard let call else { return }
        call.timeout?.cancel()
        handlerQueue.async { call.reply(result) }
    }
}

/// Lets a reply closure run only once even if a handler calls it twice.
private final class ReplyOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}
