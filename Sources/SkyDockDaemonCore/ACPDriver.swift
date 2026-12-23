import Foundation
import SkyDockKit

/// All of the daemon's state lives on one serial queue. Connections, the socket server and
/// timers hop onto it; async flows (`await`) hop back with `DaemonQueue.run`.
public enum DaemonQueue {
    public static let state = DispatchQueue(label: "app.skydock.daemon.state", qos: .userInitiated)

    /// Runs `body` on the state queue and returns its result.
    @discardableResult
    public static func run<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            state.async { continuation.resume(with: Result { try body() }) }
        }
    }

    @discardableResult
    public static func run<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            state.async { continuation.resume(returning: body()) }
        }
    }
}

public enum AgentError: Error, CustomStringConvertible, Equatable {
    case notInstalled(provider: AgentProvider, hint: String)
    case needsSignIn(provider: AgentProvider, hint: String)
    case startFailed(String)
    case unknownFlag(String)
    case protocolError(String)
    case busy
    case notFound(String)
    case invalid(String)

    public var description: String {
        switch self {
        case let .notInstalled(provider, hint):
            return "\(provider.agentName) isn't installed. \(hint)"
        case let .needsSignIn(provider, hint):
            return "\(provider.displayName) needs you to sign in. \(hint)"
        case let .startFailed(message), let .unknownFlag(message), let .protocolError(message), let .invalid(message):
            return message
        case .busy:
            return "This chat is still answering. Wait for it to finish or stop it first."
        case let .notFound(what):
            return "\(what) doesn't exist (any more)."
        }
    }
}

/// Receives what an agent sends. Always called on `DaemonQueue.state`.
protocol ACPConnectionDelegate: AnyObject {
    func connection(_ connection: ACPConnection, didSend update: ACP.Update, sessionID: String)
    func connection(_ connection: ACPConnection, requestsPermission params: JSONValue, sessionID: String,
                    reply: @escaping (JSONValue) -> Void)
    func connectionDidClose(_ connection: ACPConnection, stderr: String)
}

/// One running agent (one process), which may host several sessions.
final class ACPConnection: @unchecked Sendable {
    let id = UUID().uuidString.lowercased()
    let provider: AgentProvider
    /// The folder the agent was started in; file access it asks SkyDock for stays inside it.
    let workspace: String
    let process: AgentProcess
    let peer: JSONRPCPeer
    private(set) var info = ACP.AgentInfo()
    weak var delegate: ACPConnectionDelegate?
    let apiKey: String?
    private let profile: ProviderProfile

    // State-queue only.
    var activeTurns = 0
    var lastActivity = Date()
    var sessions = Set<String>()
    /// Files the person attached, which the agent may read even outside the folder: per ACP
    /// session, as real paths, so one chat's attachment isn't readable from another chat that
    /// shares this agent.
    var extraReadablePaths: [String: Set<String>] = [:]
    /// Sessions whose history the agent is replaying (`session/load`): their updates are
    /// already in the database.
    var replaying = Set<String>()

    private init(provider: AgentProvider, workspace: String, process: AgentProcess, peer: JSONRPCPeer, apiKey: String?) {
        self.provider = provider
        self.workspace = workspace
        self.process = process
        self.peer = peer
        self.apiKey = apiKey
        self.profile = ProviderCatalog.profile(for: provider)
    }

    var isAlive: Bool { process.isRunning && !peer.isClosed }

