import Darwin
import Foundation
import IOKit.pwr_mgt
import Security
import SkyDockKit

// MARK: - Secrets

/// API keys and tokens. Stored in the login Keychain, never in the database or in files, and
/// handed to an agent only as an environment variable when it starts.
public protocol SecretStore: AnyObject {
    func secret(_ name: String) -> String?
    func setSecret(_ value: String?, for name: String) throws
    func secretNames() -> [String]
}

public struct SecretStoreError: Error, CustomStringConvertible {
    public let status: OSStatus
    public var description: String {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return "Keychain: \(text)"
    }
}

/// Generic passwords under the service `app.skydock.secrets`, readable only after the Mac has
/// been unlocked once, and never synced to other devices.
public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    public static let service = SkyDockHome.keychainService
    private let lock = NSLock()
    private var cache: [String: String] = [:]

    public init() {}

    private func baseQuery(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: name]
    }

    public func secret(_ name: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[name] { return cached }
        var query = baseQuery(name)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        cache[name] = value
        return value
    }

    public func setSecret(_ value: String?, for name: String) throws {
        lock.lock()
        defer { lock.unlock() }
        cache[name] = nil
        let query = baseQuery(name)
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretStoreError(status: status) }
            return
        }
        let data = Data(value.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            add[kSecAttrLabel as String] = "SkyDock: \(name)"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SecretStoreError(status: status) }
        cache[name] = value
    }

    public func secretNames() -> [String] {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: Self.service,
                                    kSecReturnAttributes as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitAll]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    /// Removes every SkyDock secret (uninstalling).
    public static func removeAll() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(query as CFDictionary)
    }
}

/// Keeps secrets in memory only: tests and CI (`SKYDOCK_SECRETS=memory`).
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init(_ initial: [String: String] = [:]) { values = initial }

    public func secret(_ name: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[name]
    }

    public func setSecret(_ value: String?, for name: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values[name] = (value?.isEmpty ?? true) ? nil : value
    }

    public func secretNames() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return values.keys.sorted()
    }
}

/// A random token, URL-safe.
func randomToken(bytes count: Int = 32) -> String {
    var bytes = [UInt8](repeating: 0, count: count)
    if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
    }
    return Data(bytes).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

// MARK: - Sleep

/// Keeps the Mac from idle-sleeping while any agent turn or automation runs, and lets it sleep
/// again as soon as everything is idle. Counted, so overlapping runs share one assertion.
public final class SleepGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var assertion: IOPMAssertionID = 0
    /// Off in tests, so they don't hold the Mac awake.
    public var isEnabled = true

    public init() {}

    public var isPreventingSleep: Bool {
        lock.lock()
        defer { lock.unlock() }
        return assertion != 0
    }

    public func acquire() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        guard count == 1, isEnabled, assertion == 0 else { return }
        var id: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "SkyDock agents are working" as CFString, &id)
        if status == kIOReturnSuccess { assertion = id }
    }

    public func release() {
        lock.lock()
        defer { lock.unlock() }
        count = max(0, count - 1)
        guard count == 0, assertion != 0 else { return }
        IOPMAssertionRelease(assertion)
        assertion = 0
    }

    public func releaseAll() {
        lock.lock()
        defer { lock.unlock() }
        count = 0
        if assertion != 0 { IOPMAssertionRelease(assertion) }
        assertion = 0
    }
}

// MARK: - Environment

