import CryptoKit
import Foundation
import SkyDockKit

/// Installs the ACP adapters SkyDock runs (Claude's, Codex's and the Gemini CLI) at the versions
/// this release was tested with, and the Node.js they run on when the Mac has none that works.
///
/// Under `~/.skydock`:
///
///     adapters/<provider>/<version>/node_modules/…   one folder per installed version
///     adapters/<provider>/current                      the version in use
///     runtime/node-v<version>-darwin-<arch>/           Node.js, when SkyDock had to download it
///     logs/adapters.log                                what installs printed
///
/// An install goes into a staging folder and is checked before it replaces the version in use,
/// so a failed or interrupted install never breaks a working adapter. Installs run one at a time.
final class AdapterManager: @unchecked Sendable {
    struct Installed: Equatable {
        let version: String
        /// The adapter's entry script, run with Node.js.
        let script: String
    }

    struct NodeRuntime: Equatable {
        let node: String
        /// npm's entry script, when this Node.js has npm.
        let npmCLI: String?
        let major: Int
        /// SkyDock downloaded it.
        let managed: Bool
    }

    enum InstallError: Error, CustomStringConvertible {
        case notIncluded(AgentProvider)
        case noNode(String)
        case download(String)
        case npm(String)
        case verify(String)

        var description: String {
            switch self {
            case let .notIncluded(provider):
                return "This build of SkyDock doesn't include \(provider.agentName). Install it yourself, then check again."
            case let .noNode(message), let .download(message), let .npm(message), let .verify(message):
                return message
            }
        }
    }

    let adaptersDirectory: String
    let runtimeDirectory: String
    let logPath: String
    /// `Resources/Adapters`: the tested version and lockfile of each adapter (nil: none in this build).
    let manifestsDirectory: String?
    private let environment: EnvironmentResolver
    private let overrides: [String: String]
    private let queue = DispatchQueue(label: "app.skydock.adapters", qos: .utility)
    private let lock = NSLock()
    private var states: [AgentProvider: (state: AdapterStatus.State, detail: String?, at: Date)] = [:]
    private var cachedNode: NodeRuntime??
    private var tested: [AgentProvider: String?] = [:]

    /// Called on `DaemonQueue.state` when an adapter's install state changes; `finished` after an install.
    var onChange: ((AgentProvider, _ finished: Bool) -> Void)?
    /// Whether the provider has agents running (state queue): the version they run is kept until they stop.
    var isRunning: ((AgentProvider) -> Bool)?
    /// How long an install may take before it's stopped.
    var installTimeout: TimeInterval = 20 * 60

    init(home: String, environment base: [String: String], resolver: EnvironmentResolver, manifestsDirectory: String?) {
        adaptersDirectory = SkyDockHome.adaptersDirectory(environment: base, home: home)
        runtimeDirectory = SkyDockHome.runtimeDirectory(environment: base, home: home)
        logPath = SkyDockHome.logsDirectory(environment: base, home: home) + "/adapters.log"
        environment = resolver
        overrides = base
        if let explicit = base["SKYDOCK_ADAPTERS_DIR"] {
            self.manifestsDirectory = explicit.isEmpty ? nil : explicit
        } else {
            self.manifestsDirectory = manifestsDirectory
        }
    }

