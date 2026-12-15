import Foundation

/// A five-field cron schedule (`minute hour day-of-month month day-of-week`), as in crontab.
///
/// Supports `*`, lists (`1,15`), ranges (`1-5`), steps (`*/10`, `8-18/2`), month and weekday
/// names (`jan`, `mon-fri`), `7` for Sunday, and `@hourly`, `@daily`, `@midnight`, `@weekly`,
/// `@monthly`, `@yearly`/`@annually`. When both day fields are restricted, a day matches if
/// either matches, as in Vixie cron.
public struct CronSchedule: Equatable, CustomStringConvertible, Sendable {
    public struct ParseError: Error, CustomStringConvertible, Equatable {
        public let message: String
        public var description: String { message }
    }

    public let expression: String
    let minutes: Set<Int>
    let hours: Set<Int>
    let daysOfMonth: Set<Int>
    let months: Set<Int>
    let daysOfWeek: Set<Int>
    let dayOfMonthRestricted: Bool
    let dayOfWeekRestricted: Bool

    public var description: String { expression }

    static let macros: [String: String] = [
        "@yearly": "0 0 1 1 *", "@annually": "0 0 1 1 *", "@monthly": "0 0 1 * *",
        "@weekly": "0 0 * * 0", "@daily": "0 0 * * *", "@midnight": "0 0 * * *", "@hourly": "0 * * * *",
    ]
    static let monthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    static let dayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    public init(_ expression: String) throws {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        self.expression = trimmed
        let expanded = Self.macros[trimmed.lowercased()] ?? trimmed
        let fields = expanded.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard fields.count == 5 else {
            throw ParseError(message: "A schedule has five parts: minute, hour, day of month, month and day of week (for example \"0 9 * * 1-5\").")
        }
        minutes = try Self.field(fields[0], name: "minute", range: 0...59)
        hours = try Self.field(fields[1], name: "hour", range: 0...23)
        daysOfMonth = try Self.field(fields[2], name: "day of month", range: 1...31)
        months = try Self.field(fields[3], name: "month", range: 1...12, names: Self.monthNames, nameOffset: 1)
        var weekdays = try Self.field(fields[4], name: "day of week", range: 0...7, names: Self.dayNames, nameOffset: 0)
        if weekdays.contains(7) {
            weekdays.remove(7)
            weekdays.insert(0)
        }
        daysOfWeek = weekdays
        dayOfMonthRestricted = fields[2] != "*" && fields[2] != "?"
        dayOfWeekRestricted = fields[4] != "*" && fields[4] != "?"
    }

    static func field(_ text: String, name: String, range: ClosedRange<Int>, names: [String] = [],
                      nameOffset: Int = 0) throws -> Set<Int> {
        func value(_ token: String) throws -> Int {
            if let number = Int(token), range.contains(number) { return number }
            if let index = names.firstIndex(of: token.lowercased()) { return index + nameOffset }
            throw ParseError(message: "\"\(token)\" isn't a valid \(name).")
        }
        var result = Set<Int>()
        for part in text.split(separator: ",", omittingEmptySubsequences: false).map(String.init) {
            guard !part.isEmpty else { throw ParseError(message: "The \(name) has an empty item.") }
            let pieces = part.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard pieces.count <= 2 else { throw ParseError(message: "\"\(part)\" isn't a valid \(name).") }
            var step = 1
            if pieces.count == 2 {
                guard let s = Int(pieces[1]), s > 0 else { throw ParseError(message: "\"\(pieces[1])\" isn't a valid step.") }
                step = s
            }
            let base = pieces[0]
            var low = range.lowerBound, high = range.upperBound
            if base == "*" || base == "?" {
                if name == "day of week" { high = 6 }
            } else if let dash = base.firstIndex(of: "-") {
                low = try value(String(base[..<dash]))
                high = try value(String(base[base.index(after: dash)...]))
                guard low <= high else { throw ParseError(message: "\"\(base)\" runs backwards.") }
            } else {
                low = try value(base)
                high = pieces.count == 2 ? range.upperBound : low
                if pieces.count == 2, name == "day of week" { high = 6 }
            }
            result.formUnion(stride(from: low, through: high, by: step))
        }
        return result
    }

