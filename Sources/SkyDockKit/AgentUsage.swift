import Foundation

// AI coding-agent usage, read from the logs the agents already keep on this Mac.
//
//   Claude Code  ~/.claude/projects/<project>/<session>.jsonl   (one JSON object per line)
//   Codex CLI    ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl
//
// Nothing is sent anywhere and nothing is written: SkyDock only reads these files to add up
// tokens, estimate what the same work would cost at API list prices, and show Codex's own
// plan-limit readings. Parsing is pure and lives here so it is unit-tested on macOS and Linux;
// `UsageScanner` adds incremental, append-only file reading on top.

// MARK: - Tokens and prices

/// Tokens of one model response, or a sum of many, split the way providers bill them.
public struct TokenCounts: Equatable, Codable, Sendable {
    /// Input tokens that were not served from a prompt cache.
    public var input: Int
    public var output: Int
    /// Input tokens written to a prompt cache, by cache lifetime (Anthropic only).
    public var cacheWrite5m: Int
    public var cacheWrite1h: Int
    /// Input tokens served from a prompt cache.
    public var cacheRead: Int

    public init(input: Int = 0, output: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }

    public static let zero = TokenCounts()

    public var total: Int { input + output + cacheWrite5m + cacheWrite1h + cacheRead }

    public static func + (a: TokenCounts, b: TokenCounts) -> TokenCounts {
        TokenCounts(input: a.input + b.input, output: a.output + b.output,
                    cacheWrite5m: a.cacheWrite5m + b.cacheWrite5m, cacheWrite1h: a.cacheWrite1h + b.cacheWrite1h,
                    cacheRead: a.cacheRead + b.cacheRead)
    }

    public static func += (a: inout TokenCounts, b: TokenCounts) { a = a + b }
}

/// List price of a model in US dollars per million tokens.
public struct ModelPrice: Equatable, Sendable {
    public let input: Double
    public let output: Double
    public let cacheWrite5m: Double
    public let cacheWrite1h: Double
    public let cacheRead: Double

    public init(input: Double, output: Double, cacheWrite5m: Double, cacheWrite1h: Double, cacheRead: Double) {
        self.input = input
        self.output = output
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }

    /// Anthropic's scheme: cache writes cost 1.25× (5 minutes) or 2× (1 hour) the input price;
    /// cache reads 0.1× unless the model has its own read price.
    static func anthropic(_ input: Double, _ output: Double, cacheRead: Double? = nil) -> ModelPrice {
        ModelPrice(input: input, output: output, cacheWrite5m: input * 1.25, cacheWrite1h: input * 2,
                   cacheRead: cacheRead ?? input * 0.1)
    }

    /// OpenAI's scheme: cached input has its own price and there is no cache-write charge.
    static func openAI(_ input: Double, _ output: Double, cachedInput: Double) -> ModelPrice {
        ModelPrice(input: input, output: output, cacheWrite5m: input, cacheWrite1h: input, cacheRead: cachedInput)
    }

    public func cost(of tokens: TokenCounts) -> Double {
        (Double(tokens.input) * input + Double(tokens.output) * output
            + Double(tokens.cacheWrite5m) * cacheWrite5m + Double(tokens.cacheWrite1h) * cacheWrite1h
            + Double(tokens.cacheRead) * cacheRead) / 1_000_000
    }
}