    /// The `Adapters` folder of the app bundle `executable` is in (`Contents/MacOS/skydockd` →
    /// `Contents/Resources/Adapters`), or, for a development build, of the source tree it was built in.
    static func findManifests(near executable: String) -> String? {
        var folder = URL(fileURLWithPath: executable).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = folder.appendingPathComponent("Resources/Adapters")
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("claude/package.json").path) {
                return candidate.path
            }
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path { break }
            folder = parent
        }
        return nil
    }

    // MARK: State

    /// The version this release was tested with (nil: SkyDock doesn't install this provider's agent).
    func testedVersion(_ provider: AgentProvider) -> String? {
        lock.lock()
        if let known = tested[provider] { lock.unlock(); return known }
        lock.unlock()
        var version: String?
        if let adapter = AdapterCatalog.adapter(for: provider), let manifests = manifestsDirectory,
           let data = FileManager.default.contents(atPath: "\(manifests)/\(provider.rawValue)/package.json"),
           let json = try? JSONParser.parse(String(decoding: data, as: UTF8.self)) {
            version = AdapterCatalog.pinnedVersion(manifest: json, package: adapter.package)
        }
        lock.lock()
        tested[provider] = version
        lock.unlock()
        return version
    }

    /// The installed adapter, when its files are all there.
    func installed(_ provider: AgentProvider) -> Installed? {
        guard let adapter = AdapterCatalog.adapter(for: provider) else { return nil }
        let folder = "\(adaptersDirectory)/\(provider.rawValue)"
        guard let text = try? String(contentsOfFile: folder + "/current", encoding: .utf8) else { return nil }
        let version = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSafeName(version) else { return nil }
        let package = "\(folder)/\(version)/node_modules/\(adapter.package)"
        guard let data = FileManager.default.contents(atPath: package + "/package.json"),
              let json = try? JSONParser.parse(String(decoding: data, as: UTF8.self)),
              json["version"]?.stringValue == version,
              let script = AdapterCatalog.binScript(packageJSON: json, bin: adapter.bin),
              FileManager.default.fileExists(atPath: package + "/" + script) else { return nil }
        return Installed(version: version, script: package + "/" + script)
    }

    func state(_ provider: AgentProvider) -> (state: AdapterStatus.State, detail: String?, at: Date?) {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = states[provider] else { return (.idle, nil, nil) }
        return (entry.state, entry.detail, entry.at)
    }

    func status(_ provider: AgentProvider, source: AdapterStatus.Source?) -> AdapterStatus {
        let tested = testedVersion(provider)
        let current = state(provider)
        return AdapterStatus(source: source, installedVersion: installed(provider)?.version, testedVersion: tested,
                             state: current.state, detail: current.detail,
                             size: tested == nil ? nil : AdapterCatalog.adapter(for: provider)?.approximateSize)
    }

    private func setState(_ provider: AgentProvider, _ state: AdapterStatus.State, _ detail: String?, finished: Bool = false) {
        lock.lock()
        states[provider] = (state, detail, Date())
        lock.unlock()
        DaemonQueue.state.async { self.onChange?(provider, finished) }
    }

    /// The command that runs SkyDock's adapter: `[node, script, args…]`, and the folder to put
    /// first on `PATH` so the agent's own `node` calls find the same Node.js.
    func launchCommand(for provider: AgentProvider) -> (command: [String], pathEntry: String)? {
        guard let adapter = AdapterCatalog.adapter(for: provider), let installed = installed(provider),
              let node = node(), node.major >= adapter.minimumNodeMajor else { return nil }
        return ([node.node, installed.script] + adapter.arguments, (node.node as NSString).deletingLastPathComponent)
    }

    // MARK: Installing

    /// Installs the provider's adapter when it's missing or not the tested version (or always,
    /// with `force`). Waits for installs already queued.
    @discardableResult
    func install(_ provider: AgentProvider, force: Bool = false) async throws -> Installed {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try self.installNow(provider, force: force) })
            }
        }
    }

    /// Queues installs for the providers that need one; returns at once.
    func ensure(_ providers: [AgentProvider]) {
        for provider in providers {
            guard testedVersion(provider) != nil, !isCurrent(provider), state(provider).state != .installing else { continue }
            queue.async { _ = try? self.installNow(provider, force: false) }
        }
    }

    /// Removes versions nothing uses any more, unfinished installs, and older Node.js downloads.
    func prune() {
        queue.async {
            _ = self.node()
            for provider in AgentProvider.allCases { self.pruneVersions(provider) }
            self.pruneRuntimes()
        }
    }

    /// The lockfile's hash marks an install: a lockfile-only change (a security fix deep in the
    /// tree, with the same top-level version) reinstalls too.
    static let lockHashFile = ".skydock-lock-sha256"

    func manifestLockHash(_ provider: AgentProvider) -> String? {
        guard let manifests = manifestsDirectory else { return nil }
        return try? Self.sha256(of: URL(fileURLWithPath: "\(manifests)/\(provider.rawValue)/package-lock.json"))
    }

    /// True when the tested version is installed from the lockfile that ships with this SkyDock.
    func isCurrent(_ provider: AgentProvider) -> Bool {
        guard let tested = testedVersion(provider), let current = installed(provider), current.version == tested else {
            return false
        }
        guard let wanted = manifestLockHash(provider) else { return true }
        let marker = "\(adaptersDirectory)/\(provider.rawValue)/\(current.version)/\(Self.lockHashFile)"
        let have = (try? String(contentsOfFile: marker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return have == wanted
    }

    private func installNow(_ provider: AgentProvider, force: Bool) throws -> Installed {
        guard let adapter = AdapterCatalog.adapter(for: provider), let manifests = manifestsDirectory,
              let version = testedVersion(provider) else {
            throw InstallError.notIncluded(provider)
        }
        if !force, isCurrent(provider), let current = installed(provider), current.version == version {
            if state(provider).state != .idle { setState(provider, .idle, nil) }
            return current
        }
        setState(provider, .installing, "Getting Node.js ready")
        do {
            let node = try ensureNode(minimumMajor: adapter.minimumNodeMajor)
            setState(provider, .installing, "Downloading \(provider.agentName) \(version) (about \(adapter.approximateSize))")
            let result = try installPackage(provider, adapter: adapter, version: version, manifests: manifests, node: node)
            setState(provider, .idle, nil, finished: true)
            pruneVersions(provider)
            log("Installed \(adapter.package)@\(version) for \(provider.rawValue)")
            return result
        } catch {
            let message = (error as? InstallError)?.description ?? "\(error)"
            log("Install of \(adapter.package)@\(version) failed: \(message)")
            setState(provider, .failed, message)
            throw error
        }
    }

    private func installPackage(_ provider: AgentProvider, adapter: ManagedAdapter, version: String, manifests: String,
                                node: NodeRuntime) throws -> Installed {
        let fm = FileManager.default
        guard let npm = node.npmCLI else {
            throw InstallError.noNode("The Node.js at \(node.node) has no npm. Reinstall Node.js, then try again.")
        }
        let folder = "\(adaptersDirectory)/\(provider.rawValue)"
        let staging = "\(folder)/.install-\(UUID().uuidString.prefix(8))"
        try fm.createDirectory(atPath: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var keepStaging = false
        defer { if !keepStaging { try? fm.removeItem(atPath: staging) } }
        for file in ["package.json", "package-lock.json"] {
            try fm.copyItem(atPath: "\(manifests)/\(provider.rawValue)/\(file)", toPath: "\(staging)/\(file)")
        }

        // Exactly the locked tree, every package checked against its integrity hash, and no
        // install scripts: nothing from the registry runs while installing. Nothing inherited
        // may change how node or npm run (NODE_OPTIONS can load code; npm_config_* can turn
        // the flags below back off).
        var env = environment.environment().filter { key, _ in
            let lower = key.lowercased()
            return !lower.hasPrefix("npm_config_") && !["node_options", "node_path", "npm_token"].contains(lower)
        }
        let nodeFolder = (node.node as NSString).deletingLastPathComponent
        env["PATH"] = nodeFolder + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        env["npm_config_update_notifier"] = "false"
        env["npm_config_fund"] = "false"
        env["npm_config_audit"] = "false"
        env["npm_config_cache"] = "\(adaptersDirectory)/.npm-cache"
        let argv = [node.node, npm, "ci", "--ignore-scripts", "--no-audit", "--no-fund", "--omit=dev", "--loglevel=error"]
        log("Installing \(adapter.package)@\(version) with Node.js \(node.major) (\(node.node))")
        let result = try run(argv, cwd: staging, environment: env, timeout: installTimeout)
        guard result.status == 0 else {
            throw InstallError.npm("Installing \(provider.agentName) didn't finish: \(Self.npmSummary(result.output))")
        }

        let package = "\(staging)/node_modules/\(adapter.package)"
        guard let data = fm.contents(atPath: package + "/package.json"),
              let json = try? JSONParser.parse(String(decoding: data, as: UTF8.self)),
              json["version"]?.stringValue == version,
              let script = AdapterCatalog.binScript(packageJSON: json, bin: adapter.bin),
              fm.fileExists(atPath: package + "/" + script) else {
            throw InstallError.verify("\(provider.agentName) \(version) didn't install completely. Try again.")
        }

        if let hash = try? Self.sha256(of: URL(fileURLWithPath: "\(staging)/package-lock.json")) {
            try? Data((hash + "\n").utf8).write(to: URL(fileURLWithPath: "\(staging)/\(Self.lockHashFile)"))
        }
        let target = "\(folder)/\(version)"
        if fm.fileExists(atPath: target) {
            // Reinstalling the version in use: move it aside so agents still running keep their files.
            try? fm.moveItem(atPath: target, toPath: "\(folder)/.old-\(UUID().uuidString.prefix(8))")
        }
        try fm.moveItem(atPath: staging, toPath: target)
        keepStaging = true
        try Data((version + "\n").utf8).write(to: URL(fileURLWithPath: folder + "/current"), options: .atomic)
        try? fm.removeItem(atPath: "\(adaptersDirectory)/.npm-cache")
        return Installed(version: version, script: "\(target)/node_modules/\(adapter.package)/\(script)")
    }

    private func pruneVersions(_ provider: AgentProvider) {
        let running = DaemonQueue.state.sync { isRunning?(provider) ?? false }
        let folder = "\(adaptersDirectory)/\(provider.rawValue)"
        let current = installed(provider)?.version
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return }
        // Installs run one at a time on this queue, so a staging folder here is from a service
        // that stopped mid-install. Older versions wait until no agent of this provider runs.
        for name in names where name != "current" && name != current {
            if !name.hasPrefix(".install-"), running { continue }
            try? FileManager.default.removeItem(atPath: "\(folder)/\(name)")
        }
    }

    private func pruneRuntimes() {
        let running = DaemonQueue.state.sync { AgentProvider.allCases.contains { isRunning?($0) ?? false } }
        guard !running, let names = try? FileManager.default.contentsOfDirectory(atPath: runtimeDirectory) else { return }
        let keep = AdapterCatalog.nodeFolderName(arch: Self.arch)
        for name in names where name != keep {
            try? FileManager.default.removeItem(atPath: "\(runtimeDirectory)/\(name)")
        }
    }

    // MARK: Node.js

    static var arch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x64"
        #endif
    }

    /// The Node.js adapters run with: SkyDock's download if there is one, else the newest-enough
    /// one on the login shell's `PATH`. Found once; `forgetNode()` looks again.
    func node() -> NodeRuntime? {
        lock.lock()
        if let cachedNode, cachedNode.map({ FileManager.default.isExecutableFile(atPath: $0.node) }) ?? true {
            lock.unlock()
            return cachedNode
        }
        lock.unlock()
        let found = findNode()
        lock.lock()
        cachedNode = .some(found)
        lock.unlock()
        return found
    }

    func forgetNode() {
        lock.lock()
        cachedNode = nil
        lock.unlock()
    }

    private func findNode() -> NodeRuntime? {
        if let explicit = overrides["SKYDOCK_NODE"], !explicit.isEmpty {
            return NodeRuntime(node: explicit, npmCLI: overrides["SKYDOCK_NPM_CLI"] ?? Self.npmCLI(besides: explicit),
                               major: Self.nodeMajor(explicit) ?? 0, managed: false)
        }
        let pinned = "\(runtimeDirectory)/\(AdapterCatalog.nodeFolderName(arch: Self.arch))/bin/node"
        if FileManager.default.isExecutableFile(atPath: pinned), let major = Self.nodeMajor(pinned) {
            return NodeRuntime(node: pinned, npmCLI: Self.npmCLI(besides: pinned), major: major, managed: true)
        }
        // Every `node` on PATH, in order: the first may be broken (a package manager's half-removed one).
        let minimum = AgentProvider.allCases.compactMap { AdapterCatalog.adapter(for: $0)?.minimumNodeMajor }.max() ?? 0
        for folder in environment.path.split(separator: ":") where !folder.isEmpty {
            let candidate = "\(folder)/node"
            guard FileManager.default.isExecutableFile(atPath: candidate), let major = Self.nodeMajor(candidate),
                  major >= minimum else { continue }
            return NodeRuntime(node: candidate, npmCLI: Self.npmCLI(besides: candidate) ?? npmOnPath(), major: major,
                               managed: false)
        }
        return nil
    }

    /// `node --version`'s major number, or nil when it doesn't run.
    static func nodeMajor(_ node: String) -> Int? {
        guard let result = try? runQuietly([node, "--version"], timeout: 15), result.status == 0 else { return nil }
        return AdapterCatalog.nodeMajor(result.output)
    }

    /// npm installed alongside `node` (`…/bin/node` → `…/lib/node_modules/npm/bin/npm-cli.js`).
    static func npmCLI(besides node: String) -> String? {
        let real = URL(fileURLWithPath: node).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        let script = real.appendingPathComponent("lib/node_modules/npm/bin/npm-cli.js").path
        return FileManager.default.fileExists(atPath: script) ? script : nil
    }

    private func npmOnPath() -> String? {
        guard let npm = LoginEnvironment.resolve("npm", path: environment.path) else { return nil }
        let real = URL(fileURLWithPath: npm).resolvingSymlinksInPath().path
        return real.hasSuffix(".js") ? real : nil
    }

    /// A Node.js the adapters run on, downloading SkyDock's own when the Mac has none.
    private func ensureNode(minimumMajor: Int) throws -> NodeRuntime {
        if let found = node(), found.major >= minimumMajor, found.npmCLI != nil { return found }
        try downloadNode()
        forgetNode()
        guard let found = node(), found.major >= minimumMajor, found.npmCLI != nil else {
            throw InstallError.noNode("SkyDock couldn't get Node.js \(AdapterCatalog.nodeVersion) ready. Try again.")
        }
        return found
    }

    /// Downloads the pinned Node.js from nodejs.org, checks its SHA-256 and unpacks it.
    private func downloadNode() throws {
        let arch = Self.arch
        guard let expected = AdapterCatalog.nodeChecksums[arch] else {
            throw InstallError.noNode("SkyDock has no Node.js for this Mac. Install Node.js 22 or later, then try again.")
        }
        let fm = FileManager.default
        try fm.createDirectory(atPath: runtimeDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = "\(runtimeDirectory)/.download-\(UUID().uuidString.prefix(8))"
        try fm.createDirectory(atPath: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: staging) }

        let url = AdapterCatalog.nodeArchiveURL(arch: arch)
        log("Downloading \(url.absoluteString)")
        let archive = URL(fileURLWithPath: staging + "/node.tar.gz")
        try Self.download(url, to: archive, timeout: installTimeout)
        let actual = try Self.sha256(of: archive)
        guard actual == expected else {
            throw InstallError.download("The Node.js download didn't match its checksum, so SkyDock didn't use it. Try again later.")
        }
        let unpacked = staging + "/unpacked"
        try fm.createDirectory(atPath: unpacked, withIntermediateDirectories: true)
        let tar = try Self.runQuietly(["/usr/bin/tar", "-xzf", archive.path, "-C", unpacked], timeout: 300)
        let name = AdapterCatalog.nodeFolderName(arch: arch)
        guard tar.status == 0, fm.isExecutableFile(atPath: "\(unpacked)/\(name)/bin/node") else {
            throw InstallError.download("SkyDock couldn't unpack Node.js. Try again.")
        }
        let target = "\(runtimeDirectory)/\(name)"
        try? fm.removeItem(atPath: target)
        try fm.moveItem(atPath: "\(unpacked)/\(name)", toPath: target)
        log("Node.js \(AdapterCatalog.nodeVersion) is in \(target)")
    }

    static func download(_ url: URL, to destination: URL, timeout: TimeInterval) throws {
        let done = DispatchSemaphore(value: 0)
        var outcome: Result<URL, Error> = .failure(InstallError.download("The download didn't start."))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url) { location, response, error in
            if let error {
                outcome = .failure(InstallError.download("Node.js didn't download: \(error.localizedDescription)"))
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                outcome = .failure(InstallError.download("Node.js didn't download (HTTP \(http.statusCode))."))
            } else if let location {
                do {
                    try FileManager.default.moveItem(at: location, to: destination)
                    outcome = .success(destination)
                } catch {
                    outcome = .failure(error)
                }
            }
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + timeout + 5) == .timedOut {
            task.cancel()
            throw InstallError.download("Node.js took too long to download. Try again.")
        }
        _ = try outcome.get()
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Running programs

    /// Runs a program and appends what it prints to the adapters log.
    private func run(_ argv: [String], cwd: String, environment: [String: String], timeout: TimeInterval) throws
        -> (status: Int32, output: String) {
        let result = try Self.runQuietly(argv, cwd: cwd, environment: environment, timeout: timeout)
        if !result.output.isEmpty { log(result.output.trimmingCharacters(in: .newlines)) }
        return result
    }

    static func runQuietly(_ argv: [String], cwd: String? = nil, environment: [String: String]? = nil,
                           timeout: TimeInterval) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: argv[0])
        process.arguments = Array(argv.dropFirst())
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        let output = SyncBox(Data())
        let reader = DispatchGroup()
        reader.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            output.mutate { $0 = data }
            reader.leave()
        }
        // Set before `run()`: a program that exits at once would otherwise never signal.
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            pipe.fileHandleForWriting.closeFile()
            reader.wait()
            throw error
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 5) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            _ = reader.wait(timeout: .now() + 5)
            return (-1, String(decoding: output.value, as: UTF8.self) + "\n(stopped after \(Int(timeout)) seconds)")
        }
        _ = reader.wait(timeout: .now() + 5)
        return (process.terminationStatus, String(decoding: output.value, as: UTF8.self))
    }

    /// The lines of npm's output that say what went wrong.
    static func npmSummary(_ output: String) -> String {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let errors = lines.filter { $0.hasPrefix("npm error") || $0.hasPrefix("npm ERR!") }
            .map { $0.replacingOccurrences(of: "npm error ", with: "").replacingOccurrences(of: "npm ERR! ", with: "") }
            .filter { !$0.hasPrefix("A complete log") && !$0.hasPrefix("Log files") && !$0.contains("_logs/") }
        let picked = (errors.isEmpty ? lines : errors).prefix(3).joined(separator: " ")
        if picked.lowercased().contains("enotfound") || picked.lowercased().contains("network") {
            return "SkyDock couldn't reach the npm registry. Check the internet connection, then try again."
        }
        return picked.isEmpty ? "npm stopped without saying why. See ~/.skydock/logs/adapters.log." : String(picked.prefix(400))
    }

    private static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && name.count < 64
    }

    private func log(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let text = message.split(separator: "\n", omittingEmptySubsequences: false).map { "\(stamp) \($0)" }.joined(separator: "\n") + "\n"
        guard let data = text.data(using: .utf8) else { return }
        if let handle = FileHandle(forWritingAtPath: logPath) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: logPath, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }
}
