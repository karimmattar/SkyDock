import Dispatch
import Foundation

// MARK: - Transport

/// A request to a provider.
public struct GatewayUpstreamRequest: Sendable {
    public var method: String
    public var url: URL
    public var headers: [(String, String)]
    public var body: Data
    /// Seconds to wait for the provider to start answering (and between pieces of a stream).
    public var timeout: TimeInterval

    public init(method: String = "POST", url: URL, headers: [(String, String)], body: Data = Data(), timeout: TimeInterval) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }

    public func header(_ name: String) -> String? {
        headers.last { $0.0.lowercased() == name.lowercased() }?.1
    }
}

/// A provider's answer, its body arriving in pieces. Stopping the iteration cancels the request.
public struct GatewayUpstreamResponse: Sendable {
    public var status: Int
    /// Lower-case names.
    public var headers: [String: String]
    public var body: AsyncThrowingStream<Data, Error>

    public init(status: Int, headers: [String: String], body: AsyncThrowingStream<Data, Error>) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, last in last })
        self.body = body
    }
}

/// Sends requests to providers. The daemon uses URLSession; tests use a fake.
public protocol GatewayTransport: Sendable {
    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse
}

public struct GatewayTimeout: Error {
    public init() {}
}

// MARK: - Records

/// One provider tried for a request.
public struct GatewayAttempt: Codable, Equatable, Sendable {
    public var provider: String
    public var model: String
    /// "ok", "no_key", a limit code ("rpm", "cooldown", ...), "http_<status>", "timeout",
    /// "unreachable", "stream_error", "empty".
    public var outcome: String

    public init(provider: String, model: String, outcome: String) {
        self.provider = provider
        self.model = model
        self.outcome = outcome
    }
}

/// What the gateway keeps about a request: metadata only, never the messages or the answer.
public struct GatewayRequestRecord: Codable, Equatable, Sendable {
    public var id: String
    public var startedAt: Date
    public var durationMs: Int
    /// Until the first byte of a streamed answer.
    public var firstByteMs: Int?
    public var requestedModel: String
    /// The provider and model that answered (nil when none did).
    public var provider: String?
    public var model: String?
    public var status: Int
    public var stream: Bool
    public var inputTokens: Int
    public var outputTokens: Int
    public var estimated: Bool
    public var cost: Double?
    public var attempts: [GatewayAttempt]
    /// SkyDock's own short description of a failure (never provider text with request content).
    public var error: String?

    public init(id: String, startedAt: Date, durationMs: Int, firstByteMs: Int?, requestedModel: String, provider: String?,
                model: String?, status: Int, stream: Bool, inputTokens: Int, outputTokens: Int, estimated: Bool, cost: Double?,
                attempts: [GatewayAttempt], error: String?) {
        self.id = id
        self.startedAt = startedAt
        self.durationMs = durationMs
        self.firstByteMs = firstByteMs
        self.requestedModel = requestedModel
        self.provider = provider
        self.model = model
        self.status = status
        self.stream = stream
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.estimated = estimated
        self.cost = cost
        self.attempts = attempts
        self.error = error
    }
}

// MARK: - Output

/// Writes an answer from async code without holding a Swift concurrency thread while a slow
/// client reads: each write runs on the request's own queue, and the caller awaits it.
public final class GatewayOutput: @unchecked Sendable {
    private let writer: HTTPResponseWriter
    private let queue = DispatchQueue(label: "app.skydock.gateway.output")

    public init(_ writer: HTTPResponseWriter) { self.writer = writer }

    private func run<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }

    public func send(_ response: HTTPResponse) async { await run { self.writer.send(response) } }
    public func startStream(status: Int, headers: [(String, String)]) async -> Bool {
        await run { self.writer.startStream(status: status, headers: headers) }
    }
    public func write(_ data: Data) async -> Bool { await run { self.writer.write(data) } }
    public func finish() async { await run { self.writer.finish() } }
}

// MARK: - Engine

/// The API format a client speaks.
public enum GatewayDialect: Sendable {
    /// Chat Completions (`/v1/chat/completions`).
    case openAI
    /// Anthropic Messages (`/v1/messages`).
    case anthropic
    /// OpenAI Responses (`/v1/responses`), which Codex speaks.
    case responses
    /// Google's Gemini API (`/v1beta/models/<model>:generateContent`), which Gemini CLI and
    /// Antigravity speak. Translated to Chat Completions on the way in.
    case gemini
}

/// The gateway's request handling, independent of sockets, Keychain and storage, which the
/// daemon supplies.
///
/// - `GET /v1/models` lists routes (`skydock/<name>`) and every `provider/model`.
/// - `POST /v1/chat/completions` (OpenAI format) and `POST /v1/messages` (Anthropic format),
///   streaming or not, try the request's targets in order. It moves to the next on a 429, a 5xx, a timeout or a provider it can't reach,
///   and skips providers without a key or at one of the person's limits. Once a provider
///   starts answering, the answer comes from that provider alone. A 402 (out of credits) and a
///   404 (that provider doesn't have the model, such as one it retired) also move on. Any other
///   4xx is the request's own problem and goes straight back.
/// - `POST /v1/responses` (OpenAI's Responses format, which Codex speaks) works the same way.
/// - `POST /v1beta/models/<model>:generateContent` and `:streamGenerateContent` (Google's Gemini
///   format, which Gemini CLI and Antigravity speak) too, and `:countTokens` gets a rough count.
/// - `POST /v1/messages/count_tokens` answers with SkyDock's rough count.
public final class GatewayEngine: @unchecked Sendable {
    public struct Environment: Sendable {
        public var config: @Sendable () -> GatewayConfig
        /// The provider's key from the Keychain.
        public var key: @Sendable (GatewayProvider) -> String?
        /// The token clients must send. Nil refuses every request.
        public var token: @Sendable () -> String?
        public var record: @Sendable (GatewayRequestRecord) -> Void
        /// The port the gateway listens on, for the browser `Origin` check.
        public var port: @Sendable () -> UInt16

