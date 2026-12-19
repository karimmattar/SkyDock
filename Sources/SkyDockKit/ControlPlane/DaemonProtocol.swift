import Dispatch
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Where the agent hub keeps its files.
///
/// * `~/.skydock/` (0700): `daemon.sock`, `daemon.lock`, `bin/` (adapters you pin), `logs/`,
///   and `worktrees/` for automation runs.
/// * `~/Library/Application Support/SkyDock/skydock.db`: chats, events, MCP servers,
///   automations (SQLite, WAL).
///
/// `SKYDOCK_HOME` moves everything, the database included, into one folder (tests, CI).
public enum SkyDockHome {
    /// The folder's name in the home folder.
    public static let directoryName = ".skydock"
    /// Where the agent service keeps API keys and tokens (Keychain generic passwords).
    public static let keychainService = "app.skydock.secrets"

    public static func directory(environment: [String: String] = ProcessInfo.processInfo.environment,
                                 home: String = NSHomeDirectory()) -> String {
        if let override = environment["SKYDOCK_HOME"], override.hasPrefix("/") { return override }
        return home + "/" + directoryName
    }

    public static func socketPath(environment: [String: String] = ProcessInfo.processInfo.environment,
                                  home: String = NSHomeDirectory()) -> String {
        if let override = environment["SKYDOCK_DAEMON_SOCKET"], override.hasPrefix("/") { return override }
        return directory(environment: environment, home: home) + "/daemon.sock"
    }

    public static func lockPath(environment: [String: String] = ProcessInfo.processInfo.environment,
                                home: String = NSHomeDirectory()) -> String {
        directory(environment: environment, home: home) + "/daemon.lock"
    }

    /// The adapters SkyDock installs: `<provider>/<version>/node_modules/…`.
    public static func adaptersDirectory(environment: [String: String] = ProcessInfo.processInfo.environment,
                                         home: String = NSHomeDirectory()) -> String {
        directory(environment: environment, home: home) + "/adapters"
    }

    /// The Node.js SkyDock downloads when the Mac has none it can use.
    public static func runtimeDirectory(environment: [String: String] = ProcessInfo.processInfo.environment,
                                        home: String = NSHomeDirectory()) -> String {
        directory(environment: environment, home: home) + "/runtime"
    }

    /// Adapters placed here are found before anything else, SkyDock's own included.
    public static func binDirectory(environment: [String: String] = ProcessInfo.processInfo.environment,
                                    home: String = NSHomeDirectory()) -> String {
        directory(environment: environment, home: home) + "/bin"
    }

    public static func worktreesDirectory(environment: [String: String] = ProcessInfo.processInfo.environment,
                                          home: String = NSHomeDirectory()) -> String {
        directory(environment: environment, home: home) + "/worktrees"
    }

    public static func logsDirectory(environment: [String: String] = ProcessInfo.processInfo.environment,
                                     home: String = NSHomeDirectory()) -> String {
        directory(environment: environment, home: home) + "/logs"
    }

    public static func databasePath(environment: [String: String] = ProcessInfo.processInfo.environment,
                                    home: String = NSHomeDirectory()) -> String {
        if let override = environment["SKYDOCK_DB_PATH"], override.hasPrefix("/") { return override }
        if let override = environment["SKYDOCK_HOME"], override.hasPrefix("/") { return override + "/skydock.db" }
        return IPC.supportDirectory(home: home) + "/skydock.db"
    }
}

/// The daemon's socket protocol: JSON-RPC 2.0, one message per line, on a connection that
/// stays open. After `events.subscribe`, the daemon pushes `event` notifications.
public enum DaemonProtocol {
    /// Raised when the socket protocol changes incompatibly; the app restarts an older daemon.
    public static let version = 1
    /// Label of the LaunchAgent and of the plist in `SkyDock.app/Contents/Library/LaunchAgents`.
    public static let launchAgentLabel = "app.skydock.daemon"
    public static let launchAgentPlistName = "app.skydock.daemon.plist"
    /// Exit status that asks launchd to start a fresh daemon (a non-zero exit with KeepAlive).
    public static let restartExitCode: Int32 = 75
}