/// Public API list prices, used to say what local agent work would have cost on the API.
/// Subscriptions (Claude Pro/Max, ChatGPT plans) are billed differently, so the app calls
/// this "API value", never a bill. Unknown models get no price rather than a guess.
public enum ModelPricing {
    /// Prices checked December 2026. A prefix matches a model name when the name equals it or
    /// continues with "-" (a date or variant suffix), so `gpt-5` prices `gpt-5-codex` but not `gpt-5.2`.
    static let table: [(prefix: String, price: ModelPrice)] = [
        ("claude-fable-5-2", .anthropic(8, 40, cacheRead: 0.20)),
        ("claude-mythos-5-2", .anthropic(8, 40, cacheRead: 0.20)),
        ("claude-fable-5-1", .anthropic(10, 50, cacheRead: 0.25)),
        ("claude-mythos-5-1", .anthropic(10, 50, cacheRead: 0.25)),
        ("claude-fable-5", .anthropic(10, 50, cacheRead: 1)),
        ("claude-mythos-5", .anthropic(10, 50, cacheRead: 1)),
        ("claude-opus-5-5", .anthropic(4, 20, cacheRead: 0.20)),
        ("claude-opus-5", .anthropic(5, 25)),
        ("claude-opus-4-8", .anthropic(5, 25)),
        ("claude-opus-4-7", .anthropic(5, 25)),
        ("claude-opus-4-6", .anthropic(5, 25)),
        ("claude-opus-4-5", .anthropic(5, 25)),
        ("claude-opus-4-1", .anthropic(15, 75)),
        ("claude-opus-4", .anthropic(15, 75)),
        ("claude-sonnet-5-5", .anthropic(2, 10, cacheRead: 0.10)),
        ("claude-sonnet-5", .anthropic(2, 10)),
        ("claude-sonnet-4-6", .anthropic(3, 15)),
        ("claude-sonnet-4-5", .anthropic(3, 15)),
        ("claude-sonnet-4", .anthropic(3, 15)),
        ("claude-3-7-sonnet", .anthropic(3, 15)),
        ("claude-3-5-sonnet", .anthropic(3, 15)),
        ("claude-haiku-5-5", .anthropic(0.10, 0.50)),
        ("claude-haiku-4-5", .anthropic(1, 5)),
        ("claude-3-5-haiku", .anthropic(0.80, 4)),
        ("gpt-5.1-codex-mini", .openAI(0.25, 2, cachedInput: 0.025)),
        ("gpt-5.1", .openAI(1.25, 10, cachedInput: 0.125)),
        ("gpt-5-mini", .openAI(0.25, 2, cachedInput: 0.025)),
        ("gpt-5-nano", .openAI(0.05, 0.40, cachedInput: 0.005)),
        ("gpt-5", .openAI(1.25, 10, cachedInput: 0.125)),
    ].sorted { $0.prefix.count > $1.prefix.count }

    public static func price(for model: String) -> ModelPrice? {
        let name = normalized(model)
        for entry in table where name.hasPrefix(entry.prefix) {
            let rest = name.dropFirst(entry.prefix.count)
            if rest.isEmpty || rest.hasPrefix("-") || rest.hasPrefix("[") || rest.hasPrefix("@") { return entry.price }
        }
        return nil
    }

    /// Strips cloud-provider prefixes ("us.anthropic.claude-…", "anthropic/claude-…").
    static func normalized(_ model: String) -> String {
        var name = model.lowercased()
        if let range = name.range(of: "claude-") { name = String(name[range.lowerBound...]) }
        if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
        return name
    }
}

// MARK: - Records

/// Tokens used by one model response.
public struct UsageRecord: Equatable, Sendable {
    public var agent: AgentKind
    public var date: Date
    public var model: String
    /// The working directory of the session, if the log says.
    public var project: String?
    public var tokens: TokenCounts
    /// Claude Code can log one response several times (once per content block, and again in a
    /// resumed session's file); records with the same non-zero key are counted once.
    public var dedupeKey: UInt64

    public init(agent: AgentKind, date: Date, model: String, project: String?, tokens: TokenCounts, dedupeKey: UInt64 = 0) {
        self.agent = agent
        self.date = date
        self.model = model
        self.project = project
        self.tokens = tokens
        self.dedupeKey = dedupeKey
    }

    public var cost: Double? { ModelPricing.price(for: model)?.cost(of: tokens) }
}

/// One of Codex's plan-limit windows, as Codex itself last reported it.
public struct RateLimitWindow: Equatable, Codable, Sendable {
    /// 0–100.
    public var usedPercent: Double
    public var windowMinutes: Int?
    public var resetsAt: Date?

    public init(usedPercent: Double, windowMinutes: Int?, resetsAt: Date?) {
        self.usedPercent = usedPercent
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
    }

