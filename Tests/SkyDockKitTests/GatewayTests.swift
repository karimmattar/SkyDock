import Foundation
import Testing
@testable import SkyDockKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Test doubles

/// Captures what the engine answers.
final class RecordingWriter: HTTPResponseWriter, @unchecked Sendable {
    private let lock = NSLock()
    private var _response: HTTPResponse?
    private var _streamStatus: Int?
    private var _streamHeaders: [(String, String)] = []
    private var _chunks = Data()
    private var _finished = false
    var refuseWritesAfter: Int?

    var response: HTTPResponse? { lock.lock(); defer { lock.unlock() }; return _response }
    var streamStatus: Int? { lock.lock(); defer { lock.unlock() }; return _streamStatus }
    var streamHeaders: [(String, String)] { lock.lock(); defer { lock.unlock() }; return _streamHeaders }
    var streamed: String { lock.lock(); defer { lock.unlock() }; return String(decoding: _chunks, as: UTF8.self) }
    var finished: Bool { lock.lock(); defer { lock.unlock() }; return _finished }

    func send(_ response: HTTPResponse) {
        lock.lock(); defer { lock.unlock() }
        guard _response == nil, _streamStatus == nil else { return }
        _response = response
        _finished = true
    }

    func startStream(status: Int, headers: [(String, String)]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard _response == nil, _streamStatus == nil else { return false }
        _streamStatus = status
        _streamHeaders = headers
        return true
    }

    func write(_ data: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard _streamStatus != nil, !_finished else { return false }
        if let limit = refuseWritesAfter, _chunks.count >= limit { return false }
        _chunks.append(data)
        return true
    }

    func finish() {
        lock.lock(); defer { lock.unlock() }
        _finished = true
    }

    /// The JSON events of the streamed body (without `[DONE]`), and how many `[DONE]`s came.
    func events() -> (json: [JSONValue], done: Int) {
        var parser = SSEStreamParser()
        let all = ((try? parser.feed(Data(streamed.utf8))) ?? []) + parser.finish()
        return (all.compactMap { $0.data == "[DONE]" ? nil : try? JSONParser.parse($0.data) },
                all.filter { $0.data == "[DONE]" }.count)
    }

    var json: JSONValue? {
        guard let body = response?.body else { return nil }
        return try? JSONParser.parse(String(decoding: body, as: UTF8.self))
    }

    func header(_ name: String) -> String? {
        (response?.headers ?? streamHeaders).last { $0.0.lowercased() == name.lowercased() }?.1
    }
}

/// Answers each request from a script keyed by host.
final class FakeTransport: GatewayTransport, @unchecked Sendable {
    enum Reply {
        case answer(status: Int, headers: [String: String] = [:], chunks: [String])
        case failure(Error)
        /// Some chunks, then the stream breaks.
        case broken(chunks: [String])
    }

    private let lock = NSLock()
    private var script: [String: [Reply]] = [:]
    private var _requests: [GatewayUpstreamRequest] = []

    var requests: [GatewayUpstreamRequest] { lock.lock(); defer { lock.unlock() }; return _requests }

    func enqueue(_ host: String, _ reply: Reply) {
        lock.lock(); defer { lock.unlock() }
        script[host, default: []].append(reply)
    }

    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let reply: Reply? = {
            lock.lock(); defer { lock.unlock() }
            _requests.append(request)
            let host = request.url.host ?? ""
            guard var queue = script[host], !queue.isEmpty else { return nil }
            let first = queue.removeFirst()
            script[host] = queue
            return first
        }()
        switch reply {
        case nil:
            throw URLError(.cannotConnectToHost)
        case let .failure(error)?:
            throw error
        case let .answer(status, headers, chunks)?:
            return GatewayUpstreamResponse(status: status, headers: headers, body: AsyncThrowingStream { continuation in
                for chunk in chunks { continuation.yield(Data(chunk.utf8)) }
                continuation.finish()
            })
        case let .broken(chunks)?:
            return GatewayUpstreamResponse(status: 200, headers: [:], body: AsyncThrowingStream { continuation in
                for chunk in chunks { continuation.yield(Data(chunk.utf8)) }
                continuation.finish(throwing: URLError(.networkConnectionLost))
            })
        }
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date) { current = start }
    var now: Date { lock.lock(); defer { lock.unlock() }; return current }
    func advance(_ seconds: TimeInterval) { lock.lock(); current += seconds; lock.unlock() }
}

