import Foundation
import SkyDockKit

/// Sends the gateway's requests to providers with URLSession, streaming the body as it comes.
/// Redirects stay on the same site (requests carry the person's key).
final class URLSessionGatewayTransport: GatewayTransport, @unchecked Sendable {
    let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 3600
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration, delegate: SameSiteRedirects(), delegateQueue: nil)
    }

    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        // The request timeout is also the longest silence allowed between pieces of a stream.
        var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        if !request.body.isEmpty { urlRequest.httpBody = request.body }
        let opened: (URLSession.AsyncBytes, URLResponse)
        do {
            opened = try await session.bytes(for: urlRequest)
        } catch let error as URLError where error.code == .timedOut {
            throw GatewayTimeout()
        }
        let (bytes, response) = opened
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key.lowercased()] = value }
        }
        let body = AsyncThrowingStream<Data, Error> { continuation in
            let reader = Task {
                var buffer = Data()
                do {
                    for try await byte in bytes {
                        buffer.append(byte)
                        // Hand over each line at once (stream events are lines), big bodies in pieces.
                        if byte == 10 || buffer.count >= 16_384 {
                            continuation.yield(buffer)
                            buffer = Data()
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(buffer) }
                    continuation.finish()
                } catch let error as URLError where error.code == .timedOut {
                    continuation.finish(throwing: GatewayTimeout())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                bytes.task.cancel()
            }
        }
        return GatewayUpstreamResponse(status: http.statusCode, headers: headers, body: body)
    }
}

/// The local LLM gateway: an OpenAI-compatible endpoint at `http://127.0.0.1:<port>/v1`, off
/// until the person turns it on. Its settings live in the database (`kv`), the providers' keys
/// and the gateway's own token in the Keychain, and its log keeps metadata only.
final class GatewayService: @unchecked Sendable {
    static let configKey = "gateway.config"
    static let tokenSecret = "skydock.gateway.token"
    /// The log is kept this long (a month's budget needs a month of costs).
    static let keepDays: Double = 35

    let store: Store
    let secrets: SecretStore
    let bus: EventBus
    let limiter = GatewayLimiter()
    private(set) var engine: GatewayEngine!

    private let lock = NSLock()
    private var server: HTTPServer?
    private var current = GatewayConfig()
    private var currentToken: String?
    private var startError: String?
    private var savedSincePrune = 0

    init(store: Store, secrets: SecretStore, bus: EventBus, transport: GatewayTransport = URLSessionGatewayTransport()) {
        self.store = store
        self.secrets = secrets
        self.bus = bus
        engine = GatewayEngine(transport: transport, limiter: limiter, environment: .init(
            config: { [weak self] in self?.config ?? GatewayConfig() },
            key: { [weak self] provider in self?.key(for: provider) },
            token: { [weak self] in self?.lock.locked { self?.currentToken } },
            record: { [weak self] record in self?.save(record) },
            port: { [weak self] in self?.port ?? 0 }))
    }

    // MARK: State (any thread)

    var config: GatewayConfig { lock.locked { current } }
    var port: UInt16 { lock.locked { server?.port ?? 0 } }
    var isRunning: Bool { port != 0 }
    var url: String? { isRunning ? "http://127.0.0.1:\(port)/v1" : nil }
    var lastError: String? { lock.locked { startError } }