    /// "5-hour", "Weekly", or the window in hours or days.
    public var title: String {
        guard let minutes = windowMinutes, minutes > 0 else { return "Plan" }
        if minutes == 10_080 { return "Weekly" }
        if minutes % 1440 == 0 { return "\(minutes / 1440)-day" }
        if minutes % 60 == 0 { return "\(minutes / 60)-hour" }
        return "\(minutes)-minute"
    }
}

public struct CodexRateLimits: Equatable, Codable, Sendable {
    public var primary: RateLimitWindow?
    public var secondary: RateLimitWindow?
    public var plan: String?
    /// When Codex wrote this reading.
    public var observedAt: Date

    public init(primary: RateLimitWindow?, secondary: RateLimitWindow?, plan: String?, observedAt: Date) {
        self.primary = primary
        self.secondary = secondary
        self.plan = plan
        self.observedAt = observedAt
    }

    /// The windows that haven't reset since Codex reported them; a reading from before a reset
    /// would show a stale percentage.
    public func current(now: Date = Date()) -> [RateLimitWindow] {
        [primary, secondary].compactMap { $0 }.filter { ($0.resetsAt ?? .distantFuture) > now }
    }
}

// MARK: - Log parsers

/// Reads Claude Code transcript lines.
public enum ClaudeTranscript {
    private struct Line: Decodable {
        let type: String?
        let timestamp: String?
        let cwd: String?
        let requestId: String?
        let message: Message?
    }

    private struct Message: Decodable {
        let id: String?
        let model: String?
        let usage: Usage?
    }

    private struct Usage: Decodable {
        let input_tokens: Int?
        let output_tokens: Int?
        let cache_creation_input_tokens: Int?
        let cache_read_input_tokens: Int?
        let cache_creation: CacheCreation?
    }

    private struct CacheCreation: Decodable {
        let ephemeral_5m_input_tokens: Int?
        let ephemeral_1h_input_tokens: Int?
    }

    private static let markers = [Data("\"usage\"".utf8), Data("\"assistant\"".utf8)]

    /// A usage record for an assistant line that reports token usage, or nil for anything else
    /// (user turns, tool results, summaries, synthetic messages, unreadable lines).
    public static func record(fromLine line: Data) -> UsageRecord? {
        // Most lines are user turns and tool output; skip them without decoding.
        guard markers.allSatisfy({ line.range(of: $0) != nil }),
              let parsed = try? JSONDecoder().decode(Line.self, from: line),
              parsed.type == "assistant",
              let message = parsed.message, let usage = message.usage,
              let model = message.model, !model.isEmpty, !model.hasPrefix("<"),
              let stamp = parsed.timestamp, let date = UsageTimestamp.parse(stamp) else { return nil }
        let created = usage.cache_creation_input_tokens ?? 0
        let oneHour = usage.cache_creation?.ephemeral_1h_input_tokens ?? 0
        let fiveMinutes = usage.cache_creation?.ephemeral_5m_input_tokens ?? max(0, created - oneHour)
        let tokens = TokenCounts(input: usage.input_tokens ?? 0, output: usage.output_tokens ?? 0,
                                 cacheWrite5m: fiveMinutes, cacheWrite1h: oneHour,
                                 cacheRead: usage.cache_read_input_tokens ?? 0)
        guard tokens.total > 0 else { return nil }
        var key: UInt64 = 0
        if let id = message.id {
            key = UsageHash.fnv1a(id + ":" + (parsed.requestId ?? ""))
        }
        return UsageRecord(agent: .claude, date: date, model: model, project: parsed.cwd, tokens: tokens, dedupeKey: key)
    }
}

/// Reads one Codex rollout file, line by line. Codex logs running totals per session, so the
/// parser keeps the previous total and turns each new one into the tokens of that turn.
public struct CodexRolloutParser: Sendable {
    public private(set) var model: String?
    public private(set) var cwd: String?
    private var lastTotal: RawTotals?

    public init() {}

    public struct Output: Equatable {
        public var record: UsageRecord?
        public var limits: CodexRateLimits?
    }