private let token = "sk-skydock-test-token"

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private struct Harness {
    let transport = FakeTransport()
    let records = Locked<[GatewayRequestRecord]>([])
    let clock = Clock(Date(timeIntervalSince1970: 1_800_000_000))
    let engine: GatewayEngine

    init(_ config: GatewayConfig, keys: [String: String] = ["openai": "sk-o", "groq": "gsk", "anthropic": "sk-ant"]) {
        let records = self.records
        let clock = self.clock
        engine = GatewayEngine(
            transport: transport, limiter: GatewayLimiter(calendar: utcCalendar(), clock: { clock.now }),
            environment: .init(config: { config }, key: { keys[$0.id] }, token: { token },
                               record: { record in records.mutate { $0.append(record) } }, port: { 4141 }),
            clock: { clock.now })
    }

    func call(_ method: String = "POST", _ path: String = "/v1/chat/completions", body: String? = nil,
              headers: [String: String] = ["Authorization": "Bearer \(token)", "Content-Type": "application/json"],
              writer: RecordingWriter = RecordingWriter()) async -> RecordingWriter {
        let request = HTTPRequest(method: method, path: path, headers: headers, body: Data((body ?? "").utf8))
        await engine.respond(to: request, output: GatewayOutput(writer))
        return writer
    }
}

private let twoProviders = GatewayConfig(enabled: true, providers: [
    GatewayProvider(preset: GatewayPresets.preset("openai")!, models: ["gpt-a", "gpt-b"]),
    GatewayProvider(preset: GatewayPresets.preset("groq")!, models: ["llama-x"]),
    GatewayProvider(preset: GatewayPresets.preset("anthropic")!, models: ["claude-x"]),
], routes: [
    GatewayRoute(name: "fast", targets: [GatewayTarget(provider: "openai", model: "gpt-a"), GatewayTarget(provider: "groq", model: "llama-x")]),
    GatewayRoute(name: "smart", targets: [GatewayTarget(provider: "anthropic", model: "claude-x"), GatewayTarget(provider: "openai", model: "gpt-b")]),
])

private let completionJSON = #"{"id":"c1","object":"chat.completion","created":1,"model":"gpt-a","choices":[{"index":0,"message":{"role":"assistant","content":"hi there"},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":3,"total_tokens":15}}"#

private func chatBody(_ model: String, stream: Bool = false, extra: String = "") -> String {
    #"{"model":"\#(model)","messages":[{"role":"user","content":"Say hi"}],"stream":\#(stream)\#(extra)}"#
}

// MARK: - Configuration and routing

@Suite struct GatewayConfigTests {
    @Test func validatesProvidersAndRoutes() throws {
        let good = try twoProviders.validated()
        #expect(good.providers.count == 3)

        var http = twoProviders
        http.providers[0].baseURL = "http://api.example.com/v1"
        #expect(throws: GatewayConfigError.self) { try http.validated() }

        var local = twoProviders
        local.providers.append(GatewayProvider(id: "box", name: "Box", baseURL: "http://127.0.0.1:8080/v1/", models: ["m", "m", " "]))
        let tidied = try local.validated()
        #expect(tidied.provider("box")?.baseURL == "http://127.0.0.1:8080/v1")
        #expect(tidied.provider("box")?.models == ["m"])
        #expect(tidied.provider("box")?.isLocal == true && tidied.provider("box")?.needsKey == false)

        var duplicate = twoProviders
        duplicate.providers.append(GatewayProvider(preset: GatewayPresets.preset("openai")!))
        #expect(throws: GatewayConfigError.self) { try duplicate.validated() }

        var badRoute = twoProviders
        badRoute.routes.append(GatewayRoute(name: "x", targets: [GatewayTarget(provider: "nobody", model: "m")]))
        #expect(throws: GatewayConfigError.self) { try badRoute.validated() }

        var badID = twoProviders
        badID.providers[1].id = "Groq Cloud"
        #expect(throws: GatewayConfigError.self) { try badID.validated() }

        var badPort = twoProviders
        badPort.port = 80
        #expect(throws: GatewayConfigError.self) { try badPort.validated() }

        var credentials = twoProviders
        credentials.providers[0].baseURL = "https://user:pass@api.openai.com/v1"
        #expect(throws: GatewayConfigError.self) { try credentials.validated() }
    }

    @Test func sharesAgentKeysOnlyForPresets() {
        #expect(GatewayProvider(preset: GatewayPresets.preset("anthropic")!).keySecret == "ANTHROPIC_API_KEY")
        #expect(GatewayProvider(preset: GatewayPresets.preset("google")!).keySecret == "GEMINI_API_KEY")
        #expect(GatewayProvider(preset: GatewayPresets.preset("groq")!).keySecret == "gateway.groq")
        var second = GatewayProvider(preset: GatewayPresets.preset("openai")!)
        second.id = "openai-work"
        #expect(second.keySecret == "gateway.openai-work")
        #expect(GatewayProvider(preset: GatewayPresets.preset("ollama")!).needsKey == false)
        #expect(GatewayPresets.all.allSatisfy { $0.isLocal || $0.baseURL.hasPrefix("https://") })
    }

