import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum UnixSocketError: Error, CustomStringConvertible, Equatable {
    case pathTooLong(String)
    case socketFailed(Int32)
    case connectFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case writeFailed(Int32)
    case readFailed(Int32)
    case timedOut
    case messageTooLarge
    case closedWithoutResponse
    /// The socket's folder belongs to someone else, or anyone else could write to it.
    case insecureDirectory(String)
    /// Something other than a socket already exists at the socket path; it is left alone.
    case notASocket(String)

    public var description: String {
        switch self {
        case let .pathTooLong(p): return "Socket path is too long: \(p)"
        case let .socketFailed(e): return "socket() failed: \(String(cString: strerror(e)))"
        case let .connectFailed(e): return "connect() failed: \(String(cString: strerror(e)))"
        case let .bindFailed(e): return "bind() failed: \(String(cString: strerror(e)))"
        case let .listenFailed(e): return "listen() failed: \(String(cString: strerror(e)))"
        case let .writeFailed(e): return "write failed: \(String(cString: strerror(e)))"
        case let .readFailed(e): return "read failed: \(String(cString: strerror(e)))"
        case .timedOut: return "Timed out"
        case .messageTooLarge: return "Message too large"
        case .closedWithoutResponse: return "Connection closed without a response"
        case let .insecureDirectory(p): return "Refusing to use \(p) for the socket: it isn't private to this user"
        case let .notASocket(p): return "Refusing to replace \(p): it isn't a socket"
        }
    }

    /// True when the failure means "the app is not running" rather than a real error.
    public var isNotRunning: Bool {
        if case let .connectFailed(e) = self { return e == ENOENT || e == ECONNREFUSED }
        return false
    }
}

/// Minimal, dependency-free Unix domain socket helpers shared by the CLI and the app.
public enum UnixSocket {
    #if os(Linux)
    static let streamType = Int32(SOCK_STREAM.rawValue)
    #else
    static let streamType = SOCK_STREAM
    #endif

