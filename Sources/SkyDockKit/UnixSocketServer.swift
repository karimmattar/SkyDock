import Dispatch
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Serves `IPCRequest`s on a Unix domain socket: one request per connection, answered by
/// `handler` with one `IPCResponse`.
///
/// Safety and resource limits:
/// * Only the current user can connect: the socket file is 0600 inside a private folder
///   (`UnixSocket.listen`), and every peer's user ID is checked again on accept.
/// * New connections are picked up by a dispatch source, so no thread sits blocked in
///   `accept()` and `stop()` takes effect immediately.
/// * At most `maxConcurrentConnections` requests are served at once. Further clients get an
///   immediate "busy" answer instead of queueing, so a burst of connections (or clients that
///   connect and never write) can't pile up threads or memory.
/// * Each client has `timeout` seconds to send its request and read the answer.
/// * At most `maxRequestsPerSecond` connections are served per second (all peers are the same
///   user, so this is one budget, not one per peer). A runaway script gets "busy" answers
///   instead of keeping the main thread, where requests are handled, from drawing.
///
/// `handler` runs on a background queue. Hop to the main thread inside it if it touches UI.
public final class UnixSocketServer {
    public typealias Handler = (IPCRequest) -> IPCResponse

    public let path: String
    public let maxConcurrentConnections: Int
    public let timeout: Double
    public let maxRequestsPerSecond: Int

    private let handler: Handler
    /// Only touched on `acceptQueue`, which is serial.
    private var rate: RequestRateLimiter
    private let slots: DispatchSemaphore
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private let acceptQueue = DispatchQueue(label: "app.skydock.ipc.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "app.skydock.ipc.client", qos: .userInitiated,
                                            attributes: .concurrent)

    public init(path: String, maxConcurrentConnections: Int = 8, timeout: Double = 2,
                maxRequestsPerSecond: Int = 200, handler: @escaping Handler) {
        self.path = path
        self.maxConcurrentConnections = max(1, maxConcurrentConnections)
        self.timeout = timeout
        self.maxRequestsPerSecond = max(1, maxRequestsPerSecond)
        self.rate = RequestRateLimiter(limit: max(1, maxRequestsPerSecond), window: 1)
        self.handler = handler
        self.slots = DispatchSemaphore(value: max(1, maxConcurrentConnections))
    }

    deinit { stop() }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return source != nil
    }

    /// Binds the socket and starts accepting connections. Calling it again while running does nothing.
    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard source == nil else { return }

        let fd = try UnixSocket.listen(at: path)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptPending(on: fd) }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }

    /// Stops accepting connections and removes the socket file. Requests already being served finish.
    public func stop() {
        lock.lock()
        let source = self.source
        self.source = nil
        lock.unlock()
        guard let source else { return }
        source.cancel()
        try? UnixSocket.removeStaleSocket(at: path)
    }

    /// Accepts every connection that is waiting, then returns to the dispatch source.
    private func acceptPending(on listenFD: Int32) {
        let ownUID = getuid()
        while true {
            let client = accept(listenFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return // EAGAIN: nothing more waiting (or the socket was closed by stop()).
            }
            // Accepted sockets inherit O_NONBLOCK on BSD; serving relies on blocking reads with a timeout.
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)

            if let uid = UnixSocket.peerUID(client), uid != ownUID {
                close(client)
                continue
            }
            guard rate.allow(at: DispatchTime.now().uptimeNanoseconds) else {
                UnixSocket.reject(connection: client, with: .failure("SkyDock is busy. Try again."))
                continue
            }
            guard slots.wait(timeout: .now()) == .success else {
                UnixSocket.reject(connection: client, with: .failure("SkyDock is busy. Try again."))
                continue
            }
            clientQueue.async { [handler, slots, timeout] in
                defer { slots.signal() }
                UnixSocket.serve(connection: client, timeout: timeout, handler: handler)
            }
        }
    }
}

/// Allows at most `limit` events in any `window` seconds (a sliding window over the times of
/// the last `limit` events allowed).
struct RequestRateLimiter {
    let limit: Int
    let windowNanoseconds: UInt64
    private var recent: [UInt64] = []
    private var oldest = 0

    init(limit: Int, window: Double) {
        self.limit = max(1, limit)
        self.windowNanoseconds = UInt64(max(0, window) * 1_000_000_000)
    }

    /// Records an event at `now` (nanoseconds, monotonic) if it is within the limit.
    mutating func allow(at now: UInt64) -> Bool {
        if recent.count < limit {
            recent.append(now)
            return true
        }
        // `recent` is a ring buffer; `oldest` is the earliest of the last `limit` events.
        guard now >= recent[oldest] &+ windowNanoseconds else { return false }
        recent[oldest] = now
        oldest = (oldest + 1) % limit
        return true
    }
}