    @Test func decodesWithDefaults() throws {
        let json = try JSONParser.parse(#"{"providers":[{"id":"groq","preset":"groq","baseURL":"https://api.groq.com/openai/v1"}]}"#)
        let config = try json.decode(GatewayConfig.self)
        #expect(!config.enabled && config.port == 4141 && config.firstByteTimeout == 60)
        #expect(config.providers[0].enabled && config.providers[0].format == .openAI && config.providers[0].limits.isEmpty)
        let back = try JSONValue(encoding: config).decode(GatewayConfig.self)
        #expect(back == config)
    }

    @Test func routesModels() throws {
        var config = twoProviders
        config.providers.append(GatewayProvider(id: "openrouter", preset: "openrouter", name: "OpenRouter",
                                                baseURL: "https://openrouter.ai/api/v1", models: ["meta/llama-3"]))
        config.providers.append(GatewayProvider(preset: GatewayPresets.preset("ollama")!, models: ["qwen"]))
        let fast = try GatewayRouter.targets(for: "skydock/fast", in: config)
        #expect(fast == [GatewayTarget(provider: "openai", model: "gpt-a"), GatewayTarget(provider: "groq", model: "llama-x")])
        #expect(try GatewayRouter.targets(for: "fast", in: config) == fast)
        #expect(try GatewayRouter.targets(for: "skydock/auto", in: config).map(\.provider) == ["openai", "groq", "anthropic", "openrouter", "ollama"])
        #expect(try GatewayRouter.targets(for: "skydock/local", in: config) == [GatewayTarget(provider: "ollama", model: "qwen")])
        #expect(try GatewayRouter.targets(for: "openrouter/meta/llama-3", in: config) == [GatewayTarget(provider: "openrouter", model: "meta/llama-3")])
        #expect(try GatewayRouter.targets(for: "groq/anything-new", in: config) == [GatewayTarget(provider: "groq", model: "anything-new")])
        #expect(try GatewayRouter.targets(for: "gpt-b", in: config) == [GatewayTarget(provider: "openai", model: "gpt-b")])
        #expect(throws: GatewayRouter.NotFound.self) { try GatewayRouter.targets(for: "skydock/nope", in: config) }
        #expect(throws: GatewayRouter.NotFound.self) { try GatewayRouter.targets(for: "unknown-model", in: config) }

        config.providers[0].enabled = false
        #expect(try GatewayRouter.targets(for: "skydock/fast", in: config) == [GatewayTarget(provider: "groq", model: "llama-x")])
        #expect(throws: GatewayRouter.NotFound.self) { try GatewayRouter.targets(for: "openai/gpt-a", in: config) }

        let names = GatewayRouter.modelList(config).map(\.id)
        #expect(names.prefix(4) == ["skydock/fast", "skydock/smart", "skydock/auto", "skydock/local"])
        #expect(names.contains("openrouter/meta/llama-3") && !names.contains("openai/gpt-a"))
    }
}

// MARK: - Wire formats

@Suite struct GatewayFormatTests {
    @Test func parsesServerSentEventsInPieces() throws {
        var parser = SSEStreamParser()
        var events = try parser.feed(Data("event: message_start\r\ndata: {\"a\"".utf8))
        #expect(events.isEmpty)
        events += try parser.feed(Data(":1}\r\n\r\n: keep-alive\n\ndata: one\ndata: two\n\n".utf8))
        events += try parser.feed(Data("data: [DONE]".utf8))
        events += parser.finish()
        #expect(events == [SSEEvent(event: "message_start", data: #"{"a":1}"#), SSEEvent(data: "one\ntwo"), SSEEvent(data: "[DONE]")])
        #expect(String(decoding: SSEEvent(data: "a\nb").encoded, as: UTF8.self) == "data: a\ndata: b\n\n")
    }