public enum DaemonMethod {
    public static let hello = "hello"
    public static let status = "daemon.status"
    public static let shutdown = "daemon.shutdown"
    public static let subscribe = "events.subscribe"

    public static let sessionsList = "sessions.list"
    public static let sessionsGet = "sessions.get"
    public static let sessionsCreate = "sessions.create"
    public static let sessionsPrompt = "sessions.prompt"
    /// A chat with a model answers its last message again (the new answer replaces the old one
    /// in what it remembers).
    public static let sessionsRegenerate = "sessions.regenerate"
    /// A folder's project settings (`path`); `projects.set` saves them (empty settings remove them).
    public static let projectsGet = "projects.get"
    public static let projectsSet = "projects.set"
    public static let projectsList = "projects.list"
    public static let sessionsCancel = "sessions.cancel"
    public static let sessionsDelete = "sessions.delete"
    public static let sessionsArchive = "sessions.archive"
    public static let sessionsFork = "sessions.fork"
    public static let sessionsResume = "sessions.resume"
    public static let sessionsRename = "sessions.rename"
    public static let sessionsSetMode = "sessions.setMode"
    public static let sessionsSetModel = "sessions.setModel"
    public static let sessionsEvents = "sessions.events"
    public static let sessionsWait = "sessions.wait"

    public static let permissionsPending = "permissions.pending"
    public static let permissionsRespond = "permissions.respond"

    public static let providersStatus = "providers.status"
    public static let providersCheck = "providers.check"
    public static let providersSettings = "providers.settings"
    public static let providersSetSettings = "providers.setSettings"
    /// Installs (or updates) SkyDock's adapters: `{provider?, force?}`; waits until done.
    public static let providersInstall = "providers.install"
    /// `{enabled}`: whether SkyDock installs and updates adapters by itself (on by default).
    public static let providersSetAutoInstall = "providers.setAutoInstall"

    public static let secretsList = "secrets.list"
    public static let secretsSet = "secrets.set"

    public static let mcpServersList = "mcp.servers.list"
    public static let mcpServersUpsert = "mcp.servers.upsert"
    public static let mcpServersDelete = "mcp.servers.delete"
    public static let mcpProfilesList = "mcp.profiles.list"
    public static let mcpProfilesUpsert = "mcp.profiles.upsert"
    public static let mcpProfilesDelete = "mcp.profiles.delete"
    public static let mcpEndpoint = "mcp.endpoint"
    /// One MCP message from `skydock mcp` (the stdio bridge), answered by SkyDock's MCP server.
    public static let mcpHandle = "mcp.handle"

    public static let automationsList = "automations.list"
    public static let automationsUpsert = "automations.upsert"
    public static let automationsDelete = "automations.delete"
    public static let automationsRun = "automations.run"
    public static let automationsCancelRun = "automations.cancelRun"
    public static let automationsRuns = "automations.runs"
    public static let automationsDiscardWorktree = "automations.discardWorktree"

    public static let a2aAgentsList = "a2a.agents.list"
    public static let a2aAgentsUpsert = "a2a.agents.upsert"
    public static let a2aAgentsDelete = "a2a.agents.delete"
    public static let a2aAgentsRefresh = "a2a.agents.refresh"
    public static let a2aServerSettings = "a2a.server.settings"
    public static let a2aServerSetSettings = "a2a.server.setSettings"

    /// `{provider}` → `{command, path}`: what to run in Terminal to sign in with the provider's
    /// own account, and a `.command` file (0700, in `~/.skydock/sign-in`) that runs it.
    public static let providersSignInCommand = "providers.signInCommand"