        public init(config: @escaping @Sendable () -> GatewayConfig, key: @escaping @Sendable (GatewayProvider) -> String?,
                    token: @escaping @Sendable () -> String?, record: @escaping @Sendable (GatewayRequestRecord) -> Void,
                    port: @escaping @Sendable () -> UInt16) {
            self.config = config
            self.key = key
            self.token = token
            self.record = record
            self.port = port
        }
    }

    /// The most SkyDock reads of a provider's whole (non-streamed) answer.
    public static let maxResponseBytes = 32 * 1_048_576

    public let transport: GatewayTransport
    public let limiter: GatewayLimiter
    public let environment: Environment
    private let clock: @Sendable () -> Date

    public init(transport: GatewayTransport, limiter: GatewayLimiter, environment: Environment,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.limiter = limiter
        self.environment = environment
        self.clock = clock
    }

    /// For `HTTPServer(streamingHandler:)`.
    public func handle(_ request: HTTPRequest, _ writer: HTTPResponseWriter) {
        let output = GatewayOutput(writer)
        Task { await self.respond(to: request, output: output) }
    }

    /// A `Host` naming this Mac (any port). A page that renames itself to reach 127.0.0.1 (DNS
    /// rebinding) sends its own name instead.
    public static func isLoopbackHost(_ value: String) -> Bool {
        var host = value.trimmingCharacters(in: .whitespaces).lowercased()
        if host.hasPrefix("[") {
            guard let end = host.firstIndex(of: "]") else { return false }
            host = String(host[...end])
        } else if let colon = host.lastIndex(of: ":") {
            host = String(host[..<colon])
        }
        return ["127.0.0.1", "localhost", "[::1]"].contains(host)
    }

    public func respond(to request: HTTPRequest, output: GatewayOutput) async {
        var path = request.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let gemini = GatewayGemini.parse(path: path)
        // `/model/<model>/v1/…`: every request goes to that model (see `GatewayRouter.baseURL`).
        let pinned = GatewayRouter.pinnedModel(in: path)
        if gemini == nil, let pinned { path = pinned.rest }
        let dialect: GatewayDialect = gemini != nil ? .gemini
            : path.hasPrefix("/v1/messages") ? .anthropic : path == "/v1/responses" ? .responses : .openAI
        if let host = request.header("host"), !Self.isLoopbackHost(host) {
            await output.send(errorResponse(dialect, 403, "Host not allowed", type: "permission_error"))
            return
        }
        if let origin = request.header("origin"), !MCPHTTPEndpoint.isLocalOrigin(origin, port: environment.port()) {
            await output.send(errorResponse(dialect, 403, "Origin not allowed", type: "permission_error"))
            return
        }
        guard let expected = environment.token(), !expected.isEmpty else {
            await output.send(errorResponse(dialect, 503, "The SkyDock gateway isn't ready", type: "server_error"))
            return
        }
        // Gemini clients send their key as `x-goog-api-key` (or `?key=`).
        let presented = MCPHTTPEndpoint.bearerToken(request.header("authorization")) ?? request.header("x-api-key")
            ?? request.header("x-goog-api-key") ?? request.query["key"]
        guard let presented, MCPHTTPEndpoint.constantTimeEquals(presented, expected) else {
            var response = errorResponse(dialect, 401, "Send your SkyDock gateway token as the API key",
                                         type: "authentication_error", code: "invalid_api_key")
            response.headers.append(("WWW-Authenticate", "Bearer"))
            await output.send(response)
            return
        }
        if let gemini {
            guard request.method == "POST" else { return await output.send(methodNotAllowed(dialect)) }
            if let type = request.header("content-type"), !type.lowercased().hasPrefix("application/json") {
                return await output.send(errorResponse(dialect, 415, "Send application/json", type: "invalid_request_error"))
            }
            guard let body = try? JSONParser.parse(String(decoding: request.body, as: UTF8.self)), body.objectValue != nil else {
                return await output.send(errorResponse(dialect, 400, "The body isn't a JSON object", type: "invalid_request_error"))
            }
            await respondToGemini(gemini, body: body, output: output)
            return
        }
        switch path {
        case "/v1/models":
            guard request.method == "GET" else { return await output.send(methodNotAllowed(dialect)) }
            await output.send(models())
        case "/v1/chat/completions", "/v1/messages", "/v1/messages/count_tokens", "/v1/responses":
            guard request.method == "POST" else { return await output.send(methodNotAllowed(dialect)) }
            if let type = request.header("content-type"), !type.lowercased().hasPrefix("application/json") {
                return await output.send(errorResponse(dialect, 415, "Send application/json", type: "invalid_request_error"))
            }
            guard var body = try? JSONParser.parse(String(decoding: request.body, as: UTF8.self)), body.objectValue != nil else {
                return await output.send(errorResponse(dialect, 400, "The body isn't a JSON object", type: "invalid_request_error"))
            }
            if let pinned { body = body.setting("model", to: .string(pinned.model)) }
            switch path {
            case "/v1/chat/completions":
                await respondLocally(body: body, output: output)
            case "/v1/messages":
                await respondToMessages(body: body, headers: request.headers, output: output)
            case "/v1/responses":
                await respondToResponses(body: body, output: output)
            default:
                let characters = GatewayAnthropic.promptCharacters(body)
                await output.send(.json(200, ["input_tokens": JSONValue(GatewayOpenAI.estimateTokens(characters: characters))]))
            }
        default:
            await output.send(errorResponse(dialect, 404, "SkyDock's gateway has no \(request.method) \(path)",
                                            type: "invalid_request_error", code: "not_found"))
        }
    }