/// Captures the person's login-shell environment once and finds the agents' programs in it.
public final class EnvironmentResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: [String: String]?
    private let base: [String: String]
    private let home: String
    /// Tests pass the environment directly and skip the shell.
    private let override: [String: String]?

    public init(base: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory(),
                override: [String: String]? = nil) {
        self.base = base
        self.home = home
        self.override = override
    }

    /// The environment agents run with (captured once; `refresh()` reads it again).
    public func environment() -> [String: String] {
        lock.lock()
        if let cached { lock.unlock(); return cached }
        lock.unlock()
        let pinned = SkyDockHome.binDirectory(environment: base, home: home)
        let captured = override ?? (base["SKYDOCK_SKIP_LOGIN_SHELL"] == "1" ? nil : Self.captureLoginShell(base: base, home: home))
        var env = LoginEnvironment.merge(captured: captured, current: base, home: home, pinnedBin: pinned)
        for key in ["SKYDOCK_HOME", "SKYDOCK_DB_PATH", "SKYDOCK_DAEMON_SOCKET", "SKYDOCK_SECRETS"] {
            if let value = base[key] { env[key] = value }
        }
        lock.lock()
        cached = env
        lock.unlock()
        return env
    }

    public func refresh() {
        lock.lock()
        cached = nil
        lock.unlock()
    }

    public var path: String { environment()["PATH"] ?? "/usr/bin:/bin" }

    /// Finds the first command whose program exists: `[absolute path, args…]`.
    public func resolve(_ candidates: [[String]], path: String? = nil) -> [String]? {
        let path = path ?? self.path
        for candidate in candidates {
            guard let program = candidate.first, let resolved = LoginEnvironment.resolve(program, path: path) else { continue }
            return [resolved] + candidate.dropFirst()
        }
        return nil
    }

    static func captureLoginShell(base: [String: String], home: String) -> [String: String]? {
        let shell = base["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
        for interactive in [true, false] {
            let args = LoginEnvironment.captureArguments(shell: shell, interactive: interactive)
            if let output = runCapture(shell, args, environment: LoginEnvironment.captureEnvironment(base: base), home: home),
               let env = LoginEnvironment.parse(output) {
                return env
            }
        }
        return nil
    }

    /// Runs the shell with no terminal and a deadline: a slow or prompting rc file can't hang the daemon.
    static func runCapture(_ shell: String, _ args: [String], environment: [String: String], home: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = args
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: home)
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        // Read on another thread and handed over behind a lock: the shell may outlive the wait.
        let output = SyncBox<Data?>(nil)
        let reader = DispatchGroup()
        reader.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = out.fileHandleForReading.readDataToEndOfFile()
            output.mutate { $0 = data }
            reader.leave()
        }
        do { try process.run() } catch {
            out.fileHandleForWriting.closeFile()
            reader.wait()
            return nil
        }
        let watchdog = DispatchWorkItem {
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
        process.waitUntilExit()
        watchdog.cancel()
        _ = reader.wait(timeout: .now() + 2)
        return output.value
    }
}

// MARK: - Agent processes

/// An agent running as a child process, in its own process group so that stopping it also
/// stops everything it started (node workers, shells, test runners).
public final class AgentProcess: @unchecked Sendable {
    public let pid: pid_t
    public let stdinFD: Int32
    public let stdoutFD: Int32
    private let stderrFD: Int32
    private let lock = NSLock()
    private var stderrBuffer = Data()
    private var exitStatus: Int32?
    private var exitHandlers: [(Int32) -> Void] = []
    public let command: [String]

    public struct SpawnError: Error, CustomStringConvertible {
        public let message: String
        public var description: String { message }
    }

    private init(pid: pid_t, stdinFD: Int32, stdoutFD: Int32, stderrFD: Int32, command: [String]) {
        self.pid = pid
        self.stdinFD = stdinFD
        self.stdoutFD = stdoutFD
        self.stderrFD = stderrFD
        self.command = command
    }

