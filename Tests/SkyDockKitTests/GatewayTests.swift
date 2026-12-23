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
        // With OpenAI off, an OpenRouter name that starts with "openai/" goes to OpenRouter.
        config.providers[3].models.append("openai/gpt-a")
        #expect(try GatewayRouter.targets(for: "openai/gpt-a", in: config) == [GatewayTarget(provider: "openrouter", model: "openai/gpt-a")])
        config.providers[3].models.removeLast()

        let names = GatewayRouter.modelList(config).map(\.id)
        #expect(names.prefix(4) == ["skydock/fast", "skydock/smart", "skydock/auto", "skydock/local"])
        #expect(names.contains("openrouter/meta/llama-3") && !names.contains("openai/gpt-a"))
    }

    @Test func keepsTheDefaultModelFirstAfterARefresh() {
        let listed = ["brand-new/model", "openrouter/auto", "meta/llama-3"]
        // No default yet: OpenRouter starts with its Auto router, not its newest model.
        let openRouter = GatewayProvider(preset: GatewayPresets.preset("openrouter")!)
        #expect(openRouter.refreshedModels(listed) == ["openrouter/auto", "brand-new/model", "meta/llama-3"])
        #expect(openRouter.refreshedModels(["a", "b"]) == ["a", "b"])
        // A default the person has stays first.
        let chosen = GatewayProvider(preset: GatewayPresets.preset("openrouter")!, models: ["meta/llama-3"])
        #expect(chosen.refreshedModels(listed) == ["meta/llama-3", "brand-new/model", "openrouter/auto"])
        // Google starts with its current Flash, not the speech models it lists first.
        let google = GatewayProvider(preset: GatewayPresets.preset("google")!)
        #expect(google.refreshedModels(["gemini-2.5-pro", "gemini-flash-latest"]).first == "gemini-flash-latest")
        #expect(GatewayPresets.isGoogleNonChatModel("gemini-2.5-flash-preview-tts") && GatewayPresets.isGoogleNonChatModel("lyria-4"))
        #expect(!GatewayPresets.isGoogleNonChatModel("gemini-3.5-flash-lite") && !GatewayPresets.isGoogleNonChatModel("gemma-4-31b-it"))
        // Other presets keep the provider's own order.
        let groq = GatewayProvider(preset: GatewayPresets.preset("groq")!)
        #expect(groq.refreshedModels(["x", "openrouter/auto"]) == ["x", "openrouter/auto"])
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

    @Test func movesOnWhenAProviderIsOutOfCredits() async throws {
        let harness = Harness(twoProviders)
        let noCredits = #"{"error":{"message":"This request requires more credits, or fewer max_tokens.","code":402}}"#
        harness.transport.enqueue("api.openai.com", .answer(status: 402, chunks: [noCredits]))
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: [completionJSON]))
        let writer = await harness.call(body: chatBody("skydock/fast"))
        #expect(writer.response?.status == 200)
        #expect(writer.header("X-SkyDock-Provider") == "groq")
        #expect(harness.records.value.last?.attempts.map(\.outcome) == ["http_402", "ok"])

        // No cool-down (credits can come back at any moment), and when nobody else answers the
        // provider's own message comes back as a 402.
        harness.transport.enqueue("api.openai.com", .answer(status: 402, chunks: [noCredits]))
        let alone = await harness.call(body: chatBody("openai/gpt-a"))
        #expect(alone.response?.status == 402)
        #expect(alone.json?[path: "error", "message"]?.stringValue == "OpenAI: This request requires more credits, or fewer max_tokens.")
        #expect(harness.records.value.last?.attempts.map(\.outcome) == ["http_402"])
    }

    @Test func movesOnWhenAProviderNoLongerHasTheModel() async throws {
        // A route whose first model the provider retired still answers from the next one.
        let harness = Harness(twoProviders)
        let retired = #"{"error":{"message":"This model is no longer available to new users.","code":404}}"#
        harness.transport.enqueue("api.openai.com", .answer(status: 404, chunks: [retired]))
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: [completionJSON]))
        let writer = await harness.call(body: chatBody("skydock/fast"))
        #expect(writer.response?.status == 200)
        #expect(writer.header("X-SkyDock-Provider") == "groq")
        #expect(harness.records.value.last?.attempts.map(\.outcome) == ["http_404", "ok"])

        // Asked for that model alone, the provider's own words come back as a 404.
        harness.transport.enqueue("api.openai.com", .answer(status: 404, chunks: [retired]))
        let alone = await harness.call(body: chatBody("openai/gpt-a"))
        #expect(alone.response?.status == 404)
        #expect(alone.json?[path: "error", "message"]?.stringValue == "OpenAI: This model is no longer available to new users.")
    }

    @Test(arguments: [("openrouter", "openrouter.ai"), ("google", "generativelanguage.googleapis.com")])
    func pausesOnlyTheModelThatWasRateLimited(preset: String, host: String) async throws {
        let config = GatewayConfig(enabled: true, providers: [
            GatewayProvider(preset: GatewayPresets.preset(preset)!, models: ["paid/model", "some/model:free"]),
        ])
        let harness = Harness(config, keys: [preset: "sk-or"])
        harness.transport.enqueue(host, .answer(status: 429, headers: ["Retry-After": "600"],
                                                          chunks: [#"{"error":{"message":"Rate limit exceeded: free-models-per-day"}}"#]))
        let limited = await harness.call(body: chatBody("\(preset)/some/model:free"))
        #expect(limited.response?.status == 429)

        // The paid model isn't held back by the free one's limit…
        harness.transport.enqueue(host, .answer(status: 200, chunks: [completionJSON]))
        #expect(await harness.call(body: chatBody("\(preset)/paid/model")).response?.status == 200)
        #expect(harness.transport.requests.count == 2)
        // …while the free one waits without asking the provider again.
        let again = await harness.call(body: chatBody("\(preset)/some/model:free"))
        #expect(again.response?.status == 429)
        #expect(again.header("Retry-After") == "600")
        #expect(harness.records.value.last?.attempts.map(\.outcome) == ["cooldown"])
        #expect(harness.transport.requests.count == 2)
    }

    @Test func sendsOpenAIMaxCompletionTokensAndOthersMaxTokens() async throws {
        let harness = Harness(twoProviders)
        harness.transport.enqueue("api.openai.com", .answer(status: 200, chunks: [completionJSON]))
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: [completionJSON]))
        _ = await harness.call(body: chatBody("openai/gpt-a", extra: #","max_tokens":8192"#))
        _ = await harness.call(body: chatBody("groq/llama-x", extra: #","max_tokens":8192"#))
        let sent = try harness.transport.requests.map { try JSONParser.parse(String(decoding: $0.body, as: UTF8.self)) }
        #expect(sent[0]["max_completion_tokens"]?.intValue == 8192 && sent[0]["max_tokens"] == nil)
        #expect(sent[1]["max_tokens"]?.intValue == 8192 && sent[1]["max_completion_tokens"] == nil)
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
        // OpenRouter's batch-only variants can't chat, so they aren't offered.
        harness.transport.enqueue("openrouter.ai", .answer(status: 200, chunks: [
            #"{"data":[{"id":"google/gemini-x"},{"id":"google/gemini-x:batch"},{"id":"some/model:free"}]}"#,
        ]))
        let openRouter = try await harness.engine.fetchModels(provider: GatewayProvider(preset: GatewayPresets.preset("openrouter")!), key: "or")
        #expect(openRouter == ["google/gemini-x", "some/model:free"])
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

// MARK: - Anthropic format (`/v1/messages`)

private let anthropicHeaders = ["x-api-key": token, "Content-Type": "application/json", "anthropic-version": "2023-06-01",
                                "anthropic-beta": "interleaved-thinking-2025-05-14,context-1m"]

/// The events of a streamed body, with their names.
private func namedEvents(_ writer: RecordingWriter) -> [(name: String?, json: JSONValue?)] {
    var parser = SSEStreamParser()
    let all = ((try? parser.feed(Data(writer.streamed.utf8))) ?? []) + parser.finish()
    return all.map { ($0.event, try? JSONParser.parse($0.data)) }
}

@Suite struct GatewayMessagesTests {
    @Test func sendsClaudeTheRequestAsItCame() async throws {
        let harness = Harness(twoProviders)
        let message = #"{"id":"msg_1","type":"message","role":"assistant","model":"claude-x","content":[{"type":"thinking","thinking":"hmm","signature":"s"},{"type":"text","text":"Hi"}],"stop_reason":"end_turn","stop_sequence":null,"usage":{"input_tokens":20,"output_tokens":5,"cache_read_input_tokens":100}}"#
        harness.transport.enqueue("api.anthropic.com", .answer(status: 200, chunks: [message]))
        let body = #"{"model":"skydock/smart","max_tokens":1024,"system":[{"type":"text","text":"Be brief.","cache_control":{"type":"ephemeral"}}],"thinking":{"type":"enabled","budget_tokens":512},"context_management":{"edits":[]},"messages":[{"role":"user","content":"Hello"}]}"#
        let writer = await harness.call("POST", "/v1/messages", body: body, headers: anthropicHeaders)
        #expect(writer.response?.status == 200)
        #expect(writer.header("X-SkyDock-Provider") == "anthropic")
        // Claude's answer, untouched (thinking included).
        #expect(writer.json?["content"]?.arrayValue?.first?["type"]?.stringValue == "thinking")
        #expect(writer.json?["id"]?.stringValue == "msg_1")

        let request = try #require(harness.transport.requests.first)
        #expect(request.url.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.header("x-api-key") == "sk-ant")
        #expect(request.header("anthropic-beta") == "interleaved-thinking-2025-05-14,context-1m")
        #expect(request.headers.filter { $0.0.lowercased() == "anthropic-version" }.count == 1)
        let sent = try JSONParser.parse(String(decoding: request.body, as: UTF8.self))
        let original = try JSONParser.parse(body)
        #expect(sent == original.setting("model", to: "claude-x"))

        let record = try #require(harness.records.value.last)
        #expect(record.inputTokens == 120 && record.outputTokens == 5 && !record.estimated)
    }

    @Test func translatesForOtherProviders() async throws {
        let harness = Harness(twoProviders)
        let completion = #"{"id":"c9","object":"chat.completion","model":"gpt-a","choices":[{"index":0,"message":{"role":"assistant","content":"Reading it.","tool_calls":[{"id":"call_2","type":"function","function":{"name":"read","arguments":"{\"path\":\"b.txt\"}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":40,"completion_tokens":9}}"#
        harness.transport.enqueue("api.openai.com", .answer(status: 200, chunks: [completion]))
        let body = #"""
        {"model":"openai/gpt-a","max_tokens":256,"system":"Be brief.","stop_sequences":["END"],
         "tools":[{"name":"read","description":"Read a file","input_schema":{"type":"object","properties":{"path":{"type":"string"}}}},
                  {"type":"web_search_20250305","name":"web_search"}],
         "tool_choice":{"type":"auto","disable_parallel_tool_use":true},
         "messages":[{"role":"user","content":"Read a.txt"},
                     {"role":"assistant","content":[{"type":"thinking","thinking":"x","signature":"s"},{"type":"tool_use","id":"call_1","name":"read","input":{"path":"a.txt"}}]},
                     {"role":"user","content":[{"type":"tool_result","tool_use_id":"call_1","content":[{"type":"text","text":"alpha"}]},{"type":"text","text":"Now b.txt"}]}]}
        """#
        let writer = await harness.call("POST", "/v1/messages", body: body, headers: anthropicHeaders)
        #expect(writer.response?.status == 200)
        let answer = try #require(writer.json)
        #expect(answer["type"]?.stringValue == "message" && answer["role"]?.stringValue == "assistant")
        #expect(answer["stop_reason"]?.stringValue == "tool_use")
        let content = answer["content"]?.arrayValue ?? []
        #expect(content.first?["text"]?.stringValue == "Reading it.")
        #expect(content.last?["type"]?.stringValue == "tool_use" && content.last?["id"]?.stringValue == "call_2")
        #expect(content.last?[path: "input", "path"]?.stringValue == "b.txt")
        #expect(answer[path: "usage", "input_tokens"]?.intValue == 40 && answer[path: "usage", "output_tokens"]?.intValue == 9)

        let request = try #require(harness.transport.requests.first)
        #expect(request.url.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(request.header("anthropic-beta") == nil)
        let sent = try JSONParser.parse(String(decoding: request.body, as: UTF8.self))
        #expect(sent["model"]?.stringValue == "gpt-a")
        #expect(sent["max_completion_tokens"]?.intValue == 256 && sent["max_tokens"] == nil)
        #expect(sent["stop"]?.arrayValue?.first?.stringValue == "END")
        #expect(sent["parallel_tool_calls"]?.boolValue == false && sent["tool_choice"] == nil)
        #expect(sent["tools"]?.arrayValue?.count == 1)
        #expect(sent["tools"]?.arrayValue?.first?[path: "function", "parameters", "type"]?.stringValue == "object")
        let messages = sent["messages"]?.arrayValue ?? []
        #expect(messages.map { $0["role"]?.stringValue ?? "" } == ["system", "user", "assistant", "tool", "user"])
        #expect(messages[2][path: "tool_calls"]?.arrayValue?.first?[path: "function", "arguments"]?.stringValue == #"{"path":"a.txt"}"#)
        #expect(messages[2]["content"] == .null)
        #expect(messages[3]["tool_call_id"]?.stringValue == "call_1" && messages[3]["content"]?.stringValue == "alpha")
        #expect(messages[4]["content"]?.stringValue == "Now b.txt")
    }

    @Test func streamsOtherProvidersAsAnthropicEvents() async throws {
        let harness = Harness(twoProviders)
        let stream = [
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"\"}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Let me \"}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"look.\"}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_7\",\"type\":\"function\",\"function\":{\"name\":\"read\",\"arguments\":\"\"}}]}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"{\\\"path\\\":\"}}]}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"a\\\"}\"}}]}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"tool_calls\"}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[],\"usage\":{\"prompt_tokens\":30,\"completion_tokens\":12}}\n\n",
            "data: [DONE]\n\n",
        ]
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: stream))
        let body = #"{"model":"groq/llama-x","max_tokens":100,"stream":true,"messages":[{"role":"user","content":"Read a"}]}"#
        let writer = await harness.call("POST", "/v1/messages", body: body, headers: anthropicHeaders)
        #expect(writer.streamStatus == 200 && writer.finished)
        #expect(!writer.streamed.contains("[DONE]"))
        let events = namedEvents(writer)
        #expect(events.map { $0.name ?? "" } == [
            "message_start", "content_block_start", "content_block_delta", "content_block_delta", "content_block_stop",
            "content_block_start", "content_block_delta", "content_block_delta", "content_block_stop", "message_delta", "message_stop",
        ])
        #expect(events.allSatisfy { $0.json?["type"]?.stringValue == $0.name })
        #expect(events[0].json?[path: "message", "model"]?.stringValue == "llama-x")
        #expect(events[1].json?[path: "content_block", "type"]?.stringValue == "text")
        #expect(events[5].json?[path: "content_block", "id"]?.stringValue == "call_7" && events[5].json?["index"]?.intValue == 1)
        let arguments = events[6...7].compactMap { $0.json?[path: "delta", "partial_json"]?.stringValue }.joined()
        #expect(arguments == #"{"path":"a"}"#)
        #expect(events[9].json?[path: "delta", "stop_reason"]?.stringValue == "tool_use")
        #expect(events[9].json?[path: "usage", "output_tokens"]?.intValue == 12)
        let sent = try JSONParser.parse(String(decoding: try #require(harness.transport.requests.first).body, as: UTF8.self))
        #expect(sent["max_tokens"]?.intValue == 100 && sent[path: "stream_options", "include_usage"]?.boolValue == true)
        #expect(harness.records.value.last?.inputTokens == 30)
    }

    @Test func streamsClaudeAsSent() async throws {
        let harness = Harness(twoProviders)
        let events = [
            "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg\",\"model\":\"claude-x\",\"usage\":{\"input_tokens\":11,\"output_tokens\":1}}}\n\n",
            "event: ping\ndata: {\"type\":\"ping\"}\n\n",
            "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"thinking\",\"thinking\":\"\"}}\n\n",
            "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"hm\"}}\n\n",
            "event: content_block_stop\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\n",
            "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":4}}\n\n",
            "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n",
        ]
        harness.transport.enqueue("api.anthropic.com", .answer(status: 200, chunks: events))
        let body = #"{"model":"anthropic/claude-x","max_tokens":100,"stream":true,"messages":[{"role":"user","content":"Hi"}]}"#
        let writer = await harness.call("POST", "/v1/messages", body: body, headers: anthropicHeaders)
        #expect(writer.streamed == events.joined())
        let record = try #require(harness.records.value.last)
        #expect(record.inputTokens == 11 && record.outputTokens == 4 && record.attempts.map(\.outcome) == ["ok"])

        // A stream that stops before `message_stop` ends with an error event.
        harness.transport.enqueue("api.anthropic.com", .answer(status: 200, chunks: Array(events.prefix(4))))
        let cut = await harness.call("POST", "/v1/messages", body: body, headers: anthropicHeaders)
        #expect(namedEvents(cut).last?.name == "error")
        #expect(namedEvents(cut).last?.json?[path: "error", "type"]?.stringValue == "api_error")
    }

    @Test func answersErrorsInAnthropicFormat() async throws {
        let harness = Harness(twoProviders)
        let unauthorized = await harness.call("POST", "/v1/messages", body: "{}", headers: ["anthropic-version": "2023-06-01"])
        #expect(unauthorized.response?.status == 401)
        #expect(unauthorized.json?["type"]?.stringValue == "error")
        #expect(unauthorized.json?[path: "error", "type"]?.stringValue == "authentication_error")

        let missing = await harness.call("POST", "/v1/messages", body: #"{"model":"skydock/nope","max_tokens":5,"messages":[{"role":"user","content":"x"}]}"#,
                                         headers: anthropicHeaders)
        #expect(missing.response?.status == 404 && missing.json?[path: "error", "type"]?.stringValue == "not_found_error")
        #expect(await harness.call("POST", "/v1/messages", body: #"{"model":"skydock/smart"}"#, headers: anthropicHeaders)
            .json?[path: "error", "type"]?.stringValue == "invalid_request_error")

        // Claude's own refusal comes back word for word.
        let refusal = #"{"type":"error","error":{"type":"invalid_request_error","message":"context_management: Extra inputs are not permitted"}}"#
        harness.transport.enqueue("api.anthropic.com", .answer(status: 400, chunks: [refusal]))
        let refused = await harness.call("POST", "/v1/messages", body: #"{"model":"skydock/smart","max_tokens":5,"messages":[{"role":"user","content":"x"}]}"#,
                                         headers: anthropicHeaders)
        #expect(refused.response?.status == 400)
        #expect(refused.response.map { String(decoding: $0.body, as: UTF8.self) } == refusal)

        // Every provider limited: a 429 Claude Code can wait out.
        var config = twoProviders
        config.providers[2].limits = GatewayLimits(requestsPerMinute: 1)
        let limited = Harness(config)
        limited.transport.enqueue("api.anthropic.com", .answer(status: 200, chunks: [#"{"type":"message","content":[],"usage":{"input_tokens":1,"output_tokens":1}}"#]))
        let request = #"{"model":"anthropic/claude-x","max_tokens":5,"messages":[{"role":"user","content":"x"}]}"#
        #expect(await limited.call("POST", "/v1/messages", body: request, headers: anthropicHeaders).response?.status == 200)
        let second = await limited.call("POST", "/v1/messages", body: request, headers: anthropicHeaders)
        #expect(second.response?.status == 429 && second.json?[path: "error", "type"]?.stringValue == "rate_limit_error")
        #expect(second.header("Retry-After") != nil)

        let counted = await harness.call("POST", "/v1/messages/count_tokens",
                                         body: #"{"model":"skydock/smart","system":"abcd","messages":[{"role":"user","content":"efghijkl"}]}"#,
                                         headers: anthropicHeaders)
        #expect(counted.json?["input_tokens"]?.intValue == 3)
    }
}

// MARK: - Responses format (`/v1/responses`)

private let openAIHeaders = ["Authorization": "Bearer \(token)", "Content-Type": "application/json"]

@Suite struct GatewayResponsesTests {
    @Test func sendsOpenAITheRequestAsItCame() async throws {
        let harness = Harness(twoProviders)
        let answer = #"{"id":"resp_1","object":"response","status":"completed","model":"gpt-a","output":[{"type":"reasoning","id":"rs_1","encrypted_content":"xyz"},{"type":"message","id":"msg_1","role":"assistant","content":[{"type":"output_text","text":"Hi"}]}],"usage":{"input_tokens":30,"output_tokens":4,"total_tokens":34}}"#
        harness.transport.enqueue("api.openai.com", .answer(status: 200, chunks: [answer]))
        let body = #"{"model":"openai/gpt-a","instructions":"Be brief.","input":[{"type":"message","role":"user","content":[{"type":"input_text","text":"Hello"}]}],"store":false,"include":["reasoning.encrypted_content"],"reasoning":{"effort":"high"}}"#
        let writer = await harness.call("POST", "/v1/responses", body: body, headers: openAIHeaders)
        #expect(writer.response?.status == 200)
        #expect(writer.json?["id"]?.stringValue == "resp_1" && writer.json?["output"]?.arrayValue?.count == 2)
        let request = try #require(harness.transport.requests.first)
        #expect(request.url.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.header("Authorization") == "Bearer sk-o")
        let sent = try JSONParser.parse(String(decoding: request.body, as: UTF8.self))
        #expect(sent == (try JSONParser.parse(body)).setting("model", to: "gpt-a"))
        let record = try #require(harness.records.value.last)
        #expect(record.inputTokens == 30 && record.outputTokens == 4 && !record.estimated)

        // Streams come back as sent; one cut short ends with `response.failed`.
        let events = [
            "event: response.created\ndata: {\"type\":\"response.created\",\"response\":{\"id\":\"resp_2\",\"status\":\"in_progress\"}}\n\n",
            "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"item_id\":\"m\",\"output_index\":0,\"content_index\":0,\"delta\":\"Hey\"}\n\n",
            "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp_2\",\"status\":\"completed\",\"usage\":{\"input_tokens\":9,\"output_tokens\":2}}}\n\n",
        ]
        harness.transport.enqueue("api.openai.com", .answer(status: 200, chunks: events))
        let streamed = #"{"model":"openai/gpt-a","stream":true,"input":"Hello"}"#
        let stream = await harness.call("POST", "/v1/responses", body: streamed, headers: openAIHeaders)
        #expect(stream.streamed == events.joined())
        #expect(harness.records.value.last?.outputTokens == 2)
        harness.transport.enqueue("api.openai.com", .answer(status: 200, chunks: Array(events.prefix(2))))
        let cut = await harness.call("POST", "/v1/responses", body: streamed, headers: openAIHeaders)
        #expect(namedEvents(cut).last?.name == "response.failed")
        #expect(!cut.streamed.contains("[DONE]"))
    }

    @Test func translatesForOtherProviders() async throws {
        let harness = Harness(twoProviders)
        let completion = #"{"id":"c","object":"chat.completion","model":"llama-x","choices":[{"index":0,"message":{"role":"assistant","content":"Patching.","tool_calls":[{"id":"call_9","type":"function","function":{"name":"apply_patch","arguments":"{\"input\":\"*** Begin Patch\"}"}},{"id":"call_10","type":"function","function":{"name":"shell","arguments":"{\"command\":[\"ls\"]}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":50,"completion_tokens":20}}"#
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: [completion]))
        let body = #"""
        {"model":"groq/llama-x","instructions":"You are Codex.","max_output_tokens":500,"parallel_tool_calls":false,
         "tools":[{"type":"function","name":"shell","description":"Run","parameters":{"type":"object","properties":{"command":{"type":"array"}}}},
                  {"type":"custom","name":"apply_patch","description":"Edit files"},{"type":"web_search"}],
         "input":[{"type":"message","role":"developer","content":[{"type":"input_text","text":"Sandbox: on"}]},
                  {"type":"message","role":"user","content":[{"type":"input_text","text":"List files"}]},
                  {"type":"reasoning","id":"rs","summary":[]},
                  {"type":"function_call","call_id":"call_1","name":"shell","arguments":"{\"command\":[\"pwd\"]}"},
                  {"type":"function_call_output","call_id":"call_1","output":"/w"},
                  {"type":"custom_tool_call","call_id":"call_2","name":"apply_patch","input":"*** Begin"},
                  {"type":"custom_tool_call_output","call_id":"call_2","output":"Done"},
                  {"type":"message","role":"assistant","content":[{"type":"output_text","text":"Done."}]},
                  {"role":"user","content":"Now patch"}]}
        """#
        let writer = await harness.call("POST", "/v1/responses", body: body, headers: openAIHeaders)
        #expect(writer.response?.status == 200)
        let answer = try #require(writer.json)
        #expect(answer["object"]?.stringValue == "response" && answer["status"]?.stringValue == "completed")
        let output = answer["output"]?.arrayValue ?? []
        #expect(output.map { $0["type"]?.stringValue ?? "" } == ["message", "custom_tool_call", "function_call"])
        #expect(output[0][path: "content"]?.arrayValue?.first?["text"]?.stringValue == "Patching.")
        #expect(output[1]["input"]?.stringValue == "*** Begin Patch" && output[1]["call_id"]?.stringValue == "call_9")
        #expect(output[2]["arguments"]?.stringValue == #"{"command":["ls"]}"#)
        #expect(answer[path: "usage", "input_tokens"]?.intValue == 50 && answer[path: "usage", "total_tokens"]?.intValue == 70)

        let request = try #require(harness.transport.requests.first)
        #expect(request.url.absoluteString == "https://api.groq.com/openai/v1/chat/completions")
        let sent = try JSONParser.parse(String(decoding: request.body, as: UTF8.self))
        #expect(sent["model"]?.stringValue == "llama-x" && sent["max_tokens"]?.intValue == 500)
        #expect(sent["parallel_tool_calls"]?.boolValue == false)
        let tools = sent["tools"]?.arrayValue ?? []
        #expect(tools.compactMap { $0[path: "function", "name"]?.stringValue } == ["shell", "apply_patch"])
        #expect(tools[1][path: "function", "parameters", "required"]?.arrayValue?.first?.stringValue == "input")
        let messages = sent["messages"]?.arrayValue ?? []
        #expect(messages.map { $0["role"]?.stringValue ?? "" } == ["system", "system", "user", "assistant", "tool", "assistant", "tool", "assistant", "user"])
        #expect(messages[3][path: "tool_calls"]?.arrayValue?.first?["id"]?.stringValue == "call_1")
        #expect(messages[5][path: "tool_calls"]?.arrayValue?.first?[path: "function", "arguments"]?.stringValue == #"{"input":"*** Begin"}"#)
        #expect(messages[7]["content"]?.stringValue == "Done.")
        #expect(messages[8]["content"]?.stringValue == "Now patch")
    }

    /// Codex 2.15 declares its tools in an `additional_tools` input item, grouped in namespaces,
    /// and expects calls back with their own name and namespace.
    @Test func takesCodexsNamespacedTools() async throws {
        let harness = Harness(twoProviders)
        let completion = #"{"id":"c","object":"chat.completion","model":"llama-x","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"call_9","type":"function","function":{"name":"exec","arguments":"{\"input\":\"ls\"}"}},{"id":"call_10","type":"function","function":{"name":"clock__sleep","arguments":"{\"duration_ms\":5}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":50,"completion_tokens":20}}"#
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: [completion]))
        let body = #"""
        {"model":"groq/llama-x","tool_choice":"auto",
         "input":[{"type":"additional_tools","id":"at_1","role":"developer","tools":[
                     {"type":"namespace","name":"functions","description":"","tools":[
                        {"type":"custom","name":"exec","description":"Run code","format":{"type":"grammar","syntax":"lark","definition":"start: x"}},
                        {"type":"function","name":"wait","strict":"false","parameters":{"type":"object","properties":{"cell_id":{"type":"string"}}}}]},
                     {"type":"namespace","name":"clock","tools":[
                        {"type":"function","name":"sleep","parameters":{"type":"object","properties":{"duration_ms":{"type":"number"}}}}]},
                     {"type":"namespace","name":"collaboration","tools":[
                        {"type":"function","name":"send_message","parameters":{"type":"object","properties":{"message":{"type":"string","encrypted":true},"encrypted":{"type":"boolean"}}}}]},
                     {"type":"tool_search"}]},
                  {"type":"message","role":"user","content":[{"type":"input_text","text":"Wait"}]},
                  {"type":"function_call","call_id":"call_1","name":"sleep","namespace":"clock","arguments":"{}"},
                  {"type":"function_call_output","call_id":"call_1","output":"slept"},
                  {"type":"custom_tool_call","call_id":"call_2","name":"exec","namespace":"functions","input":"pwd"},
                  {"type":"custom_tool_call_output","call_id":"call_2","output":"/w"}]}
        """#
        let writer = await harness.call("POST", "/v1/responses", body: body, headers: openAIHeaders)
        #expect(writer.response?.status == 200)
        let output = writer.json?["output"]?.arrayValue ?? []
        #expect(output.map { $0["type"]?.stringValue ?? "" } == ["custom_tool_call", "function_call"])
        #expect(output[0]["name"]?.stringValue == "exec" && output[0]["namespace"]?.stringValue == "functions")
        #expect(output[0]["input"]?.stringValue == "ls")
        #expect(output[1]["name"]?.stringValue == "sleep" && output[1]["namespace"]?.stringValue == "clock")

        let sent = try JSONParser.parse(String(decoding: try #require(harness.transport.requests.first).body, as: UTF8.self))
        let tools = sent["tools"]?.arrayValue ?? []
        #expect(tools.compactMap { $0[path: "function", "name"]?.stringValue } == ["exec", "wait", "clock__sleep", "collaboration__send_message"])
        #expect(tools[1][path: "function"]?["strict"] == nil)
        let schema = try #require(tools[3][path: "function", "parameters", "properties"])
        #expect(schema["message"]?["encrypted"] == nil && schema["encrypted"]?["type"]?.stringValue == "boolean")
        #expect(sent["tool_choice"]?.stringValue == "auto")
        let messages = sent["messages"]?.arrayValue ?? []
        #expect(messages.map { $0["role"]?.stringValue ?? "" } == ["user", "assistant", "tool", "assistant", "tool"])
        #expect(messages[1][path: "tool_calls"]?.arrayValue?.first?[path: "function", "name"]?.stringValue == "clock__sleep")
        #expect(messages[3][path: "tool_calls"]?.arrayValue?.first?[path: "function", "name"]?.stringValue == "exec")
    }

    @Test func streamsOtherProvidersAsResponsesEvents() async throws {
        let harness = Harness(twoProviders)
        let stream = [
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"\"}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Look\"}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"ing.\"}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_3\",\"type\":\"function\",\"function\":{\"name\":\"shell\",\"arguments\":\"{\\\"command\\\":\"}}]}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"[\\\"ls\\\"]}\"}}]}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"tool_calls\"}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[],\"usage\":{\"prompt_tokens\":40,\"completion_tokens\":11}}\n\n",
            "data: [DONE]\n\n",
        ]
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: stream))
        let body = #"{"model":"groq/llama-x","stream":true,"input":"List","tools":[{"type":"function","name":"shell","parameters":{"type":"object"}}]}"#
        let writer = await harness.call("POST", "/v1/responses", body: body, headers: openAIHeaders)
        #expect(writer.streamStatus == 200 && !writer.streamed.contains("[DONE]"))
        let events = namedEvents(writer)
        #expect(events.map { $0.name ?? "" } == [
            "response.created", "response.in_progress", "response.output_item.added", "response.content_part.added",
            "response.output_text.delta", "response.output_text.delta", "response.output_text.done", "response.output_item.done",
            "response.output_item.added", "response.function_call_arguments.delta", "response.function_call_arguments.delta",
            "response.function_call_arguments.done", "response.output_item.done", "response.completed",
        ])
        #expect(events.allSatisfy { $0.json?["type"]?.stringValue == $0.name })
        #expect(events.map { $0.json?["sequence_number"]?.intValue ?? -1 } == Array(0..<events.count))
        #expect(events[7].json?[path: "item", "content"]?.arrayValue?.first?["text"]?.stringValue == "Looking.")
        #expect(events[12].json?[path: "item", "arguments"]?.stringValue == #"{"command":["ls"]}"#)
        #expect(events[12].json?["output_index"]?.intValue == 1)
        let completed = try #require(events.last?.json?["response"])
        #expect(completed["status"]?.stringValue == "completed" && completed["output"]?.arrayValue?.count == 2)
        #expect(completed[path: "usage", "output_tokens"]?.intValue == 11)
        #expect(harness.records.value.last?.inputTokens == 40)
    }

    @Test func streamsClaudeAsResponsesEvents() async throws {
        let harness = Harness(twoProviders)
        let events = [
            "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg\",\"model\":\"claude-x\",\"usage\":{\"input_tokens\":11,\"output_tokens\":1}}}\n\n",
            "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Hi\"}}\n\n",
            "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":4}}\n\n",
            "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n",
        ]
        harness.transport.enqueue("api.anthropic.com", .answer(status: 200, chunks: events))
        let writer = await harness.call("POST", "/v1/responses", body: #"{"model":"skydock/smart","stream":true,"input":"Hi"}"#,
                                        headers: openAIHeaders)
        let request = try #require(harness.transport.requests.first)
        #expect(request.url.absoluteString == "https://api.anthropic.com/v1/messages")
        let sent = try JSONParser.parse(String(decoding: request.body, as: UTF8.self))
        #expect(sent["messages"]?.arrayValue?.first?["role"]?.stringValue == "user")
        let named = namedEvents(writer)
        #expect(named.compactMap { $0.name == "response.output_text.delta" ? $0.json?["delta"]?.stringValue : nil }.joined() == "Hi")
        #expect(named.last?.name == "response.completed")
        #expect(named.last?.json?[path: "response", "usage", "output_tokens"]?.intValue == 4)
    }

    @Test func sendsEveryRequestToThePinnedModel() async throws {
        // `/model/<model>/v1/…`, as Codex is pointed at SkyDock: its own model names don't matter.
        let harness = Harness(twoProviders)
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: [completionJSON]))
        let writer = await harness.call("POST", "/model/groq%2Fllama-x/v1/responses", body: #"{"model":"gpt-6.3-astra","input":"Hi"}"#,
                                        headers: openAIHeaders)
        #expect(writer.response?.status == 200 && writer.json?["object"]?.stringValue == "response")
        let sent = try JSONParser.parse(String(decoding: try #require(harness.transport.requests.last).body, as: UTF8.self))
        #expect(sent["model"]?.stringValue == "llama-x")
        #expect(harness.records.value.last?.requestedModel == "groq/llama-x")
        harness.transport.enqueue("api.openai.com", .answer(status: 200, chunks: [completionJSON]))
        let chat = await harness.call("POST", "/model/skydock%2Ffast/v1/chat/completions", body: chatBody("anything"))
        #expect(chat.response?.status == 200 && harness.transport.requests.last?.url.host == "api.openai.com")
        #expect(await harness.call("GET", "/model/skydock%2Ffast/v1/models").response?.status == 200)
    }

    @Test func refusesWhatItCantDo() async {
        let harness = Harness(twoProviders)
        let previous = await harness.call("POST", "/v1/responses", body: #"{"model":"openai/gpt-a","input":"Hi","previous_response_id":"resp_1"}"#,
                                          headers: openAIHeaders)
        #expect(previous.response?.status == 400 && previous.json?[path: "error", "type"]?.stringValue == "invalid_request_error")
        #expect(await harness.call("POST", "/v1/responses", body: #"{"model":"openai/gpt-a"}"#, headers: openAIHeaders).response?.status == 400)
        let file = await harness.call("POST", "/v1/responses", body: #"{"model":"groq/llama-x","input":[{"role":"user","content":[{"type":"input_file","file_id":"f"}]}]}"#,
                                      headers: openAIHeaders)
        #expect(file.response?.status == 400 && file.json?[path: "error", "message"]?.stringValue?.contains("OpenAI") == true)
        #expect(harness.transport.requests.isEmpty)
    }
}

// MARK: - Gemini format (`/v1beta/models/<model>:generateContent`)

private let geminiHeaders = ["x-goog-api-key": token, "Content-Type": "application/json"]

private let withGoogle = GatewayConfig(enabled: true, providers: [
    GatewayProvider(preset: GatewayPresets.preset("groq")!, models: ["llama-x"]),
    GatewayProvider(preset: GatewayPresets.preset("google")!, models: ["gemini-x"]),
    GatewayProvider(preset: GatewayPresets.preset("anthropic")!, models: ["claude-x"]),
], routes: [
    GatewayRoute(name: "smart", targets: [GatewayTarget(provider: "groq", model: "llama-x")]),
])

@Suite struct GatewayGeminiTests {
    @Test func readsPathsAndBaseURLs() {
        #expect(GatewayGemini.parse(path: "/v1beta/models/gemini-x:generateContent")
                == .init(model: "gemini-x", operation: .generate))
        #expect(GatewayGemini.parse(path: "/v1beta/models/gemini-x:streamGenerateContent")?.operation == .stream)
        #expect(GatewayGemini.parse(path: "/v1/models/openrouter%2Fmeta%2Fllama:countTokens")
                == .init(model: "openrouter/meta/llama", operation: .countTokens))
        // A model named in the base URL takes every request, whatever model the path names.
        let base = GatewayGemini.baseURL(origin: "http://127.0.0.1:4141", model: "skydock/smart")
        #expect(base == "http://127.0.0.1:4141/model/skydock%2Fsmart")
        #expect(GatewayGemini.parse(path: "/model/skydock%2Fsmart/v1beta/models/gemini-3.1-flash-lite:generateContent")
                == .init(model: "skydock/smart", operation: .generate))
        #expect(GatewayGemini.parse(path: "/model/x%3Afree/v1beta/models/m:streamGenerateContent")?.model == "x:free")
        #expect(GatewayGemini.baseURL(origin: "http://127.0.0.1:4141", model: nil) == "http://127.0.0.1:4141")
        #expect(GatewayGemini.parse(path: "/v1beta/models/gemini-x:embedContent") == nil)
        #expect(GatewayGemini.parse(path: "/v1/chat/completions") == nil)
    }

    @Test func translatesRequests() throws {
        let body = try JSONParser.parse(#"""
        {"systemInstruction":{"parts":[{"text":"You are Gemini CLI."}]},
         "contents":[
           {"role":"user","parts":[{"text":"List files"},{"inlineData":{"mimeType":"image/png","data":"iVBOR"}}]},
           {"role":"model","parts":[{"text":"Thinking…","thought":true},{"text":"Let me look."},
                                    {"functionCall":{"name":"ls","args":{"path":"."}},"thoughtSignature":"sig-1"},
                                    {"functionCall":{"name":"ls","args":{"path":"src"}}}]},
           {"role":"user","parts":[{"functionResponse":{"name":"ls","response":{"output":"a.txt"}}},
                                   {"functionResponse":{"name":"ls","response":{"files":["b.swift"]}}}]},
           {"role":"user","parts":[{"text":"Thanks"}]}],
         "tools":[{"functionDeclarations":[
            {"name":"ls","description":"List","parametersJsonSchema":{"type":"object","properties":{"path":{"type":"string"}}}},
            {"name":"grep","parameters":{"type":"OBJECT","properties":{"pattern":{"type":"STRING"}}}}]},
           {"googleSearch":{}}],
         "toolConfig":{"functionCallingConfig":{"mode":"ANY","allowedFunctionNames":["ls"]}},
         "generationConfig":{"temperature":0.2,"maxOutputTokens":800,"stopSequences":["END"],
                             "responseMimeType":"application/json","responseJsonSchema":{"type":"object"}}}
        """#)
        let chat = try GatewayGemini.chatRequest(from: body, stream: true)
        let messages = chat["messages"]?.arrayValue ?? []
        #expect(messages.map { $0["role"]?.stringValue ?? "" } == ["system", "user", "assistant", "tool", "tool", "user"])
        #expect(messages[0]["content"]?.stringValue == "You are Gemini CLI.")
        #expect(messages[1]["content"]?.arrayValue?.last?[path: "image_url", "url"]?.stringValue == "data:image/png;base64,iVBOR")
        #expect(messages[2]["content"]?.stringValue == "Let me look.")
        let calls = messages[2]["tool_calls"]?.arrayValue ?? []
        #expect(calls.count == 2 && calls[0][path: "function", "arguments"]?.stringValue == #"{"path":"."}"#)
        #expect(calls[0][path: "extra_content", "google", "thought_signature"]?.stringValue == "sig-1")
        // Results without ids answer the calls in order.
        #expect(messages[3]["tool_call_id"] == calls[0]["id"] && messages[4]["tool_call_id"] == calls[1]["id"])
        #expect(messages[3]["content"]?.stringValue == "a.txt" && messages[4]["content"]?.stringValue == #"{"files":["b.swift"]}"#)
        let tools = chat["tools"]?.arrayValue ?? []
        #expect(tools.compactMap { $0[path: "function", "name"]?.stringValue } == ["ls", "grep"])
        #expect(tools[1][path: "function", "parameters", "properties", "pattern", "type"]?.stringValue == "string")
        #expect(chat[path: "tool_choice", "function", "name"]?.stringValue == "ls")
        #expect(chat["max_tokens"]?.intValue == 800 && chat["stream"]?.boolValue == true)
        #expect(chat["stop"]?.arrayValue?.first?.stringValue == "END")
        #expect(chat[path: "response_format", "type"]?.stringValue == "json_schema")
        // Signatures go only to Google.
        #expect(GatewayGemini.withoutSignatures(chat)["messages"]?.arrayValue?[2]["tool_calls"]?.arrayValue?
            .allSatisfy { $0["extra_content"] == nil } == true)
        #expect(throws: GatewayGemini.TranslationError.self) { try GatewayGemini.chatRequest(from: ["contents": []], stream: false) }

        // Antigravity sends a tool's result in a model turn.
        let antigravity = try GatewayGemini.chatRequest(from: try JSONParser.parse(#"""
        {"contents":[{"role":"user","parts":[{"text":"Write a.txt"}]},
                     {"role":"model","parts":[{"functionCall":{"id":"w1","name":"write_file","args":{}},"thoughtSignature":"s"}]},
                     {"role":"model","parts":[{"functionResponse":{"id":"w1","name":"write_file","response":{"output":"ok"}}}]}]}
        """#), stream: true)
        let turns = antigravity["messages"]?.arrayValue ?? []
        #expect(turns.map { $0["role"]?.stringValue ?? "" } == ["user", "assistant", "tool"])
        #expect(turns[2]["tool_call_id"]?.stringValue == "w1" && turns[2]["content"]?.stringValue == "ok")
        // Google gets a signature on every step's first call.
        let signed = GatewayGemini.withSignatures(chat)["messages"]?.arrayValue?[2]["tool_calls"]?.arrayValue ?? []
        #expect(signed.map { $0[path: "extra_content", "google", "thought_signature"]?.stringValue } == ["sig-1", nil])
        let unsigned = GatewayGemini.withSignatures(GatewayGemini.withoutSignatures(chat))["messages"]?.arrayValue?[2]["tool_calls"]?
            .arrayValue ?? []
        #expect(unsigned.first?[path: "extra_content", "google", "thought_signature"]?.stringValue == "skip_thought_signature_validator")
    }

    @Test func answersInGeminiFormat() async throws {
        let harness = Harness(withGoogle, keys: ["groq": "gsk", "google": "g-key", "anthropic": "sk-ant"])
        let completion = #"{"id":"c","object":"chat.completion","model":"llama-x","choices":[{"index":0,"message":{"role":"assistant","content":"Reading.","tool_calls":[{"id":"call_7","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"a.txt\"}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":20,"completion_tokens":6}}"#
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: [completion]))
        let body = #"{"contents":[{"role":"user","parts":[{"text":"Read a.txt"}]}]}"#
        // The base URL's model (a route) takes the request the CLI made for its own model.
        let writer = await harness.call("POST", "/model/skydock%2Fsmart/v1beta/models/gemini-3.1-pro:generateContent",
                                        body: body, headers: geminiHeaders)
        #expect(writer.response?.status == 200)
        let answer = try #require(writer.json)
        let parts = answer[path: "candidates"]?.arrayValue?.first?[path: "content", "parts"]?.arrayValue ?? []
        #expect(parts.first?["text"]?.stringValue == "Reading.")
        #expect(parts.last?[path: "functionCall", "name"]?.stringValue == "read_file")
        #expect(parts.last?[path: "functionCall", "args", "path"]?.stringValue == "a.txt")
        #expect(parts.last?[path: "functionCall", "id"]?.stringValue == "call_7")
        #expect(answer[path: "candidates"]?.arrayValue?.first?["finishReason"]?.stringValue == "STOP")
        #expect(answer[path: "usageMetadata", "promptTokenCount"]?.intValue == 20)
        #expect(answer[path: "usageMetadata", "totalTokenCount"]?.intValue == 26)
        let sent = try JSONParser.parse(String(decoding: try #require(harness.transport.requests.first).body, as: UTF8.self))
        #expect(sent["model"]?.stringValue == "llama-x" && sent["messages"]?.arrayValue?.first?["content"]?.stringValue == "Read a.txt")
        #expect(harness.records.value.last?.requestedModel == "skydock/smart")

        // Errors come back in Google's format, and the key can be a query item.
        let wrong = await harness.call("POST", "/v1beta/models/gemini-x:generateContent", body: body,
                                       headers: ["x-goog-api-key": "nope", "Content-Type": "application/json"])
        #expect(wrong.response?.status == 401 && wrong.json?[path: "error", "status"]?.stringValue == "UNAUTHENTICATED")
        let query = HTTPRequest(method: "POST", path: "/v1beta/models/nothing:generateContent", query: ["key": token],
                                headers: ["Content-Type": "application/json"], body: Data(body.utf8))
        let missing = RecordingWriter()
        await harness.engine.respond(to: query, output: GatewayOutput(missing))
        #expect(missing.response?.status == 404 && missing.json?[path: "error", "status"]?.stringValue == "NOT_FOUND")
        let count = await harness.call("POST", "/v1beta/models/gemini-x:countTokens", body: body, headers: geminiHeaders)
        #expect(count.response?.status == 200 && (count.json?["totalTokens"]?.intValue ?? 0) > 0)
    }

    @Test func streamsAndKeepsGooglesThoughtSignatures() async throws {
        let harness = Harness(withGoogle, keys: ["groq": "gsk", "google": "g-key", "anthropic": "sk-ant"])
        let stream = [
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"Lo\"}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"oking.\"}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"ls\",\"arguments\":\"{\\\"path\\\":\"},\"extra_content\":{\"google\":{\"thought_signature\":\"sig-9\"}}}]}}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\".\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\n",
            "data: {\"id\":\"c\",\"choices\":[],\"usage\":{\"prompt_tokens\":30,\"completion_tokens\":8}}\n\n",
            "data: [DONE]\n\n",
        ]
        harness.transport.enqueue("generativelanguage.googleapis.com", .answer(status: 200, chunks: stream))
        let body = #"{"contents":[{"role":"user","parts":[{"text":"ls"}]},{"role":"model","parts":[{"functionCall":{"name":"ls","args":{}},"thoughtSignature":"sig-0"}]},{"role":"user","parts":[{"functionResponse":{"name":"ls","response":{"output":"x"}}}]}]}"#
        let writer = await harness.call("POST", "/v1beta/models/gemini-x:streamGenerateContent", body: body, headers: geminiHeaders)
        #expect(writer.streamStatus == 200 && !writer.streamed.contains("[DONE]"))
        let answers = writer.events().json
        let texts = answers.compactMap { $0[path: "candidates"]?.arrayValue?.first?[path: "content", "parts"]?.arrayValue?.first?["text"]?.stringValue }
        #expect(texts.joined() == "Looking.")
        let last = try #require(answers.last)
        let call = try #require(last[path: "candidates"]?.arrayValue?.first?[path: "content", "parts"]?.arrayValue?.first)
        #expect(call[path: "functionCall", "name"]?.stringValue == "ls" && call[path: "functionCall", "args", "path"]?.stringValue == ".")
        #expect(call["thoughtSignature"]?.stringValue == "sig-9")
        #expect(last[path: "candidates"]?.arrayValue?.first?["finishReason"]?.stringValue == "STOP")
        #expect(last[path: "usageMetadata", "candidatesTokenCount"]?.intValue == 8)
        // Google got the earlier signature back.
        let sent = try JSONParser.parse(String(decoding: try #require(harness.transport.requests.first).body, as: UTF8.self))
        #expect(sent["messages"]?.arrayValue?[1][path: "tool_calls"]?.arrayValue?.first?[path: "extra_content", "google", "thought_signature"]?
            .stringValue == "sig-0")
        #expect(sent["stream"]?.boolValue == true)

        // Claude answers a Gemini client too, without Google's signatures.
        let events = [
            "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg\",\"model\":\"claude-x\",\"usage\":{\"input_tokens\":11,\"output_tokens\":1}}}\n\n",
            "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Hi\"}}\n\n",
            "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":4}}\n\n",
            "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n",
        ]
        harness.transport.enqueue("api.anthropic.com", .answer(status: 200, chunks: events))
        let claude = await harness.call("POST", "/model/anthropic%2Fclaude-x/v1beta/models/gemini-x:streamGenerateContent",
                                        body: body, headers: geminiHeaders)
        let fromClaude = claude.events().json
        #expect(fromClaude.compactMap { $0[path: "candidates"]?.arrayValue?.first?[path: "content", "parts"]?.arrayValue?.first?["text"]?.stringValue }
            .joined() == "Hi")
        #expect(fromClaude.last?[path: "usageMetadata", "candidatesTokenCount"]?.intValue == 4)
        let toClaude = String(decoding: try #require(harness.transport.requests.last).body, as: UTF8.self)
        #expect(!toClaude.contains("sig-0"))
    }

    /// Codex keeps only a call's id, so Google's thought signature rides in it and goes back to
    /// Google with the call; a call that lost its signature gets Google's stand-in.
    @Test func keepsGooglesSignaturesForCodex() async throws {
        let harness = Harness(withGoogle, keys: ["groq": "gsk", "google": "g-key", "anthropic": "sk-ant"])
        let completion = #"{"id":"c","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"call_g","type":"function","function":{"name":"wait","arguments":"{}"},"extra_content":{"google":{"thought_signature":"ab+c/d=="}}}]},"finish_reason":"tool_calls"}]}"#
        harness.transport.enqueue("generativelanguage.googleapis.com", .answer(status: 200, chunks: [completion]))
        let tools = #""tools":[{"type":"function","name":"wait","parameters":{"type":"object"}}]"#
        let first = await harness.call("POST", "/v1/responses", body: #"{"model":"google/gemini-x",\#(tools),"input":"Wait"}"#,
                                       headers: openAIHeaders)
        let callID = try #require(first.json?["output"]?.arrayValue?.first?["call_id"]?.stringValue)
        #expect(callID != "call_g" && callID.hasPrefix("call_g"))
        #expect(GatewayGemini.splitCallID(callID) == ("call_g", "ab+c/d=="))

        harness.transport.enqueue("generativelanguage.googleapis.com", .answer(status: 200, chunks: [completion]))
        let history = #"""
        {"model":"google/gemini-x",\#(tools),"input":[{"role":"user","content":"Wait"},
          {"type":"function_call","call_id":"\#(callID)","name":"wait","arguments":"{}"},
          {"type":"function_call_output","call_id":"\#(callID)","output":"ok"},
          {"type":"function_call","call_id":"call_old","name":"wait","arguments":"{}"},
          {"type":"function_call_output","call_id":"call_old","output":"ok"}]}
        """#
        _ = await harness.call("POST", "/v1/responses", body: history, headers: openAIHeaders)
        let sent = try JSONParser.parse(String(decoding: try #require(harness.transport.requests.last).body, as: UTF8.self))
        let messages = sent["messages"]?.arrayValue ?? []
        let call = try #require(messages[1]["tool_calls"]?.arrayValue?.first)
        #expect(call["id"]?.stringValue == "call_g")
        #expect(call[path: "extra_content", "google", "thought_signature"]?.stringValue == "ab+c/d==")
        #expect(messages[2]["tool_call_id"]?.stringValue == "call_g")
        #expect(messages[3]["tool_calls"]?.arrayValue?.first?[path: "extra_content", "google", "thought_signature"]?.stringValue
                == "skip_thought_signature_validator")

        // Other providers get the calls without Google's signatures.
        harness.transport.enqueue("api.groq.com", .answer(status: 200, chunks: [completion]))
        _ = await harness.call("POST", "/v1/responses", body: history.replacingOccurrences(of: "google/gemini-x", with: "groq/llama-x"),
                               headers: openAIHeaders)
        let toGroq = String(decoding: try #require(harness.transport.requests.last).body, as: UTF8.self)
        #expect(!toGroq.contains("thought_signature") && toGroq.contains(#""id":"call_g""#))
    }

    /// An answer that is only a tool call (Gemini CLI writing a file) sends nothing before its
    /// last event, and is still an answer, not an empty one.
    @Test func streamsAnAnswerThatIsOnlyAToolCall() async throws {
        let harness = Harness(withGoogle, keys: ["groq": "gsk", "google": "g-key", "anthropic": "sk-ant"])
        let stream = [
            "data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"write_file\",\"arguments\":\"{\\\"file_path\\\":\\\"a.txt\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\n",
            "data: [DONE]\n\n",
        ]
        harness.transport.enqueue("generativelanguage.googleapis.com", .answer(status: 200, chunks: stream))
        let body = #"{"contents":[{"role":"user","parts":[{"text":"write a.txt"}]}]}"#
        let writer = await harness.call("POST", "/v1beta/models/gemini-x:streamGenerateContent", body: body, headers: geminiHeaders)
        #expect(writer.streamStatus == 200)
        let answers = writer.events().json
        #expect(answers.count == 1)
        let call = try #require(answers.last?[path: "candidates"]?.arrayValue?.first?[path: "content", "parts"]?.arrayValue?.first)
        #expect(call[path: "functionCall", "name"]?.stringValue == "write_file")
        #expect(call[path: "functionCall", "args", "file_path"]?.stringValue == "a.txt")
        #expect(harness.transport.requests.count == 1)
    }
}