    /// An error in the format the client speaks.
    func errorResponse(_ dialect: GatewayDialect, _ status: Int, _ message: String, type: String, code: String? = nil,
                       headers: [(String, String)] = []) -> HTTPResponse {
        switch dialect {
        case .openAI, .responses:
            return GatewayOpenAI.errorResponse(status, message, type: type, code: code, headers: headers)
        case .anthropic:
            var response = HTTPResponse.json(status, GatewayAnthropic.error(
                message, type: GatewayAnthropic.errorType(status: status, openAIType: type)))
            response.headers.append(contentsOf: headers)
            return response
        case .gemini:
            return GatewayGemini.errorResponse(status, message, headers: headers)
        }
    }

    /// A Gemini API call that has passed the checks.
    func respondToGemini(_ call: GatewayGemini.Call, body: JSONValue, output: GatewayOutput) async {
        if call.operation == .countTokens {
            let characters = GatewayGemini.promptCharacters(body)
            return await output.send(.json(200, ["totalTokens": JSONValue(GatewayOpenAI.estimateTokens(characters: characters))]))
        }
        let request: JSONValue
        do {
            request = try GatewayGemini.chatRequest(from: body, stream: call.operation == .stream)
        } catch {
            let message = (error as? GatewayGemini.TranslationError)?.description ?? "SkyDock couldn't read the request"
            return await output.send(errorResponse(.gemini, 400, message, type: "invalid_request_error"))
        }
        await chat(body: request, model: call.model, dialect: .gemini, output: output)
    }

    /// A Responses request that has passed the checks.
    func respondToResponses(body: JSONValue, output: GatewayOutput) async {
        guard let model = body["model"]?.stringValue, !model.isEmpty else {
            return await output.send(errorResponse(.responses, 400, "model is required", type: "invalid_request_error"))
        }
        guard body["input"]?.stringValue != nil || !(body["input"]?.arrayValue?.isEmpty ?? true) else {
            return await output.send(errorResponse(.responses, 400, "input is required", type: "invalid_request_error"))
        }
        if body["previous_response_id"] != nil {
            // SkyDock keeps no answers, so it can't continue one: the client must send the whole conversation.
            return await output.send(errorResponse(.responses, 400, "SkyDock's gateway doesn't keep responses; "
                                                   + "send the whole conversation instead of previous_response_id",
                                                   type: "invalid_request_error"))
        }
        await chat(body: body, model: model, dialect: .responses, output: output)
    }

    /// True when a provider gets the client's request as it came: Claude for Anthropic clients,
    /// OpenAI for Responses clients.
    static func passesThrough(_ dialect: GatewayDialect, _ provider: GatewayProvider) -> Bool {
        switch dialect {
        case .openAI: return false
        case .anthropic: return provider.format == .anthropic
        case .responses: return provider.format == .openAI && provider.preset == "openai"
        case .gemini: return false
        }
    }

    /// An Anthropic Messages request that has passed the checks.
    func respondToMessages(body: JSONValue, headers: [String: String], output: GatewayOutput) async {
        guard let model = body["model"]?.stringValue, !model.isEmpty else {
            return await output.send(errorResponse(.anthropic, 400, "model: Field required", type: "invalid_request_error"))
        }
        guard let messages = body["messages"]?.arrayValue, !messages.isEmpty else {
            return await output.send(errorResponse(.anthropic, 400, "messages: Field required", type: "invalid_request_error"))
        }
        // `anthropic-version`, `anthropic-beta` and any newer `anthropic-*` header go to Claude as sent.
        let forward = headers.filter { $0.key.hasPrefix("anthropic-") }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        await chat(body: body, model: model, dialect: .anthropic, forwardHeaders: forward, output: output)
    }

    /// A Chat Completions request that has passed the checks (or comes from SkyDock itself).
    func respondLocally(body: JSONValue, output: GatewayOutput) async {
        guard let model = body["model"]?.stringValue, !model.isEmpty else {
            return await output.send(GatewayOpenAI.errorResponse(400, "model is required", type: "invalid_request_error"))
        }
        guard let messages = body["messages"]?.arrayValue, !messages.isEmpty else {
            return await output.send(GatewayOpenAI.errorResponse(400, "messages is required", type: "invalid_request_error"))
        }
        await chat(body: body, model: model, output: output)
    }

    private func methodNotAllowed(_ dialect: GatewayDialect) -> HTTPResponse {
        errorResponse(dialect, 405, "Method not allowed", type: "invalid_request_error")
    }

    private func models() -> HTTPResponse {
        let data: [JSONValue] = GatewayRouter.modelList(environment.config()).map { entry in
            ["id": .string(entry.id), "object": "model", "created": 0, "owned_by": .string(entry.ownedBy)]
        }
        return .json(200, ["object": "list", "data": .array(data)])
    }

    // MARK: Chat

    private struct Failure {
        var status: Int
        var message: String
    }

    private enum Outcome {
        case answered
        case tryNext(String)
    }

    private struct Context {
        let id = "req_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24)
        let started: Date
        let requestedModel: String
        let dialect: GatewayDialect
        /// A Responses request's tools, by the name the model sees.
        var tools = GatewayResponses.ToolMap()
        let stream: Bool
        let clientWantsUsage: Bool
        let promptCharacters: Int
        var attempts: [GatewayAttempt] = []
    }

    private func milliseconds(since date: Date) -> Int { max(0, Int(clock().timeIntervalSince(date) * 1000)) }

    private func finishRecord(_ context: Context, status: Int, provider: String? = nil, model: String? = nil,
                              usage: GatewayUsage? = nil, cost: Double? = nil, firstByteMs: Int? = nil, error: String? = nil) {
        environment.record(GatewayRequestRecord(
            id: String(context.id), startedAt: context.started, durationMs: milliseconds(since: context.started),
            firstByteMs: firstByteMs, requestedModel: String(context.requestedModel.prefix(200)), provider: provider, model: model,
            status: status, stream: context.stream, inputTokens: usage?.input ?? 0, outputTokens: usage?.output ?? 0,
            estimated: usage?.estimated ?? false, cost: cost, attempts: context.attempts, error: error))
    }

