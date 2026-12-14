import Foundation
import Testing
@testable import SkyDockKit

/// Agent usage: log parsers, prices, the report, and incremental scanning.
@Suite struct UsageTests {
    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static func date(_ text: String) -> Date { UsageTimestamp.parse(text)! }

    static func claudeLine(id: String = "msg_1", request: String = "req_1", model: String = "claude-opus-5-5",
                           time: String = "2026-12-14T10:20:00.000Z", input: Int = 100, output: Int = 50,
                           cacheWrite: Int = 0, cacheWrite1h: Int? = nil, cacheRead: Int = 0, cwd: String = "/Users/me/Code/SkyDock") -> String {
        let split = cacheWrite1h.map { ",\"cache_creation\":{\"ephemeral_5m_input_tokens\":\(cacheWrite - $0),\"ephemeral_1h_input_tokens\":\($0)}" } ?? ""
        return """
        {"parentUuid":"a","cwd":"\(cwd)","sessionId":"s1","type":"assistant","requestId":"\(request)","timestamp":"\(time)",\
        "message":{"id":"\(id)","type":"message","role":"assistant","model":"\(model)","content":[{"type":"text","text":"Hi"}],\
        "usage":{"input_tokens":\(input),"cache_creation_input_tokens":\(cacheWrite),"cache_read_input_tokens":\(cacheRead),\
        "output_tokens":\(output)\(split)}}}
        """
    }

    static func codexTokenCount(time: String, input: Int, cached: Int, output: Int, limits: String = "") -> String {
        """
        {"timestamp":"\(time)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":\
        {"input_tokens":\(input),"cached_input_tokens":\(cached),"output_tokens":\(output),"reasoning_output_tokens":0,\
        "total_tokens":\(input + output)},"last_token_usage":{"input_tokens":\(input),"cached_input_tokens":\(cached),\
        "output_tokens":\(output)},"model_context_window":272000}\(limits)}}
        """
    }

    // MARK: Parsers

    @Test func readsClaudeAssistantUsage() throws {
        let line = Self.claudeLine(input: 120, output: 40, cacheWrite: 1000, cacheWrite1h: 600, cacheRead: 5000)
        let record = try #require(ClaudeTranscript.record(fromLine: Data(line.utf8)))
        #expect(record.agent == .claude)
        #expect(record.model == "claude-opus-5-5")
        #expect(record.project == "/Users/me/Code/SkyDock")
        #expect(record.tokens == TokenCounts(input: 120, output: 40, cacheWrite5m: 400, cacheWrite1h: 600, cacheRead: 5000))
        #expect(record.dedupeKey != 0)
        #expect(record.date == Self.date("2026-12-14T10:20:00Z"))
    }

    @Test func treatsUnsplitCacheWritesAsFiveMinuteWrites() throws {
        let record = try #require(ClaudeTranscript.record(fromLine: Data(Self.claudeLine(cacheWrite: 700).utf8)))
        #expect(record.tokens.cacheWrite5m == 700)
        #expect(record.tokens.cacheWrite1h == 0)
    }

    @Test func ignoresClaudeLinesWithoutUsage() {
        let user = #"{"type":"user","timestamp":"2026-12-14T10:00:00Z","message":{"role":"user","content":"what is usage?"}}"#
        let synthetic = Self.claudeLine(model: "<synthetic>")
        let empty = Self.claudeLine(input: 0, output: 0)
        #expect(ClaudeTranscript.record(fromLine: Data(user.utf8)) == nil)
        #expect(ClaudeTranscript.record(fromLine: Data(synthetic.utf8)) == nil)
        #expect(ClaudeTranscript.record(fromLine: Data(empty.utf8)) == nil)
        #expect(ClaudeTranscript.record(fromLine: Data("not json \"usage\" \"assistant\"".utf8)) == nil)
    }

    @Test func turnsCodexRunningTotalsIntoTurns() throws {
        var parser = CodexRolloutParser()
        let meta = #"{"timestamp":"2026-12-14T09:00:00Z","type":"session_meta","payload":{"id":"x","cwd":"/work/api","cli_version":"0.60"}}"#
        let context = #"{"timestamp":"2026-12-14T09:00:01Z","type":"turn_context","payload":{"cwd":"/work/api","model":"gpt-5-codex"}}"#
        let metaOutput = parser.consume(line: Data(meta.utf8))
        let contextOutput = parser.consume(line: Data(context.utf8))
        #expect(metaOutput == nil)
        #expect(contextOutput == nil)

        let firstOutput = parser.consume(line: Data(Self.codexTokenCount(time: "2026-12-14T09:01:00Z", input: 1000, cached: 200, output: 50).utf8))
        let first = try #require(firstOutput)
        #expect(first.record?.tokens == TokenCounts(input: 800, output: 50, cacheRead: 200))
        #expect(first.record?.model == "gpt-5-codex")
        #expect(first.record?.project == "/work/api")

        let secondOutput = parser.consume(line: Data(Self.codexTokenCount(time: "2026-12-14T09:02:00Z", input: 1500, cached: 300, output: 80).utf8))
        let second = try #require(secondOutput)
        #expect(second.record?.tokens == TokenCounts(input: 400, output: 30, cacheRead: 100))

        // The same total again (Codex repeats it with fresh limit readings) adds nothing.
        let repeated = parser.consume(line: Data(Self.codexTokenCount(time: "2026-12-14T09:03:00Z", input: 1500, cached: 300, output: 80).utf8))
        #expect(repeated == nil)
    }