    static func makeAddress(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = Array(path.utf8)
        guard bytes.count < capacity else { throw UnixSocketError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        #if canImport(Darwin)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        return addr
    }

    static func setTimeout(_ fd: Int32, seconds: Double) {
        var tv = timeval()
        tv.tv_sec = Int(seconds)
        #if canImport(Darwin)
        tv.tv_usec = Int32((seconds - Double(Int(seconds))) * 1_000_000)
        #else
        tv.tv_usec = Int((seconds - Double(Int(seconds))) * 1_000_000)
        #endif
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    static func disableSigPipe(_ fd: Int32) {
        #if canImport(Darwin)
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    static var sendFlags: Int32 {
        #if os(Linux)
        return Int32(MSG_NOSIGNAL)
        #else
        return 0
        #endif
    }

    static func sysSend(_ fd: Int32, _ buf: UnsafeRawPointer, _ len: Int, _ flags: Int32) -> Int {
        #if canImport(Darwin)
        return Darwin.send(fd, buf, len, flags)
        #else
        return Glibc.send(fd, buf, len, flags)
        #endif
    }

    /// Writes all bytes, retrying on partial writes and EINTR.
    public static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let n = sysSend(fd, base + offset, raw.count - offset, sendFlags)
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK { throw UnixSocketError.timedOut }
                    throw UnixSocketError.writeFailed(errno)
                }
                offset += n
            }
        }
    }

    /// Reads until a newline, EOF, or `limit` bytes.
    public static func readLine(_ fd: Int32, limit: Int = IPC.maxMessageBytes) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { throw UnixSocketError.timedOut }
                throw UnixSocketError.readFailed(errno)
            }
            if n == 0 { return result }
            if let newline = buffer[0..<n].firstIndex(of: 0x0A) {
                result.append(contentsOf: buffer[0...newline])
                return result
            }
            result.append(contentsOf: buffer[0..<n])
            if result.count > limit { throw UnixSocketError.messageTooLarge }
        }
    }

    /// Sends one request and waits for the response.
    public static func send(_ request: IPCRequest, to path: String, timeout: Double = 3) throws -> IPCResponse {
        let fd = socket(AF_UNIX, streamType, 0)
        guard fd >= 0 else { throw UnixSocketError.socketFailed(errno) }
        defer { close(fd) }
        disableSigPipe(fd)
        setTimeout(fd, seconds: timeout)

        var addr = try makeAddress(path)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw UnixSocketError.connectFailed(errno) }
        return try exchange(request, over: fd)
    }

    /// Writes one request on a connected socket and reads the response.
    ///
    /// A busy server answers and closes without reading the request (see `reject`), and it can
    /// close before the request is fully written. The write then fails with EPIPE or
    /// ECONNRESET (on macOS also ENOTCONN, once the server's side is gone), but the server's
    /// answer is already waiting in this socket, so read it instead of reporting a broken pipe.
    static func exchange(_ request: IPCRequest, over fd: Int32) throws -> IPCResponse {
        do {
            try writeAll(fd, try request.encodedLine())
        } catch UnixSocketError.writeFailed(let code) where code == EPIPE || code == ECONNRESET || code == ENOTCONN {
            guard let line = try? readLine(fd), !line.isEmpty else { throw UnixSocketError.writeFailed(code) }
            return try IPCResponse.decode(line: line)
        }
        let line = try readLine(fd)
        guard !line.isEmpty else { throw UnixSocketError.closedWithoutResponse }
        return try IPCResponse.decode(line: line)
    }

    /// Creates, binds and listens on a socket at `path`, replacing a stale socket left by an
    /// earlier run. The socket file is created 0600 inside a folder that `prepareDirectory`
    /// has checked, so only the current user can connect.
    public static func listen(at path: String, backlog: Int32 = 16) throws -> Int32 {
        try prepareDirectory((path as NSString).deletingLastPathComponent)
        try removeStaleSocket(at: path)

        let fd = socket(AF_UNIX, streamType, 0)
        guard fd >= 0 else { throw UnixSocketError.socketFailed(errno) }
        disableSigPipe(fd)

        let addr: sockaddr_un
        do { addr = try makeAddress(path) } catch { close(fd); throw error }
        var address = addr
        // No umask() games here: the mask is process-wide, so changing it would also strip
        // permissions from folders other threads create meanwhile. Until the chmod below the
        // socket has the default mode, which grants nobody else write access (needed to
        // connect), it sits in a private folder, and the server checks every peer's user ID.
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let e = errno
            close(fd)
            throw UnixSocketError.bindFailed(e)
        }
        guard chmod(path, 0o600) == 0 else {
            let e = errno
            close(fd)
            unlink(path)
            throw UnixSocketError.bindFailed(e)
        }
        guard Foundation.listen(fd, backlog) == 0 else {
            let e = errno
            close(fd)
            throw UnixSocketError.listenFailed(e)
        }
        return fd
    }

    /// Creates the socket's folder if needed (0700) and checks that nobody else can tamper with
    /// it: a folder others can write to is refused unless it is "sticky" like `/tmp` (where
    /// nobody can remove or replace a file they don't own), and so is a sticky folder that
    /// belongs to someone else's account. Existing folders are never modified.
    static func prepareDirectory(_ directory: String) throws {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard stat(directory, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw UnixSocketError.insecureDirectory(directory)
        }
        let othersCanWrite = (info.st_mode & 0o022) != 0
        let sticky = (info.st_mode & S_ISVTX) != 0
        let ownedBySystemOrUs = info.st_uid == getuid() || info.st_uid == 0
        guard ownedBySystemOrUs, !othersCanWrite || sticky else {
            throw UnixSocketError.insecureDirectory(directory)
        }
    }

    /// Unlinks a socket left at `path` by an earlier run. Anything else (a file, a folder, a
    /// link) is never deleted: that would be a sign of a misconfigured or hostile path.
    static func removeStaleSocket(at path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw UnixSocketError.notASocket(path) }
        unlink(path)
    }

    /// Returns the effective uid of the peer, when the platform supports it.
    public static func peerUID(_ fd: Int32) -> uid_t? {
        #if canImport(Darwin)
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
        #else
        // The socket file is mode 0600 inside a 0700 directory, which already limits peers.
        return nil
        #endif
    }

    /// True when the peer runs as this user. On macOS a peer whose uid can't be read is
    /// refused (fail closed); elsewhere the socket's 0600 mode inside a 0700 folder decides.
    public static func isSameUserPeer(_ fd: Int32) -> Bool {
        #if canImport(Darwin)
        guard let uid = peerUID(fd) else { return false }
        return uid == getuid()
        #else
        if let uid = peerUID(fd) { return uid == getuid() }
        return true
        #endif
    }

    /// Serves one accepted connection: read request, ask `handler`, write response, close.
    /// The handler is invoked synchronously on the calling thread.
    public static func serve(connection fd: Int32, timeout: Double = 2, handler: (IPCRequest) -> IPCResponse) {
        defer { close(fd) }
        disableSigPipe(fd)
        setTimeout(fd, seconds: timeout)
        let response: IPCResponse
        if !isSameUserPeer(fd) {
            response = .failure("Permission denied")
        } else {
            do {
                let line = try readLine(fd)
                let request = try IPCRequest.decode(line: line)
                if let unsupported = request.unsupportedVersionMessage {
                    response = .failure(unsupported)
                } else {
                    response = handler(request)
                }
            } catch {
                response = .failure("Bad request: \(error)")
            }
        }
        if let data = try? response.encodedLine() {
            try? writeAll(fd, data)
        }
    }

    /// Answers a connection without reading it (used when the server is busy), then closes it.
    static func reject(connection fd: Int32, with response: IPCResponse) {
        defer { close(fd) }
        disableSigPipe(fd)
        setTimeout(fd, seconds: 0.2)
        if let data = try? response.encodedLine() {
            try? writeAll(fd, data)
        }
    }
}