    private func chat(body: JSONValue, model: String, dialect: GatewayDialect = .openAI,
                      forwardHeaders: [(String, String)] = [], output: GatewayOutput) async {
        let config = environment.config()
        var context = Context(started: clock(), requestedModel: model, dialect: dialect, stream: body["stream"]?.boolValue == true,
                              clientWantsUsage: dialect == .openAI && body[path: "stream_options", "include_usage"]?.boolValue == true,
                              promptCharacters: dialect == .anthropic ? GatewayAnthropic.promptCharacters(body)
                                  : dialect == .responses ? GatewayResponses.promptCharacters(body)
                                  : GatewayOpenAI.promptCharacters(body))
        if dialect == .responses { context.tools = GatewayResponses.ToolMap(body) }
        let targets: [GatewayTarget]
        do {
            targets = try GatewayRouter.targets(for: model, in: config)
        } catch {
            let message = (error as? GatewayRouter.NotFound)?.description ?? "No provider is set up for “\(model)”."
            await output.send(errorResponse(context.dialect, 404, message, type: "invalid_request_error", code: "model_not_found"))
            finishRecord(context, status: 404, error: "model not found")
            return
        }
        let estimate = GatewayOpenAI.estimateTokens(characters: context.promptCharacters)
        var lastFailure: Failure?
        var soonest: Date?
        var limitNotes: [String] = []

        for target in targets {
            guard let provider = config.provider(target.provider), provider.enabled else { continue }
            // Local servers need no key, but get one when it's saved (a local proxy may want it).
            let key = environment.key(provider).flatMap { $0.isEmpty ? nil : $0 }
            if provider.needsKey, key == nil {
                context.attempts.append(GatewayAttempt(provider: provider.id, model: target.model, outcome: "no_key"))
                limitNotes.append("\(provider.name): no API key")
                continue
            }
            if provider.rateLimitsPerModel, let until = limiter.coolingDown(provider: provider.id, model: target.model) {
                context.attempts.append(GatewayAttempt(provider: provider.id, model: target.model, outcome: "cooldown"))
                limitNotes.append("\(provider.name) \(target.model): rate limited by the provider")
                soonest = min(soonest ?? until, until)
                continue
            }
            let ticket: GatewayLimiter.Ticket
            switch limiter.admit(provider: provider.id, limits: provider.limits, estimatedTokens: estimate) {
            case let .failure(blocked):
                context.attempts.append(GatewayAttempt(provider: provider.id, model: target.model, outcome: blocked.block.code))
                limitNotes.append("\(provider.name): \(blocked.block)")
                let until: Date
                switch blocked.block {
                case let .coolingDown(date): until = date
                case .requestsPerMinute, .tokensPerMinute: until = clock().addingTimeInterval(60)
                default: until = clock().addingTimeInterval(3600)
                }
                soonest = min(soonest ?? until, until)
                continue
            case let .success(admitted):
                ticket = admitted
            }

            let upstream: GatewayUpstreamRequest
            do {
                upstream = try upstreamRequest(provider: provider, model: target.model, body: body, key: key,
                                               stream: context.stream, timeout: config.firstByteTimeout,
                                               dialect: dialect, forwardHeaders: forwardHeaders)
            } catch {
                limiter.complete(ticket, tokens: 0, cost: nil)
                let message = (error as? GatewayAnthropic.TranslationError)?.description
                    ?? (error as? GatewayResponses.TranslationError)?.description ?? "SkyDock couldn't build the request"
                context.attempts.append(GatewayAttempt(provider: provider.id, model: target.model, outcome: "invalid_request"))
                await output.send(errorResponse(context.dialect, 400, message, type: "invalid_request_error"))
                finishRecord(context, status: 400, error: "invalid request")
                return
            }

            let response: GatewayUpstreamResponse
            do {
                response = try await transport.send(upstream)
            } catch {
                limiter.complete(ticket, tokens: 0, cost: nil)
                let outcome = error is GatewayTimeout ? "timeout" : "unreachable"
                context.attempts.append(GatewayAttempt(provider: provider.id, model: target.model, outcome: outcome))
                lastFailure = Failure(status: error is GatewayTimeout ? 504 : 502,
                                      message: error is GatewayTimeout ? "\(provider.name) didn't answer in time"
                                                                       : "\(provider.name) couldn't be reached")
                continue
            }

            guard (200..<300).contains(response.status) else {
                let errorBody = await Self.collect(response.body, limit: 65_536)
                limiter.complete(ticket, tokens: 0, cost: nil)
                let status = response.status
                context.attempts.append(GatewayAttempt(provider: provider.id, model: target.model, outcome: "http_\(status)"))
                let detail = GatewayOpenAI.errorMessage(errorBody ?? Data()).map { String($0.prefix(500)) } ?? "HTTP \(status)"
                if status == 429 {
                    let until = clock().addingTimeInterval(GatewayRetryAfter.wait(headers: response.headers, now: clock()))
                    if provider.rateLimitsPerModel {
                        limiter.coolDown(provider: provider.id, model: target.model, until: until)
                        limitNotes.append("\(provider.name) \(target.model): rate limited by the provider")
                    } else {
                        limiter.coolDown(provider: provider.id, until: until)
                        limitNotes.append("\(provider.name): rate limited by the provider")
                    }
                    soonest = min(soonest ?? until, until)
                    lastFailure = Failure(status: 429, message: "\(provider.name): \(detail)")
                    continue
                }
                if status >= 500 || status == 408 {
                    lastFailure = Failure(status: 502, message: "\(provider.name): \(detail)")
                    continue
                }
                if status == 402 {
                    // Out of credits (OpenRouter, DeepSeek): the account's problem, not the
                    // request's, so another provider may still answer. No cool-down: credits can
                    // be added at any moment. The provider's message (how much it can afford)
                    // reaches the client if nobody answers.
                    lastFailure = Failure(status: 402, message: "\(provider.name): \(detail)")
                    continue
                }
                if status == 404 {
                    // The provider doesn't have this model (retired, renamed, or not for this
                    // API, like OpenRouter's batch models). The route's next model may answer; if
                    // none does, the provider's own words reach the client.
                    lastFailure = Failure(status: 404, message: "\(provider.name): \(detail)")
                    continue
                }
                if dialect == .anthropic, provider.format == .anthropic, let errorBody {
                    // Claude's own error, as sent: Claude Code recovers from some by their wording.
                    await output.send(HTTPResponse(status: status, headers: [("Content-Type", "application/json"),
                                                                             ("X-SkyDock-Provider", provider.id)], body: errorBody))
                    finishRecord(context, status: status, provider: provider.id, model: target.model, error: "provider refused (\(status))")
                    return
                }
                let type = status == 401 || status == 403 ? "authentication_error" : "invalid_request_error"
                await output.send(errorResponse(context.dialect, status, "\(provider.name): \(detail)", type: type,
                                                headers: [("X-SkyDock-Provider", provider.id)]))
                finishRecord(context, status: status, provider: provider.id, model: target.model, error: "provider refused (\(status))")
                return
            }

            let outcome: Outcome
            if context.stream {
                outcome = await relayStream(response, provider: provider, model: target.model, ticket: ticket,
                                            context: &context, output: output)
            } else {
                outcome = await relayWhole(response, provider: provider, model: target.model, ticket: ticket,
                                           context: &context, output: output)
            }
            switch outcome {
            case .answered:
                return
            case let .tryNext(reason):
                context.attempts.append(GatewayAttempt(provider: provider.id, model: target.model, outcome: reason))
                lastFailure = Failure(status: 502, message: "\(provider.name) sent an answer SkyDock couldn't read")
            }
        }

        // Nobody answered.
        if context.attempts.isEmpty {
            await output.send(errorResponse(context.dialect, 503, "No provider for “\(model)” is turned on", type: "server_error",
                                                          code: "no_provider"))
            finishRecord(context, status: 503, error: "no provider enabled")
            return
        }
        let onlyLimits = lastFailure == nil || lastFailure?.status == 429
        if onlyLimits, let soonest {
            let wait = max(1, Int(soonest.timeIntervalSince(clock()).rounded(.up)))
            let message = "Every provider for “\(model)” is at a limit (" + limitNotes.joined(separator: "; ") + ")"
            await output.send(errorResponse(context.dialect, 429, message, type: "rate_limit_error", code: "rate_limit_exceeded",
                                                          headers: [("Retry-After", String(wait))]))
            finishRecord(context, status: 429, error: "all providers at a limit")
            return
        }
        if let lastFailure {
            var message = lastFailure.message
            if !limitNotes.isEmpty { message += " (also skipped: " + limitNotes.joined(separator: "; ") + ")" }
            let status = lastFailure.status == 429 ? 502 : lastFailure.status
            await output.send(errorResponse(context.dialect, status, message, type: "upstream_error", code: "upstream_failed"))
            finishRecord(context, status: status, error: "no provider answered")
            return
        }
        let message = "No provider for “\(model)” can take requests (" + limitNotes.joined(separator: "; ") + ")"
        await output.send(errorResponse(context.dialect, 503, message, type: "server_error", code: "no_provider"))
        finishRecord(context, status: 503, error: "no usable provider")
    }