    @Test func readsCodexLimitsWithRelativeAndAbsoluteResets() throws {
        var parser = CodexRolloutParser()
        let limits = """
        ,"rate_limits":{"primary":{"used_percent":42.5,"window_minutes":300,"resets_in_seconds":600},\
        "secondary":{"used_percent":12,"window_minutes":10080,"resets_at":1798000000},"plan_type":"plus"}
        """
        let consumed = parser.consume(line: Data(Self.codexTokenCount(time: "2026-12-14T09:00:00Z", input: 10, cached: 0, output: 5, limits: limits).utf8))
        let output = try #require(consumed)
        let reading = try #require(output.limits)
        #expect(reading.primary?.usedPercent == 42.5)
        #expect(reading.primary?.title == "5-hour")
        #expect(reading.primary?.resetsAt == Self.date("2026-12-14T09:10:00Z"))
        #expect(reading.secondary?.title == "Weekly")
        #expect(reading.secondary?.resetsAt == Date(timeIntervalSince1970: 1_798_000_000))
        #expect(reading.plan == "plus")
        #expect(reading.current(now: Self.date("2026-12-14T09:20:00Z")).count == 1)
    }

    @Test func parsesTimestamps() {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let text = "2026-12-14T09:30:05.123Z"
        let fast = UsageTimestamp.parse(text)!
        #expect(abs(fast.timeIntervalSince(formatter.date(from: text)!)) < 0.000_5)
        #expect(UsageTimestamp.parse("2024-02-29T23:59:59Z") == ISO8601DateFormatter().date(from: "2024-02-29T23:59:59Z"))
        #expect(UsageTimestamp.parse("2026-12-14T11:30:05+02:00") == UsageTimestamp.parse("2026-12-14T09:30:05Z"))
        #expect(UsageTimestamp.parse("yesterday") == nil)
        #expect(UsageTimestamp.parse("2026-13-14T09:30:05Z") == nil)
    }

    // MARK: Prices

    @Test func pricesKnownModelsAndRefusesToGuess() throws {
        let opus = try #require(ModelPricing.price(for: "claude-opus-5-5"))
        #expect(opus.cost(of: TokenCounts(input: 1_000_000, output: 1_000_000)) == 24)
        #expect(opus.cacheRead == 0.20)
        #expect(ModelPricing.price(for: "claude-sonnet-4-5-20250929")?.input == 3)
        #expect(ModelPricing.price(for: "claude-opus-4-1-20250805")?.output == 75)
        #expect(ModelPricing.price(for: "us.anthropic.claude-opus-4-1-20250805-v1:0")?.input == 15)
        #expect(ModelPricing.price(for: "gpt-5-codex")?.input == 1.25)
        #expect(ModelPricing.price(for: "gpt-5.1-codex-mini")?.output == 2)
        #expect(ModelPricing.price(for: "gpt-5.2") == nil)
        #expect(ModelPricing.price(for: "llama-3") == nil)
        let haiku = try #require(ModelPricing.price(for: "claude-haiku-4-5"))
        #expect(haiku.cacheWrite5m == 1.25)
        #expect(haiku.cacheWrite1h == 2)
        #expect(abs(haiku.cacheRead - 0.1) < 1e-12)
    }

    // MARK: Report

    @Test func buildsDaysModelsProjectsAndDeduplicates() {
        let now = Self.date("2026-12-14T14:00:00Z")
        let a = ClaudeTranscript.record(fromLine: Data(Self.claudeLine(id: "m1", time: "2026-12-14T10:20:00Z", input: 1_000_000, output: 0).utf8))!
        let duplicate = a
        let b = ClaudeTranscript.record(fromLine: Data(Self.claudeLine(id: "m2", time: "2026-12-12T08:00:00Z", input: 0, output: 1_000_000, cwd: "/x/Other").utf8))!
        let codex = UsageRecord(agent: .codex, date: Self.date("2026-12-14T11:00:00Z"), model: "gpt-5.2", project: "/x/api",
                                tokens: TokenCounts(input: 500))
        let old = ClaudeTranscript.record(fromLine: Data(Self.claudeLine(id: "m3", time: "2026-11-01T08:00:00Z").utf8))!
        let report = UsageReport.build(records: [a, duplicate, b, codex, old], limits: nil, now: now, calendar: Self.utc)

        #expect(report.days.count == 7)
        #expect(report.today?.claude.tokens.input == 1_000_000)
        #expect(report.today?.claude.cost == 4)
        #expect(report.today?.codex.unpricedTokens == 500)
        #expect(report.days[4].claude.cost == 20)
        #expect(report.period.responses == 3)
        #expect(report.models.first?.name == "claude-opus-5-5")
        #expect(report.models.first?.totals.cost == 24)
        #expect(report.projects.map(\.name).contains("SkyDock"))
        #expect(report.projects.map(\.name).contains("api"))
    }