    @Test func translatesRequestsToAnthropic() throws {
        let openAI = try JSONParser.parse("""
        {"model":"x","max_tokens":100,"temperature":1.6,"stop":"END","stream":true,"user":"u1",
         "messages":[
          {"role":"system","content":"Be brief."},
          {"role":"developer","content":[{"type":"text","text":"Use metric."}]},
          {"role":"user","content":[{"type":"text","text":"What's this?"},{"type":"image_url","image_url":{"url":"data:image/png;base64,QUJD"}}]},
          {"role":"assistant","content":null,"tool_calls":[{"id":"call_1","type":"function","function":{"name":"lookup","arguments":"{\\"q\\":\\"x\\"}"}}]},
          {"role":"tool","tool_call_id":"call_1","content":"42"},
          {"role":"user","content":"Thanks"}],
         "tools":[{"type":"function","function":{"name":"lookup","description":"Find","parameters":{"type":"object","properties":{"q":{"type":"string"}}}}}],
         "tool_choice":"required","parallel_tool_calls":false}
        """)
        let request = try GatewayAnthropic.request(from: openAI, model: "claude-x")
        #expect(request["model"]?.stringValue == "claude-x")
        #expect(request["max_tokens"]?.intValue == 100)
        #expect(request["system"]?.stringValue == "Be brief.\n\nUse metric.")
        #expect(request["temperature"]?.doubleValue == 1)
        #expect(request["stop_sequences"] == ["END"])
        #expect(request["stream"]?.boolValue == true)
        #expect(request[path: "metadata", "user_id"]?.stringValue == "u1")
        let messages = try #require(request["messages"]?.arrayValue)
        #expect(messages.map { $0["role"]?.stringValue } == ["user", "assistant", "user"])
        #expect(messages[0][path: "content"]?.arrayValue?[1][path: "source", "media_type"]?.stringValue == "image/png")
        #expect(messages[1]["content"]?.arrayValue?[0] == ["type": "tool_use", "id": "call_1", "name": "lookup", "input": ["q": "x"]])
        let results = try #require(messages[2]["content"]?.arrayValue)
        #expect(results[0] == ["type": "tool_result", "tool_use_id": "call_1", "content": "42"])
        #expect(results[1] == ["type": "text", "text": "Thanks"])
        #expect(request["tools"]?.arrayValue?[0]["input_schema"]?["type"]?.stringValue == "object")
        #expect(request["tool_choice"] == ["type": "any", "disable_parallel_tool_use": true])

        let minimal = try GatewayAnthropic.request(from: try JSONParser.parse(#"{"messages":[{"role":"user","content":"hi"}]}"#), model: "m")
        #expect(minimal["max_tokens"]?.intValue == GatewayAnthropic.defaultMaxTokens)
        #expect(throws: GatewayAnthropic.TranslationError.self) {
            try GatewayAnthropic.request(from: try JSONParser.parse(#"{"messages":[{"role":"system","content":"only"}]}"#), model: "m")
        }
        #expect(throws: GatewayAnthropic.TranslationError.self) {
            try GatewayAnthropic.request(from: try JSONParser.parse(
                #"{"messages":[{"role":"user","content":[{"type":"image_url","image_url":{"url":"http://insecure/x.png"}}]}]}"#), model: "m")
        }
    }

    @Test func translatesAnthropicAnswers() throws {
        let message = try JSONParser.parse("""
        {"id":"msg_1","type":"message","model":"claude-x","content":[{"type":"text","text":"Let me check."},
         {"type":"tool_use","id":"tu_1","name":"lookup","input":{"q":"x"}}],
         "stop_reason":"tool_use","usage":{"input_tokens":10,"cache_read_input_tokens":5,"output_tokens":7}}
        """)
        let completion = GatewayAnthropic.completion(from: message, created: 99)
        #expect(completion["object"]?.stringValue == "chat.completion")
        let choice = try #require(completion["choices"]?.arrayValue?.first)
        #expect(choice["finish_reason"]?.stringValue == "tool_calls")
        #expect(choice[path: "message", "content"]?.stringValue == "Let me check.")
        #expect(choice[path: "message", "tool_calls"]?.arrayValue?[0][path: "function", "arguments"]?.stringValue == #"{"q":"x"}"#)
        #expect(completion[path: "usage", "prompt_tokens"]?.intValue == 15)
        #expect(completion[path: "usage", "completion_tokens"]?.intValue == 7)

        var translator = GatewayAnthropic.StreamTranslator(created: 1)
        var chunks: [JSONValue] = []
        let events = [
            #"{"type":"message_start","message":{"id":"msg_2","model":"claude-x","usage":{"input_tokens":20,"output_tokens":1}}}"#,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
            #"{"type":"ping"}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hel"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"lo"}}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"tu_9","name":"run","input":{}}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"a\":"}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"1}"}}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":9}}"#,
            #"{"type":"message_stop"}"#,
        ]
        for data in events {
            for out in translator.translate(SSEEvent(data: data)) {
                if case let .chunk(chunk) = out { chunks.append(chunk) }
            }
        }
        #expect(translator.finished)
        #expect(translator.usage == GatewayUsage(input: 20, output: 9))
        let deltas = chunks.compactMap { $0["choices"]?.arrayValue?.first?["delta"] }
        #expect(deltas.first?["role"]?.stringValue == "assistant")
        #expect(deltas.compactMap { $0["content"]?.stringValue }.joined() == "Hello")
        #expect(deltas.compactMap { $0["tool_calls"]?.arrayValue?.first?[path: "function", "arguments"]?.stringValue }.joined() == #"{"a":1}"#)
        #expect(chunks.last?["choices"]?.arrayValue?.first?["finish_reason"]?.stringValue == "tool_calls")
        #expect(chunks.allSatisfy { $0["id"]?.stringValue == "msg_2" && $0["model"]?.stringValue == "claude-x" })
        #expect(translator.usageChunk()?[path: "usage", "total_tokens"]?.intValue == 29)
        #expect(translator.translate(SSEEvent(data: #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#))
            == [.error("Overloaded")])
    }

    @Test func readsProviderWaits() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(GatewayRetryAfter.wait(headers: ["retry-after": "7"], now: now) == 7)
        #expect(GatewayRetryAfter.wait(headers: [:], now: now) == GatewayRetryAfter.defaultWait)
        #expect(GatewayRetryAfter.wait(headers: ["x-ratelimit-reset-requests": "1m3.5s", "x-ratelimit-reset-tokens": "250ms"], now: now) == 63.5)
        #expect(GatewayRetryAfter.wait(headers: ["anthropic-ratelimit-requests-reset": "2027-01-15T08:00:30Z"],
                                       now: GatewayRetryAfter.rfc3339("2027-01-15T08:00:00Z")!) == 30)
        #expect(GatewayRetryAfter.wait(headers: ["retry-after": "999999"], now: now) == GatewayRetryAfter.maxWait)
        #expect(GatewayRetryAfter.duration("2h") == 7200)
        #expect(GatewayRetryAfter.duration("soon") == nil)
        #expect(GatewayRetryAfter.httpDate("Wed, 21 Oct 2026 07:28:00 GMT") != nil)
    }
}

// MARK: - Limits

@Suite struct GatewayLimiterTests {
    @Test func countsRequestsTokensAndSpending() throws {
        let clock = Clock(Date(timeIntervalSince1970: 1_800_000_000))
        let limiter = GatewayLimiter(calendar: utcCalendar(), clock: { clock.now })
        let limits = GatewayLimits(requestsPerMinute: 2, tokensPerMinute: 1000, dailyBudget: 0.01)

        let first = try limiter.admit(provider: "p", limits: limits, estimatedTokens: 100).get()
        limiter.complete(first, tokens: 600, cost: 0.004)
        _ = try limiter.admit(provider: "p", limits: limits, estimatedTokens: 100).get()
        #expect(throws: GatewayBlockError(block: .requestsPerMinute)) { try limiter.admit(provider: "p", limits: limits, estimatedTokens: 1).get() }
        #expect(limiter.usage(provider: "p").requestsLastMinute == 2)
        #expect(limiter.usage(provider: "p").tokensLastMinute == 700)

        clock.advance(61)
        #expect(limiter.check(provider: "p", limits: limits) == nil)
        let big = try limiter.admit(provider: "p", limits: limits, estimatedTokens: 900).get()
        #expect(throws: GatewayBlockError(block: .tokensPerMinute)) { try limiter.admit(provider: "p", limits: limits, estimatedTokens: 200).get() }
        limiter.complete(big, tokens: 900, cost: 0.007)
        clock.advance(61)
        #expect(limiter.check(provider: "p", limits: limits) == .dailyBudget)
        #expect(limiter.usage(provider: "p").costToday > 0.0109)
        // A new day resets the budget; the rolling day still counts the requests.
        clock.advance(86_400)
        #expect(limiter.check(provider: "p", limits: limits) == nil)
        #expect(limiter.usage(provider: "p").requestsLastDay == 0)
        // Other providers are untouched.
        #expect(limiter.check(provider: "q", limits: limits) == nil)
    }