    // Shared context
    /// `{chatId? | workspacePath? + taskId?, scope?, query?, pinnedOnly?, includeDeleted?, limit?}`
    /// → `{entries}`: a chat's notes (its task, folder and global ones), a folder's, or, with
    /// none of those, every note.
    public static let memoryList = "memory.list"
    /// `{scope, chatId? | workspacePath? | taskId?, key, content, tags?, pinned?, expectedVersion?}` → `{entry}`.
    public static let memoryWrite = "memory.write"
    /// `{id}`: leaves a tombstone. `{id, restore: true}` brings it back.
    public static let memoryDelete = "memory.delete"
    /// `{id, pinned}`: pinned notes are handed to every agent up front.
    public static let memoryPin = "memory.pin"
    /// `{chatId? | workspacePath? + taskId?, limit?}` → `{artifacts}`.
    public static let artifactsList = "artifacts.list"
    /// `{id, offsetLines?, maxLines?}` → `{artifact, content, nextOffset?}`.
    public static let artifactsGet = "artifacts.get"
    public static let artifactsDelete = "artifacts.delete"
    /// `{id, to, instruction, model?, mode?, preview?}` → `{session, capsule, markdown}` (with
    /// `preview`, nothing is created: only the capsule and its text).
    public static let sessionsHandoff = "sessions.handoff"

    // The local LLM gateway.
    /// `{}` → `{enabled, running, port, url?, error?, providers, routes, models, presets, …}`.
    public static let gatewayStatus = "gateway.status"
    /// `{config}` (a whole `GatewayConfig`) → the status.
    public static let gatewaySetConfig = "gateway.setConfig"
    /// `{rotate?}` → `{token, url?}`.
    public static let gatewayToken = "gateway.token"
    /// `{provider, value}` (empty value removes it) → `{ok}`.
    public static let gatewaySetKey = "gateway.setKey"
    /// `{provider}` → `{models}`, also saved as the provider's models.
    public static let gatewayRefreshModels = "gateway.refreshModels"
    /// `{limit?, since?}` → `{requests}` (metadata only).
    public static let gatewayRequests = "gateway.requests"
    /// `{window?: "24h"|"7d"|"30d"}` → `{report}` (a `GatewayUsageReport`, from the metadata log).
    public static let gatewayUsage = "gateway.usage"
}

/// `type` of the daemon's `event` notifications.
public enum DaemonEventType {
    public static let sessionUpdated = "session.updated"
    public static let sessionDeleted = "session.deleted"
    public static let sessionEvent = "session.event"
    /// A streamed piece of an answer or thought, not stored on its own: `{sessionID, kind, text}`.
    public static let sessionDelta = "session.delta"
    public static let permissionRequested = "permission.requested"
    public static let permissionResolved = "permission.resolved"
    public static let toast = "toast"
    public static let automationUpdated = "automation.updated"
    public static let automationDeleted = "automation.deleted"
    public static let automationRun = "automation.run"
    public static let providersUpdated = "providers.updated"
    public static let configUpdated = "config.updated"
    public static let notify = "island.notify"
    /// Shared memory or artifacts changed: `{area: "memory"|"artifacts"|"handoff", scope?, scopeID?}`.
    public static let contextUpdated = "context.updated"
    /// An agent reported usage for a chat: `{sessionID, usage}`.
    public static let sessionUsage = "session.usage"
    /// The gateway answered (or refused) a request: `{provider?, status}`.
    public static let gatewayRequest = "gateway.request"
}

// MARK: - Socket server

/// Serves JSON-RPC on a Unix domain socket, one long-lived `JSONRPCPeer` per connection.
///
/// The same protections as SkyDock's request socket apply: the socket is 0600 in a 0700 folder
/// (`UnixSocket.listen`), every peer's user ID is checked on accept, and the number of
/// connections is capped so a misbehaving client can't exhaust the daemon.
public final class JSONRPCSocketServer: @unchecked Sendable {
    public let path: String
    public let maxConnections: Int
    private let onConnection: (JSONRPCPeer) -> Void
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var peers: [JSONRPCPeer] = []
    private var counter = 0
    private let acceptQueue = DispatchQueue(label: "app.skydock.daemon.accept")

    public init(path: String, maxConnections: Int = 32, onConnection: @escaping (JSONRPCPeer) -> Void) {
        self.path = path
        self.maxConnections = max(1, maxConnections)
        self.onConnection = onConnection
    }