    @Test func findsTheCurrentClaudeWindow() throws {
        func record(_ time: String) -> UsageRecord {
            UsageRecord(agent: .claude, date: Self.date(time), model: "claude-opus-5-5", project: nil, tokens: TokenCounts(input: 10))
        }
        let records = [record("2026-12-14T03:10:00Z"), record("2026-12-14T10:20:00Z"), record("2026-12-14T13:00:00Z")]
        let open = try #require(UsageReport.build(records: records, limits: nil, now: Self.date("2026-12-14T14:00:00Z"), calendar: Self.utc).claudeWindow)
        #expect(open.start == Self.date("2026-12-14T10:00:00Z"))
        #expect(open.end == Self.date("2026-12-14T15:00:00Z"))
        #expect(open.totals.responses == 2)
        #expect(UsageReport.build(records: records, limits: nil, now: Self.date("2026-12-14T15:30:00Z"), calendar: Self.utc).claudeWindow == nil)
        // A message after the window ended starts the next window at its own hour.
        let next = try #require(UsageReport.build(records: records + [record("2026-12-14T15:40:00Z")], limits: nil,
                                                  now: Self.date("2026-12-14T16:00:00Z"), calendar: Self.utc).claudeWindow)
        #expect(next.start == Self.date("2026-12-14T15:00:00Z"))
        #expect(next.totals.responses == 1)
    }

    // MARK: Scanner

    @Test func scansOnlyWhatWasAppended() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let claudeDir = root.appendingPathComponent("claude/projects/-Users-me-SkyDock")
        let codexDir = root.appendingPathComponent("codex/sessions/2026/12/14")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let claudeFile = claudeDir.appendingPathComponent("s1.jsonl")
        let codexFile = codexDir.appendingPathComponent("rollout-1.jsonl")

        let now = Self.date("2026-12-14T12:00:00Z")
        try (Self.claudeLine(id: "m1") + "\n" + #"{"type":"user","message":{"content":"hi"}}"# + "\n").write(to: claudeFile, atomically: true, encoding: .utf8)
        let limits = #","rate_limits":{"primary":{"used_percent":20,"window_minutes":300,"resets_in_seconds":3600}}"#
        try (Self.codexTokenCount(time: "2026-12-14T11:00:00Z", input: 100, cached: 0, output: 10, limits: limits) + "\n")
            .write(to: codexFile, atomically: true, encoding: .utf8)

        let scanner = UsageScanner(sources: [.init(agent: .claude, root: root.appendingPathComponent("claude/projects")),
                                             .init(agent: .codex, root: root.appendingPathComponent("codex/sessions"))],
                                   lookback: 100 * 365 * 86_400)
        var result = scanner.scan(now: now)
        #expect(result.records.count == 2)
        #expect(result.limits?.primary?.usedPercent == 20)

        // Append a whole line plus the start of another: only the whole line counts.
        let handle = try FileHandle(forWritingTo: claudeFile)
        try handle.seekToEnd()
        let next = Self.claudeLine(id: "m2")
        try handle.write(contentsOf: Data((next + "\n" + next.prefix(40)).utf8))
        result = scanner.scan(now: now)
        #expect(result.records.filter { $0.agent == .claude }.count == 2)

        // Finishing the partial line (a repeat of m2) adds a record that the report de-duplicates.
        try handle.write(contentsOf: Data((next.dropFirst(40) + "\n").utf8))
        try handle.close()
        result = scanner.scan(now: now)
        #expect(result.records.filter { $0.agent == .claude }.count == 3)
        let report = UsageReport.build(records: result.records, limits: result.limits, now: now, calendar: Self.utc)
        #expect(report.today?.claude.responses == 2)
        #expect(report.today?.codex.responses == 1)
    }

    // MARK: Formatting

    @Test func formatsTokensAndDollars() {
        #expect(Format.tokens(950) == "950")
        #expect(Format.tokens(12_400) == "12K")
        #expect(Format.tokens(9_960) == "10K")
        #expect(Format.tokens(9_940) == "9.9K")
        #expect(Format.tokens(1_240_000) == "1.2M")
        #expect(Format.tokens(999_999) == "1.0M")
        #expect(Format.tokens(3_400_000_000) == "3.4B")
        #expect(Format.usd(0) == "$0")
        #expect(Format.usd(0.004) == "<$0.01")
        #expect(Format.usd(4.2) == "$4.20")
        #expect(Format.usd(1234.4) == "$1,234")
    }
}