    private struct RawTotals: Equatable, Sendable {
        var input = 0, cached = 0, output = 0
    }

    private struct Line: Decodable {
        let timestamp: String?
        let type: String?
        let payload: Payload?
    }

    private struct Payload: Decodable {
        let type: String?
        let cwd: String?
        let model: String?
        let info: Info?
        let rate_limits: Limits?
    }

    private struct Info: Decodable {
        let total_token_usage: Usage?
        let last_token_usage: Usage?
    }

    private struct Usage: Decodable {
        let input_tokens: Int?
        let cached_input_tokens: Int?
        let output_tokens: Int?
    }

    private struct Limits: Decodable {
        let primary: Window?
        let secondary: Window?
        let plan_type: String?
    }

    private struct Window: Decodable {
        let used_percent: Double?
        let window_minutes: Int?
        let resets_in_seconds: Double?
        let resets_at: Double?
    }

    private static let markers = ["\"token_count\"", "\"turn_context\"", "\"session_meta\""].map { Data($0.utf8) }

    public mutating func consume(line: Data) -> Output? {
        guard Self.markers.contains(where: { line.range(of: $0) != nil }),
              let parsed = try? JSONDecoder().decode(Line.self, from: line),
              let payload = parsed.payload else { return nil }
        switch parsed.type {
        case "session_meta", "turn_context":
            if let cwd = payload.cwd, !cwd.isEmpty { self.cwd = cwd }
            if let model = payload.model, !model.isEmpty { self.model = model }
            return nil
        case "event_msg" where payload.type == "token_count":
            guard let stamp = parsed.timestamp, let date = UsageTimestamp.parse(stamp) else { return nil }
            var output = Output()
            if let total = payload.info?.total_token_usage {
                let now = RawTotals(input: total.input_tokens ?? 0, cached: total.cached_input_tokens ?? 0,
                                    output: total.output_tokens ?? 0)
                var delta: RawTotals
                if let last = lastTotal, now.input >= last.input, now.output >= last.output, now.cached >= last.cached {
                    delta = RawTotals(input: now.input - last.input, cached: now.cached - last.cached, output: now.output - last.output)
                } else if lastTotal != nil, let turn = payload.info?.last_token_usage {
                    // The running total went down (a new conversation in the same file): count this turn only.
                    delta = RawTotals(input: turn.input_tokens ?? 0, cached: turn.cached_input_tokens ?? 0, output: turn.output_tokens ?? 0)
                } else {
                    delta = now
                }
                lastTotal = now
                delta.cached = min(delta.cached, delta.input)
                let tokens = TokenCounts(input: delta.input - delta.cached, output: delta.output, cacheRead: delta.cached)
                if tokens.total > 0 {
                    output.record = UsageRecord(agent: .codex, date: date, model: model ?? "codex", project: cwd, tokens: tokens)
                }
            }
            if let limits = payload.rate_limits {
                func window(_ w: Window?) -> RateLimitWindow? {
                    guard let w, let used = w.used_percent else { return nil }
                    let resets = w.resets_at.map { Date(timeIntervalSince1970: $0) }
                        ?? w.resets_in_seconds.map { date.addingTimeInterval($0) }
                    return RateLimitWindow(usedPercent: min(max(used, 0), 100), windowMinutes: w.window_minutes, resetsAt: resets)
                }
                let reading = CodexRateLimits(primary: window(limits.primary), secondary: window(limits.secondary),
                                              plan: limits.plan_type, observedAt: date)
                if reading.primary != nil || reading.secondary != nil { output.limits = reading }
            }
            return output.record == nil && output.limits == nil ? nil : output
        default:
            return nil
        }
    }
}