    deinit { stop() }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard source == nil else { return }
        let fd = try UnixSocket.listen(at: path, backlog: 32)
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
        let open = peers
        peers.removeAll()
        lock.unlock()
        guard let source else { return }
        source.cancel()
        open.forEach { $0.close() }
        try? UnixSocket.removeStaleSocket(at: path)
    }

    public var connectionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        peers.removeAll { $0.isClosed }
        return peers.count
    }

    private func acceptPending(on listenFD: Int32) {
        while true {
            let client = accept(listenFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            UnixSocket.disableSigPipe(client)
            if !UnixSocket.isSameUserPeer(client) {
                close(client)
                continue
            }
            lock.lock()
            peers.removeAll { $0.isClosed }
            let full = peers.count >= maxConnections
            counter += 1
            let number = counter
            lock.unlock()
            if full {
                let busy = JSONRPCMessage.errorResponse(id: nil, error: .internalError("SkyDock's agent service is busy"))
                _ = JSONRPCPeer.writeAll(client, Data((busy.json.compactText + "\n").utf8))
                close(client)
                continue
            }
            let peer = JSONRPCPeer(readFD: client, writeFD: client, label: "client-\(number)")
            lock.lock()
            peers.append(peer)
            lock.unlock()
            onConnection(peer)
            peer.start()
        }
    }
}

// MARK: - Client

public enum DaemonConnectionError: Error, CustomStringConvertible {
    case notRunning
    case failed(String)

    public var description: String {
        switch self {
        case .notRunning: return "SkyDock's agent service isn't running. Turn it on in SkyDock: Settings → AI → Agents."
        case let .failed(message): return message
        }
    }
}

/// A connection to the daemon, for the app (long-lived, with events) and the CLI.
public final class DaemonConnection: @unchecked Sendable {
    public let peer: JSONRPCPeer

    private init(peer: JSONRPCPeer) {
        self.peer = peer
    }

    /// Connects to the daemon's socket. Set the peer's handlers before calling `start()`.
    public static func connect(path: String = SkyDockHome.socketPath(), label: String = "daemon",
                               handlerQueue: DispatchQueue? = nil) throws -> DaemonConnection {
        let fd = socket(AF_UNIX, UnixSocket.streamType, 0)
        guard fd >= 0 else { throw DaemonConnectionError.failed("socket() failed") }
        UnixSocket.disableSigPipe(fd)
        var addr: sockaddr_un
        do { addr = try UnixSocket.makeAddress(path) } catch {
            sysClose(fd)
            throw DaemonConnectionError.failed("\(error)")
        }
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Foundation.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            sysClose(fd)
            if code == ENOENT || code == ECONNREFUSED { throw DaemonConnectionError.notRunning }
            throw DaemonConnectionError.failed("connect() failed: \(String(cString: strerror(code)))")
        }
        let peer = JSONRPCPeer(readFD: fd, writeFD: fd, label: label, handlerQueue: handlerQueue)
        return DaemonConnection(peer: peer)
    }

    public func start() { peer.start() }

    /// A blocking call, for the CLI. Never call it on the peer's handler queue.
    public func call(_ method: String, _ params: JSONValue? = nil, timeout: TimeInterval = 30) throws -> JSONValue {
        try peer.callSync(method, params: params, timeout: timeout)
    }

    public func close() { peer.close() }

    /// Connects, sends one request and disconnects.
    public static func oneShot(_ method: String, _ params: JSONValue? = nil, timeout: TimeInterval = 30,
                               path: String = SkyDockHome.socketPath()) throws -> JSONValue {
        let connection = try connect(path: path, label: "cli")
        connection.start()
        defer { connection.close() }
        return try connection.call(method, params, timeout: timeout)
    }
}

/// `close(2)`, callable where a type's own `close()` method would shadow it.
@discardableResult
func sysClose(_ fd: Int32) -> Int32 {
    #if canImport(Darwin)
    return Darwin.close(fd)
    #else
    return Glibc.close(fd)
    #endif
}
