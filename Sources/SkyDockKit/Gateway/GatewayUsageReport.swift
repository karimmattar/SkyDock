import Foundation

/// How far back a usage report looks.
public enum GatewayUsageWindow: String, Codable, CaseIterable, Identifiable, Sendable {
    case day = "24h", week = "7d", month = "30d"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .day: return "24 Hours"
        case .week: return "7 Days"
        case .month: return "30 Days"
        }
    }

    /// Hours for a day, days for longer windows.
    public var bucketCount: Int {
        switch self {
        case .day: return 24
        case .week: return 7
        case .month: return 30
        }
    }

    public var bucketsAreHours: Bool { self == .day }

    public init?(loose text: String) {
        switch text.lowercased() {
        case "24h", "day", "1d", "today": self = .day
        case "7d", "week", "1w": self = .week
        case "30d", "month", "1m": self = .month
        default: return nil
        }
    }
}

/// Totals for a set of gateway requests.
public struct GatewayUsageStats: Codable, Equatable, Sendable {
    public var requests = 0
    /// Requests no provider answered, or answered with an error.
    public var failures = 0
    public var inputTokens = 0
    public var outputTokens = 0
    /// US dollars, for models with a price.
    public var cost: Double = 0
    /// Some counts are SkyDock's estimates (the provider didn't report them).
    public var estimated = false
    /// Median time to the whole answer, and to its first byte, of answered requests.
    public var medianDurationMs: Int?
    public var medianFirstByteMs: Int?
    /// Output tokens a second once the answer started, over answered requests.
    public var tokensPerSecond: Double?

    public init() {}

    public var tokens: Int { inputTokens + outputTokens }
    public var answered: Int { requests - failures }
}

/// What the gateway did over a window: totals, each provider and model, and a bar for each
/// hour (24 hours) or day (7 and 30 days). Built from the request log, which keeps metadata
/// only, so this never sees a message.
public struct GatewayUsageReport: Codable, Equatable, Sendable {
    public struct Model: Codable, Equatable, Sendable {
        public var model: String
        public var stats: GatewayUsageStats
    }

    public struct Provider: Codable, Equatable, Sendable, Identifiable {
        /// The provider's id; `""` for requests no provider answered.
        public var id: String
        public var stats: GatewayUsageStats
        public var models: [Model]
    }

    public struct Bucket: Codable, Equatable, Sendable {
        public var start: Date
        public var requests: Int
        public var failures: Int
        public var tokens: Int
        public var cost: Double
    }

    public var window: GatewayUsageWindow
    public var since: Date
    public var total: GatewayUsageStats
    /// Most requests first.
    public var providers: [Provider]
    /// Oldest first, `window.bucketCount` of them.
    public var buckets: [Bucket]
    /// The log ran out before the window did (records are kept 35 days, at most `limit`).
    public var truncated: Bool

    public init(window: GatewayUsageWindow, since: Date, total: GatewayUsageStats, providers: [Provider], buckets: [Bucket],
                truncated: Bool = false) {
        self.window = window
        self.since = since
        self.total = total
        self.providers = providers
        self.buckets = buckets
        self.truncated = truncated
    }

