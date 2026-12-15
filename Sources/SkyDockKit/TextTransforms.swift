import Foundation

public struct TransformError: Error, CustomStringConvertible, Equatable {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// Developer text transforms available on any clipboard item ("Dev Tools").
public enum TextTransform: String, CaseIterable, Identifiable, Codable {
    case formatJSON, minifyJSON, decodeJWT
    case base64Encode, base64Decode
    case urlEncode, urlDecode, cleanURL
    case epochToDate, dateToEpoch
    case colorConvert
    case sha256
    case uppercase, lowercase, titleCase, camelCase, snakeCase, kebabCase
    case trimWhitespace, sortLines, uniqueLines, joinLines
    case escapeJSONString, unescapeJSONString
    case countStats

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .formatJSON: return "Format JSON"
        case .minifyJSON: return "Minify JSON"
        case .decodeJWT: return "Decode JWT"
        case .base64Encode: return "Base64 Encode"
        case .base64Decode: return "Base64 Decode"
        case .urlEncode: return "URL Encode"
        case .urlDecode: return "URL Decode"
        case .cleanURL: return "Remove Tracking"
        case .epochToDate: return "Epoch → Date"
        case .dateToEpoch: return "Date → Epoch"
        case .colorConvert: return "Color → RGB/HSL"
        case .sha256: return "SHA-256"
        case .uppercase: return "UPPERCASE"
        case .lowercase: return "lowercase"
        case .titleCase: return "Title Case"
        case .camelCase: return "camelCase"
        case .snakeCase: return "snake_case"
        case .kebabCase: return "kebab-case"
        case .trimWhitespace: return "Trim"
        case .sortLines: return "Sort Lines"
        case .uniqueLines: return "Unique Lines"
        case .joinLines: return "Join Lines"
        case .escapeJSONString: return "Escape String"
        case .unescapeJSONString: return "Unescape String"
        case .countStats: return "Count"
        }
    }

    public var symbolName: String {
        switch self {
        case .formatJSON, .minifyJSON: return "curlybraces"
        case .decodeJWT: return "key.horizontal"
        case .base64Encode, .base64Decode: return "lock.doc"
        case .urlEncode, .urlDecode: return "link"
        case .cleanURL: return "eye.slash"
        case .epochToDate, .dateToEpoch: return "clock"
        case .colorConvert: return "paintpalette"
        case .sha256: return "number"
        case .uppercase, .lowercase, .titleCase, .camelCase, .snakeCase, .kebabCase: return "textformat"
        case .trimWhitespace, .joinLines: return "scissors"
        case .sortLines, .uniqueLines: return "arrow.up.arrow.down"
        case .escapeJSONString, .unescapeJSONString: return "quote.bubble"
        case .countStats: return "sum"
        }
    }

    /// Transforms worth showing first for the given kind of content.
    public static func suggestions(for kind: ContentKind) -> [TextTransform] {
        switch kind {
        case .json: return [.formatJSON, .minifyJSON, .escapeJSONString, .base64Encode]
        case .jwt: return [.decodeJWT, .base64Decode]
        case .base64: return [.base64Decode, .sha256]
        case .url: return [.cleanURL, .urlDecode, .urlEncode, .base64Encode]
        case .timestamp: return [.epochToDate]
        case .hexColor: return [.colorConvert]
        case .uuid: return [.uppercase, .lowercase]
        case .email, .filePath: return [.urlEncode, .lowercase]
        case .number: return [.epochToDate]
        case .code, .multiline: return [.trimWhitespace, .sortLines, .uniqueLines, .joinLines, .escapeJSONString, .countStats]
        case .text: return [.base64Encode, .urlEncode, .camelCase, .snakeCase, .sha256, .dateToEpoch]
        }
    }

    public func apply(_ input: String) throws -> String {
        switch self {
        case .formatJSON:
            do { return try JSONFormatter.prettyPrint(input) } catch { throw TransformError("Not valid JSON: \(error)") }
        case .minifyJSON:
            do { return try JSONFormatter.minify(input) } catch { throw TransformError("Not valid JSON: \(error)") }
        case .decodeJWT:
            return try Self.decodeJWT(input)
        case .base64Encode:
            return Data(input.utf8).base64EncodedString()
        case .base64Decode:
            let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = Base64.decode(trimmed, urlSafe: false) else { throw TransformError("Not valid Base64") }
            guard let s = String(data: data, encoding: .utf8) else { throw TransformError("Decoded data is not UTF-8 text") }
            return s
        case .urlEncode:
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            return input.addingPercentEncoding(withAllowedCharacters: allowed) ?? input
        case .cleanURL:
            let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ContentClassifier.isURL(trimmed) else { throw TransformError("Not a link") }
            return LinkCleaner.clean(trimmed) ?? trimmed
        case .urlDecode:
            guard let s = input.replacingOccurrences(of: "+", with: " ").removingPercentEncoding else {
                throw TransformError("Not valid percent-encoding")
            }
            return s
        case .epochToDate:
            guard let date = TimestampConverter.date(fromEpoch: input) else { throw TransformError("Not a Unix timestamp") }
            return TimestampConverter.iso8601(date) + "\n" + TimestampConverter.iso8601(date, timeZone: TimeZone(identifier: "UTC")!)
        case .dateToEpoch:
            guard let epoch = TimestampConverter.epoch(fromISO8601: input) else { throw TransformError("Not an ISO-8601 date") }
            return String(epoch)
        case .colorConvert:
            guard let c = RGBA(hex: input) else { throw TransformError("Not a hex color") }
            return [c.hexString, c.rgbString, c.hslString].joined(separator: "\n")
        case .sha256:
            return SHA256.hexDigest(Data(input.utf8))
        case .uppercase: return input.uppercased()
        case .lowercase: return input.lowercased()
        case .titleCase: return Self.words(input).map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined(separator: " ")
        case .camelCase:
            let w = Self.words(input).map { $0.lowercased() }
            guard let first = w.first else { return "" }
            return first + w.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        case .snakeCase: return Self.words(input).map { $0.lowercased() }.joined(separator: "_")
        case .kebabCase: return Self.words(input).map { $0.lowercased() }.joined(separator: "-")
        case .trimWhitespace:
            return input.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        case .sortLines:
            return input.components(separatedBy: "\n").sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: "\n")
        case .uniqueLines:
            var seen = Set<String>()
            return input.components(separatedBy: "\n").filter { seen.insert($0).inserted }.joined(separator: "\n")
        case .joinLines:
            return input.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        case .escapeJSONString:
            return JSONFormatter.escape(input)
        case .unescapeJSONString:
            var t = input.trimmingCharacters(in: .whitespacesAndNewlines)
            if !(t.hasPrefix("\"") && t.hasSuffix("\"") && t.count >= 2) { t = "\"" + t + "\"" }
            guard case let .string(s)? = try? JSONParser.parse(t) else { throw TransformError("Not a valid JSON string") }
            return s
        case .countStats:
            let lines = input.isEmpty ? 0 : input.components(separatedBy: "\n").count
            let words = input.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
            return "\(input.count) characters · \(words) words · \(lines) lines · \(input.utf8.count) bytes"
        }
    }

    static func decodeJWT(_ token: String) throws -> String {
        let parts = token.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { throw TransformError("Not a JWT") }
        guard let header = Base64.decodeToString(String(parts[0]), urlSafe: true),
              let payload = Base64.decodeToString(String(parts[1]), urlSafe: true) else {
            throw TransformError("JWT segments are not valid Base64URL")
        }
        let prettyHeader = (try? JSONFormatter.prettyPrint(header)) ?? header
        var prettyPayload = (try? JSONFormatter.prettyPrint(payload)) ?? payload
        if let json = try? JSONParser.parse(payload) {
            var notes: [String] = []
            for key in ["iat", "nbf", "exp"] {
                if let n = json[key]?.doubleValue {
                    let d = Date(timeIntervalSince1970: n)
                    notes.append("\(key): \(TimestampConverter.iso8601(d))")
                }
            }
            if let exp = json["exp"]?.doubleValue {
                notes.append(Date(timeIntervalSince1970: exp) < Date() ? "⚠︎ expired" : "✓ not expired")
            }
            if !notes.isEmpty { prettyPayload += "\n\n// " + notes.joined(separator: "\n// ") }
        }
        return "// header\n\(prettyHeader)\n\n// payload\n\(prettyPayload)"
    }

    /// Splits identifiers and phrases into words: "fooBar baz-qux_HTTPServer" → [foo, Bar, baz, qux, HTTP, Server].
    static func words(_ s: String) -> [String] {
        var result: [String] = []
        var current = ""
        let chars = Array(s)
        for (i, c) in chars.enumerated() {
            if !(c.isLetter || c.isNumber) {
                if !current.isEmpty { result.append(current); current = "" }
                continue
            }
            if c.isUppercase, !current.isEmpty {
                let prev = chars[i - 1]
                let nextIsLower = i + 1 < chars.count && chars[i + 1].isLowercase
                if prev.isLowercase || prev.isNumber || (prev.isUppercase && nextIsLower) {
                    result.append(current); current = ""
                }
            }
            current.append(c)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

/// Portable SHA-256 (FIPS 180-4) so hashing works identically on every platform.
public enum SHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    public static func digest(_ data: Data) -> [UInt8] {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var message = [UInt8](data)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for i in (0..<8).reversed() { message.append(UInt8((bitLength >> (UInt64(i) * 8)) & 0xFF)) }

        var w = [UInt32](repeating: 0, count: 64)
        for chunk in stride(from: 0, to: message.count, by: 64) {
            for i in 0..<16 {
                let j = chunk + i * 4
                w[i] = UInt32(message[j]) << 24 | UInt32(message[j + 1]) << 16 | UInt32(message[j + 2]) << 8 | UInt32(message[j + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ S1 &+ ch &+ k[i] &+ w[i]
                let S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = S0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }
        var out: [UInt8] = []
        out.reserveCapacity(32)
        for v in h { for s in stride(from: 24, through: 0, by: -8) { out.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
        return out
    }

    public static func hexDigest(_ data: Data) -> String {
        digest(data).map { b in
            let s = String(b, radix: 16)
            return b < 16 ? "0" + s : s
        }.joined()
    }

    @inline(__always) private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
}

/// Removes tracking parameters from web links ("utm_source", "fbclid", "gclid"…), keeping
/// everything else, including the order of the remaining parameters and the fragment.
public enum LinkCleaner {
    /// Exact parameter names used only for tracking.
    static let trackers: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid", "li_fat_id",
        "mc_cid", "mc_eid", "_hsenc", "_hsmi", "hsctatracking", "mkt_tok", "igshid", "igsh", "si", "ref_src", "ref_url",
        "s_cid", "vero_id", "vero_conv", "oly_anon_id", "oly_enc_id", "rb_clickid", "_openstat", "wickedid", "srsltid",
        "spm", "scm", "trk", "trkcampaign", "ga_source", "ga_medium", "ga_campaign", "ga_content", "ga_term", "ncid",
        "cmpid", "sr_share", "__twitter_impression",
    ]
    /// Parameter-name prefixes used only for tracking.
    static let trackerPrefixes = ["utm_", "pk_", "mtm_", "hmb_", "_ga", "_gl", "ga_", "itm_", "stm_"]

    /// The link without tracking parameters, or nil when there is nothing to remove (or it isn't
    /// an http(s) link).
    public static func clean(_ link: String) -> String? {
        guard var components = URLComponents(string: link),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let items = components.queryItems, !items.isEmpty else { return nil }
        let kept = items.filter { !isTracker($0.name) }
        guard kept.count != items.count else { return nil }
        components.queryItems = kept.isEmpty ? nil : kept
        return components.string
    }

    static func isTracker(_ name: String) -> Bool {
        let lower = name.lowercased()
        return trackers.contains(lower) || trackerPrefixes.contains { lower.hasPrefix($0) }
    }
}
