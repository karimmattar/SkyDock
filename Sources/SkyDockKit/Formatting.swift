import Foundation

public enum Format {
    /// `s` quoted for a shell command line (left as is when it needs no quotes).
    public static func shellQuoted(_ s: String) -> String {
        if s.allSatisfy({ $0.isLetter || $0.isNumber || "/._-+:@".contains($0) }) && !s.isEmpty { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// One line from possibly long, multi-line text, cut to `limit` characters with an ellipsis.
    public static func summarize(_ text: String, limit: Int = 80) -> String {
        let oneLine = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard oneLine.count > limit else { return oneLine }
        return String(oneLine.prefix(limit - 1)) + "…"
    }

    /// `1.2 GB`, `512 KB` (decimal units, like Finder and Activity Monitor).
    public static func bytes(_ value: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var v = value.isFinite ? min(max(0, value), 1e18) : 0
        var i = 0
        while v >= 1000, i < units.count - 1 { v /= 1000; i += 1 }
        if i == 0 { return "\(Int(v)) B" }
        return (v >= 100 ? String(Int(v.rounded())) : oneDecimal(v)) + " " + units[i]
    }

    /// Network/disk throughput: `1.2 MB/s`.
    public static func rate(_ bytesPerSecond: Double) -> String {
        bytes(bytesPerSecond) + "/s"
    }

    /// Clock style: `4:05`, `1:02:03`.
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(bounded(seconds).rounded(.up))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return "\(h):\(pad(m)):\(pad(s))" }
        return "\(m):\(pad(s))"
    }

    /// Compact human duration: `45s`, `3m 05s`, `2h 10m`.
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(bounded(seconds).rounded())
        if total < 60 { return "\(total)s" }
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        return s > 0 ? "\(m)m \(pad(s))s" : "\(m)m"
    }

    /// Seconds safe to convert to `Int`: never negative, NaN or infinite, and at most ten years,
    /// so a stray value (a corrupt setting, a far-future date) can't trap.
    static func bounded(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite else { return 0 }
        return min(max(0, seconds), 10 * 365 * 86_400)
    }

    /// `in 5 min`, `in 1 h 20 min`, `now`, `5 min ago`.
    public static func relative(from now: Date, to date: Date) -> String {
        let delta = date.timeIntervalSince(now)
        let minutes = Int((bounded(abs(delta)) / 60).rounded())
        if minutes == 0 { return "now" }
        let text: String
        if minutes < 60 {
            text = "\(minutes) min"
        } else {
            let h = minutes / 60, m = minutes % 60
            text = m == 0 ? "\(h) h" : "\(h) h \(m) min"
        }
        return delta > 0 ? "in " + text : text + " ago"
    }

    public static func percent(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }

    /// Token counts: `950`, `12K`, `1.2M`, `3.4B`.
    public static func tokens(_ value: Int) -> String {
        let v = Double(max(0, value))
        if v < 1000 { return "\(Int(v))" }
        let units: [(Double, String)] = [(1e9, "B"), (1e6, "M"), (1e3, "K")]
        for (scale, unit) in units where v >= scale * 0.9995 {
            let scaled = v / scale
            // 9.96K rounds to 10.0 at one decimal: show it as 10K like every value from 10 up.
            let tenths = (scaled * 10).rounded() / 10
            return (tenths >= 10 ? String(Int(scaled.rounded())) : oneDecimal(scaled)) + unit
        }
        return "\(Int(v))"
    }

    /// US dollars: `$0`, `<$0.01`, `$4.20`, `$1,234`.
    public static func usd(_ value: Double) -> String {
        if value <= 0 { return "$0" }
        if value < 0.01 { return "<$0.01" }
        if value < 1000 {
            let cents = Int((value * 100).rounded())
            return "$\(cents / 100).\(pad(cents % 100))"
        }
        let whole = Int(value.rounded())
        var digits = String(whole)
        var grouped = ""
        while digits.count > 3 {
            grouped = "," + digits.suffix(3) + grouped
            digits.removeLast(3)
        }
        return "$" + digits + grouped
    }

    static func pad(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }

    static func oneDecimal(_ v: Double) -> String {
        let r = (v * 10).rounded() / 10
        let whole = Int(r)
        let frac = Int(((r - Double(whole)) * 10).rounded())
        return "\(whole).\(abs(frac))"
    }
}

/// Fuzzy subsequence matcher used for clipboard/quick-action search.
public enum FuzzyMatcher {
    /// Returns a score (higher is better) or nil if `query` is not a subsequence of `text`.
    public static func score(_ query: String, in text: String) -> Int? {
        let q = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !q.isEmpty else { return 0 }
        let t = Array(text.lowercased())
        var qi = 0
        var score = 0
        var lastMatch = -2
        for (ti, c) in t.enumerated() where qi < q.count && c == q[qi] {
            score += 1
            if ti == lastMatch + 1 { score += 3 }          // consecutive bonus
            if ti == 0 || !(t[ti - 1].isLetter || t[ti - 1].isNumber) { score += 2 } // word start
            lastMatch = ti
            qi += 1
        }
        guard qi == q.count else { return nil }
        if text.lowercased().contains(query.lowercased()) { score += 10 }
        return score
    }
}

/// Semantic version comparison for update checks (`v1.2.3`, `1.2`, `1.2.3-beta.1`).
public struct SemanticVersion: Comparable, CustomStringConvertible {
    public let major: Int, minor: Int, patch: Int
    public let prerelease: String?

    public init?(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("v") || t.hasPrefix("V") { t.removeFirst() }
        let mainAndPre = t.split(separator: "-", maxSplits: 1).map(String.init)
        // "", "v" and "-" split into nothing: a malformed tag from the network is not a version.
        guard let main = mainAndPre.first else { return nil }
        let nums = main.split(separator: ".").map { Int($0) }
        guard !nums.isEmpty, nums.count <= 3, nums.allSatisfy({ $0 != nil }) else { return nil }
        major = nums[0]!
        minor = nums.count > 1 ? nums[1]! : 0
        patch = nums.count > 2 ? nums[2]! : 0
        prerelease = mainAndPre.count > 1 ? mainAndPre[1] : nil
    }

    public var description: String {
        "\(major).\(minor).\(patch)" + (prerelease.map { "-" + $0 } ?? "")
    }

    public static func < (a: SemanticVersion, b: SemanticVersion) -> Bool {
        if a.major != b.major { return a.major < b.major }
        if a.minor != b.minor { return a.minor < b.minor }
        if a.patch != b.patch { return a.patch < b.patch }
        switch (a.prerelease, b.prerelease) {
        case (nil, nil): return false
        case (nil, _): return false
        case (_, nil): return true
        case let (x?, y?): return x.compare(y, options: .numeric) == .orderedAscending
        }
    }

    public static func == (a: SemanticVersion, b: SemanticVersion) -> Bool {
        a.major == b.major && a.minor == b.minor && a.patch == b.patch && a.prerelease == b.prerelease
    }
}