    // MARK: Building requests

    func upstreamRequest(provider: GatewayProvider, model: String, body: JSONValue, key: String?, stream: Bool,
                         timeout: TimeInterval, dialect: GatewayDialect = .openAI,
                         forwardHeaders: [(String, String)] = []) throws -> GatewayUpstreamRequest {
        if dialect == .responses {
            if !Self.passesThrough(dialect, provider) {
                // Everyone else gets Chat Completions (and Claude, from there, its own format).
                return try upstreamRequest(provider: provider, model: model, body: try GatewayResponses.chatRequest(from: body),
                                           key: key, stream: stream, timeout: timeout)
            }
            guard let url = URL(string: provider.baseURL + "/responses") else {
                throw GatewayConfigError("\(provider.name)'s address isn't a valid URL.")
            }
            var headers: [(String, String)] = [("Content-Type", "application/json"),
                                               ("Accept", stream ? "text/event-stream" : "application/json")]
            if let key { headers.append(("Authorization", "Bearer \(key)")) }
            return GatewayUpstreamRequest(url: url, headers: headers, body: Data(body.setting("model", to: .string(model)).compactText.utf8),
                                          timeout: timeout)
        }
        var headers: [(String, String)] = [("Content-Type", "application/json"),
                                           ("Accept", stream ? "text/event-stream" : "application/json")]
        let payload: JSONValue
        let path: String
        switch provider.format {
        case .openAI:
            path = "/chat/completions"
            var source = dialect == .anthropic ? try GatewayAnthropic.openAIRequest(from: body) : body
            // Thought signatures are for Google only, and Google wants one on every step's
            // first call: a client that lost it gets Google's stand-in.
            source = provider.preset == "google" ? GatewayGemini.withSignatures(source) : GatewayGemini.withoutSignatures(source)
            var openAI = source.setting("model", to: .string(model))
            // OpenAI's newer models refuse `max_tokens` and take only `max_completion_tokens`
            // (which its older ones take too), whatever API the client speaks. SkyDock's own
            // chats send `max_tokens`, which every other provider reads.
            if provider.preset == "openai", let maxTokens = openAI["max_tokens"] {
                openAI = openAI.removing("max_tokens")
                if openAI["max_completion_tokens"] == nil { openAI = openAI.setting("max_completion_tokens", to: maxTokens) }
            }
            if stream, provider.reportsStreamUsage {
                let options = (body["stream_options"]?.objectValue != nil ? body["stream_options"]! : [:])
                openAI = openAI.setting("stream_options", to: options.setting("include_usage", to: true))
            }
            payload = openAI
            if let key { headers.append(("Authorization", "Bearer \(key)")) }
            if provider.preset == "openrouter" { headers.append(("X-Title", "SkyDock")) }
        case .anthropic:
            path = "/messages"
            if let key { headers.append(("x-api-key", key)) }
            if dialect == .anthropic {
                // The client's request and `anthropic-*` headers, as sent: only the model changes.
                payload = body.setting("model", to: .string(model))
                if !forwardHeaders.contains(where: { $0.0 == "anthropic-version" }) {
                    headers.append(("anthropic-version", GatewayAnthropic.version))
                }
                headers.append(contentsOf: forwardHeaders)
            } else {
                payload = try GatewayAnthropic.request(from: body, model: model)
                headers.append(("anthropic-version", GatewayAnthropic.version))
            }
        }
        guard let url = URL(string: provider.baseURL + path) else {
            throw GatewayConfigError("\(provider.name)'s address isn't a valid URL.")
        }
        return GatewayUpstreamRequest(url: url, headers: headers, body: Data(payload.compactText.utf8), timeout: timeout)
    }