/// Fast parsing of the ISO 8601 timestamps both agents write ("2026-12-14T09:30:05.123Z").
public enum UsageTimestamp {
    public static func parse(_ text: String) -> Date? {
        let bytes = Array(text.utf8)
        guard bytes.count >= 20, bytes[4] == 45, bytes[7] == 45, bytes[10] == 84, bytes[13] == 58, bytes[16] == 58 else {
            return fallback(text)
        }
        func number(_ start: Int, _ length: Int) -> Int? {
            var value = 0
            for i in start..<(start + length) {
                let b = bytes[i]
                guard b >= 48, b <= 57 else { return nil }
                value = value * 10 + Int(b - 48)
            }
            return value
        }
        guard let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2),
              (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61 else { return nil }
        var index = 19
        var fraction = 0.0
        if index < bytes.count, bytes[index] == 46 {
            index += 1
            var scale = 0.1
            while index < bytes.count, bytes[index] >= 48, bytes[index] <= 57 {
                fraction += Double(bytes[index] - 48) * scale
                scale /= 10
                index += 1
            }
        }
        // Only UTC ("Z") is written by both agents; anything else goes through Foundation.
        guard index == bytes.count - 1, bytes[index] == 90 else { return fallback(text) }
        let days = daysFromCivil(year: year, month: month, day: day)
        let seconds = Double(days * 86_400 + hour * 3600 + minute * 60 + second) + fraction
        return Date(timeIntervalSince1970: seconds)
    }

    /// Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's algorithm).
    static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func fallback(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

enum UsageHash {
    static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash == 0 ? 1 : hash
    }
}

// MARK: - Report

public struct UsageTotals: Equatable, Codable, Sendable {
    public var tokens = TokenCounts.zero
    /// Estimated API value in US dollars of the priced part.
    public var cost: Double = 0
    /// Tokens from models without a known price (not included in `cost`).
    public var unpricedTokens = 0
    public var responses = 0

    public init() {}

    public mutating func add(_ record: UsageRecord) {
        tokens += record.tokens
        responses += 1
        if let cost = record.cost { self.cost += cost } else { unpricedTokens += record.tokens.total }
    }
}

public struct UsageReport: Equatable, Codable, Sendable {
    public struct Day: Equatable, Codable, Sendable {
        public var start: Date
        public var claude = UsageTotals()
        public var codex = UsageTotals()

        public init(start: Date) {
            self.start = start
        }
        public var total: UsageTotals {
            var t = UsageTotals()
            t.tokens = claude.tokens + codex.tokens
            t.cost = claude.cost + codex.cost
            t.unpricedTokens = claude.unpricedTokens + codex.unpricedTokens
            t.responses = claude.responses + codex.responses
            return t
        }
    }

    public struct Ranked: Equatable, Codable, Sendable {
        public var name: String
        public var agent: AgentKind
        public var totals: UsageTotals

        public init(name: String, agent: AgentKind, totals: UsageTotals) {
            self.name = name
            self.agent = agent
            self.totals = totals
        }
    }

    /// An estimated Claude usage-limit window: Claude's limits run in 5-hour windows that start
    /// with the first message, so the window and its reset time follow from the log.
    public struct Window: Equatable, Codable, Sendable {
        public var start: Date
        public var end: Date
        public var totals: UsageTotals

        public init(start: Date, end: Date, totals: UsageTotals) {
            self.start = start
            self.end = end
            self.totals = totals
        }
    }

    public var generated: Date
    /// Oldest first; the last entry is today.
    public var days: [Day]
    /// Over `days`, highest estimated value first.
    public var models: [Ranked]
    public var projects: [Ranked]
    public var claudeWindow: Window?
    public var codexLimits: CodexRateLimits?

    public init(generated: Date, days: [Day], models: [Ranked], projects: [Ranked], claudeWindow: Window?,
                codexLimits: CodexRateLimits?) {
        self.generated = generated
        self.days = days
        self.models = models
        self.projects = projects
        self.claudeWindow = claudeWindow
        self.codexLimits = codexLimits
    }

    public var today: Day? { days.last }
    public var period: UsageTotals {
        var t = UsageTotals()
        for day in days {
            let d = day.total
            t.tokens += d.tokens
            t.cost += d.cost
            t.unpricedTokens += d.unpricedTokens
            t.responses += d.responses
        }
        return t
    }

    public var isEmpty: Bool { period.responses == 0 && claudeWindow == nil && codexLimits == nil }

