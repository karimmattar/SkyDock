import Foundation

/// Why a provider is skipped for now.
public enum GatewayBlock: Equatable, Sendable, CustomStringConvertible {
    /// The provider said to wait (429 with `Retry-After` or a reset time).
    case coolingDown(until: Date)
    case requestsPerMinute
    case requestsPerDay
    case tokensPerMinute
    case tokensPerDay
    case dailyBudget
    case monthlyBudget

    public var description: String {
        switch self {
        case .coolingDown: return "rate limited by the provider"
        case .requestsPerMinute: return "requests-per-minute limit"
        case .requestsPerDay: return "requests-per-day limit"
        case .tokensPerMinute: return "tokens-per-minute limit"
        case .tokensPerDay: return "tokens-per-day limit"
        case .dailyBudget: return "daily budget"
        case .monthlyBudget: return "monthly budget"
        }
    }

    /// Short machine name, for logs and the app.
    public var code: String {
        switch self {
        case .coolingDown: return "cooldown"
        case .requestsPerMinute: return "rpm"
        case .requestsPerDay: return "rpd"
        case .tokensPerMinute: return "tpm"
        case .tokensPerDay: return "tpd"
        case .dailyBudget: return "daily_budget"
        case .monthlyBudget: return "monthly_budget"
        }
    }
}

/// What a provider has used, for the app's meters.
public struct GatewayProviderUsage: Codable, Equatable, Sendable {
    public var requestsLastMinute: Int
    public var requestsLastDay: Int
    public var tokensLastMinute: Int
    public var tokensLastDay: Int
    public var costToday: Double
    public var costThisMonth: Double
    public var coolingDownUntil: Date?

    public init(requestsLastMinute: Int, requestsLastDay: Int, tokensLastMinute: Int, tokensLastDay: Int, costToday: Double,
                costThisMonth: Double, coolingDownUntil: Date?) {
        self.requestsLastMinute = requestsLastMinute
        self.requestsLastDay = requestsLastDay
        self.tokensLastMinute = tokensLastMinute
        self.tokensLastDay = tokensLastDay
        self.costToday = costToday
        self.costThisMonth = costThisMonth
        self.coolingDownUntil = coolingDownUntil
    }
}

/// Counts each provider's requests, tokens and spending against the person's limits, and
/// remembers when a provider asked SkyDock to wait. Request and token limits are rolling (the
/// last minute, the last 24 hours); budgets follow the calendar day and month.
public final class GatewayLimiter: @unchecked Sendable {
    private struct Event {
        let id: UInt64
        let at: Date
        var tokens: Int
    }

    private struct State {
        var events: [Event] = []
        var dayCost: [String: Double] = [:]
        var monthCost: [String: Double] = [:]
        var coolUntil: Date?
    }

    /// A request that was let through; finish it with `complete`.
    public struct Ticket: Equatable, Sendable {
        public let provider: String
        fileprivate let id: UInt64
    }

    private let lock = NSLock()
    private var states: [String: State] = [:]
    /// Pauses for one model of a provider, by "provider\0model" (see `coolDown(provider:model:until:)`).
    private var modelCoolUntil: [String: Date] = [:]
    private var nextID: UInt64 = 0
    private let clock: @Sendable () -> Date
    private let calendar: Calendar

    public init(calendar: Calendar = .current, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.calendar = calendar
        self.clock = clock
    }