    func matchesDay(dayOfMonth: Int, weekday: Int) -> Bool {
        let dom = daysOfMonth.contains(dayOfMonth)
        let dow = daysOfWeek.contains(weekday)
        if dayOfMonthRestricted && dayOfWeekRestricted { return dom || dow }
        if dayOfMonthRestricted { return dom }
        if dayOfWeekRestricted { return dow }
        return true
    }

    /// A short description of a common schedule ("Weekdays at 9:00 AM", "Every 15 minutes"), or
    /// nil when the schedule is unusual enough that the expression says it better.
    public func summary(locale: Locale = .current) -> String? {
        guard months.count == 12 else { return nil }
        let everyDay = !dayOfMonthRestricted && !dayOfWeekRestricted
        if hours.count == 24 && everyDay {
            let sorted = minutes.sorted()
            if sorted.count == 60 { return "Every minute" }
            if sorted.count == 1 { return sorted[0] == 0 ? "Every hour" : String(format: "Every hour at :%02d", sorted[0]) }
            if sorted.count > 1, sorted[0] == 0, sorted == Array(stride(from: 0, to: 60, by: sorted[1])) {
                return "Every \(sorted[1]) minutes"
            }
            return nil
        }
        guard minutes.count == 1, hours.count == 1, let minute = minutes.first, let hour = hours.first else { return nil }
        let time = Self.timeText(hour: hour, minute: minute, locale: locale)
        if everyDay || daysOfWeek.count == 7 && !dayOfMonthRestricted { return "Every day at \(time)" }
        if dayOfMonthRestricted {
            guard !dayOfWeekRestricted, daysOfMonth.count == 1, let day = daysOfMonth.first else { return nil }
            return "Monthly on day \(day) at \(time)"
        }
        if daysOfWeek == [1, 2, 3, 4, 5] { return "Weekdays at \(time)" }
        if daysOfWeek == [0, 6] { return "Weekends at \(time)" }
        let names = ["Sundays", "Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays"]
        // Monday first, as people read a week.
        let days = daysOfWeek.sorted { ($0 + 6) % 7 < ($1 + 6) % 7 }.map { names[$0] }
        let list = days.count < 3 ? days.joined(separator: " and ")
            : days.dropLast().joined(separator: ", ") + " and " + days[days.count - 1]
        return "\(list) at \(time)"
    }

    static func timeText(hour: Int, minute: Int, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        guard let date = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute)) else {
            return String(format: "%02d:%02d", hour, minute)
        }
        return formatter.string(from: date)
    }

    /// The first time after `date` (not equal to it) that the schedule fires, or nil if it never
    /// does within eight years (`0 0 31 2 *`).
    public func nextFire(after date: Date, calendar inputCalendar: Calendar = .current) -> Date? {
        var calendar = inputCalendar
        calendar.locale = Locale(identifier: "en_US_POSIX")
        // The minute after `date`'s minute, with seconds at zero.
        let units: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute]
        guard let floored = calendar.date(from: calendar.dateComponents(units, from: date)),
              let first = calendar.date(byAdding: .minute, value: 1, to: floored) else { return nil }
        var parts = calendar.dateComponents(units, from: first)
        guard let limit = calendar.date(byAdding: .year, value: 8, to: date) else { return nil }
        while let current = calendar.date(from: parts), current <= limit {
            let month = parts.month!, day = parts.day!, hour = parts.hour!, minute = parts.minute!
            if !months.contains(month) {
                parts.month = month + 1
                parts.day = 1; parts.hour = 0; parts.minute = 0
                if parts.month! > 12 { parts.month = 1; parts.year! += 1 }
                continue
            }
            let weekday = calendar.component(.weekday, from: current) - 1
            if !matchesDay(dayOfMonth: day, weekday: weekday) {
                guard let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: current)) else { return nil }
                parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: next)
                continue
            }
            if !hours.contains(hour) {
                guard let next = calendar.date(byAdding: .hour, value: 1, to: current) else { return nil }
                parts = calendar.dateComponents([.year, .month, .day, .hour], from: next)
                parts.minute = 0
                continue
            }
            if !minutes.contains(minute) {
                guard let next = calendar.date(byAdding: .minute, value: 1, to: current) else { return nil }
                parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: next)
                continue
            }
            return current
        }
        return nil
    }
}