    public static let claudeWindowLength: TimeInterval = 5 * 3600

    /// Builds the report for the `dayCount` days ending today. Records with the same dedupe key
    /// count once.
    public static func build(records: [UsageRecord], limits: CodexRateLimits?, dayCount: Int = 7,
                             now: Date = Date(), calendar: Calendar = .current, rankLimit: Int = 5) -> UsageReport {
        let today = calendar.startOfDay(for: now)
        let starts: [Date] = (0..<max(1, dayCount)).reversed().compactMap {
            calendar.date(byAdding: .day, value: -$0, to: today)
        }
        var days = starts.map { Day(start: $0) }
        let first = starts.first ?? today

        var seen = Set<UInt64>()
        var unique: [UsageRecord] = []
        unique.reserveCapacity(records.count)
        for record in records where record.date <= now {
            if record.dedupeKey != 0 {
                guard seen.insert(record.dedupeKey).inserted else { continue }
            }
            unique.append(record)
        }

        var models: [String: Ranked] = [:]
        var projects: [String: Ranked] = [:]
        for record in unique where record.date >= first {
            let start = calendar.startOfDay(for: record.date)
            if let index = starts.firstIndex(of: start) {
                if record.agent == .codex { days[index].codex.add(record) } else { days[index].claude.add(record) }
            }
            models[record.model, default: Ranked(name: record.model, agent: record.agent, totals: UsageTotals())].totals.add(record)
            let project = record.project.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 } ?? "Other"
            projects[project, default: Ranked(name: project, agent: record.agent, totals: UsageTotals())].totals.add(record)
        }

        func ranked(_ items: [String: Ranked]) -> [Ranked] {
            Array(items.values.sorted {
                $0.totals.cost != $1.totals.cost ? $0.totals.cost > $1.totals.cost : $0.totals.tokens.total > $1.totals.tokens.total
            }.prefix(rankLimit))
        }

        return UsageReport(generated: now, days: days, models: ranked(models), projects: ranked(projects),
                           claudeWindow: currentClaudeWindow(unique.filter { $0.agent == .claude }, now: now, calendar: calendar),
                           codexLimits: limits)
    }

    /// The 5-hour window that contains `now`, if Claude was used in it. A window starts at the
    /// hour of the first message after the previous window ended.
    static func currentClaudeWindow(_ records: [UsageRecord], now: Date, calendar: Calendar) -> Window? {
        let sorted = records.sorted { $0.date < $1.date }
        var window: Window?
        for record in sorted {
            if let current = window, record.date < current.end {
                window?.totals.add(record)
            } else {
                let hour = calendar.dateInterval(of: .hour, for: record.date)?.start ?? record.date
                var totals = UsageTotals()
                totals.add(record)
                window = Window(start: hour, end: hour.addingTimeInterval(claudeWindowLength), totals: totals)
            }
        }
        guard let window, window.end > now else { return nil }
        return window
    }
}

// MARK: - Scanner

/// Finds the agents' log files and reads what was appended since the last scan. Not
/// thread-safe: use one instance from one queue.
public final class UsageScanner {
    public struct Source: Equatable {
        public var agent: AgentKind
        public var root: URL

        public init(agent: AgentKind, root: URL) {
            self.agent = agent
            self.root = root
        }
    }

