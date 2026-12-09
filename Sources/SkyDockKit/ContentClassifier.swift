import Foundation

/// What a piece of clipboard text most likely is. Drives icons and suggested transforms.
public enum ContentKind: String, Codable, CaseIterable {
    case url, email, json, jwt, hexColor, uuid, timestamp, filePath, number, base64, code, multiline, text

    public var symbolName: String {
        switch self {
        case .url: return "link"
        case .email: return "envelope"
        case .json: return "curlybraces"
        case .jwt: return "key.horizontal"
        case .hexColor: return "paintpalette"
        case .uuid: return "number.square"
        case .timestamp: return "clock"
        case .filePath: return "folder"
        case .number: return "number"
        case .base64: return "lock.doc"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .multiline: return "text.alignleft"
        case .text: return "text.quote"
        }
    }

    public var label: String {
        switch self {
        case .url: return "Link"
        case .email: return "Email"
        case .json: return "JSON"
        case .jwt: return "JWT"
        case .hexColor: return "Color"
        case .uuid: return "UUID"
        case .timestamp: return "Timestamp"
        case .filePath: return "Path"
        case .number: return "Number"
        case .base64: return "Base64"
        case .code: return "Code"
        case .multiline: return "Text"
        case .text: return "Text"
        }
    }
}

public enum ContentClassifier {
    /// Single-line checks (colors, UUIDs, JWTs, emails, URLs, numbers, paths) only look at
    /// text up to this many bytes; nothing longer is one of those.
    public static let maxTokenBytes = 16 * 1024
    /// JSON is only parsed up to this size. Classification runs on every clipboard change, on
    /// the main thread, so a multi-megabyte paste must never trigger a full parse.
    public static let maxJSONBytes = 512 * 1024
    /// Base64 is only decoded, and code signals only searched, in this many leading bytes.
    public static let maxScanBytes = 64 * 1024

    public static func classify(_ raw: String) -> ContentKind {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .text }
        let bytes = text.utf8.count
        let isSingleLine = !text.contains("\n")

        if isSingleLine, bytes <= maxTokenBytes {
            if isHexColor(text) { return .hexColor }
            if isUUID(text) { return .uuid }
            if isJWT(text) { return .jwt }
            if isEmail(text) { return .email }
            if isURL(text) { return .url }
            if TimestampConverter.date(fromEpoch: text) != nil { return .timestamp }
            if Double(text) != nil { return .number }
            if isFilePath(text) { return .filePath }
        }
        if bytes <= maxJSONBytes, JSONParser.isStructuredJSON(text) { return .json }
        if isSingleLine, bytes <= maxScanBytes, isLikelyBase64(text) { return .base64 }
        if looksLikeCode(bytes <= maxScanBytes ? text : String(decoding: text.utf8.prefix(maxScanBytes), as: UTF8.self)) { return .code }
        return isSingleLine ? .text : .multiline
    }

    public static func isHexColor(_ s: String) -> Bool {
        var body = Substring(s)
        if body.hasPrefix("#") { body = body.dropFirst() } else { return false }
        guard [3, 4, 6, 8].contains(body.count) else { return false }
        return body.allSatisfy { $0.isHexDigit }
    }

    public static func isUUID(_ s: String) -> Bool {
        UUID(uuidString: s) != nil
    }

    public static func isJWT(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count > 4, parts[1].count > 4 else { return false }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard parts.allSatisfy({ $0.allSatisfy { allowed.contains($0) } }) else { return false }
        guard let header = Base64.decodeToString(String(parts[0]), urlSafe: true) else { return false }
        return header.contains("\"alg\"") || header.contains("\"typ\"")
    }

    public static func isEmail(_ s: String) -> Bool {
        guard !s.contains(" "), s.filter({ $0 == "@" }).count == 1 else { return false }
        let parts = s.split(separator: "@")
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let domain = parts[1]
        guard let dot = domain.lastIndex(of: "."), domain.distance(from: dot, to: domain.endIndex) >= 3 else { return false }
        return !domain.hasPrefix(".")
    }

    public static func isURL(_ s: String) -> Bool {
        guard !s.contains(" "), let url = URL(string: s), let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "http", "https": return url.host != nil && !(url.host ?? "").isEmpty
        case "ftp", "ssh", "git", "file", "mailto", "tel", "vscode", "slack", "zoommtg", "obsidian", "raycast", "skydock":
            return true
        default: return false
        }
    }

    public static func isFilePath(_ s: String) -> Bool {
        guard s.count > 1, !s.contains("\n") else { return false }
        if s.hasPrefix("~/") || s.hasPrefix("/") {
            // Exclude things like "/s" regex fragments: require a second component or extension.
            let components = s.split(separator: "/")
            return !components.isEmpty && !s.contains("  ")
        }
        return false
    }

    public static func isLikelyBase64(_ s: String) -> Bool {
        guard s.count >= 16, s.count % 4 == 0 else { return false }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        guard s.allSatisfy({ allowed.contains($0) }) else { return false }
        // Must decode to mostly printable text to be worth suggesting.
        guard let decoded = Base64.decodeToString(s, urlSafe: false) else { return false }
        let printable = decoded.unicodeScalars.filter { $0.value >= 0x20 || $0 == "\n" || $0 == "\t" }.count
        return Double(printable) / Double(max(decoded.unicodeScalars.count, 1)) > 0.9
    }

    public static func looksLikeCode(_ s: String) -> Bool {
        let signals = ["func ", "def ", "class ", "import ", "const ", "let ", "var ", "return ", "=> ", "};",
                       "#include", "public ", "private ", "fn ", "SELECT ", "#!/", "<div", "</"]
        let hits = signals.filter { s.contains($0) }.count
        let braces = s.filter { "{}();".contains($0) }.count
        return hits >= 2 || (hits >= 1 && braces >= 4)
    }
}