    func key(for provider: GatewayProvider) -> String? {
        guard let value = secrets.secret(provider.keySecret)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    // MARK: Lifecycle (state queue)

    func start() {
        var loaded = GatewayConfig()
        if let text = try? store.value(Self.configKey), let json = try? JSONParser.parse(text),
           let decoded = try? json.decode(GatewayConfig.self) {
            loaded = decoded
        }
        lock.locked { current = loaded }
        _ = token
        try? store.pruneGatewayRequests(olderThan: Date().addingTimeInterval(-Self.keepDays * 86_400))
        seedLimiter(loaded)
        restartServer()
    }

    func stop() {
        lock.locked {
            server?.stop()
            server = nil
        }
    }

    /// The token clients send as their API key, made on first use.
    var token: String {
        if let cached = lock.locked({ currentToken }) { return cached }
        let value: String
        if let existing = secrets.secret(Self.tokenSecret), existing.count >= 32 {
            value = existing
        } else {
            value = "sdg_" + randomToken()
            try? secrets.setSecret(value, for: Self.tokenSecret)
        }
        lock.locked { currentToken = value }
        return value
    }

    func rotateToken() {
        let fresh = "sdg_" + randomToken()
        try? secrets.setSecret(fresh, for: Self.tokenSecret)
        lock.locked { currentToken = fresh }
    }

    /// Checks, saves and applies new settings; restarts the endpoint when it has to.
    @discardableResult
    func apply(_ config: GatewayConfig) throws -> GatewayConfig {
        let valid = try config.validated()
        try store.setValue(try JSONValue(encoding: valid).compactText, for: Self.configKey)
        let old = lock.locked { () -> GatewayConfig in
            let previous = current
            current = valid
            return previous
        }
        if old.enabled != valid.enabled || old.port != valid.port || valid.enabled != isRunning { restartServer() }
        bus.publish(DaemonEventType.configUpdated, ["area": "gateway"])
        return valid
    }

    private func restartServer() {
        stop()
        let config = self.config
        guard config.enabled else {
            lock.locked { startError = nil }
            return
        }
        // Bodies may carry images; answers stream, so a request may take a while to read.
        func makeServer() -> HTTPServer {
            HTTPServer(host: "127.0.0.1", port: UInt16(clamping: config.port), maxBodyBytes: 32 * 1_048_576, readTimeout: 30,
                       maxConnections: 32, streamingHandler: { [weak self] request, writer in
                guard let self else {
                    writer.send(.text(503, "Stopping"))
                    return
                }
                self.engine.handle(request, writer)
            })
        }
        // A server that just stopped on this port closes its socket a moment later: try a few
        // times before calling the port taken.
        for attempt in 0..<10 {
            let server = makeServer()
            do {
                try server.start()
                lock.locked {
                    self.server = server
                    startError = nil
                }
                return
            } catch {
                if attempt < 9 { usleep(50_000) }
            }
        }
        lock.locked { startError = "Port \(config.port) is in use or can't be opened. Pick another port." }
    }

    // MARK: Log (state queue, except `save`)

    private func save(_ record: GatewayRequestRecord) {
        DaemonQueue.state.async { [weak self] in
            guard let self else { return }
            try? self.store.saveGatewayRequest(record)
            self.savedSincePrune += 1
            if self.savedSincePrune >= 500 {
                self.savedSincePrune = 0
                try? self.store.pruneGatewayRequests(olderThan: Date().addingTimeInterval(-Self.keepDays * 86_400))
            }
            self.bus.publish(DaemonEventType.gatewayRequest, .object(dropNils: [
                ("provider", record.provider.map(JSONValue.string)), ("status", JSONValue(record.status)),
            ]))
        }
    }

    /// Outcomes that never reached the provider, so they don't count against its limits.
    static let notSent: Set<String> = ["no_key", "invalid_request", "cooldown", "rpm", "rpd", "tpm", "tpd", "daily_budget",
                                       "monthly_budget"]

    /// Restores the last day's counts and this month's spending after a restart.
    private func seedLimiter(_ config: GatewayConfig) {
        let now = Date()
        let recent = (try? store.gatewayRequests(since: now.addingTimeInterval(-86_400), limit: 100_000)) ?? []
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: now)
        let startOfMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? startOfDay
        for provider in config.providers {
            var requests: [(at: Date, tokens: Int)] = []
            for record in recent {
                for attempt in record.attempts where attempt.provider == provider.id && !Self.notSent.contains(attempt.outcome) {
                    let answered = record.provider == provider.id && attempt.outcome != "unreachable"
                    requests.append((record.startedAt, answered ? record.inputTokens + record.outputTokens : 0))
                }
            }
            limiter.seed(provider: provider.id, requests: requests,
                         costToday: (try? store.gatewayCost(provider: provider.id, since: startOfDay)) ?? 0,
                         costThisMonth: (try? store.gatewayCost(provider: provider.id, since: startOfMonth)) ?? 0)
        }
    }