    /// Claude Code's and Codex's log folders, honouring `CLAUDE_CONFIG_DIR` and `CODEX_HOME`.
    public static func defaultSources(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                      environment: [String: String] = ProcessInfo.processInfo.environment) -> [Source] {
        var sources: [Source] = []
        let claudeRoots: [URL]
        if let configured = environment["CLAUDE_CONFIG_DIR"], !configured.isEmpty {
            claudeRoots = configured.split(separator: ",").map { URL(fileURLWithPath: String($0).trimmingCharacters(in: .whitespaces)) }
        } else {
            claudeRoots = [home.appendingPathComponent(".claude"), home.appendingPathComponent(".config/claude")]
        }
        for root in claudeRoots {
            sources.append(Source(agent: .claude, root: root.appendingPathComponent("projects")))
        }
        let codexHome = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".codex")
        sources.append(Source(agent: .codex, root: codexHome.appendingPathComponent("sessions")))
        sources.append(Source(agent: .codex, root: codexHome.appendingPathComponent("archived_sessions")))
        return sources
    }

    private struct FileState {
        var agent: AgentKind
        var offset: UInt64 = 0
        var size: UInt64 = 0
        var modified = Date.distantPast
        var records: [UsageRecord] = []
        var codex = CodexRolloutParser()
        var limits: CodexRateLimits?
    }

    public let sources: [Source]
    /// Files untouched for longer than this are not read.
    public let lookback: TimeInterval
    private var files: [String: FileState] = [:]
    /// Lines longer than this are skipped (a real usage line is a few kilobytes).
    static let maxLineBytes = 16 << 20
    private static let chunkBytes = 1 << 20

    public init(sources: [Source] = UsageScanner.defaultSources(), lookback: TimeInterval = 32 * 86_400) {
        self.sources = sources
        self.lookback = lookback
    }

    /// Reads new log lines and returns every record from the lookback period, plus the most
    /// recent Codex limit reading.
    public func scan(now: Date = Date()) -> (records: [UsageRecord], limits: CodexRateLimits?) {
        let cutoff = now.addingTimeInterval(-lookback)
        var live = Set<String>()
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        for source in sources {
            guard let enumerator = FileManager.default.enumerator(at: source.root, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                      let modified = values.contentModificationDate, modified >= cutoff else { continue }
                let size = UInt64(values.fileSize ?? 0)
                let path = url.path
                live.insert(path)
                var state = files[path] ?? FileState(agent: source.agent)
                if state.size == size, state.modified == modified { continue }
                if size < state.offset { state = FileState(agent: source.agent) }   // rewritten or truncated
                read(url, into: &state)
                state.size = size
                state.modified = modified
                files[path] = state
            }
        }
        files = files.filter { live.contains($0.key) }

        var records: [UsageRecord] = []
        var limits: CodexRateLimits?
        for state in files.values {
            records.append(contentsOf: state.records.lazy.filter { $0.date >= cutoff })
            if let reading = state.limits, reading.observedAt > (limits?.observedAt ?? .distantPast) { limits = reading }
        }
        return (records, limits)
    }

    /// Reads complete lines from `state.offset` to the end of the file. A partial last line
    /// stays unread until the agent finishes writing it.
    private func read(_ url: URL, into state: inout FileState) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: state.offset) } catch { return }
        var pending = Data()        // the current line's bytes from earlier chunks
        var pendingLength = 0       // its length so far, including bytes dropped while skipping
        var skipping = false        // the current line is too long to be a usage line
        while let chunk = try? handle.read(upToCount: Self.chunkBytes), !chunk.isEmpty {
            var lineStart = chunk.startIndex
            while let newline = chunk[lineStart...].firstIndex(of: 10) {
                let piece = chunk[lineStart..<newline]
                if !skipping {
                    if pending.isEmpty {
                        consume(piece, into: &state)
                    } else {
                        pending.append(piece)
                        consume(pending, into: &state)
                    }
                }
                state.offset += UInt64(pendingLength + piece.count + 1)
                pending.removeAll(keepingCapacity: true)
                pendingLength = 0
                skipping = false
                lineStart = chunk.index(after: newline)
            }
            let tail = chunk[lineStart...]
            pendingLength += tail.count
            if !skipping {
                if pendingLength > Self.maxLineBytes {
                    pending = Data()
                    skipping = true
                } else {
                    pending.append(tail)
                }
            }
        }
    }

    private func consume(_ line: Data, into state: inout FileState) {
        guard !line.isEmpty else { return }
        switch state.agent {
        case .codex:
            if let output = state.codex.consume(line: line) {
                if let record = output.record { state.records.append(record) }
                if let limits = output.limits { state.limits = limits }
            }
        default:
            if let record = ClaudeTranscript.record(fromLine: line) { state.records.append(record) }
        }
    }
}