    @Test func coolsDownAndSeeds() {
        let clock = Clock(Date(timeIntervalSince1970: 1_800_000_000))
        let limiter = GatewayLimiter(calendar: utcCalendar(), clock: { clock.now })
        limiter.coolDown(provider: "p", until: clock.now + 30)
        limiter.coolDown(provider: "p", until: clock.now + 10)
        #expect(limiter.check(provider: "p", limits: GatewayLimits()) == .coolingDown(until: clock.now + 30))
        clock.advance(31)
        #expect(limiter.check(provider: "p", limits: GatewayLimits()) == nil)

        limiter.seed(provider: "s", requests: [(clock.now - 30, 50), (clock.now - 7200, 10), (clock.now - 90_000, 99)],
                     costToday: 1.5, costThisMonth: 4)
        let usage = limiter.usage(provider: "s")
        #expect(usage.requestsLastMinute == 1 && usage.requestsLastDay == 2 && usage.tokensLastDay == 60)
        #expect(usage.costToday == 1.5 && usage.costThisMonth == 4)
        #expect(limiter.check(provider: "s", limits: GatewayLimits(requestsPerDay: 2)) == .requestsPerDay)
        #expect(limiter.check(provider: "s", limits: GatewayLimits(monthlyBudget: 4)) == .monthlyBudget)
    }
}

// MARK: - Engine

@Suite struct GatewayEngineTests {
    @Test func guardsAccess() async {
        let harness = Harness(twoProviders)
        #expect(await harness.call("GET", "/v1/models", headers: [:]).response?.status == 401)
        #expect(await harness.call("GET", "/v1/models", headers: ["Authorization": "Bearer nope"]).response?.status == 401)
        #expect(await harness.call("GET", "/v1/models", headers: ["Authorization": "Bearer \(token)", "Origin": "https://evil.example"])
            .response?.status == 403)
        #expect(await harness.call("GET", "/v1/models", headers: ["Authorization": "Bearer \(token)", "Host": "evil.example:4141"])
            .response?.status == 403)
        #expect(GatewayEngine.isLoopbackHost("127.0.0.1:4141") && GatewayEngine.isLoopbackHost("[::1]:9") && GatewayEngine.isLoopbackHost("localhost"))
        #expect(!GatewayEngine.isLoopbackHost("127.0.0.1.evil.example") && !GatewayEngine.isLoopbackHost("[::1"))
        let viaKeyHeader = await harness.call("GET", "/v1/models/", headers: ["x-api-key": token])
        #expect(viaKeyHeader.response?.status == 200)
        #expect(viaKeyHeader.json?["data"]?.arrayValue?.first?["id"]?.stringValue == "skydock/fast")
        #expect(await harness.call("GET", "/v1/chat/completions").response?.status == 405)
        #expect(await harness.call(body: "nope").response?.status == 400)
        #expect(await harness.call(body: #"{"model":"skydock/fast"}"#).response?.status == 400)
        #expect(await harness.call(body: chatBody("skydock/missing")).json?[path: "error", "code"]?.stringValue == "model_not_found")
        #expect(await harness.call("POST", "/v1/embeddings", body: "{}").response?.status == 404)
        #expect(harness.transport.requests.isEmpty)
    }

    @Test func fallsBackAfterARateLimitAndRemembersIt() async throws {
        let harness = Harness(twoProviders)
        harness.transport.enqueue("api.openai.com", .answer(status: 429, headers: ["Retry-After": "30"],
                                                           chunks: [#"{"error":{"message":"Slow down"}}"#]))
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: [completionJSON]))
        let writer = await harness.call(body: chatBody("skydock/fast"))
        #expect(writer.response?.status == 200)
        #expect(writer.header("X-SkyDock-Provider") == "groq")
        #expect(writer.json?[path: "choices"]?.arrayValue?.first?[path: "message", "content"]?.stringValue == "hi there")

        let requests = harness.transport.requests
        #expect(requests.map(\.url.absoluteString) == ["https://api.openai.com/v1/chat/completions", "https://api.groq.com/openai/v1/chat/completions"])
        #expect(requests[0].header("Authorization") == "Bearer sk-o")
        let sent = try JSONParser.parse(String(decoding: requests[1].body, as: UTF8.self))
        #expect(sent["model"]?.stringValue == "llama-x")

        let record = try #require(harness.records.value.last)
        #expect(record.provider == "groq" && record.status == 200 && record.inputTokens == 12 && record.outputTokens == 3 && !record.estimated)
        #expect(record.attempts.map(\.outcome) == ["http_429", "ok"])

        // OpenAI is cooling down: the next request goes straight to Groq.
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: [completionJSON]))
        #expect(await harness.call(body: chatBody("skydock/fast")).response?.status == 200)
        #expect(harness.transport.requests.count == 3)
        #expect(harness.records.value.last?.attempts.map(\.outcome) == ["cooldown", "ok"])

        // Both limited: a 429 with the shortest wait.
        harness.transport.enqueue("api.groq.com", .answer(status: 429, headers: ["retry-after": "5"], chunks: ["{}"]))
        let limited = await harness.call(body: chatBody("skydock/fast"))
        #expect(limited.response?.status == 429)
        #expect(limited.header("Retry-After") == "5")
        #expect(limited.json?[path: "error", "type"]?.stringValue == "rate_limit_error")
    }

    @Test func passesRequestErrorsStraightBack() async {
        let harness = Harness(twoProviders)
        harness.transport.enqueue("api.openai.com", .answer(status: 400, chunks: [#"{"error":{"message":"Bad temperature"}}"#]))
        let writer = await harness.call(body: chatBody("skydock/fast"))
        #expect(writer.response?.status == 400)
        #expect(writer.json?[path: "error", "message"]?.stringValue == "OpenAI: Bad temperature")
        #expect(harness.transport.requests.count == 1)
    }

    @Test func movesOnFromServerErrorsMissingKeysAndUnreachableProviders() async {
        var config = twoProviders
        config.routes.append(GatewayRoute(name: "all", targets: [
            GatewayTarget(provider: "openai", model: "gpt-a"), GatewayTarget(provider: "groq", model: "llama-x"),
            GatewayTarget(provider: "anthropic", model: "claude-x"),
        ]))
        let harness = Harness(config, keys: ["groq": "gsk", "anthropic": "sk-ant"])
        harness.transport.enqueue("api.groq.com", .answer(status: 503, chunks: ["upstream down"]))
        // Nothing queued for Anthropic: it can't be reached.
        let writer = await harness.call(body: chatBody("skydock/all"))
        #expect(writer.response?.status == 502)
        #expect(harness.records.value.last?.attempts.map(\.outcome) == ["no_key", "http_503", "unreachable"])
        #expect(writer.json?[path: "error", "message"]?.stringValue?.contains("OpenAI: no API key") == true)
    }

    @Test func streamsOpenAIAndHidesTheUsageSkyDockAskedFor() async throws {
        let harness = Harness(twoProviders)
        let stream = [
            "data: {\"id\":\"c\",\"object\":\"chat.completion.chunk\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"\"}}]}\n\n",
            "data: {\"id\":\"c\",\"object\":\"chat.completion.chunk\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Hel",
            "lo\"}}]}\n\ndata: {\"id\":\"c\",\"object\":\"chat.completion.chunk\",\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n",
            "data: {\"id\":\"c\",\"object\":\"chat.completion.chunk\",\"choices\":[],\"usage\":{\"prompt_tokens\":8,\"completion_tokens\":2}}\n\n",
            "data: [DONE]\n\n",
        ]
        harness.transport.enqueue("api.openai.com", .answer(status: 200, headers: ["Content-Type": "text/event-stream"], chunks: stream))
        let writer = await harness.call(body: chatBody("openai/gpt-a", stream: true))
        #expect(writer.streamStatus == 200 && writer.finished)
        #expect(writer.header("Content-Type")?.hasPrefix("text/event-stream") == true)
        let (events, done) = writer.events()
        #expect(done == 1)
        #expect(events.count == 3)
        #expect(events.compactMap { $0["choices"]?.arrayValue?.first?[path: "delta", "content"]?.stringValue }.joined() == "Hello")
        let sent = try JSONParser.parse(String(decoding: try #require(harness.transport.requests.first).body, as: UTF8.self))
        #expect(sent[path: "stream_options", "include_usage"]?.boolValue == true)
        let record = try #require(harness.records.value.last)
        #expect(record.stream && record.inputTokens == 8 && record.outputTokens == 2 && record.firstByteMs != nil)

        // A client that asks for usage gets the chunk.
        harness.transport.enqueue("api.openai.com", .answer(status: 200, chunks: stream))
        let asking = await harness.call(body: chatBody("openai/gpt-a", stream: true, extra: #","stream_options":{"include_usage":true}"#))
        #expect(asking.events().json.last?[path: "usage", "prompt_tokens"]?.intValue == 8)
    }

    @Test func streamsAnthropicAsOpenAIChunks() async throws {
        let harness = Harness(twoProviders)
        let events = [
            "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg\",\"model\":\"claude-x\",\"usage\":{\"input_tokens\":11,\"output_tokens\":1}}}\n\n",
            "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Hi\"}}\n\n",
            "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":4}}\n\n",
            "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n",
        ]
        harness.transport.enqueue("api.anthropic.com", .answer(status: 200, chunks: events))
        let writer = await harness.call(body: chatBody("skydock/smart", stream: true, extra: #","stream_options":{"include_usage":true}"#))
        let request = try #require(harness.transport.requests.first)
        #expect(request.url.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.header("x-api-key") == "sk-ant" && request.header("anthropic-version") == GatewayAnthropic.version)
        #expect(request.header("Authorization") == nil)
        let (chunks, done) = writer.events()
        #expect(done == 1)
        #expect(chunks.compactMap { $0["choices"]?.arrayValue?.first?[path: "delta", "content"]?.stringValue }.joined() == "Hi")
        #expect(chunks.contains { $0["choices"]?.arrayValue?.first?["finish_reason"]?.stringValue == "stop" })
        #expect(chunks.last?[path: "usage", "completion_tokens"]?.intValue == 4)
        #expect(harness.records.value.last?.inputTokens == 11)
    }

    @Test func fallsBackWhenAStreamFailsBeforeItsFirstWord() async throws {
        let harness = Harness(twoProviders)
        harness.transport.enqueue("api.openai.com", .broken(chunks: []))
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: [
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"ok\"}}]}\n\n", "data: [DONE]\n\n",
        ]))
        let writer = await harness.call(body: chatBody("skydock/fast", stream: true))
        #expect(writer.header("X-SkyDock-Provider") == "groq")
        #expect(writer.events().done == 1)
        let record = try #require(harness.records.value.last)
        #expect(record.attempts.map(\.outcome) == ["stream_error", "ok"])
        // No usage from Groq here: estimated.
        #expect(record.estimated && record.outputTokens == 1)
    }

    @Test func endsABrokenStreamWithAnError() async throws {
        let harness = Harness(twoProviders)
        harness.transport.enqueue("api.openai.com", .broken(chunks: ["data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"par\"}}]}\n\n"]))
        let writer = await harness.call(body: chatBody("skydock/fast", stream: true))
        let (events, done) = writer.events()
        #expect(done == 1)
        #expect(events.last?[path: "error", "type"]?.stringValue == "upstream_error")
        // Never switches providers mid-answer.
        #expect(harness.transport.requests.count == 1)
        #expect(harness.records.value.last?.attempts.map(\.outcome) == ["stream_error"])
    }

    @Test func respectsTheBudget() async throws {
        var config = twoProviders
        config.providers[0].prices = ["gpt-a": GatewayModelPrice(input: 1_000_000, output: 0)]
        config.providers[0].limits = GatewayLimits(dailyBudget: 5)
        let harness = Harness(config)
        harness.transport.enqueue("api.openai.com", .answer(status: 200, chunks: [completionJSON]))
        #expect(await harness.call(body: chatBody("openai/gpt-a")).response?.status == 200)
        #expect(harness.records.value.last?.cost == 12)
        let over = await harness.call(body: chatBody("openai/gpt-a"))
        #expect(over.response?.status == 429)
        #expect(over.json?[path: "error", "message"]?.stringValue?.contains("daily budget") == true)
        #expect(harness.transport.requests.count == 1)
    }

    @Test func fetchesModelLists() async throws {
        let harness = Harness(twoProviders)
        harness.transport.enqueue("generativelanguage.googleapis.com", .answer(status: 200, chunks: [
            #"{"object":"list","data":[{"id":"models/gemini-x"},{"id":"models/gemini-y"}]}"#,
        ]))
        let models = try await harness.engine.fetchModels(provider: GatewayProvider(preset: GatewayPresets.preset("google")!), key: "g")
        #expect(models == ["gemini-x", "gemini-y"])
        #expect(harness.transport.requests.last?.method == "GET")
        #expect(harness.transport.requests.last?.header("Authorization") == "Bearer g")
        harness.transport.enqueue("api.anthropic.com", .answer(status: 401, chunks: [#"{"error":{"message":"invalid x-api-key"}}"#]))
        await #expect(throws: GatewayConfigError.self) {
            try await harness.engine.fetchModels(provider: GatewayProvider(preset: GatewayPresets.preset("anthropic")!), key: "bad")
        }
    }

    /// The whole path over a real socket: chunked streaming through `HTTPServer`.
    @Test func servesOverHTTP() async throws {
        let harness = Harness(twoProviders)
        let server = HTTPServer(host: "127.0.0.1", port: 0, streamingHandler: harness.engine.handle)
        try server.start()
        defer { server.stop() }
        harness.transport.enqueue("api.openai.com", .answer(status: 200, chunks: [
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"one \"}}]}\n\n",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"two\"}}]}\n\n", "data: [DONE]\n\n",
        ]))
        harness.transport.enqueue("api.openai.com", .answer(status: 200, chunks: [completionJSON]))

        func post(_ body: String) async throws -> (Int, String, String?) {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/v1/chat/completions")!)
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            return (http?.statusCode ?? 0, String(decoding: data, as: UTF8.self), http?.value(forHTTPHeaderField: "X-SkyDock-Provider"))
        }
        let streamed = try await post(chatBody("openai/gpt-a", stream: true))
        #expect(streamed.0 == 200 && streamed.2 == "openai")
        #expect(streamed.1.contains("one ") && streamed.1.contains("two") && streamed.1.hasSuffix("data: [DONE]\n\n"))
        let whole = try await post(chatBody("openai/gpt-a"))
        #expect(whole.0 == 200 && whole.1.contains("hi there"))
    }
}