    /// The interpreter a script names on its `#!` line, when that's an absolute path that doesn't
    /// exist. (`#!/usr/bin/env node` isn't checked here: env reports a missing program itself.)
    static func missingInterpreter(of program: String) -> String? {
        guard FileManager.default.fileExists(atPath: program), let handle = FileHandle(forReadingAtPath: program) else { return nil }
        defer { try? handle.close() }
        let head = handle.readData(ofLength: 512)
        guard head.starts(with: Array("#!".utf8)), let text = String(data: head, encoding: .utf8) else { return nil }
        let line = text.dropFirst(2).prefix { $0 != "\n" }
        guard let interpreter = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init),
              interpreter.hasPrefix("/") else { return nil }
        return FileManager.default.fileExists(atPath: interpreter) ? nil : interpreter
    }

    /// Starts `argv[0]` (an absolute path) in `cwd`.
    public static func spawn(_ argv: [String], environment: [String: String], cwd: String) throws -> AgentProcess {
        guard let program = argv.first, program.hasPrefix("/") else { throw SpawnError(message: "No program to start") }
        var inPipe: [Int32] = [0, 0], outPipe: [Int32] = [0, 0], errPipe: [Int32] = [0, 0]
        guard pipe(&inPipe) == 0 else { throw SpawnError(message: "pipe() failed") }
        guard pipe(&outPipe) == 0 else { close(inPipe[0]); close(inPipe[1]); throw SpawnError(message: "pipe() failed") }
        guard pipe(&errPipe) == 0 else {
            [inPipe[0], inPipe[1], outPipe[0], outPipe[1]].forEach { close($0) }
            throw SpawnError(message: "pipe() failed")
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, cwd)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own process group; no inherited descriptors; default signal handling (the daemon
        // ignores SIGPIPE, the agent's tools must not).
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in [SIGPIPE, SIGINT, SIGTERM, SIGHUP, SIGCHLD] { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)

        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            cArgs.forEach { free($0) }
            cEnv.forEach { free($0) }
        }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, program, &actions, &attributes, cArgs, cEnv)
        close(inPipe[0]); close(outPipe[1]); close(errPipe[1])
        guard rc == 0 else {
            close(inPipe[1]); close(outPipe[0]); close(errPipe[0])
            let name = (program as NSString).lastPathComponent
            if rc == ENOENT, let interpreter = missingInterpreter(of: program) {
                // A script whose interpreter moved (Node.js upgraded or removed): the kernel says ENOENT.
                throw SpawnError(message: "Couldn't start \(name): it runs with \(interpreter), which isn't there any more. "
                                 + "Reinstall \(name) (or what provides \((interpreter as NSString).lastPathComponent)), then check again.")
            }
            throw SpawnError(message: "Couldn't start \(name): \(String(cString: strerror(rc)))")
        }
        for fd in [inPipe[1], outPipe[0], errPipe[0]] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        let process = AgentProcess(pid: pid, stdinFD: inPipe[1], stdoutFD: outPipe[0], stderrFD: errPipe[0], command: argv)
        process.startStderrReader()
        process.startWaiter()
        return process
    }

    private func startStderrReader() {
        let thread = Thread { [self] in
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let n = buffer.withUnsafeMutableBytes { read(stderrFD, $0.baseAddress, $0.count) }
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                lock.lock()
                stderrBuffer.append(contentsOf: buffer[0..<n])
                if stderrBuffer.count > 64 * 1024 { stderrBuffer.removeFirst(stderrBuffer.count - 64 * 1024) }
                lock.unlock()
            }
            close(stderrFD)
        }
        thread.name = "SkyDock agent stderr \(pid)"
        thread.start()
    }

    private func startWaiter() {
        let thread = Thread { [self] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            lock.lock()
            exitStatus = code
            let handlers = exitHandlers
            exitHandlers.removeAll()
            lock.unlock()
            handlers.forEach { $0(code) }
        }
        thread.name = "SkyDock agent wait \(pid)"
        thread.start()
    }

    /// Called once with the exit status (right away if it already exited).
    public func onExit(_ handler: @escaping (Int32) -> Void) {
        lock.lock()
        if let exitStatus {
            lock.unlock()
            handler(exitStatus)
            return
        }
        exitHandlers.append(handler)
        lock.unlock()
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return exitStatus == nil
    }

    /// The last 64 KB the agent wrote to stderr, for diagnostics.
    public var stderrTail: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: stderrBuffer, as: UTF8.self)
    }

    /// How the process ended, or nil while it runs.
    public var exitedStatus: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return exitStatus
    }

    /// Asks the whole process group to stop, then kills it after `grace` seconds.
    public func terminate(grace: TimeInterval = 3) {
        guard isRunning else { return }
        kill(-pid, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) { [self] in
            if isRunning { kill(-pid, SIGKILL) }
        }
    }
}
