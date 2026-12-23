import Foundation
import SkyDockKit

/// `skydockd`: the agent hub's background service. Owns the database, the agent processes,
/// SkyDock's MCP server, A2A, and automations, so chats keep running while the app is closed
/// or restarting. The app and the CLI talk to it over `~/.skydock/daemon.sock`.
public final class Daemon: @unchecked Sendable {
    public struct Options {
        public var environment: [String: String]
        public var home: String
        /// nil: the Keychain (or memory, with `SKYDOCK_SECRETS=memory`, for tests and CI).
        public var secrets: SecretStore?
        public var preventSleep: Bool
        public var startHTTP: Bool
        /// The program agents run for SkyDock's tools over stdio: `[skydockd, "mcp-stdio"]`.
        public var bridgeCommand: [String]
        public var idleLimit: TimeInterval
        /// The adapter manifests SkyDock installs from (`Contents/Resources/Adapters`); nil: this
        /// service doesn't install adapters (`SKYDOCK_ADAPTERS_DIR` overrides).
        public var adapterManifests: String?

        public init(environment: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory(),
                    secrets: SecretStore? = nil, preventSleep: Bool = true, startHTTP: Bool = true,
                    bridgeCommand: [String] = [], idleLimit: TimeInterval = 15 * 60, adapterManifests: String? = nil) {
            self.environment = environment
            self.home = home
            self.secrets = secrets
            self.preventSleep = preventSleep
            self.startHTTP = startHTTP
            self.bridgeCommand = bridgeCommand
            self.idleLimit = idleLimit
            self.adapterManifests = adapterManifests
        }
    }

    public enum StartError: Error, CustomStringConvertible {
        case alreadyRunning
        case failed(String)

        public var description: String {
            switch self {
            case .alreadyRunning: return "Another SkyDock agent service is already running."
            case let .failed(message): return message
            }
        }
    }

    public let options: Options
    public let socketPath: String
    let store: Store
    let bus = EventBus()
    let sleep = SleepGuard()
    let secrets: SecretStore
    let environment: EnvironmentResolver
    let sessions: SessionManager
    let pool: ProcessPool
    let acp: ACPAgentDriver
    let a2a: A2ADriver
    let mcp: MCPService
    /// MCP servers of chats with a model that use tools.
    let chatTools: ChatToolService
    let context: ContextService
    let automations: AutomationEngine
    let a2aServer: A2AServer
    let adapters: AdapterManager
    let gateway: GatewayService
    let startedAt = Date()

    private var socketServer: JSONRPCSocketServer?
    private var lockFD: Int32 = -1
    private var reaper: DispatchSourceTimer?
    /// Results of the last provider check (state queue).
    private var checked: [AgentProvider: ProviderStatus] = [:]
    /// The sign-in command each agent offered in its last check (ACP terminal auth). State queue.
    private var terminalSignIn: [AgentProvider: [String]] = [:]
    /// Called when the daemon wants the process to exit (shutdown, restart).
    public var onExit: ((Int32) -> Void)?

    public init(options: Options = Options()) throws {
        self.options = options
        let env = options.environment
        socketPath = SkyDockHome.socketPath(environment: env, home: options.home)
        store = try Store(path: SkyDockHome.databasePath(environment: env, home: options.home))
        if let provided = options.secrets {
            secrets = provided
        } else if env["SKYDOCK_SECRETS"] == "memory" {
            secrets = MemorySecretStore()
        } else {
            secrets = KeychainSecretStore()
        }
        sleep.isEnabled = options.preventSleep
        environment = EnvironmentResolver(base: env, home: options.home)
        sessions = SessionManager(store: store, bus: bus, sleep: sleep)
        pool = ProcessPool(idleLimit: options.idleLimit)
        acp = ACPAgentDriver(pool: pool)
        a2a = A2ADriver(store: store, secrets: secrets)
        context = ContextService(store: store, bus: bus, sessions: sessions, environment: environment)
        mcp = MCPService(store: store, secrets: secrets, environment: environment, sessions: sessions, bus: bus,
                         context: context, bridgeCommand: options.bridgeCommand, socketPath: socketPath)
        automations = AutomationEngine(store: store, sessions: sessions, bus: bus, secrets: secrets, environment: environment,
                                       worktreesDirectory: SkyDockHome.worktreesDirectory(environment: env, home: options.home))
        a2aServer = A2AServer(store: store, secrets: secrets, automations: automations, sessions: sessions)
        adapters = AdapterManager(home: options.home, environment: env, resolver: environment,
                                  manifestsDirectory: options.adapterManifests)
        gateway = GatewayService(store: store, secrets: secrets, bus: bus)

        let resolver = environment
        chatTools = ChatToolService(transport: URLSessionGatewayTransport(), home: options.home,
                                    environment: { resolver.environment() })
        let llm = LLMDriver(store: store, gateway: gateway, tools: chatTools)
        acp.sink = sessions
        a2a.sink = sessions
        llm.sink = sessions
        sessions.drivers = [.acp: acp, .a2a: a2a, .llm: llm]
        // Weak: these outlive the daemon in tests that start and stop several.
        acp.mcpServers = { [weak self] chat, agent in self?.mcp.servers(for: chat, agent: agent) ?? [] }
        chatTools.resolve = { [weak self] chat in
            guard let self else { return [] }
            return await DaemonQueue.run { self.mcp.toolServers(forGatewayChat: chat) }
        }
        pool.launchSpec = { [weak self] provider, purpose in
            guard let self else { throw AgentError.startFailed("SkyDock's agent service is stopping") }
            return try self.launchSpec(for: provider, purpose: purpose)
        }
        sessions.onTurnFinished = { [weak self] chatID, result in
            self?.automations.turnFinished(chatID: chatID, result: result)
        }
        sessions.onUsage = { [weak self] chatID, usage in
            self?.automations.usageReported(chatID: chatID, usage: usage)
        }
        // An agent's request: a paused automation stays paused, and one already running is
        // skipped rather than queued (`manual` is for the person's own clicks).
        mcp.runAutomation = { [weak self] reference, input, trigger in
            try await DaemonQueue.run {
                guard let self, let automation = self.automations.find(reference) else {
                    throw AgentError.notFound("The automation “\(reference)”")
                }
                let run = try self.automations.start(automation, trigger: trigger, input: input, manual: false)
                if run.status == .skipped { throw AgentError.invalid("“\(automation.name)” is already running.") }
                return run.id
            }
        }
        mcp.extraRoutes["/hooks/"] = { [weak self] request in
            await self?.automations.handleWebhook(request) ?? .text(503, "Stopping")
        }
        // Weak: an install queued before the service stopped can finish after it's gone.
        adapters.isRunning = { [weak self] provider in
            self?.pool.connections.values.contains { $0.provider == provider && $0.isAlive } ?? false
        }
        adapters.onChange = { [weak self] provider, finished in self?.adapterChanged(provider, finished: finished) }
    }

    /// The adapter manifests that ship with the app `executable` is in (or, for a development
    /// build, with the source tree it was built from).
    public static func adapterManifests(near executable: String) -> String? {
        AdapterManager.findManifests(near: executable)
    }

    // MARK: Lifecycle