    // MARK: Socket API

    /// Everything the app's Gateway settings show.
    func statusJSON() -> JSONValue {
        let config = self.config
        let providers: [JSONValue] = config.providers.map { provider in
            let preset = provider.presetInfo
            return .object(dropNils: [
                ("id", .string(provider.id)), ("name", .string(provider.name)), ("preset", .string(provider.preset)),
                ("baseURL", .string(provider.baseURL)), ("format", .string(provider.format.rawValue)),
                ("enabled", .bool(provider.enabled)), ("isLocal", .bool(provider.isLocal)), ("needsKey", .bool(provider.needsKey)),
                ("keySet", .bool(key(for: provider) != nil)), ("keySecret", .string(provider.keySecret)),
                ("models", .array(provider.models.map(JSONValue.string))),
                ("limits", (try? JSONValue(encoding: provider.limits)) ?? [:]),
                ("usage", (try? JSONValue(encoding: limiter.usage(provider: provider.id))) ?? [:]),
                ("blocked", limiter.check(provider: provider.id, limits: provider.limits).map { JSONValue.string($0.code) }),
                ("keysURL", preset?.keysURL.map(JSONValue.string)), ("note", preset?.note.map(JSONValue.string)),
            ])
        }
        let presets: [JSONValue] = GatewayPresets.all.map { preset in
            .object(dropNils: [
                ("id", .string(preset.id)), ("name", .string(preset.name)), ("baseURL", .string(preset.baseURL)),
                ("format", .string(preset.format.rawValue)), ("needsKey", .bool(preset.needsKey)), ("isLocal", .bool(preset.isLocal)),
                ("keysURL", preset.keysURL.map(JSONValue.string)), ("note", preset.note.map(JSONValue.string)),
            ])
        }
        return .object(dropNils: [
            ("enabled", .bool(config.enabled)), ("running", .bool(isRunning)), ("port", JSONValue(config.port)),
            ("url", url.map(JSONValue.string)), ("error", lastError.map(JSONValue.string)),
            ("firstByteTimeout", JSONValue(config.firstByteTimeout)),
            ("providers", .array(providers)), ("routes", (try? JSONValue(encoding: config.routes)) ?? []),
            ("models", .array(GatewayRouter.modelList(config).map { .string($0.id) })),
            ("presets", .array(presets)),
            ("config", (try? JSONValue(encoding: config)) ?? [:]),
        ])
    }

    /// Fetches a provider's models and keeps them, with the current default still first.
    func refreshModels(providerID: String) async throws -> [String] {
        guard let provider = config.provider(providerID) else { throw AgentError.notFound("The provider “\(providerID)”") }
        if provider.needsKey, key(for: provider) == nil {
            throw AgentError.invalid("Add \(provider.name)'s API key first.")
        }
        var models = try await engine.fetchModels(provider: provider, key: key(for: provider))
        guard !models.isEmpty else { throw AgentError.invalid("\(provider.name) didn't list any models.") }
        if let current = provider.models.first, let index = models.firstIndex(of: current) {
            models.remove(at: index)
            models.insert(current, at: 0)
        }
        let fetched = models
        try await DaemonQueue.run {
            var config = self.config
            guard let index = config.providers.firstIndex(where: { $0.id == providerID }) else { return }
            config.providers[index].models = fetched
            try self.apply(config)
        }
        return fetched
    }
}
