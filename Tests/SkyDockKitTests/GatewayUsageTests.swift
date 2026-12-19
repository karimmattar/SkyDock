import Foundation
import Testing
@testable import SkyDockKit

struct GatewayUsageTests {
    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Thursday 18 December 2026, 14:30 UTC.
    static let now = Date(timeIntervalSince1970: 1_797_604_200)

    static func record(_ ago: TimeInterval, provider: String? = "groq", model: String? = "llama", status: Int = 200,
                       input: Int = 100, output: Int = 50, cost: Double? = nil, duration: Int = 1000, firstByte: Int? = 200,
                       estimated: Bool = false) -> GatewayRequestRecord {
        GatewayRequestRecord(id: UUID().uuidString, startedAt: now.addingTimeInterval(-ago), durationMs: duration, firstByteMs: firstByte,
                             requestedModel: "skydock/auto", provider: provider, model: model, status: status, stream: true,
                             inputTokens: input, outputTokens: output, estimated: estimated, cost: cost, attempts: [], error: nil)
    }

    @Test func addsUpEachProviderAndModel() {
        let records = [
            Self.record(60, cost: 0.002),
            Self.record(120, model: "llama-big", output: 150, cost: 0.01, duration: 2200, firstByte: 700),
            Self.record(1800, provider: "openai", model: "gpt-5-mini", input: 300, output: 100, cost: 0.004, estimated: true),
            Self.record(3600, provider: nil, model: nil, status: 429, input: 0, output: 0, duration: 40, firstByte: nil),
            Self.record(7200, provider: "groq", status: 500, input: 0, output: 0),
            Self.record(90_000),  // older than the day
        ]
        let report = GatewayUsageReport.make(records, window: .day, now: Self.now, calendar: Self.utc)
        #expect(report.total.requests == 5 && report.total.failures == 2)
        #expect(report.total.inputTokens == 500 && report.total.outputTokens == 300)
        #expect(abs(report.total.cost - 0.016) < 1e-9)
        #expect(report.total.estimated)
        #expect(report.providers.map(\.id) == ["groq", "openai", ""])
        let groq = report.providers[0]
        #expect(groq.stats.requests == 3 && groq.stats.failures == 1)
        #expect(groq.models.map(\.model) == ["llama", "llama-big"])
        // Medians and speed count only answered requests.
        #expect(groq.stats.medianDurationMs == 1600 && groq.stats.medianFirstByteMs == 450)
        // (50 + 150) tokens over (0.8 + 1.5) s of writing.
        #expect(abs((groq.stats.tokensPerSecond ?? 0) - 200 / 2.3) < 0.01)
        #expect(report.providers[2].stats.failures == 1 && report.providers[2].models.isEmpty)

        // 24 hourly bars ending with this hour; the newest requests fall in the last one.
        #expect(report.buckets.count == 24)
        #expect(report.since == Date(timeIntervalSince1970: 1_797_519_600))  // 15:00 the day before
        #expect(report.buckets.last?.start == Date(timeIntervalSince1970: 1_797_602_400))  // 14:00
        #expect(report.buckets.last?.requests == 3)
        #expect(report.buckets.map(\.requests).reduce(0, +) == 5)
        #expect(report.buckets[report.buckets.count - 2].failures == 1)
    }

    @Test func barsAreDaysForLongerWindows() {
        let records = [Self.record(60), Self.record(86_400 * 2), Self.record(86_400 * 6 + 3600), Self.record(86_400 * 9)]
        let week = GatewayUsageReport.make(records, window: .week, now: Self.now, calendar: Self.utc)
        #expect(week.buckets.count == 7)
        #expect(week.since == Self.utc.date(byAdding: .day, value: -6, to: Self.utc.startOfDay(for: Self.now)))
        #expect(week.buckets.map(\.requests) == [1, 0, 0, 0, 1, 0, 1])
        #expect(week.total.requests == 3)
        let month = GatewayUsageReport.make(records, window: .month, now: Self.now, calendar: Self.utc)
        #expect(month.buckets.count == 30 && month.total.requests == 4)

        let empty = GatewayUsageReport.make([], window: .month, now: Self.now, calendar: Self.utc)
        #expect(empty.total.requests == 0 && empty.providers.isEmpty && empty.buckets.count == 30)
        #expect(empty.menuBarText == nil && empty.total.tokensPerSecond == nil)
    }

    @Test func saysItInFewWords() {
        #expect(GatewayUsageReport.compact(999) == "999")
        #expect(GatewayUsageReport.compact(1_000) == "1K")
        #expect(GatewayUsageReport.compact(12_345) == "12.3K")
        #expect(GatewayUsageReport.compact(2_500_000) == "2.5M")
        #expect(GatewayUsageReport.compact(150_000) == "150K")
        #expect(GatewayUsageReport.money(0) == nil)
        #expect(GatewayUsageReport.money(0.004) == "<$0.01")
        #expect(GatewayUsageReport.money(1.239) == "$1.24")
        #expect(GatewayUsageReport.money(240.4) == "$240")

        var stats = GatewayUsageStats()
        stats.requests = 42
        stats.failures = 2
        stats.inputTokens = 100_000
        stats.outputTokens = 20_000
        stats.cost = 1.24
        stats.estimated = true
        #expect(GatewayUsageReport.line(stats) == "42 requests · 2 failed · 120K~ tokens · $1.24")
        stats.medianFirstByteMs = 820
        stats.tokensPerSecond = 61.6
        #expect(GatewayUsageReport.speed(stats) == "820 ms to first token · 62 tokens/s")

        let paid = GatewayUsageReport.make([Self.record(60, cost: 0.5)], window: .day, now: Self.now, calendar: Self.utc)
        #expect(paid.menuBarText == "$0.50")
        let free = GatewayUsageReport.make([Self.record(60), Self.record(70)], window: .day, now: Self.now, calendar: Self.utc)
        #expect(free.menuBarText == "2")
        #expect(GatewayUsageWindow(loose: "week") == .week && GatewayUsageWindow(loose: "30D") == .month)
        #expect(GatewayUsageWindow(loose: "year") == nil)
    }
}