// MARK: - Helpers shared by classifier and transforms

public enum Base64 {
    public static func normalize(_ input: String, urlSafe: Bool) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        if urlSafe || s.contains("-") || s.contains("_") {
            s = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        }
        let remainder = s.count % 4
        if remainder > 0 { s += String(repeating: "=", count: 4 - remainder) }
        return s
    }

    public static func decode(_ input: String, urlSafe: Bool) -> Data? {
        Data(base64Encoded: normalize(input, urlSafe: urlSafe))
    }

    public static func decodeToString(_ input: String, urlSafe: Bool) -> String? {
        guard let data = decode(input, urlSafe: urlSafe) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

public enum TimestampConverter {
    /// Interprets seconds, milliseconds or microseconds since 1970 within a sane range (1990–2100).
    public static func date(fromEpoch text: String) -> Date? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t.count >= 9, t.count <= 16, t.allSatisfy({ $0.isNumber }), let value = Double(t) else { return nil }
        let candidates: [Double] = [value, value / 1_000, value / 1_000_000]
        let low = 631_152_000.0   // 1990-01-01
        let high = 4_102_444_800.0 // 2100-01-01
        for seconds in candidates where seconds >= low && seconds <= high {
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }

    public static func iso8601(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    public static func epoch(fromISO8601 text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: t) { return Int(d.timeIntervalSince1970) }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: t) { return Int(d.timeIntervalSince1970) }
        f.formatOptions = [.withFullDate]
        if let d = f.date(from: t) { return Int(d.timeIntervalSince1970) }
        return nil
    }
}

public struct RGBA: Equatable {
    public var r: Double, g: Double, b: Double, a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    /// Parses `#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`.
    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("#") else { return nil }
        s.removeFirst()
        if s.count == 3 || s.count == 4 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        if s.count == 6 {
            r = Double((v >> 16) & 0xFF) / 255; g = Double((v >> 8) & 0xFF) / 255; b = Double(v & 0xFF) / 255; a = 1
        } else {
            r = Double((v >> 24) & 0xFF) / 255; g = Double((v >> 16) & 0xFF) / 255
            b = Double((v >> 8) & 0xFF) / 255; a = Double(v & 0xFF) / 255
        }
    }

    public var rgbString: String {
        let R = Int((r * 255).rounded()), G = Int((g * 255).rounded()), B = Int((b * 255).rounded())
        if a < 1 {
            return "rgba(\(R), \(G), \(B), \(formatAlpha(a)))"
        }
        return "rgb(\(R), \(G), \(B))"
    }

    public var hslString: String {
        let maxV = max(r, g, b), minV = min(r, g, b)
        let l = (maxV + minV) / 2
        var h = 0.0, s = 0.0
        let d = maxV - minV
        if d > 0 {
            s = l > 0.5 ? d / (2 - maxV - minV) : d / (maxV + minV)
            if maxV == r { h = (g - b) / d + (g < b ? 6 : 0) }
            else if maxV == g { h = (b - r) / d + 2 }
            else { h = (r - g) / d + 4 }
            h /= 6
        }
        return "hsl(\(Int((h * 360).rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
    }

    public var hexString: String {
        func hx(_ v: Double) -> String {
            let n = Int((v * 255).rounded())
            let s = String(n, radix: 16, uppercase: true)
            return n < 16 ? "0" + s : s
        }
        return "#" + hx(r) + hx(g) + hx(b) + (a < 1 ? hx(a) : "")
    }

    private func formatAlpha(_ v: Double) -> String {
        let rounded = (v * 100).rounded() / 100
        var s = "\(rounded)"
        if s.hasSuffix(".0") { s.removeLast(2) }
        return s
    }
}
