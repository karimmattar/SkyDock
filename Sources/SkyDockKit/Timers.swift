import Foundation

/// Parses human durations: `25m`, `1h30m`, `90s`, `1:30` (m:s), `1:02:03`, `1.5h`, `10` (minutes).
///
/// Text can come from a web page (`skydock://timer?duration=…`), so the result is always finite
/// and at most `maximum`; anything larger is refused rather than clamped, and the arithmetic is
/// done in `Double` so no input can trap on integer overflow.
public enum DurationParser {
    /// The longest duration accepted anywhere: a week.
    public static let maximum: TimeInterval = 7 * 86_400

    public static func seconds(from text: String, bareNumberUnit: Double = 60) -> TimeInterval? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !t.isEmpty, t.count <= 64 else { return nil }
        return accepted(parse(t, bareNumberUnit: bareNumberUnit))
    }

    private static func accepted(_ seconds: TimeInterval?) -> TimeInterval? {
        guard let seconds, seconds.isFinite, seconds > 0, seconds <= maximum else { return nil }
        return seconds
    }

    private static func parse(_ t: String, bareNumberUnit: Double) -> TimeInterval? {
        if t.contains(":") {
            let parts = t.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
            guard parts.allSatisfy({ $0 != nil && $0! >= 0 }), (2...3).contains(parts.count) else { return nil }
            let values = parts.map { Double($0!) }
            return values.count == 2 ? values[0] * 60 + values[1] : values[0] * 3600 + values[1] * 60 + values[2]
        }

        if let bare = Double(t) {
            return bare * bareNumberUnit
        }

        var total: Double = 0
        var number = ""
        var matchedAny = false
        var i = t.startIndex
        while i < t.endIndex {
            let c = t[i]
            if c.isNumber || c == "." {
                number.append(c)
                i = t.index(after: i)
                continue
            }
            if c == " " { i = t.index(after: i); continue }
            // Read unit word
            var unit = ""
            while i < t.endIndex, t[i].isLetter { unit.append(t[i]); i = t.index(after: i) }
            guard let value = Double(number) else { return nil }
            let multiplier: Double
            switch unit {
            case "h", "hr", "hrs", "hour", "hours": multiplier = 3600
            case "m", "min", "mins", "minute", "minutes": multiplier = 60
            case "s", "sec", "secs", "second", "seconds": multiplier = 1
            default: return nil
            }
            total += value * multiplier
            number = ""
            matchedAny = true
        }
        guard number.isEmpty, matchedAny else { return nil }
        return total
    }
}

/// A pausable countdown that derives its state from timestamps (no ticking needed),
/// so it stays accurate across sleep and costs nothing while idle.
public struct Countdown: Equatable, Codable {
    public let id: UUID
    public var label: String
    public let duration: TimeInterval
    /// When running: the moment it will hit zero. Nil while paused.
    public private(set) var endDate: Date?
    /// While paused: the remaining time.
    public private(set) var pausedRemaining: TimeInterval?

    public init(id: UUID = UUID(), label: String, duration: TimeInterval, start: Date = Date()) {
        self.id = id
        self.label = label
        self.duration = max(1, duration)
        self.endDate = start.addingTimeInterval(self.duration)
        self.pausedRemaining = nil
    }

    public var isPaused: Bool { pausedRemaining != nil }

    public func remaining(at now: Date = Date()) -> TimeInterval {
        if let pausedRemaining { return pausedRemaining }
        guard let endDate else { return 0 }
        return max(0, endDate.timeIntervalSince(now))
    }

    public func isFinished(at now: Date = Date()) -> Bool { !isPaused && remaining(at: now) <= 0 }

    /// 0…1 completed fraction.
    public func progress(at now: Date = Date()) -> Double {
        guard duration > 0 else { return 1 }
        return min(1, max(0, 1 - remaining(at: now) / duration))
    }

    public mutating func pause(at now: Date = Date()) {
        guard !isPaused else { return }
        pausedRemaining = remaining(at: now)
        endDate = nil
    }

    public mutating func resume(at now: Date = Date()) {
        guard let pausedRemaining else { return }
        endDate = now.addingTimeInterval(pausedRemaining)
        self.pausedRemaining = nil
    }

    public func extended(by seconds: TimeInterval, at now: Date = Date()) -> Countdown {
        let remaining = self.remaining(at: now) + seconds
        var next = Countdown(id: id, label: label, duration: duration + seconds, start: now)
        next.endDate = isPaused ? nil : now.addingTimeInterval(remaining)
        next.pausedRemaining = isPaused ? remaining : nil
        return next
    }
}

/// Classic Pomodoro cycle: focus → short break, every Nth → long break.
public struct PomodoroConfig: Codable, Equatable {
    public var focusMinutes: Double = 25
    public var shortBreakMinutes: Double = 5
    public var longBreakMinutes: Double = 15
    public var sessionsBeforeLongBreak: Int = 4

    public init(focusMinutes: Double = 25, shortBreakMinutes: Double = 5, longBreakMinutes: Double = 15,
                sessionsBeforeLongBreak: Int = 4) {
        self.focusMinutes = focusMinutes
        self.shortBreakMinutes = shortBreakMinutes
        self.longBreakMinutes = longBreakMinutes
        self.sessionsBeforeLongBreak = max(1, sessionsBeforeLongBreak)
    }
}

public enum PomodoroPhase: String, Codable, Equatable {
    case focus, shortBreak, longBreak

    public var title: String {
        switch self {
        case .focus: return "Focus"
        case .shortBreak: return "Short Break"
        case .longBreak: return "Long Break"
        }
    }
}

public struct PomodoroState: Codable, Equatable {
    public private(set) var phase: PomodoroPhase = .focus
    /// Completed focus sessions in the current cycle.
    public private(set) var completedFocusSessions: Int = 0
    public var config: PomodoroConfig

    public init(config: PomodoroConfig = PomodoroConfig()) {
        self.config = config
    }

    public func duration(of phase: PomodoroPhase) -> TimeInterval {
        switch phase {
        case .focus: return config.focusMinutes * 60
        case .shortBreak: return config.shortBreakMinutes * 60
        case .longBreak: return config.longBreakMinutes * 60
        }
    }

    public var currentDuration: TimeInterval { duration(of: phase) }

    /// Advances to the next phase and returns it.
    @discardableResult
    public mutating func advance() -> PomodoroPhase {
        switch phase {
        case .focus:
            completedFocusSessions += 1
            if completedFocusSessions >= config.sessionsBeforeLongBreak {
                phase = .longBreak
            } else {
                phase = .shortBreak
            }
        case .shortBreak:
            phase = .focus
        case .longBreak:
            completedFocusSessions = 0
            phase = .focus
        }
        return phase
    }

    public mutating func reset() {
        phase = .focus
        completedFocusSessions = 0
    }
}