    public func start() throws {
        let env = options.environment
        let directory = SkyDockHome.directory(environment: env, home: options.home)
        for folder in [directory, SkyDockHome.logsDirectory(environment: env, home: options.home),
                       SkyDockHome.binDirectory(environment: env, home: options.home)] {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        try takeLock(SkyDockHome.lockPath(environment: env, home: options.home))

        DaemonQueue.state.sync {
            _ = try? store.markInterruptedSessions(message: SessionManager.interruptedMessage)
            _ = try? store.defaultMCPProfile()
            try? store.purgeDeletedMemory()
            if options.startHTTP {
                do { try mcp.start() } catch {
                    FileHandle.standardError.write(Data("skydockd: SkyDock's MCP endpoint didn't start: \(error)\n".utf8))
                }
                do { try a2aServer.start() } catch {
                    FileHandle.standardError.write(Data("skydockd: the A2A server didn't start: \(error)\n".utf8))
                }
                gateway.start()
                if let problem = gateway.lastError {
                    FileHandle.standardError.write(Data("skydockd: the LLM gateway didn't start: \(problem)\n".utf8))
                }
            }
            automations.start()
        }
        adapters.prune()
        DaemonQueue.state.async { self.ensureAdapters() }

        let server = JSONRPCSocketServer(path: socketPath) { [weak self] peer in self?.attach(peer) }
        do {
            try server.start()
        } catch {
            throw StartError.failed("Couldn't open \(socketPath): \(error)")
        }
        socketServer = server

        let timer = DispatchSource.makeTimerSource(queue: DaemonQueue.state)
        timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.pool.reap { self.acp.isBusy($0) }
            self.retryFailedAdapters()
        }
        timer.resume()
        reaper = timer
    }

    public func stop() {
        reaper?.cancel()
        reaper = nil
        socketServer?.stop()
        socketServer = nil
        DaemonQueue.state.sync {
            sessions.shutDown()
            automations.stop()
            pool.shutdownAll()
            sleep.releaseAll()
        }
        mcp.stop()
        chatTools.closeAll()
        a2aServer.stop()
        gateway.stop()
        if lockFD >= 0 {
            flock(lockFD, LOCK_UN)
            close(lockFD)
            lockFD = -1
        }
    }