    private func dayKey(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func monthKey(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    private func prune(_ state: inout State, now: Date) {
        let cutoff = now.addingTimeInterval(-86_400)
        if let first = state.events.firstIndex(where: { $0.at >= cutoff }) {
            if first > 0 { state.events.removeFirst(first) }
        } else {
            state.events.removeAll()
        }
        if let until = state.coolUntil, until <= now { state.coolUntil = nil }
        let today = dayKey(now), month = monthKey(now)
        state.dayCost = state.dayCost.filter { $0.key == today }
        state.monthCost = state.monthCost.filter { $0.key == month }
    }

    private func block(_ state: State, limits: GatewayLimits, tokens: Int, now: Date) -> GatewayBlock? {
        if let until = state.coolUntil, until > now { return .coolingDown(until: until) }
        let minuteAgo = now.addingTimeInterval(-60)
        let lastMinute = state.events.filter { $0.at >= minuteAgo }
        if let limit = limits.requestsPerMinute, lastMinute.count >= limit { return .requestsPerMinute }
        if let limit = limits.requestsPerDay, state.events.count >= limit { return .requestsPerDay }
        if let limit = limits.tokensPerMinute {
            let used = lastMinute.reduce(0) { $0 + $1.tokens }
            // A request bigger than the whole limit still goes when nothing else is in the window.
            if used > 0, used + tokens > limit { return .tokensPerMinute }
        }
        if let limit = limits.tokensPerDay {
            let used = state.events.reduce(0) { $0 + $1.tokens }
            if used > 0, used + tokens > limit { return .tokensPerDay }
        }
        if let budget = limits.dailyBudget, (state.dayCost[dayKey(now)] ?? 0) >= budget { return .dailyBudget }
        if let budget = limits.monthlyBudget, (state.monthCost[monthKey(now)] ?? 0) >= budget { return .monthlyBudget }
        return nil
    }

    /// Lets a request through, counting it at once (so requests running side by side can't all
    /// slip under a limit), or says why not.
    public func admit(provider: String, limits: GatewayLimits, estimatedTokens: Int) -> Result<Ticket, GatewayBlockError> {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        var state = states[provider] ?? State()
        prune(&state, now: now)
        if let reason = block(state, limits: limits, tokens: estimatedTokens, now: now) {
            states[provider] = state
            return .failure(GatewayBlockError(block: reason))
        }
        nextID += 1
        state.events.append(Event(id: nextID, at: now, tokens: max(0, estimatedTokens)))
        states[provider] = state
        return .success(Ticket(provider: provider, id: nextID))
    }

    /// Why a provider would be skipped right now, without counting anything.
    public func check(provider: String, limits: GatewayLimits) -> GatewayBlock? {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        var state = states[provider] ?? State()
        prune(&state, now: now)
        states[provider] = state
        return block(state, limits: limits, tokens: 0, now: now)
    }

    /// Replaces the estimate with what the request really used, and adds its cost.
    public func complete(_ ticket: Ticket, tokens: Int, cost: Double?) {
        lock.lock()
        defer { lock.unlock() }
        guard var state = states[ticket.provider] else { return }
        if let index = state.events.lastIndex(where: { $0.id == ticket.id }) { state.events[index].tokens = max(0, tokens) }
        if let cost, cost > 0 {
            let now = clock()
            state.dayCost[dayKey(now), default: 0] += cost
            state.monthCost[monthKey(now), default: 0] += cost
        }
        states[ticket.provider] = state
    }

    /// The provider asked to wait until `until`.
    public func coolDown(provider: String, until: Date) {
        lock.lock()
        defer { lock.unlock() }
        var state = states[provider] ?? State()
        if let current = state.coolUntil, current >= until { return }
        state.coolUntil = until
        states[provider] = state
    }

    /// One model of the provider asked to wait until `until`; its other models carry on. For
    /// providers in front of many others (OpenRouter), where a 429 is about one model: a free
    /// model's daily limit, or the one company behind a model being busy.
    public func coolDown(provider: String, model: String, until: Date) {
        lock.lock()
        defer { lock.unlock() }
        let key = provider + "\u{0}" + model
        if let current = modelCoolUntil[key], current >= until { return }
        modelCoolUntil[key] = until
    }

    /// Until when one of the provider's models is paused, if it is.
    public func coolingDown(provider: String, model: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        modelCoolUntil = modelCoolUntil.filter { $0.value > now }
        return modelCoolUntil[provider + "\u{0}" + model]
    }

    /// Restores counts kept by the daemon after a restart: recent requests (time and tokens) and
    /// this day's and month's spending.
    public func seed(provider: String, requests: [(at: Date, tokens: Int)], costToday: Double, costThisMonth: Double) {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        var state = State()
        for request in requests.sorted(by: { $0.at < $1.at }) {
            nextID += 1
            state.events.append(Event(id: nextID, at: request.at, tokens: max(0, request.tokens)))
        }
        if costToday > 0 { state.dayCost[dayKey(now)] = costToday }
        if costThisMonth > 0 { state.monthCost[monthKey(now)] = costThisMonth }
        prune(&state, now: now)
        states[provider] = state
    }

    public func usage(provider: String) -> GatewayProviderUsage {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        var state = states[provider] ?? State()
        prune(&state, now: now)
        states[provider] = state
        let minuteAgo = now.addingTimeInterval(-60)
        let lastMinute = state.events.filter { $0.at >= minuteAgo }
        return GatewayProviderUsage(
            requestsLastMinute: lastMinute.count, requestsLastDay: state.events.count,
            tokensLastMinute: lastMinute.reduce(0) { $0 + $1.tokens }, tokensLastDay: state.events.reduce(0) { $0 + $1.tokens },
            costToday: state.dayCost[dayKey(now)] ?? 0, costThisMonth: state.monthCost[monthKey(now)] ?? 0,
            coolingDownUntil: state.coolUntil)
    }
}

public struct GatewayBlockError: Error, Equatable, Sendable {
    public let block: GatewayBlock
}

/// Reads how long a provider wants SkyDock to wait after a 429.
public enum GatewayRetryAfter {
    /// Used when a 429 says nothing about when to come back.
    public static let defaultWait: TimeInterval = 20
    /// Never wait longer than this on a provider's word; the next request checks again.
    public static let maxWait: TimeInterval = 3600

    /// `headers` has lower-case names.
    public static func wait(headers: [String: String], now: Date = Date()) -> TimeInterval {
        var waits: [TimeInterval] = []
        if let value = headers["retry-after"] {
            if let seconds = Double(value.trimmingCharacters(in: .whitespaces)) {
                waits.append(seconds)
            } else if let date = httpDate(value) {
                waits.append(date.timeIntervalSince(now))
            }
        }
        if let value = headers["retry-after-ms"], let ms = Double(value) { waits.append(ms / 1000) }
        // OpenAI and Groq: x-ratelimit-reset-requests / -tokens = "1m3.5s", "20ms".
        for name in ["x-ratelimit-reset-requests", "x-ratelimit-reset-tokens"] {
            if let value = headers[name], let seconds = duration(value) { waits.append(seconds) }
        }
        // Anthropic: anthropic-ratelimit-*-reset = RFC 3339 time.
        for (name, value) in headers where name.hasPrefix("anthropic-ratelimit-") && name.hasSuffix("-reset") {
            if let date = rfc3339(value) { waits.append(date.timeIntervalSince(now)) }
        }
        let positive = waits.filter { $0 > 0 }
        guard let longest = positive.max() else { return waits.isEmpty ? defaultWait : 1 }
        return min(maxWait, longest)
    }

    /// "1h2m3.5s", "45s", "250ms", "2m".
    public static func duration(_ text: String) -> TimeInterval? {
        var total: TimeInterval = 0
        var number = ""
        var unit = ""
        var matched = false
        func flush() -> Bool {
            guard let value = Double(number) else { return false }
            switch unit {
            case "h": total += value * 3600
            case "m": total += value * 60
            case "s", "": total += value
            case "ms": total += value / 1000
            default: return false
            }
            matched = true
            number = ""
            unit = ""
            return true
        }
        for ch in text.trimmingCharacters(in: .whitespaces) {
            if ch.isNumber || ch == "." {
                if !unit.isEmpty { guard flush() else { return nil } }
                number.append(ch)
            } else if ch.isLetter {
                unit.append(ch)
            } else {
                return nil
            }
        }
        if !number.isEmpty { guard flush() else { return nil } }
        return matched ? total : nil
    }

    static func rfc3339(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    static func httpDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text.trimmingCharacters(in: .whitespaces))
    }
}