    /// Starts the agent and completes the ACP handshake.
    /// With `signIn` (an `authenticate` request), signs in straight after the handshake when the
    /// agent offers that method: on SkyDock's models, Codex and Gemini CLI must not fall back to
    /// a sign-in of their own.
    static func launch(provider: AgentProvider, workspace: String, command: [String], environment: [String: String],
                       apiKey: String?, signIn: JSONValue? = nil, delegate: ACPConnectionDelegate?) async throws -> ACPConnection {
        let process: AgentProcess
        do {
            process = try AgentProcess.spawn(command, environment: environment, cwd: workspace)
        } catch {
            throw AgentError.startFailed("\(error)")
        }
        let peer = JSONRPCPeer(readFD: process.stdoutFD, writeFD: process.stdinFD, label: "\(provider.rawValue)-\(process.pid)")
        let connection = ACPConnection(provider: provider, workspace: workspace, process: process, peer: peer, apiKey: apiKey)
        connection.delegate = delegate
        connection.installHandlers()
        peer.start()
        process.onExit { [weak connection] _ in connection?.peer.close() }
        do {
            let result = try await peer.call(ACP.Method.initialize, params: ACP.initializeParams(version: SkyDockInfo.version),
                                             timeout: 45)
            connection.info = ACP.AgentInfo(initializeResult: result)
        } catch {
            // Give stderr a moment to arrive if the agent quit straight away.
            try? await Task.sleep(nanoseconds: 300_000_000)
            let stderr = process.stderrTail
            process.terminate(grace: 1)
            if ProviderProfile.looksLikeUnknownFlag(stderr) { throw AgentError.unknownFlag(stderr) }
            let detail = stderr.split(separator: "\n").suffix(3).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            throw AgentError.startFailed("\(provider.agentName) didn't start: \(detail.isEmpty ? "\(error)" : detail)")
        }
        if let signIn, let methodID = signIn["methodId"]?.stringValue,
           connection.info.authMethods.contains(where: { $0.id == methodID }) {
            do {
                _ = try await peer.call(ACP.Method.authenticate, params: signIn, timeout: 60)
            } catch {
                process.terminate(grace: 1)
                throw AgentError.needsSignIn(provider: provider, hint: "\(provider.agentName) didn't accept SkyDock's models: \(error)")
            }
        }
        return connection
    }

    private func installHandlers() {
        peer.onNotification = { [weak self] method, params in
            guard let self, method == ACP.Method.sessionUpdate, let params,
                  let sessionID = params["sessionId"]?.stringValue, let update = params["update"] else { return }
            let normalized = ACP.normalize(update: update)
            DaemonQueue.state.async {
                self.lastActivity = Date()
                guard !self.replaying.contains(sessionID) else { return }
                self.delegate?.connection(self, didSend: normalized, sessionID: sessionID)
            }
        }
        peer.onRequest = { [weak self] method, params, reply in
            guard let self else { reply(.failure(.internalError("Gone"))); return }
            let params = params ?? [:]
            switch method {
            case ACP.Method.requestPermission:
                let sessionID = params["sessionId"]?.stringValue ?? ""
                DaemonQueue.state.async {
                    self.lastActivity = Date()
                    guard let delegate = self.delegate else {
                        reply(.success(ACP.permissionResponse(optionID: nil)))
                        return
                    }
                    delegate.connection(self, requestsPermission: params, sessionID: sessionID) { reply(.success($0)) }
                }
            case ACP.Method.readTextFile:
                reply(self.readTextFile(params))
            case ACP.Method.writeTextFile:
                reply(self.writeTextFile(params))
            default:
                reply(.failure(.methodNotFound(method)))
            }
        }
        peer.onClose = { [weak self] in
            guard let self else { return }
            let stderr = self.process.stderrTail
            self.process.terminate(grace: 2)
            DaemonQueue.state.async { self.delegate?.connectionDidClose(self, stderr: stderr) }
        }
        peer.onUnparsableLine = { _ in }
    }

    // MARK: File access the agent asks for

    static let maxReadBytes = 4 * 1_048_576
    static let maxWriteBytes = 16 * 1_048_576

    /// Lets a session read a file the person attached (state queue).
    func allowReading(_ path: String, sessionID: String) {
        guard let real = Self.realPath(of: path, directory: false) else { return }
        extraReadablePaths[sessionID, default: []].insert(real)
    }

    /// The path the system has for an open file: symlinks and `..` resolved, as it was opened.
    static func realPath(fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else { return nil }
        return String(cString: buffer)
    }