    /// The models a provider offers (`GET <base>/models`), for Settings.
    public func fetchModels(provider: GatewayProvider, key: String?, timeout: TimeInterval = 20) async throws -> [String] {
        guard let url = URL(string: provider.baseURL + "/models") else {
            throw GatewayConfigError("\(provider.name)'s address isn't a valid URL.")
        }
        var headers: [(String, String)] = [("Accept", "application/json")]
        if let key, !key.isEmpty {
            switch provider.format {
            case .openAI: headers.append(("Authorization", "Bearer \(key)"))
            case .anthropic:
                headers.append(("x-api-key", key))
                headers.append(("anthropic-version", GatewayAnthropic.version))
            }
        }
        let response = try await transport.send(GatewayUpstreamRequest(method: "GET", url: url, headers: headers, timeout: timeout))
        let body = await Self.collect(response.body, limit: 8 * 1_048_576) ?? Data()
        guard (200..<300).contains(response.status) else {
            throw GatewayConfigError("\(provider.name) answered \(response.status): "
                                     + (GatewayOpenAI.errorMessage(body).map { String($0.prefix(300)) } ?? "no details"))
        }
        guard let json = try? JSONParser.parse(String(decoding: body, as: UTF8.self)) else {
            throw GatewayConfigError("\(provider.name) sent a model list SkyDock couldn't read.")
        }
        // OpenAI and Anthropic: {"data":[{"id":...}]}; Ollama's native list: {"models":[{"name":...}]}.
        let entries = json["data"]?.arrayValue ?? json["models"]?.arrayValue ?? []
        var ids: [String] = []
        for entry in entries {
            guard var id = entry["id"]?.stringValue ?? entry["name"]?.stringValue else { continue }
            // Gemini's OpenAI-compatible list names models "models/<id>".
            if provider.preset == "google", id.hasPrefix("models/") { id.removeFirst("models/".count) }
            // OpenRouter lists batch-only variants that its chat API refuses (404), so a chat
            // with one could never answer.
            if provider.preset == "openrouter", id.hasSuffix(":batch") { continue }
            // Google lists models that can't chat (speech, embeddings, images…).
            if provider.preset == "google", GatewayPresets.isGoogleNonChatModel(id) { continue }
            if !id.isEmpty, !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    // MARK: Relaying answers

    static func collect(_ body: AsyncThrowingStream<Data, Error>, limit: Int) async -> Data? {
        var data = Data()
        do {
            for try await piece in body {
                data.append(piece)
                if data.count > limit { return nil }
            }
        } catch {
            return data.isEmpty ? nil : data
        }
        return data
    }

    private func cost(_ provider: GatewayProvider, _ model: String, _ usage: GatewayUsage) -> Double? {
        provider.price(for: model)?.cost(input: usage.input, output: usage.output)
    }

    private func answerHeaders(_ provider: GatewayProvider, _ model: String) -> [(String, String)] {
        [("X-SkyDock-Provider", provider.id), ("X-SkyDock-Model", model)]
    }

    private func relayWhole(_ response: GatewayUpstreamResponse, provider: GatewayProvider, model: String,
                            ticket: GatewayLimiter.Ticket, context: inout Context, output: GatewayOutput) async -> Outcome {
        guard let body = await Self.collect(response.body, limit: Self.maxResponseBytes),
              let json = try? JSONParser.parse(String(decoding: body, as: UTF8.self)), json.objectValue != nil else {
            limiter.complete(ticket, tokens: 0, cost: nil)
            return .tryNext("unreadable")
        }
        // The answer as a chat completion (to count it), and as the client gets it.
        let created = Int(clock().timeIntervalSince1970)
        let passthrough = Self.passesThrough(context.dialect, provider)
        let completion: JSONValue
        let reported: GatewayUsage?
        let outputCharacters: Int
        if passthrough, context.dialect == .responses {
            completion = json
            reported = GatewayResponses.usage(json["usage"])
            outputCharacters = (json["output"]?.arrayValue ?? []).reduce(0) {
                $0 + GatewayResponses.textOf($1["content"]).count + ($1["arguments"]?.stringValue?.count ?? 0)
            }
        } else {
            switch provider.format {
            case .openAI:
                completion = json
                reported = GatewayOpenAI.usage(json["usage"])
            case .anthropic:
                completion = GatewayAnthropic.completion(from: json, created: created)
                reported = GatewayAnthropic.usage(json["usage"])
            }
            outputCharacters = GatewayOpenAI.completionCharacters(completion)
        }
        let usage = reported ?? GatewayUsage(
            input: GatewayOpenAI.estimateTokens(characters: context.promptCharacters),
            output: GatewayOpenAI.estimateTokens(characters: outputCharacters), estimated: true)
        let spent = cost(provider, model, usage)
        limiter.complete(ticket, tokens: usage.total, cost: spent)
        context.attempts.append(GatewayAttempt(provider: provider.id, model: model, outcome: "ok"))
        let answerBody: JSONValue
        switch (context.dialect, provider.format) {
        case (.openAI, _): answerBody = completion
        case (.anthropic, .anthropic): answerBody = json
        case (.anthropic, .openAI):
            answerBody = GatewayAnthropic.message(fromCompletion: json, model: json["model"]?.stringValue ?? model, usage: usage)
        case (.responses, _):
            answerBody = passthrough ? json : GatewayResponses.response(
                fromCompletion: completion, model: json["model"]?.stringValue ?? model, usage: usage, created: created,
                tools: context.tools)
        case (.gemini, _):
            answerBody = GatewayGemini.response(fromCompletion: completion, model: model, usage: usage)
        }
        var answer = HTTPResponse.json(200, answerBody)
        answer.headers.append(contentsOf: answerHeaders(provider, model))
        await output.send(answer)
        finishRecord(context, status: 200, provider: provider.id, model: model, usage: usage, cost: spent)
        return .answered
    }

    private func relayStream(_ response: GatewayUpstreamResponse, provider: GatewayProvider, model: String,
                             ticket: GatewayLimiter.Ticket, context: inout Context, output: GatewayOutput) async -> Outcome {
        var parser = SSEStreamParser()
        let dialect = context.dialect
        // Claude's events: read for counts, and turned into OpenAI chunks for OpenAI clients
        // (Anthropic clients get them as sent).
        var translator = provider.format == .anthropic ? GatewayAnthropic.StreamTranslator(created: Int(clock().timeIntervalSince1970)) : nil
        // OpenAI chunks for an Anthropic client.
        var toAnthropic = dialect == .anthropic && provider.format == .openAI
            ? GatewayAnthropic.ChunkTranslator(model: model, inputEstimate: GatewayOpenAI.estimateTokens(characters: context.promptCharacters))
            : nil
        // OpenAI's own Responses events go to a Responses client as sent; everyone else's
        // chunks become Responses events.
        let responsesAsSent = dialect == .responses && Self.passesThrough(dialect, provider)
        var toResponses = dialect == .responses && !responsesAsSent
            ? GatewayResponses.ChunkTranslator(model: model, created: Int(clock().timeIntervalSince1970), tools: context.tools)
            : nil
        // Everyone's chunks become Gemini answers for a Gemini client.
        var toGemini = dialect == .gemini ? GatewayGemini.ChunkTranslator(model: model) : nil
        var started = false
        var clientGone = false
        var ended = false
        var usage: GatewayUsage?
        var outputCharacters = 0
        var firstByteMs: Int?
        var failure: String?
        /// The provider's own error event went to the client as sent.
        var failureForwarded = false
        let wantsUsage = context.clientWantsUsage

        // Turns provider events into what the client gets (for OpenAI clients without `[DONE]`,
        // which SkyDock sends once at the end).
        func convert(_ events: [SSEEvent]) -> Data {
            var data = Data()
            for event in events {
                if responsesAsSent {
                    data.append(event.encoded)
                    guard let json = try? JSONParser.parse(event.data) else { continue }
                    switch json["type"]?.stringValue ?? event.event {
                    case "response.output_text.delta"?, "response.function_call_arguments.delta"?, "response.custom_tool_call_input.delta"?:
                        outputCharacters += json["delta"]?.stringValue?.count ?? 0
                    case "response.completed"?, "response.incomplete"?:
                        if let reported = GatewayResponses.usage(json[path: "response", "usage"]) { usage = reported }
                        ended = true
                    case "response.failed"?:
                        failure = json[path: "response", "error", "message"]?.stringValue ?? "The provider stopped with an error"
                        failureForwarded = true
                    case "error"?:
                        failure = json["message"]?.stringValue ?? json[path: "error", "message"]?.stringValue
                            ?? "The provider stopped with an error"
                        failureForwarded = true
                    default:
                        break
                    }
                    continue
                }
                if var translating = translator {
                    var failed = false
                    for out in translating.translate(event) {
                        switch out {
                        case let .chunk(chunk):
                            outputCharacters += GatewayOpenAI.deltaCharacters(chunk)
                            if dialect == .openAI { data.append(SSEEvent.data(chunk).encoded) }
                            if var responding = toResponses {
                                for out in responding.translate(chunk) { data.append(out.encoded) }
                                toResponses = responding
                            }
                            if var answering = toGemini {
                                for out in answering.translate(chunk) { data.append(out.encoded) }
                                toGemini = answering
                            }
                        case let .error(message):
                            failure = message
                            failed = true
                        }
                    }
                    if dialect == .anthropic {
                        data.append(event.encoded)
                        if failed { failureForwarded = true }
                    }
                    if translating.finished { ended = true }
                    if let reported = translating.usage { usage = reported }
                    translator = translating
                    continue
                }
                if event.data == "[DONE]" {
                    ended = true
                    continue
                }
                guard let chunk = try? JSONParser.parse(event.data) else {
                    if dialect == .openAI { data.append(SSEEvent(data: event.data).encoded) }
                    continue
                }
                if let reported = GatewayOpenAI.usage(chunk["usage"]) { usage = reported }
                if chunk["error"] != nil {
                    failure = chunk[path: "error", "message"]?.stringValue ?? "The provider stopped with an error"
                    continue
                }
                if var translating = toAnthropic {
                    for out in translating.translate(chunk) { data.append(out.encoded) }
                    toAnthropic = translating
                    outputCharacters += GatewayOpenAI.deltaCharacters(chunk)
                    continue
                }
                if var responding = toResponses {
                    for out in responding.translate(chunk) { data.append(out.encoded) }
                    toResponses = responding
                    outputCharacters += GatewayOpenAI.deltaCharacters(chunk)
                    continue
                }
                if var answering = toGemini {
                    for out in answering.translate(chunk) { data.append(out.encoded) }
                    toGemini = answering
                    outputCharacters += GatewayOpenAI.deltaCharacters(chunk)
                    continue
                }
                // The usage-only chunk SkyDock asked for, which the client didn't.
                if !wantsUsage, chunk["usage"] != nil, chunk["choices"]?.arrayValue?.isEmpty ?? true { continue }
                outputCharacters += GatewayOpenAI.deltaCharacters(chunk)
                data.append(SSEEvent.data(chunk).encoded)
            }
            return data
        }

        func forward(_ data: Data) async -> Bool {
            guard !data.isEmpty else { return true }
            if !started {
                var headers: [(String, String)] = [("Content-Type", "text/event-stream; charset=utf-8")]
                headers.append(contentsOf: answerHeaders(provider, model))
                guard await output.startStream(status: 200, headers: headers) else { return false }
                started = true
                firstByteMs = milliseconds(since: context.started)
            }
            return await output.write(data)
        }

        do {
            for try await piece in response.body {
                let data = convert(try parser.feed(piece))
                if !started, failure != nil { break }
                guard await forward(data) else {
                    clientGone = true
                    break
                }
                if ended || failure != nil { break }
            }
            if !clientGone, !ended, failure == nil, !(await forward(convert(parser.finish()))) {
                clientGone = true
            }
        } catch {
            if !started {
                limiter.complete(ticket, tokens: 0, cost: nil)
                return .tryNext(error is GatewayTimeout ? "timeout" : "stream_error")
            }
            failure = "The provider's stream broke off"
        }

        if clientGone {
            await output.finish()
            return finishStream(clientGone: true, usage: usage, outputCharacters: outputCharacters, provider: provider,
                                model: model, ticket: ticket, context: &context, firstByteMs: firstByteMs, failure: nil)
        }
        if !started, failure != nil || !(toGemini?.holdsCalls ?? false) {
            // An error before any text, or an empty answer: the next provider can still answer.
            // (A Gemini answer that is only tool calls sends them all in its last event, below.)
            limiter.complete(ticket, tokens: 0, cost: nil)
            return .tryNext(failure == nil ? "empty" : "stream_error")
        }
        if (dialect == .anthropic && translator != nil) || responsesAsSent, !ended, failure == nil {
            // The stream stopped before its last event (`message_stop`, `response.completed`):
            // say so, or the client can't tell.
            failure = "The provider's stream ended early"
        }
        var tail = Data()
        switch dialect {
        case .openAI:
            if let failure {
                tail.append(SSEEvent.data(GatewayOpenAI.error(failure, type: "upstream_error")).encoded)
            } else if wantsUsage, let chunk = translator?.usageChunk() {
                tail.append(SSEEvent.data(chunk).encoded)
            }
            tail.append(SSEEvent.done.encoded)
        case .anthropic:
            if let failure {
                if !failureForwarded {
                    tail.append(SSEEvent(event: "error", data: GatewayAnthropic.error(failure, type: "api_error").compactText).encoded)
                }
            } else if var translating = toAnthropic {
                let outputTokens = usage?.output ?? GatewayOpenAI.estimateTokens(characters: outputCharacters)
                for event in translating.finish(outputTokens: outputTokens) { tail.append(event.encoded) }
            }
        case .responses:
            var responding = toResponses ?? GatewayResponses.ChunkTranslator(model: model, created: Int(clock().timeIntervalSince1970))
            if let failure {
                if !failureForwarded { for event in responding.failed(failure) { tail.append(event.encoded) } }
            } else if toResponses != nil {
                let counted = usage ?? GatewayUsage(input: GatewayOpenAI.estimateTokens(characters: context.promptCharacters),
                                                    output: GatewayOpenAI.estimateTokens(characters: outputCharacters), estimated: true)
                for event in responding.finish(usage: counted) { tail.append(event.encoded) }
            }
        case .gemini:
            if var answering = toGemini {
                if let failure {
                    for event in answering.failed(failure) { tail.append(event.encoded) }
                } else {
                    let counted = usage ?? GatewayUsage(input: GatewayOpenAI.estimateTokens(characters: context.promptCharacters),
                                                        output: GatewayOpenAI.estimateTokens(characters: outputCharacters), estimated: true)
                    for event in answering.finish(usage: counted) { tail.append(event.encoded) }
                }
            }
        }
        let delivered = await forward(tail)
        await output.finish()
        return finishStream(clientGone: !delivered, usage: usage, outputCharacters: outputCharacters,
                            provider: provider, model: model, ticket: ticket, context: &context, firstByteMs: firstByteMs,
                            failure: failure)
    }

    private func finishStream(clientGone: Bool, usage reported: GatewayUsage?, outputCharacters: Int,
                              provider: GatewayProvider, model: String, ticket: GatewayLimiter.Ticket, context: inout Context,
                              firstByteMs: Int?, failure: String?) -> Outcome {
        let usage = reported ?? GatewayUsage(input: GatewayOpenAI.estimateTokens(characters: context.promptCharacters),
                                             output: GatewayOpenAI.estimateTokens(characters: outputCharacters), estimated: true)
        let spent = cost(provider, model, usage)
        limiter.complete(ticket, tokens: usage.total, cost: spent)
        let outcome = failure != nil ? "stream_error" : clientGone ? "client_left" : "ok"
        context.attempts.append(GatewayAttempt(provider: provider.id, model: model, outcome: outcome))
        finishRecord(context, status: 200, provider: provider.id, model: model, usage: usage, cost: spent, firstByteMs: firstByteMs,
                     error: failure != nil ? "stream broke off" : clientGone ? "client disconnected" : nil)
        return .answered
    }
}