    /// Where the window's first bar starts: the hour 23 hours before this one, or the day
    /// 6 (or 29) days before today, in `calendar`'s time zone.
    public static func start(of window: GatewayUsageWindow, now: Date, calendar: Calendar = .current) -> Date {
        if window.bucketsAreHours {
            let hour = calendar.dateInterval(of: .hour, for: now)?.start ?? now
            return calendar.date(byAdding: .hour, value: -(window.bucketCount - 1), to: hour) ?? hour
        }
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -(window.bucketCount - 1), to: today) ?? today
    }

    public static func make(_ records: [GatewayRequestRecord], window: GatewayUsageWindow, now: Date = Date(),
                            calendar: Calendar = .current, truncated: Bool = false) -> GatewayUsageReport {
        let since = start(of: window, now: now, calendar: calendar)
        let inWindow = records.filter { $0.startedAt >= since && $0.startedAt <= now }

        var starts: [Date] = []
        for index in 0..<window.bucketCount {
            let component: Calendar.Component = window.bucketsAreHours ? .hour : .day
            starts.append(calendar.date(byAdding: component, value: index, to: since) ?? since)
        }
        var buckets = starts.map { Bucket(start: $0, requests: 0, failures: 0, tokens: 0, cost: 0) }
        for record in inWindow {
            // The last bucket whose start isn't after the record.
            guard let index = starts.lastIndex(where: { $0 <= record.startedAt }) else { continue }
            buckets[index].requests += 1
            if !Self.succeeded(record) { buckets[index].failures += 1 }
            buckets[index].tokens += record.inputTokens + record.outputTokens
            buckets[index].cost += record.cost ?? 0
        }

        var byProvider: [String: [GatewayRequestRecord]] = [:]
        for record in inWindow { byProvider[record.provider ?? "", default: []].append(record) }
        let providers = byProvider.map { id, records -> Provider in
            var byModel: [String: [GatewayRequestRecord]] = [:]
            for record in records where record.provider != nil { byModel[record.model ?? "", default: []].append(record) }
            let models = byModel.map { Model(model: $0.key, stats: stats($0.value)) }
                .sorted { ($0.stats.requests, $1.model) > ($1.stats.requests, $0.model) }
            return Provider(id: id, stats: stats(records), models: models)
        }
        // Most used first; requests nobody answered last.
        .sorted { a, b in
            if a.id.isEmpty != b.id.isEmpty { return b.id.isEmpty }
            return (a.stats.requests, b.id) > (b.stats.requests, a.id)
        }
        return GatewayUsageReport(window: window, since: since, total: stats(inWindow), providers: providers, buckets: buckets,
                                  truncated: truncated)
    }

    static func succeeded(_ record: GatewayRequestRecord) -> Bool {
        record.provider != nil && (200..<300).contains(record.status)
    }

    public static func stats(_ records: [GatewayRequestRecord]) -> GatewayUsageStats {
        var stats = GatewayUsageStats()
        var durations: [Int] = []
        var firstBytes: [Int] = []
        var streamedTokens = 0
        var streamingMs = 0
        for record in records {
            stats.requests += 1
            stats.inputTokens += record.inputTokens
            stats.outputTokens += record.outputTokens
            stats.cost += record.cost ?? 0
            if record.estimated { stats.estimated = true }
            guard succeeded(record) else {
                stats.failures += 1
                continue
            }
            durations.append(record.durationMs)
            if let first = record.firstByteMs { firstBytes.append(first) }
            let writing = record.durationMs - (record.firstByteMs ?? 0)
            if record.outputTokens > 0, writing > 0 {
                streamedTokens += record.outputTokens
                streamingMs += writing
            }
        }
        stats.medianDurationMs = median(durations)
        stats.medianFirstByteMs = median(firstBytes)
        stats.tokensPerSecond = streamingMs > 0 ? Double(streamedTokens) / (Double(streamingMs) / 1000) : nil
        return stats
    }

    static func median(_ values: [Int]) -> Int? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    // MARK: Words

    /// `1.2K`, `3.4M`: token counts in a few characters.
    public static func compact(_ count: Int) -> String {
        let value = Double(count)
        switch abs(value) {
        case 1_000_000...: return trimmed(value / 1_000_000) + "M"
        case 1_000...: return trimmed(value / 1_000) + "K"
        default: return "\(count)"
        }
    }

    private static func trimmed(_ value: Double) -> String {
        let text = value >= 100 ? String(format: "%.0f", value) : String(format: "%.1f", value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    /// `$0.42`, `$12`, `<$0.01`; nil when nothing had a price.
    public static func money(_ amount: Double) -> String? {
        guard amount > 0 else { return nil }
        if amount < 0.01 { return "<$0.01" }
        if amount >= 100 { return String(format: "$%.0f", amount) }
        return String(format: "$%.2f", amount)
    }

    /// The menu bar's few characters: the window's cost, else how many requests.
    public var menuBarText: String? {
        guard total.requests > 0 else { return nil }
        return Self.money(total.cost) ?? Self.compact(total.requests)
    }

    /// One line: "42 requests · 120K tokens · $1.24".
    public static func line(_ stats: GatewayUsageStats) -> String {
        var parts = ["\(stats.requests) request\(stats.requests == 1 ? "" : "s")"]
        if stats.failures > 0 { parts.append("\(stats.failures) failed") }
        if stats.tokens > 0 { parts.append("\(compact(stats.tokens))\(stats.estimated ? "~" : "") tokens") }
        if let cost = money(stats.cost) { parts.append(cost) }
        return parts.joined(separator: " · ")
    }

    /// "0.8 s to first token · 62 tokens/s".
    public static func speed(_ stats: GatewayUsageStats) -> String? {
        var parts: [String] = []
        if let first = stats.medianFirstByteMs {
            parts.append((first >= 1000 ? String(format: "%.1f s", Double(first) / 1000) : "\(first) ms") + " to first token")
        } else if let whole = stats.medianDurationMs {
            parts.append((whole >= 1000 ? String(format: "%.1f s", Double(whole) / 1000) : "\(whole) ms") + " an answer")
        }
        if let rate = stats.tokensPerSecond { parts.append(String(format: "%.0f tokens/s", rate)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