    static func realPath(of path: String, directory: Bool) -> String? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (directory ? O_DIRECTORY : 0))
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        return realPath(fd: fd)
    }

    /// The folder as the system names it, for comparing with `realPath(fd:)`.
    static func realWorkspace(_ workspace: String) -> String {
        realPath(of: workspace, directory: true) ?? WorkspacePolicy.resolved(workspace)
    }

    func readTextFile(_ params: JSONValue) -> Result<JSONValue, JSONRPCError> {
        let sessionID = params["sessionId"]?.stringValue ?? ""
        let extras = DaemonQueue.state.sync { extraReadablePaths[sessionID] ?? [] }
        return Self.readTextFile(params, workspace: workspace, extras: extras)
    }

    func writeTextFile(_ params: JSONValue) -> Result<JSONValue, JSONRPCError> {
        Self.writeTextFile(params, workspace: workspace)
    }

    /// Reads a file for the agent. The check is made on the file actually opened, so a symlink
    /// swapped in after the check can't point the read outside the folder, and only regular
    /// files are read (a FIFO or device would hang or never end). `extras`: real paths of
    /// attached files outside the folder.
    static func readTextFile(_ params: JSONValue, workspace: String, extras: Set<String>) -> Result<JSONValue, JSONRPCError> {
        guard let path = params["path"]?.stringValue, path.hasPrefix("/") else {
            return .failure(.invalidParams("path must be absolute"))
        }
        let refused = JSONRPCError(code: JSONRPCError.invalidParamsCode,
                                   message: "SkyDock only shares files inside \(workspace) with this agent")
        guard WorkspacePolicy.contains(root: workspace, path: path) || !extras.isEmpty else { return .failure(refused) }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return .failure(JSONRPCError(code: JSONRPCError.resourceNotFoundCode, message: "Can't read \(path)"))
        }
        defer { close(fd) }
        guard let real = realPath(fd: fd),
              WorkspacePolicy.contains(root: realWorkspace(workspace), path: real) || extras.contains(real) else {
            return .failure(refused)
        }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return .failure(JSONRPCError(code: JSONRPCError.invalidParamsCode, message: "\(path) isn't a regular file"))
        }
        guard info.st_size <= maxReadBytes else {
            return .failure(JSONRPCError(code: JSONRPCError.invalidParamsCode,
                                         message: "\(path) is over \(maxReadBytes / 1_048_576) MB; read it in parts with a tool"))
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: maxReadBytes) ?? Data() else {
            return .failure(JSONRPCError(code: JSONRPCError.resourceNotFoundCode, message: "Can't read \(path)"))
        }
        var text = String(decoding: data, as: UTF8.self)
        let line = params["line"]?.intValue
        let limit = params["limit"]?.intValue
        if line != nil || limit != nil {
            let lines = text.components(separatedBy: "\n")
            let start = max(0, (line ?? 1) - 1)
            let end = limit.map { min(lines.count, start + max(0, $0)) } ?? lines.count
            text = start < lines.count ? lines[start..<end].joined(separator: "\n") : ""
        }
        return .success(["content": .string(text)])
    }

    /// Writes a file for the agent: into a temporary file in the target's folder, then renamed
    /// over the target, all relative to the folder as opened (and checked), so a folder or
    /// symlink swapped in meanwhile can't redirect the write outside the workspace. The file
    /// keeps its permissions.
    static func writeTextFile(_ params: JSONValue, workspace: String) -> Result<JSONValue, JSONRPCError> {
        guard let path = params["path"]?.stringValue, path.hasPrefix("/"),
              let content = params["content"]?.stringValue else {
            return .failure(.invalidParams("path (absolute) and content are required"))
        }
        let refused = JSONRPCError(code: JSONRPCError.invalidParamsCode,
                                   message: "SkyDock only lets this agent write inside \(workspace)")
        guard WorkspacePolicy.contains(root: workspace, path: path) else { return .failure(refused) }
        let data = Data(content.utf8)
        guard data.count <= maxWriteBytes else {
            return .failure(.invalidParams("content is over \(maxWriteBytes / 1_048_576) MB"))
        }
        // Write where a symlink inside the folder points, not over the link itself.
        let target = WorkspacePolicy.resolved(path)
        let folder = (target as NSString).deletingLastPathComponent
        let name = (target as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return .failure(.invalidParams("path must name a file")) }
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        } catch {
            return .failure(.internalError("Couldn't create \(folder): \(error.localizedDescription)"))
        }
        let dirFD = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dirFD >= 0 else { return .failure(.internalError("Couldn't open \(folder)")) }
        defer { close(dirFD) }
        guard let realFolder = realPath(fd: dirFD), WorkspacePolicy.contains(root: realWorkspace(workspace), path: realFolder) else {
            return .failure(refused)
        }
        var existing = stat()
        let mode: mode_t = fstatat(dirFD, name, &existing, AT_SYMLINK_NOFOLLOW) == 0 && (existing.st_mode & S_IFMT) == S_IFREG
            ? existing.st_mode & 0o7777 : 0o644
        let temporary = ".\(name).skydock-\(UUID().uuidString.prefix(8)).tmp"
        let fd = openat(dirFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { return .failure(.internalError("Couldn't write \(path): \(String(cString: strerror(errno)))")) }
        var failed = false
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    failed = true
                    return
                }
                offset += written
            }
        }
        if !failed { failed = fsync(fd) != 0 }
        fchmod(fd, mode)
        close(fd)
        guard !failed, renameat(dirFD, temporary, dirFD, name) == 0 else {
            let reason = String(cString: strerror(errno))
            unlinkat(dirFD, temporary, 0)
            return .failure(.internalError("Couldn't write \(path): \(reason)"))
        }
        return .success([:])
    }

    // MARK: Sessions

    /// Calls `method`; when the agent says it needs a sign-in, signs in with the saved API key
    /// (if the agent accepts one) and tries once more.
    private func callWithSignIn(_ method: String, _ params: JSONValue, timeout: TimeInterval) async throws -> JSONValue {
        do {
            return try await peer.call(method, params: params, timeout: timeout)
        } catch let error as JSONRPCError where error.code == JSONRPCError.authRequiredCode
                    || (provider == .gemini && ProviderProfile.looksLikeRetiredSignIn(error.message)) {
            guard let methodID = profile.authMethod(from: info.authMethods, hasAPIKey: apiKey != nil) else {
                throw AgentError.needsSignIn(provider: provider, hint: profile.signInHint)
            }
            do {
                _ = try await peer.call(ACP.Method.authenticate,
                                        params: profile.authenticateParams(methodID: methodID, apiKey: apiKey), timeout: 60)
            } catch {
                throw AgentError.needsSignIn(provider: provider, hint: "The saved API key was refused. \(profile.signInHint)")
            }
            return try await peer.call(method, params: params, timeout: timeout)
        } catch let error as JSONRPCError {
            throw AgentError.protocolError("\(provider.agentName): \(error)")
        }
    }

    func newSession(mcpServers: [ACP.ResolvedMCPServer]) async throws -> ACP.SessionSetup {
        let params = ACP.newSessionParams(cwd: workspace, mcpServers: ACP.mcpServersJSON(mcpServers, agent: info))
        let result = try await callWithSignIn(ACP.Method.sessionNew, params, timeout: 90)
        let setup = ACP.SessionSetup(result: result, unrestricted: profile.unrestrictedModes)
        guard let sessionID = setup.sessionID else { throw AgentError.protocolError("The agent didn't return a session id") }
        await DaemonQueue.run { self.sessions.insert(sessionID) }
        return setup
    }

    /// Reattaches to a session the agent knows: `session/resume` (no replay) when offered,
    /// else `session/load` (replays history, which SkyDock already has, so it's ignored).
    func reattach(sessionID: String, mcpServers: [ACP.ResolvedMCPServer]) async throws -> ACP.SessionSetup {
        let params = ACP.loadSessionParams(sessionID: sessionID, cwd: workspace,
                                           mcpServers: ACP.mcpServersJSON(mcpServers, agent: info))
        let method: String
        if info.canResume { method = ACP.Method.sessionResume }
        else if info.loadSession { method = ACP.Method.sessionLoad }
        else { throw AgentError.invalid("can't reattach") }
        await DaemonQueue.run { self.replaying.insert(sessionID) }
        defer { DaemonQueue.state.async { self.replaying.remove(sessionID) } }
        let result = try await callWithSignIn(method, params, timeout: 90)
        var setup = ACP.SessionSetup(result: result, unrestricted: profile.unrestrictedModes)
        setup.sessionID = sessionID
        await DaemonQueue.run { self.sessions.insert(sessionID) }
        return setup
    }

    var canReattach: Bool { info.canResume || info.loadSession }

    func fork(sessionID: String, mcpServers: [ACP.ResolvedMCPServer]) async throws -> ACP.SessionSetup {
        let params = ACP.loadSessionParams(sessionID: sessionID, cwd: workspace,
                                           mcpServers: ACP.mcpServersJSON(mcpServers, agent: info))
        let result = try await callWithSignIn(ACP.Method.sessionFork, params, timeout: 60)
        let setup = ACP.SessionSetup(result: result, unrestricted: profile.unrestrictedModes)
        guard let newID = setup.sessionID else { throw AgentError.protocolError("The agent didn't return the fork's id") }
        await DaemonQueue.run { self.sessions.insert(newID) }
        return setup
    }

    /// Sends a prompt and waits for the turn to end. Returns the stop reason.
    func prompt(sessionID: String, blocks: [JSONValue]) async throws -> String {
        let result = try await callWithSignIn(ACP.Method.sessionPrompt, ACP.promptParams(sessionID: sessionID, blocks: blocks),
                                              timeout: 24 * 3600)
        return ACP.stopReason(result)
    }

    func cancel(sessionID: String) {
        peer.notify(ACP.Method.sessionCancel, params: ["sessionId": .string(sessionID)])
    }

    func setMode(sessionID: String, modeID: String, configOptionID: String?) async throws {
        if let configOptionID {
            _ = try await peer.call(ACP.Method.sessionSetConfigOption,
                                    params: ["sessionId": .string(sessionID), "configId": .string(configOptionID),
                                             "value": .string(modeID)], timeout: 20)
        } else {
            _ = try await peer.call(ACP.Method.sessionSetMode,
                                    params: ["sessionId": .string(sessionID), "modeId": .string(modeID)], timeout: 20)
        }
    }

    func setModel(sessionID: String, modelID: String, configOptionID: String?) async throws {
        if let configOptionID {
            _ = try await peer.call(ACP.Method.sessionSetConfigOption,
                                    params: ["sessionId": .string(sessionID), "configId": .string(configOptionID),
                                             "value": .string(modelID)], timeout: 20)
        } else {
            _ = try await peer.call(ACP.Method.sessionSetModel,
                                    params: ["sessionId": .string(sessionID), "modelId": .string(modelID)], timeout: 20)
        }
    }

    /// Asks the agent to forget a session; best effort.
    func delete(sessionID: String) async {
        if info.canDelete {
            _ = try? await peer.call(ACP.Method.sessionDelete, params: ["sessionId": .string(sessionID)], timeout: 10)
        } else if info.canClose {
            _ = try? await peer.call(ACP.Method.sessionClose, params: ["sessionId": .string(sessionID)], timeout: 10)
        }
        await DaemonQueue.run {
            self.sessions.remove(sessionID)
            self.extraReadablePaths[sessionID] = nil
        }
    }

    func closeSession(_ sessionID: String) async {
        if info.canClose {
            _ = try? await peer.call(ACP.Method.sessionClose, params: ["sessionId": .string(sessionID)], timeout: 10)
        }
    }

    func shutdown() {
        peer.close()
        process.terminate(grace: 3)
    }
}