    private func takeLock(_ path: String) throws {
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StartError.failed("Couldn't open \(path)") }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            throw StartError.alreadyRunning
        }
        ftruncate(fd, 0)
        let pid = "\(getpid())\n"
        _ = pid.withCString { write(fd, $0, strlen($0)) }
        lockFD = fd
    }

    private func scheduleExit(code: Int32) {
        // Not on the state queue: `stop()` waits on it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.stop()
            self.onExit?(code)
        }
    }

    // MARK: Agents

    /// How to start a provider's agent, in this order: the test override, a command set in
    /// Settings, a program in `~/.skydock/bin`, the adapter SkyDock installed, then the first one
    /// on the login shell's PATH. Signs in as Settings says for chats or automations: the
    /// provider's own login (subscription), the saved API key, or (auto) the key when saved.
    func launchSpec(for provider: AgentProvider, purpose: AgentPurpose = .chat) throws -> AgentLaunchSpec {
        let profile = ProviderCatalog.profile(for: provider)
        var env = environment.environment()
        var command: [String]?
        var legacy: [String]?
        var source = AdapterStatus.Source.system
        let pinnedBin = SkyDockHome.binDirectory(environment: options.environment, home: options.home)
        if let override = options.environment["SKYDOCK_ACP_COMMAND_\(provider.rawValue.uppercased())"], !override.isEmpty {
            command = override.split(separator: " ").map(String.init)
            source = .custom
        } else if let custom = (try? store.providerSettings(provider))?.customCommand, let program = custom.first {
            let resolved = program.hasPrefix("/") ? program : LoginEnvironment.resolve(program, path: environment.path)
            command = resolved.map { [$0] + custom.dropFirst() }
            source = .custom
        } else if let pinned = environment.resolve(profile.candidates, path: pinnedBin) {
            command = pinned
            legacy = profile.legacyCommand.flatMap { environment.resolve([$0], path: pinnedBin) }
            source = .pinned
        } else if let managed = adapters.launchCommand(for: provider) {
            command = managed.command
            env["PATH"] = managed.pathEntry + ":" + (env["PATH"] ?? "/usr/bin:/bin")
            source = .skydock
        } else {
            command = environment.resolve(profile.candidates)
            legacy = profile.legacyCommand.flatMap { environment.resolve([$0]) }
        }
        guard let command, !command.isEmpty else {
            if adapters.state(provider).state == .installing {
                throw AgentError.startFailed("SkyDock is still installing \(provider.agentName). Try again when it's done.")
            }
            if adapters.testedVersion(provider) != nil {
                throw AgentError.notInstalled(provider: provider, hint: "Install it in Settings → AI → Agents, "
                                              + "or run: skydock providers install \(provider.rawValue)")
            }
            throw AgentError.notInstalled(provider: provider, hint: "Install it with: \(profile.installHint)")
        }
        let settings = try? store.providerSettings(provider)
        let auth = (purpose == .automation ? settings?.automationAuth : settings?.chatAuth) ?? .auto
        var apiKey = secrets.secret(profile.apiKeySecret)
        var extraArguments: [String] = []
        var signIn: JSONValue?
        switch auth {
        case .auto:
            break
        case .subscription:
            // The CLI's own sign-in only: no key from SkyDock or from the login shell.
            apiKey = nil
            for name in Self.apiKeyVariables { env.removeValue(forKey: name) }
        case .apiKey:
            guard apiKey != nil else {
                throw AgentError.needsSignIn(provider: provider, hint: "Settings say \(purpose == .automation ? "automations" : "chats") use an API key, "
                                             + "but none is saved. Save one in Settings → AI → Agents, or switch to the subscription.")
            }
        case .gateway:
            // Model requests go to SkyDock's gateway with its key: no provider key, no sign-in.
            let who = purpose == .automation ? "automations" : "chats"
            guard gateway.isRunning else {
                throw AgentError.needsSignIn(provider: provider, hint: "Settings say \(provider.displayName) \(who) sign in with SkyDock's models, "
                                             + "but sharing them with apps is off. Turn on “Share with apps on this Mac” in Settings → AI → Models, or pick another sign-in.")
            }
            guard let routed = profile.gatewayLaunch(origin: "http://127.0.0.1:\(gateway.port)", token: gateway.token,
                                                     model: settings?.gatewayModel) else {
                throw AgentError.invalid("\(provider.agentName) can't sign in with SkyDock's models yet. Pick another sign-in.")
            }
            apiKey = routed.apiKey
            for name in Self.apiKeyVariables + Self.gatewayVariables { env.removeValue(forKey: name) }
            env.merge(routed.environment) { _, new in new }
            extraArguments = routed.arguments
            signIn = routed.signIn
            if routed.writesAntigravitySettings {
                try Self.writeAntigravitySettings(home: env["HOME"] ?? NSHomeDirectory())
            }
        }
        env.merge(profile.environment(apiKey: apiKey)) { _, new in new }
        return AgentLaunchSpec(command: command + extraArguments, legacy: legacy.map { $0 + extraArguments }, environment: env,
                               apiKey: apiKey, source: source, signIn: signIn)
    }

    /// Antigravity's settings for runs on SkyDock's models (see `ProviderProfile.antigravitySettings`),
    /// rewritten at each start so changes to the person's own settings carry over.
    static func writeAntigravitySettings(home: String) throws {
        let own = home + "/.gemini/antigravity-cli"
        let folder = own + "/" + ProviderProfile.antigravitySettingsFolder
        let current = (try? String(contentsOfFile: own + "/settings.json", encoding: .utf8)).flatMap { try? JSONParser.parse($0) }
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try Data(ProviderProfile.antigravitySettings(from: current).compactText.utf8)
                .write(to: URL(fileURLWithPath: folder + "/settings.json"), options: .atomic)
        } catch {
            throw AgentError.startFailed("SkyDock couldn't write Antigravity's settings for SkyDock's models: \(error.localizedDescription)")
        }
    }

    /// Environment variables CLIs read API keys from; left out when signing in with a subscription.
    /// Most log records a usage report reads (a month of heavy use fits).
    static let usageRecordLimit = 200_000

    static let apiKeyVariables = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY", "CODEX_API_KEY",
                                  "GEMINI_API_KEY", "GOOGLE_API_KEY"]

    /// Settings from the person's shell that would send an agent elsewhere than the gateway.
    static let gatewayVariables = ["ANTHROPIC_BASE_URL", "ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL",
                                   "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL", "ANTHROPIC_SMALL_FAST_MODEL",
                                   "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
                                   "OPENAI_BASE_URL", "GOOGLE_GEMINI_BASE_URL", "GOOGLE_VERTEX_BASE_URL", "GEMINI_MODEL",
                                   "GOOGLE_GENAI_USE_VERTEXAI"]

    /// What to run in Terminal to sign in with the provider's own account: the command the agent
    /// offered (ACP terminal sign-in), else the CLI's own login. State queue.
    func signInCommand(_ provider: AgentProvider) -> [String]? {
        if let offered = terminalSignIn[provider], let program = offered.first, program.hasPrefix("/"),
           FileManager.default.isExecutableFile(atPath: program) {
            return offered
        }
        guard let command = ProviderCatalog.profile(for: provider).signInCommand, let program = command.first,
              let resolved = LoginEnvironment.resolve(program, path: environment.path) else { return nil }
        return [resolved] + command.dropFirst()
    }

    /// Writes a `.command` file that runs the sign-in in Terminal (0700, in `~/.skydock/sign-in`).
    func writeSignInScript(_ provider: AgentProvider, command: [String]) throws -> String {
        let folder = SkyDockHome.directory(environment: options.environment, home: options.home) + "/sign-in"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let path = folder + "/\(provider.rawValue).command"
        let quoted = command.map(Self.shellQuoted).joined(separator: " ")
        let script = """
        #!/bin/sh
        # SkyDock: sign in to \(provider.displayName) with your own account.
        export PATH=\(Self.shellQuoted(environment.path))
        cd "$HOME" || exit 1
        clear
        printf '%s\\n\\n' \(Self.shellQuoted("Signing in to \(provider.displayName) for SkyDock. Follow the steps below."))
        \(quoted)
        status=$?
        echo
        if [ "$status" -eq 0 ]; then
          echo "Done. Go back to SkyDock and choose Check again."
        else
          echo "Sign-in ended with status $status."
        fi
        """
        try? FileManager.default.removeItem(atPath: path)
        guard FileManager.default.createFile(atPath: path, contents: Data(script.utf8),
                                             attributes: [.posixPermissions: 0o700]) else {
            throw AgentError.startFailed("Couldn't write \(path)")
        }
        return path
    }

    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The adapter part of a provider's status: what runs, and SkyDock's install of it.
    func adapterStatus(_ provider: AgentProvider, source: AdapterStatus.Source?) -> AdapterStatus {
        adapters.status(provider, source: source)
    }

    // MARK: Adapters

    /// Whether SkyDock installs and updates adapters by itself (Settings → AI → Agents). State queue.
    var autoInstallAdapters: Bool {
        (try? store.value("adapters.autoInstall")) != "0"
    }

    /// Providers that run SkyDock's adapter: none set to a command of their own. State queue.
    func providersWantingAdapters() -> [AgentProvider] {
        let pinnedBin = SkyDockHome.binDirectory(environment: options.environment, home: options.home)
        return AgentProvider.allCases.filter { provider in
            let profile = ProviderCatalog.profile(for: provider)
            guard adapters.testedVersion(provider) != nil,
                  options.environment["SKYDOCK_ACP_COMMAND_\(provider.rawValue.uppercased())"]?.isEmpty ?? true,
                  (try? store.providerSettings(provider))?.customCommand?.isEmpty ?? true,
                  environment.resolve(profile.candidates, path: pinnedBin) == nil else { return false }
            return true
        }
    }

    /// Installs or updates the adapters that need it, when people let SkyDock do that. State queue.
    func ensureAdapters() {
        guard autoInstallAdapters else { return }
        adapters.ensure(providersWantingAdapters())
    }

    /// Tries failed installs again, an hour after they failed. State queue.
    private func retryFailedAdapters() {
        guard autoInstallAdapters else { return }
        let due = providersWantingAdapters().filter {
            let state = adapters.state($0)
            return state.state == .failed && Date().timeIntervalSince(state.at ?? .distantPast) > 3600
        }
        if !due.isEmpty { adapters.ensure(due) }
    }

    /// An adapter's install state changed. After an install, idle agents stop so the next chat
    /// starts the new version, and the provider is checked again. State queue.
    private func adapterChanged(_ provider: AgentProvider, finished: Bool) {
        if finished {
            checked[provider] = nil
            pool.restartIdle(provider: provider)
            Task { _ = await self.check(provider) }
        }
        bus.publish(DaemonEventType.providersUpdated, ["provider": (try? JSONValue(encoding: quickStatus(provider))) ?? [:]])
    }

    /// Finds the provider's agent without starting it.
    func quickStatus(_ provider: AgentProvider) -> ProviderStatus {
        let profile = ProviderCatalog.profile(for: provider)
        let hasKey = secrets.secret(profile.apiKeySecret) != nil
        if let previous = checked[provider] {
            var status = previous
            status.hasAPIKey = hasKey
            status.canSignInInTerminal = signInCommand(provider) != nil
            status.adapter = adapterStatus(provider, source: previous.adapter?.source)
            return status
        }
        do {
            let spec = try launchSpec(for: provider)
            let known = knownModels(provider)
            return ProviderStatus(provider: provider, state: .found, command: spec.command, hasAPIKey: hasKey,
                                  modes: profile.knownModes, models: known.models, currentModel: known.current,
                                  adapter: adapterStatus(provider, source: spec.source), installHint: profile.installHint,
                                  canSignInInTerminal: signInCommand(provider) != nil)
        } catch {
            return ProviderStatus(provider: provider, state: .missing, hasAPIKey: hasKey, modes: profile.knownModes,
                                  adapter: adapterStatus(provider, source: nil),
                                  detail: (error as? AgentError)?.description, installHint: profile.installHint)
        }
    }

    /// Starts the agent in an empty folder, completes the handshake and opens a session: the
    /// onboarding smoke test.
    func check(_ provider: AgentProvider) async -> ProviderStatus {
        let profile = ProviderCatalog.profile(for: provider)
        let folder = SkyDockHome.directory(environment: options.environment, home: options.home) + "/smoke-test"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let spec: AgentLaunchSpec
        do {
            spec = try await DaemonQueue.run { try self.launchSpec(for: provider) }
        } catch {
            let adapter = await DaemonQueue.run { self.adapterStatus(provider, source: nil) }
            return await record(ProviderStatus(provider: provider, state: .missing, adapter: adapter,
                                               detail: (error as? AgentError)?.description,
                                               installHint: profile.installHint, checkedAt: Date()))
        }
        let adapter = await DaemonQueue.run { self.adapterStatus(provider, source: spec.source) }
        var command = spec.command
        var connection: ACPConnection?
        do {
            do {
                connection = try await ACPConnection.launch(provider: provider, workspace: folder, command: command,
                                                            environment: spec.environment, apiKey: spec.apiKey,
                                                            signIn: spec.signIn, delegate: nil)
            } catch AgentError.unknownFlag(let stderr) {
                guard let legacy = spec.legacy else { throw AgentError.startFailed(stderr) }
                command = legacy
                connection = try await ACPConnection.launch(provider: provider, workspace: folder, command: legacy,
                                                            environment: spec.environment, apiKey: spec.apiKey,
                                                            signIn: spec.signIn, delegate: nil)
            }
            guard let connection else { throw AgentError.startFailed("No connection") }
            defer { connection.shutdown() }
            let info = connection.info
            let offered = info.authMethods.compactMap(\.terminalCommand).first
            await DaemonQueue.run { self.terminalSignIn[provider] = offered }
            let canSignIn = await DaemonQueue.run { self.signInCommand(provider) != nil }
            var status = ProviderStatus(provider: provider, state: .ready, command: command, version: info.version,
                                        protocolVersion: info.protocolVersion, authMethods: info.authMethods.map(\.id),
                                        hasAPIKey: spec.apiKey != nil, modes: profile.knownModes, adapter: adapter,
                                        installHint: profile.installHint, checkedAt: Date(), canSignInInTerminal: canSignIn)
            do {
                let setup = try await connection.newSession(mcpServers: [])
                if !setup.modes.isEmpty { status.modes = setup.modes }
                status.models = setup.models
                status.currentModel = setup.currentModelID
                if let id = setup.sessionID { await connection.delete(sessionID: id) }
                status.detail = "\(info.name ?? provider.agentName) \(info.version ?? "") answered and opened a test chat."
            } catch let error as AgentError {
                if case .needsSignIn = error { status.state = .needsAuth } else { status.state = .failed }
                status.detail = error.description
            }
            return await record(status)
        } catch {
            connection?.shutdown()
            return await record(ProviderStatus(provider: provider, state: .failed, command: command, hasAPIKey: spec.apiKey != nil,
                                               adapter: adapter, detail: (error as? AgentError)?.description ?? "\(error)",
                                               installHint: profile.installHint, checkedAt: Date()))
        }
    }

    /// The models the provider offered in its last good check, kept across restarts so Settings
    /// and new chats can offer them before the next check. State queue.
    func knownModels(_ provider: AgentProvider) -> (models: [AgentModelInfo], current: String?) {
        if let checked = checked[provider], !checked.models.isEmpty { return (checked.models, checked.currentModel) }
        guard let text = try? store.value("models.\(provider.rawValue)"), let json = try? JSONParser.parse(text) else { return ([], nil) }
        return ((try? json["models"]?.decode([AgentModelInfo].self)) ?? [], json["current"]?.stringValue)
    }

    private func record(_ status: ProviderStatus) async -> ProviderStatus {
        await DaemonQueue.run {
            if !status.models.isEmpty {
                let saved: JSONValue = .object(dropNils: [("models", try? JSONValue(encoding: status.models)),
                                                          ("current", status.currentModel.map(JSONValue.string))])
                try? self.store.setValue(saved.compactText, for: "models.\(status.provider.rawValue)")
            }
            self.checked[status.provider] = status
            self.bus.publish(DaemonEventType.providersUpdated, ["provider": (try? JSONValue(encoding: status)) ?? [:]])
        }
        return status
    }

    // MARK: Status

    func status() -> DaemonStatus {
        let chats = (try? store.sessions(includeArchived: true, limit: 1000)) ?? []
        return DaemonStatus(version: SkyDockInfo.version, build: SkyDockInfo.build, protocolVersion: DaemonProtocol.version,
                            pid: getpid(), startedAt: startedAt, runningChats: chats.filter { $0.status == .running }.count,
                            waitingChats: chats.filter { $0.status == .awaitingApproval }.count, agentProcesses: pool.count,
                            preventingSleep: sleep.isPreventingSleep, mcpURL: mcp.url, a2aServerURL: a2aServer.url,
                            databasePath: store.path, gatewayURL: gateway.url)
    }

    // MARK: Socket API

    private func attach(_ peer: JSONRPCPeer) {
        peer.onRequest = { [weak self] method, params, reply in
            guard let self else {
                reply(.failure(.internalError("Stopping")))
                return
            }
            Task {
                do {
                    reply(.success(try await self.handle(method, params ?? [:], peer: peer)))
                } catch {
                    reply(.failure(Self.rpcError(error)))
                }
            }
        }
        peer.onNotification = { _, _ in }
    }

    static func rpcError(_ error: Error) -> JSONRPCError {
        switch error {
        case let error as JSONRPCError:
            return error
        case let error as AgentError:
            let code: Int
            switch error {
            case .invalid: code = JSONRPCError.invalidParamsCode
            case .notFound: code = JSONRPCError.resourceNotFoundCode
            case .busy: code = -32003
            case .needsSignIn: code = JSONRPCError.authRequiredCode
            case .notInstalled: code = -32004
            default: code = JSONRPCError.internalErrorCode
            }
            return JSONRPCError(code: code, message: error.description)
        case let error as SQLiteDatabase.Error:
            if error.message.contains("UNIQUE constraint failed: mcp_servers.name")
                || error.message.contains("UNIQUE constraint failed: mcp_profiles.name") {
                return .invalidParams("That name is already used. Choose another one.")
            }
            return .internalError("Database: \(error.message)")
        case let error as DecodingError:
            return .invalidParams("Malformed request: \(error)")
        default:
            return .internalError("\(error)")
        }
    }

    private func encode<T: Encodable>(_ value: T) throws -> JSONValue { try JSONValue(encoding: value) }

    /// Agents read their key when they start: restart idle ones that use `secretName` (Gemini
    /// and Antigravity share one; the gateway shares agents' keys too).
    private func providerKeyChanged(_ secretName: String) async {
        let users = AgentProvider.allCases.filter { ProviderCatalog.profile(for: $0).apiKeySecret == secretName }
        guard !users.isEmpty else { return }
        await DaemonQueue.run {
            for provider in users {
                self.checked[provider] = nil
                self.pool.restartIdle(provider: provider)
            }
            self.bus.publish(DaemonEventType.providersUpdated, [:])
        }
    }

    private func chat(_ id: String) throws -> ChatSession {
        guard let chat = try store.session(id: id) else { throw AgentError.notFound("That chat") }
        return chat
    }

    private static func attachments(_ params: JSONValue) -> [ChatAttachment] {
        (params["attachments"]?.arrayValue ?? []).compactMap { item in
            if let path = item.stringValue { return path.hasPrefix("/") ? ChatAttachment(path: path) : nil }
            guard let path = item["path"]?.stringValue, path.hasPrefix("/") else { return nil }
            return ChatAttachment(path: path, name: item["name"]?.stringValue)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func handle(_ method: String, _ params: JSONValue, peer: JSONRPCPeer?) async throws -> JSONValue {
        switch method {
        case DaemonMethod.hello:
            return ["protocolVersion": JSONValue(DaemonProtocol.version), "version": .string(SkyDockInfo.version),
                    "build": .string(SkyDockInfo.build), "pid": JSONValue(Int(getpid()))]

        case DaemonMethod.status:
            return try await DaemonQueue.run { try self.encode(self.status()) }

        case DaemonMethod.shutdown:
            let restart = params["restart"]?.boolValue ?? false
            scheduleExit(code: restart ? DaemonProtocol.restartExitCode : 0)
            return ["ok": true]

        case DaemonMethod.subscribe:
            guard let peer else { throw AgentError.invalid("Only socket clients can subscribe") }
            bus.subscribe(peer)
            return try await DaemonQueue.run {
                ["pending": try self.encode(self.sessions.broker.requests), "status": try self.encode(self.status())]
            }

        // MARK: Chats
        case DaemonMethod.sessionsList:
            let provider = params["provider"]?.stringValue.flatMap(AgentProvider.init(loose:))
            let query = params["query"]?.stringValue
            let archived = params["includeArchived"]?.boolValue ?? false
            let limit = params["limit"]?.intValue ?? 500
            return try await DaemonQueue.run {
                ["sessions": try self.encode(try self.store.sessions(includeArchived: archived, query: query, provider: provider,
                                                                      limit: limit))]
            }

        case DaemonMethod.sessionsGet:
            let id = try params.requiredString("id")
            return try await DaemonQueue.run {
                let chat = try self.chat(id)
                let driver = self.sessions.drivers[chat.transport]
                let modes = driver?.modes(for: chat) ?? []
                var models = driver?.models(for: chat) ?? []
                if models.isEmpty, chat.transport == .acp {
                    // No live session yet: what the provider offered in its last check.
                    models = self.knownModels(chat.provider).models
                }
                let live = self.sessions.liveText(id)
                return [
                    "session": try self.encode(chat),
                    "modes": try self.encode(modes),
                    "models": try self.encode(models),
                    "pending": try self.encode(self.sessions.broker.requests.filter { $0.sessionID == id }),
                    "live": ["text": .string(live.text), "thought": .string(live.thought)],
                    "running": .bool(self.sessions.isTurnActive(id)),
                    "usage": try self.sessions.usage(id).map { try self.encode($0) } ?? .null,
                ]
            }

        case DaemonMethod.sessionsCreate:
            return try await createChat(params)

        case DaemonMethod.sessionsPrompt:
            let id = try params.requiredString("id")
            let text = params["text"]?.stringValue ?? ""
            let attachments = Self.attachments(params)
            try await DaemonQueue.run { try self.sessions.startTurn(chatID: id, text: text, attachments: attachments) }
            return ["ok": true]

        case DaemonMethod.sessionsRegenerate:
            let id = try params.requiredString("id")
            try await DaemonQueue.run {
                let chat = try self.chat(id)
                guard chat.transport == .llm else {
                    throw AgentError.invalid("Only chats with a model can answer again. Send your message again instead.")
                }
                guard let last = try self.store.recentEvents(sessionID: id, limit: LLMDriver.historyEvents)
                    .last(where: { $0.kind == .userPrompt }) else {
                    throw AgentError.invalid("This chat has no message to answer yet.")
                }
                try self.sessions.startTurn(chatID: id, text: last.payload["text"]?.stringValue ?? "",
                                            attachments: Self.attachments(last.payload), meta: ["regenerate": true])
            }
            return ["ok": true]

        case DaemonMethod.sessionsCancel:
            let id = try params.requiredString("id")
            try await DaemonQueue.run { try self.sessions.cancel(chatID: id) }
            return ["ok": true]

        case DaemonMethod.sessionsDelete:
            let id = try params.requiredString("id")
            try await DaemonQueue.run { try self.sessions.delete(chatID: id) }
            mcp.forgetToken(forChat: id)
            return ["ok": true]

        case DaemonMethod.sessionsArchive:
            let id = try params.requiredString("id")
            let archived = params["archived"]?.boolValue ?? true
            try await DaemonQueue.run { try self.sessions.archive(chatID: id, archived: archived) }
            return ["ok": true]

        case DaemonMethod.sessionsFork:
            let forked = try await sessions.fork(chatID: try params.requiredString("id"), origin: .user)
            return ["session": try encode(forked)]

        case DaemonMethod.sessionsResume:
            let resumed = try await sessions.resume(chatID: try params.requiredString("id"))
            return ["session": try encode(resumed)]

        case DaemonMethod.sessionsRename:
            let id = try params.requiredString("id")
            let title = try params.requiredString("title")
            try await DaemonQueue.run { try self.sessions.rename(chatID: id, title: title) }
            return ["ok": true]

        case DaemonMethod.sessionsSetMode:
            try await sessions.setMode(chatID: try params.requiredString("id"), mode: try params.requiredString("mode"))
            return ["ok": true]

        case DaemonMethod.sessionsSetModel:
            try await sessions.setModel(chatID: try params.requiredString("id"), model: try params.requiredString("model"))
            return ["ok": true]

        case DaemonMethod.sessionsEvents:
            let id = try params.requiredString("id")
            let after = params["afterSeq"]?.intValue ?? -1
            let limit = min(2000, max(1, params["limit"]?.intValue ?? 500))
            let tail = params["tail"]?.boolValue ?? false
            return try await DaemonQueue.run {
                let events = tail ? try self.store.recentEvents(sessionID: id, limit: limit)
                    : try self.store.events(sessionID: id, afterSeq: after, limit: limit)
                let live = self.sessions.liveText(id)
                return ["events": try self.encode(events),
                        "live": ["text": .string(live.text), "thought": .string(live.thought)]]
            }

        case DaemonMethod.sessionsWait:
            let id = try params.requiredString("id")
            let timeout = TimeInterval(min(3600, max(0, params["timeout"]?.intValue ?? 600)))
            guard let result = await sessions.waitForTurn(chatID: id, timeout: timeout) else {
                return ["finished": false]
            }
            return .object(dropNils: [("finished", true), ("stopReason", .string(result.stopReason)),
                                      ("answer", result.answer.map(JSONValue.string)), ("error", result.error.map(JSONValue.string))])

        // MARK: Permissions
        case DaemonMethod.permissionsPending:
            return try await DaemonQueue.run { ["requests": try self.encode(self.sessions.broker.requests)] }

        case DaemonMethod.permissionsRespond:
            let id = try params.requiredString("requestId")
            guard let decision = PermissionDecision(rawValue: try params.requiredString("decision")) else {
                throw AgentError.invalid("decision must be allow_once, allow_session or deny")
            }
            let resolved = await DaemonQueue.run { self.sessions.resolvePermission(id, decision: decision) }
            return ["resolved": .bool(resolved)]

        // MARK: Providers
        case DaemonMethod.providersStatus:
            return try await DaemonQueue.run {
                ["providers": try self.encode(AgentProvider.allCases.map(self.quickStatus)),
                 "autoInstall": .bool(self.autoInstallAdapters)]
            }

        case DaemonMethod.providersInstall:
            // Installs (or, with force, reinstalls) SkyDock's adapters and waits for them, then
            // checks them. Without a provider: every one that runs SkyDock's adapter.
            let force = params["force"]?.boolValue ?? false
            let providers: [AgentProvider]
            if let name = params["provider"]?.stringValue, name != "all" {
                guard let provider = AgentProvider(loose: name) else { throw AgentError.invalid("Unknown provider \(name)") }
                guard adapters.testedVersion(provider) != nil else {
                    throw AgentError.invalid("This build of SkyDock doesn't install \(provider.agentName).")
                }
                providers = [provider]
            } else {
                providers = await DaemonQueue.run { self.providersWantingAdapters() }
            }
            var results: [ProviderStatus] = []
            for provider in providers {
                do {
                    try await adapters.install(provider, force: force)
                } catch {
                    // One provider asked for: its failure is the answer. Several: each status says.
                    if providers.count == 1, params["provider"] != nil {
                        throw AgentError.startFailed((error as? AdapterManager.InstallError)?.description ?? "\(error)")
                    }
                    results.append(await DaemonQueue.run { self.quickStatus(provider) })
                    continue
                }
                results.append(await check(provider))
            }
            return ["providers": try encode(results)]

        case DaemonMethod.providersSetAutoInstall:
            let enabled = params["enabled"]?.boolValue ?? true
            try await DaemonQueue.run {
                try self.store.setValue(enabled ? "1" : "0", for: "adapters.autoInstall")
                self.ensureAdapters()
                self.bus.publish(DaemonEventType.providersUpdated, [:])
            }
            return ["ok": true, "autoInstall": .bool(enabled)]

        case DaemonMethod.providersCheck:
            // A check is asked for after installing something: read the login shell again, so an
            // agent installed somewhere newly added to PATH is found without a restart.
            environment.refresh()
            adapters.forgetNode()
            let names = params["provider"]?.stringValue.map { [$0] } ?? AgentProvider.allCases.map(\.rawValue)
            var results: [ProviderStatus] = []
            for name in names {
                guard let provider = AgentProvider(loose: name) else { throw AgentError.invalid("Unknown provider \(name)") }
                results.append(await check(provider))
            }
            return ["providers": try encode(results)]

        case DaemonMethod.providersSettings:
            return try await DaemonQueue.run {
                ["settings": try self.encode(try AgentProvider.allCases.map { try self.store.providerSettings($0) })]
            }

        case DaemonMethod.providersSetSettings:
            var settings = try (params["settings"] ?? params).decode(ProviderSettings.self)
            if [settings.chatAuth, settings.automationAuth].contains(.gateway),
               !ProviderCatalog.profile(for: settings.provider).supportsGateway {
                throw AgentError.invalid("\(settings.provider.agentName) can't sign in with SkyDock's models yet.")
            }
            settings.gatewayModel = settings.gatewayModel?.trimmingCharacters(in: .whitespacesAndNewlines)
            if settings.gatewayModel?.isEmpty == true { settings.gatewayModel = nil }
            try await DaemonQueue.run {
                let previous = try? self.store.providerSettings(settings.provider)
                try self.store.saveProviderSettings(settings)
                // A different command is a different agent: check it again. Back to SkyDock's
                // adapter: install it if it isn't yet.
                if previous?.customCommand != settings.customCommand {
                    self.checked[settings.provider] = nil
                    self.ensureAdapters()
                }
                // The sign-in is fixed when an agent starts: idle ones restart so the next turn
                // uses the new one (busy ones finish first).
                if previous?.customCommand != settings.customCommand || previous?.chatAuth != settings.chatAuth
                    || previous?.automationAuth != settings.automationAuth || previous?.gatewayModel != settings.gatewayModel {
                    self.pool.restartIdle(provider: settings.provider)
                }
                self.bus.publish(DaemonEventType.providersUpdated, [:])
            }
            return ["ok": true]

        // MARK: Projects
        case DaemonMethod.projectsGet:
            let path = WorkspacePolicy.resolved(try params.requiredString("path"))
            return try await DaemonQueue.run {
                ["project": try self.store.project(path: path).map { try self.encode($0) } ?? .null]
            }

        case DaemonMethod.projectsList:
            return try await DaemonQueue.run { ["projects": try self.encode(try self.store.projects())] }

        case DaemonMethod.projectsSet:
            var project = try (params["project"] ?? params).decode(ProjectSettings.self)
            guard project.path.hasPrefix("/") else { throw AgentError.invalid("A project is a folder: give its full path.") }
            project.path = WorkspacePolicy.resolved(project.path)
            project.instructions = project.cleanedInstructions
            project.updatedAt = Date()
            try await DaemonQueue.run { try self.store.saveProject(project) }
            return ["project": project.isEmpty ? .null : try encode(project)]

        // MARK: Secrets
        case DaemonMethod.secretsList:
            let providerKeys: [JSONValue] = AgentProvider.allCases.map { provider in
                let name = ProviderCatalog.profile(for: provider).apiKeySecret
                return ["provider": .string(provider.rawValue), "name": .string(name), "set": .bool(secrets.secret(name) != nil)]
            }
            let user = secrets.secretNames().filter { $0.hasPrefix("user.") }.sorted()
            return ["providers": .array(providerKeys), "names": .array(user.map(JSONValue.string))]

        case DaemonMethod.secretsSet:
            let name = try params.requiredString("name")
            let value = params["value"]?.stringValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let providerNames = AgentProvider.allCases.map { ProviderCatalog.profile(for: $0).apiKeySecret }
            let userName = name.hasPrefix("user.") && name.range(of: "^user\\.[A-Za-z0-9_.-]{1,64}$", options: .regularExpression) != nil
            guard providerNames.contains(name) || userName else {
                throw AgentError.invalid("SkyDock only stores provider API keys and secrets named user.<name> here.")
            }
            try secrets.setSecret(value?.isEmpty == true ? nil : value, for: name)
            await providerKeyChanged(name)
            return ["ok": true]

        // MARK: Gateway
        case DaemonMethod.gatewayStatus:
            return await DaemonQueue.run { self.gateway.statusJSON() }

        case DaemonMethod.gatewaySetConfig:
            guard let json = params["config"] else { throw AgentError.invalid("config is required") }
            let config: GatewayConfig
            do { config = try json.decode(GatewayConfig.self) } catch { throw AgentError.invalid("That isn't a gateway configuration.") }
            return try await DaemonQueue.run {
                do { try self.gateway.apply(config) } catch let error as GatewayConfigError { throw AgentError.invalid(error.description) }
                return self.gateway.statusJSON()
            }

        case DaemonMethod.gatewayToken:
            if params["rotate"]?.boolValue == true { gateway.rotateToken() }
            return .object(dropNils: [("token", .string(gateway.token)), ("url", gateway.url.map(JSONValue.string))])

        case DaemonMethod.gatewaySetKey:
            let id = try params.requiredString("provider")
            guard let provider = gateway.config.provider(id) else { throw AgentError.notFound("The provider “\(id)”") }
            let value = params["value"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.map({ $0.count <= 4096 && !$0.contains(where: \.isNewline) }) ?? true else {
                throw AgentError.invalid("That doesn't look like an API key.")
            }
            try secrets.setSecret(value?.isEmpty == true ? nil : value, for: provider.keySecret)
            await providerKeyChanged(provider.keySecret)
            await DaemonQueue.run { self.bus.publish(DaemonEventType.configUpdated, ["area": "gateway"]) }
            return ["ok": true]

        case DaemonMethod.gatewayRefreshModels:
            let id = try params.requiredString("provider")
            do {
                return ["models": .array(try await gateway.refreshModels(providerID: id).map(JSONValue.string))]
            } catch let error as GatewayConfigError {
                throw AgentError.invalid(error.description)
            } catch let error as URLError {
                throw AgentError.invalid("Couldn't reach the provider: \(error.localizedDescription)")
            } catch is GatewayTimeout {
                throw AgentError.invalid("The provider didn't answer in time.")
            }

        case DaemonMethod.gatewayRequests:
            let limit = min(1000, max(1, params["limit"]?.intValue ?? 100))
            let since = params["since"]?.doubleValue.map { Date(timeIntervalSince1970: $0) }
            return try await DaemonQueue.run {
                ["requests": try self.encode(try self.store.gatewayRequests(since: since, limit: limit))]
            }

        case DaemonMethod.gatewayUsage:
            let window = params["window"]?.stringValue.flatMap(GatewayUsageWindow.init(loose:)) ?? .day
            let now = Date()
            let since = GatewayUsageReport.start(of: window, now: now)
            let limit = Self.usageRecordLimit
            return try await DaemonQueue.run {
                let records = try self.store.gatewayRequests(since: since, limit: limit)
                let report = GatewayUsageReport.make(records, window: window, now: now, truncated: records.count >= limit)
                return ["report": try self.encode(report)]
            }

        // MARK: MCP
        case DaemonMethod.mcpServersList:
            return try await DaemonQueue.run { ["servers": try self.encode(try self.store.mcpServers())] }

        case DaemonMethod.mcpServersUpsert:
            var server = try (params["server"] ?? params).decode(MCPServerConfig.self)
            if let message = server.validationError() { throw AgentError.invalid(message) }
            if server.name.lowercased() == MCPService.serverName { throw AgentError.invalid("“skydock” is SkyDock's own server's name.") }
            server.updatedAt = Date()
            let saved = server
            try await DaemonQueue.run {
                try self.store.saveMCPServer(saved)
                self.bus.publish(DaemonEventType.configUpdated, ["area": "mcp"])
            }
            return ["server": try encode(saved)]

        case DaemonMethod.mcpServersDelete:
            let id = try params.requiredString("id")
            try await DaemonQueue.run {
                try self.store.deleteMCPServer(id: id)
                self.bus.publish(DaemonEventType.configUpdated, ["area": "mcp"])
            }
            return ["ok": true]

        case DaemonMethod.mcpProfilesList:
            return try await DaemonQueue.run {
                _ = try self.store.defaultMCPProfile()
                return ["profiles": try self.encode(try self.store.mcpProfiles())]
            }

        case DaemonMethod.mcpProfilesUpsert:
            var profile = try (params["profile"] ?? params).decode(MCPProfile.self)
            profile.name = profile.name.trimmingCharacters(in: .whitespaces)
            guard !profile.name.isEmpty else { throw AgentError.invalid("Give the profile a name.") }
            profile.updatedAt = Date()
            let saved = profile
            try await DaemonQueue.run {
                let known = Set(try self.store.mcpServers().map(\.id))
                var cleaned = saved
                cleaned.serverIDs = saved.serverIDs.filter(known.contains)
                try self.store.saveMCPProfile(cleaned)
                self.bus.publish(DaemonEventType.configUpdated, ["area": "mcp"])
            }
            return ["profile": try encode(saved)]

        case DaemonMethod.mcpProfilesDelete:
            let id = try params.requiredString("id")
            try await DaemonQueue.run {
                if try self.store.mcpProfile(id: id)?.isDefault == true {
                    throw AgentError.invalid("Choose another default profile before deleting this one.")
                }
                try self.store.deleteMCPProfile(id: id)
                self.bus.publish(DaemonEventType.configUpdated, ["area": "mcp"])
            }
            return ["ok": true]

        case DaemonMethod.mcpEndpoint:
            if params["rotate"]?.boolValue == true { mcp.rotateToken() }
            return .object(dropNils: [
                ("url", mcp.url.map(JSONValue.string)),
                ("token", .string(mcp.masterToken)),
                ("bridgeCommand", .array(options.bridgeCommand.map(JSONValue.string))),
            ])

        case DaemonMethod.mcpHandle:
            guard let message = params["message"] else { throw AgentError.invalid("message is required") }
            return await mcp.handleBridged(message, token: params["token"]?.stringValue) ?? .null

        // MARK: Automations
        case DaemonMethod.automationsList:
            return await DaemonQueue.run {
                let list = ((try? self.store.automations()) ?? []).map { automation -> JSONValue in
                    var json = self.automations.describe(automation)
                    if automation.trigger == .webhook, let url = self.mcp.url {
                        json = json.setting("webhookURL", to: .string(url.replacingOccurrences(of: "/mcp", with: "/hooks/\(automation.id)")))
                        if let token = self.automations.webhookToken(for: automation.id) {
                            json = json.setting("webhookToken", to: .string(token))
                        }
                    }
                    return json
                }
                return ["automations": .array(list)]
            }

        case DaemonMethod.automationsUpsert:
            let automation = try (params["automation"] ?? params).decode(Automation.self)
            let saved = try await DaemonQueue.run { try self.automations.save(automation) }
            return ["automation": try encode(saved)]

        case DaemonMethod.automationsDelete:
            let reference = try params.requiredString("id")
            let id = try await DaemonQueue.run { () -> String in
                guard let automation = self.automations.find(reference) else { throw AgentError.notFound("That automation") }
                try self.automations.delete(id: automation.id)
                return automation.id
            }
            return ["ok": true, "id": .string(id)]

        case DaemonMethod.automationsRun:
            let reference = try params.requiredString("id")
            let input = params["input"]?.stringValue
            let trigger = params["trigger"]?.stringValue == "hotkey" ? "hotkey" : "manual"
            let run = try await DaemonQueue.run { () -> AutomationRun in
                guard let automation = self.automations.find(reference) else { throw AgentError.notFound("That automation") }
                return try self.automations.start(automation, trigger: trigger, input: input, manual: trigger == "manual")
            }
            return ["run": try encode(run)]

        case DaemonMethod.automationsCancelRun:
            let id = try params.requiredString("runId")
            try await DaemonQueue.run { try self.automations.cancel(runID: id) }
            return ["ok": true]

        case DaemonMethod.automationsRuns:
            let reference = params["automationId"]?.stringValue
            let limit = min(500, max(1, params["limit"]?.intValue ?? 50))
            return try await DaemonQueue.run {
                // A name or short id works too, as for running one.
                let id = try reference.map { reference -> String in
                    guard let automation = self.automations.find(reference) else { throw AgentError.notFound("That automation") }
                    return automation.id
                }
                return ["runs": try self.encode(try self.store.runs(automationID: id, limit: limit))]
            }

        case DaemonMethod.automationsDiscardWorktree:
            try await automations.discardWorktree(runID: try params.requiredString("runId"))
            return ["ok": true]

        // MARK: A2A
        case DaemonMethod.a2aAgentsList:
            return try await DaemonQueue.run { ["agents": try self.encode(try self.store.a2aAgents())] }

        case DaemonMethod.a2aAgentsUpsert:
            var agent = try (params["agent"] ?? params).decode(A2AAgentRecord.self)
            guard !A2A.cardURLs(for: agent.cardURL).isEmpty else {
                throw AgentError.invalid("Enter the agent's http(s) address or Agent Card URL.")
            }
            if let name = agent.authSecretName, !A2AAgentRecord.isAllowedSecretName(name, agentID: agent.id) {
                throw AgentError.invalid("A remote agent's token must be its own or one of your secrets named user.<name>.")
            }
            if let token = params["authToken"]?.stringValue {
                let name = "a2a.\(agent.id)"
                try secrets.setSecret(token.isEmpty ? nil : token, for: name)
                agent.authSecretName = token.isEmpty ? nil : name
            }
            agent.updatedAt = Date()
            let saved = agent
            try await DaemonQueue.run { try self.store.saveA2AAgent(saved) }
            var warning: String?
            var refreshed = saved
            do { refreshed = try await a2a.refresh(saved) } catch { warning = (error as? AgentError)?.description ?? "\(error)" }
            await DaemonQueue.run { self.bus.publish(DaemonEventType.configUpdated, ["area": "a2a"]) }
            return .object(dropNils: [("agent", try encode(refreshed)), ("warning", warning.map(JSONValue.string))])

        case DaemonMethod.a2aAgentsDelete:
            let id = try params.requiredString("id")
            try await DaemonQueue.run {
                if let agent = try self.store.a2aAgent(id: id), let secret = agent.authSecretName {
                    try? self.secrets.setSecret(nil, for: secret)
                }
                try self.store.deleteA2AAgent(id: id)
                self.bus.publish(DaemonEventType.configUpdated, ["area": "a2a"])
            }
            return ["ok": true]

        case DaemonMethod.a2aAgentsRefresh:
            let id = try params.requiredString("id")
            let agent = try await DaemonQueue.run { () -> A2AAgentRecord in
                guard let agent = try self.store.a2aAgent(id: id) else { throw AgentError.notFound("That agent") }
                return agent
            }
            return ["agent": try encode(try await a2a.refresh(agent))]

        case DaemonMethod.a2aServerSettings:
            return await DaemonQueue.run { self.a2aServerJSON() }

        case DaemonMethod.a2aServerSetSettings:
            var settings = await DaemonQueue.run { self.a2aServer.settings }
            if let enabled = params["enabled"]?.boolValue { settings.enabled = enabled }
            if let host = params["host"]?.stringValue { settings.host = host }
            if let port = params["port"]?.intValue { settings.port = UInt16(clamping: max(0, port)) }
            let wanted = settings
            try await DaemonQueue.run { try self.a2aServer.apply(wanted) }
            if params["rotateToken"]?.boolValue == true { try? secrets.setSecret(nil, for: A2AServer.tokenSecret) }
            return await DaemonQueue.run { self.a2aServerJSON() }

        case DaemonMethod.providersSignInCommand:
            guard let provider = params["provider"]?.stringValue.flatMap(AgentProvider.init(loose:)) else {
                throw AgentError.invalid("Unknown provider")
            }
            return try await DaemonQueue.run {
                guard let command = self.signInCommand(provider) else {
                    throw AgentError.invalid("\(provider.displayName) has no sign-in to run in Terminal. "
                                             + ProviderCatalog.profile(for: provider).signInHint)
                }
                let path = try self.writeSignInScript(provider, command: command)
                return ["command": .array(command.map(JSONValue.string)), "path": .string(path)]
            }

        // MARK: Shared context
        case DaemonMethod.memoryList, DaemonMethod.memoryWrite, DaemonMethod.memoryDelete, DaemonMethod.memoryPin,
             DaemonMethod.artifactsList, DaemonMethod.artifactsGet, DaemonMethod.artifactsDelete:
            return try await DaemonQueue.run { try self.handleContext(method, params) }

        case DaemonMethod.sessionsHandoff:
            return try await handoff(params)

        default:
            throw JSONRPCError.methodNotFound(method)
        }
    }

    private func a2aServerJSON() -> JSONValue {
        let settings = a2aServer.settings
        return .object(dropNils: [
            ("enabled", .bool(settings.enabled)), ("host", .string(settings.host)), ("port", JSONValue(Int(settings.port))),
            ("url", a2aServer.url.map(JSONValue.string)), ("token", settings.enabled ? .string(a2aServer.token) : nil),
            ("cardURL", a2aServer.url.map { .string($0.replacingOccurrences(of: "/a2a", with: "/.well-known/agent-card.json")) }),
        ])
    }

    // MARK: Creating chats

    private func createChat(_ params: JSONValue) async throws -> JSONValue {
        let transport = AgentTransport(rawValue: params["transport"]?.stringValue ?? "acp") ?? .acp
        var provider = params["provider"]?.stringValue.flatMap(AgentProvider.init(loose:))
        var workspace = params["workspacePath"]?.stringValue ?? ""
        let a2aAgentID = params["a2aAgentId"]?.stringValue
        let prompt = params["prompt"]?.stringValue ?? ""
        let attachments = Self.attachments(params)
        let origin: SessionOrigin = params["origin"]?.stringValue == "cli" ? .cli : .user
        let created: ChatSession = try await DaemonQueue.run {
            if transport == .a2a {
                guard let a2aAgentID, let agent = try self.store.a2aAgent(id: a2aAgentID) else {
                    throw AgentError.invalid("Choose a remote agent.")
                }
                provider = agent.provider
                if workspace.isEmpty { workspace = self.options.home }
            }
            let given = params["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = given.flatMap { $0.isEmpty ? nil : Format.summarize($0, limit: 80) }
            let model = (params["model"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            let chat: ChatSession
            if transport == .llm {
                // A chat with a model through the gateway: no folder, agent or permission modes.
                // Tools only from a profile chosen for it, and each call asks first.
                let wanted = model ?? GatewayChat.defaultModel
                let profileID = params["mcpProfileId"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
                if let profileID, (try? self.store.mcpProfile(id: profileID)) == nil {
                    throw AgentError.notFound("That tool profile")
                }
                chat = ChatSession(title: title ?? (prompt.isEmpty ? "New chat" : ChatSession.title(fromPrompt: prompt)),
                                   provider: GatewayChat.family(forModel: wanted, in: self.gateway.config), transport: .llm,
                                   workspacePath: "", model: wanted, mcpProfileID: profileID, origin: origin,
                                   customTitle: title != nil)
            } else {
                guard workspace.hasPrefix("/") else { throw AgentError.invalid("Choose the folder to work in.") }
                // The folder's project settings: its agent when none is named, then its model and permissions.
                let project = transport == .acp ? (try? self.store.project(path: WorkspacePolicy.resolved(workspace))) : nil
                guard let provider = provider ?? project?.provider else {
                    throw AgentError.invalid("provider must be claude, gpt, gemini or antigravity")
                }
                let projectDefaults = project?.defaults(for: provider) ?? (model: nil, permissionMode: nil)
                let settings = try? self.store.providerSettings(provider)
                let defaultMode = projectDefaults.permissionMode ?? settings?.defaultMode ?? ProviderCatalog.defaultMode(for: provider)
                let profileID = params["mcpProfileId"]?.stringValue ?? (try? self.store.defaultMCPProfile())?.id
                chat = ChatSession(title: title ?? (prompt.isEmpty ? "New chat" : ChatSession.title(fromPrompt: prompt)),
                                   provider: provider, transport: transport,
                                   workspacePath: WorkspacePolicy.resolved(workspace),
                                   permissionMode: transport == .a2a ? nil : (params["permissionMode"]?.stringValue ?? defaultMode),
                                   model: transport == .a2a ? nil : (model ?? projectDefaults.model ?? settings?.defaultModel),
                                   mcpProfileID: profileID, origin: origin, a2aAgentID: a2aAgentID,
                                   customTitle: title != nil)
            }
            let created = try self.sessions.create(chat)
            if !prompt.isEmpty || !attachments.isEmpty {
                try self.sessions.startTurn(chatID: created.id, text: prompt, attachments: attachments)
            }
            return try self.store.session(id: created.id) ?? created
        }
        return ["session": try encode(created)]
    }
}

/// How to start an agent, and where the program comes from.
struct AgentLaunchSpec {
    var command: [String]
    var legacy: [String]?
    var environment: [String: String]
    var apiKey: String?
    var source: AdapterStatus.Source
    /// The `authenticate` request to send right after the handshake (see `ACPConnection.launch`).
    var signIn: JSONValue?
}