/// What an agent process is for: people's chats and automations may sign in differently
/// (a subscription for chats, an API key for unattended runs), so they never share a process.
enum AgentPurpose: String, Sendable {
    case chat
    case automation
}

/// Keeps one warm agent per (provider, purpose, folder) and stops agents that have been idle
/// for `idleLimit` (15 minutes). State-queue only.
final class ProcessPool: @unchecked Sendable {
    let idleLimit: TimeInterval
    private(set) var connections: [String: ACPConnection] = [:]
    private var launching: [String: Task<ACPConnection, Error>] = [:]
    /// Resolves the command and environment for a provider. Throws `AgentError.notInstalled`.
    var launchSpec: ((AgentProvider, AgentPurpose) throws -> AgentLaunchSpec)?
    weak var delegate: ACPConnectionDelegate?

    init(idleLimit: TimeInterval = 15 * 60) {
        self.idleLimit = idleLimit
    }

    static func key(_ provider: AgentProvider, _ purpose: AgentPurpose, _ workspace: String) -> String {
        "\(provider.rawValue)|\(purpose.rawValue)|\(workspace)"
    }

    var count: Int { connections.values.filter(\.isAlive).count }

    /// The running agent for this provider and folder, started if needed. Call from any context.
    func connection(provider: AgentProvider, workspace: String, purpose: AgentPurpose = .chat) async throws -> ACPConnection {
        let key = Self.key(provider, purpose, workspace)
        let task: Task<ACPConnection, Error> = try await DaemonQueue.run {
            if let existing = self.connections[key], existing.isAlive {
                return Task { existing }
            }
            if let pending = self.launching[key] { return pending }
            guard let launchSpec = self.launchSpec else { throw AgentError.startFailed("No launcher") }
            let spec = try launchSpec(provider, purpose)
            let delegate = self.delegate
            let task = Task<ACPConnection, Error> {
                do {
                    return try await ACPConnection.launch(provider: provider, workspace: workspace, command: spec.command,
                                                          environment: spec.environment, apiKey: spec.apiKey, signIn: spec.signIn,
                                                          delegate: delegate)
                } catch AgentError.unknownFlag(let stderr) {
                    // An older CLI that doesn't know the flag: try its earlier name.
                    guard let legacy = spec.legacy else { throw AgentError.startFailed(stderr) }
                    return try await ACPConnection.launch(provider: provider, workspace: workspace, command: legacy,
                                                          environment: spec.environment, apiKey: spec.apiKey, signIn: spec.signIn,
                                                          delegate: delegate)
                }
            }
            self.launching[key] = task
            return task
        }
        do {
            let connection = try await task.value
            await DaemonQueue.run {
                self.launching[key] = nil
                self.connections[key] = connection
            }
            return connection
        } catch {
            await DaemonQueue.run { self.launching[key] = nil }
            throw error
        }
    }

    func remove(_ connection: ACPConnection) {
        connections = connections.filter { $0.value !== connection }
    }

    /// Stops agents with nothing to do for longer than `idleLimit`. Returns the ones stopped.
    @discardableResult
    func reap(now: Date = Date(), busy: (ACPConnection) -> Bool) -> [ACPConnection] {
        var stopped: [ACPConnection] = []
        for (key, connection) in connections {
            if !connection.isAlive {
                connections[key] = nil
                continue
            }
            guard connection.activeTurns == 0, !busy(connection),
                  now.timeIntervalSince(connection.lastActivity) > idleLimit else { continue }
            connections[key] = nil
            stopped.append(connection)
            let sessions = connection.sessions
            Task {
                for session in sessions { await connection.closeSession(session) }
                connection.shutdown()
            }
        }
        return stopped
    }

    /// Stops a provider's idle agents (after its API key changed); busy ones finish first and
    /// are replaced when they next go idle and get reaped.
    func restartIdle(provider: AgentProvider) {
        for (key, connection) in connections where connection.provider == provider && connection.activeTurns == 0 {
            connections[key] = nil
            connection.shutdown()
        }
    }

    func shutdownAll() {
        for connection in connections.values { connection.shutdown() }
        connections.removeAll()
        for task in launching.values { task.cancel() }
        launching.removeAll()
    }
}
