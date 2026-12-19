import Foundation

// Conveniences for building and reading `JSONValue`s in protocol code (ACP, MCP, A2A and the
// daemon's own socket protocol). Messages are built from literals, read with typed accessors,
// and converted to and from `Codable` models, without `JSONSerialization` (which loses key
// order and bridges numbers differently on Linux).

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByFloatLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(String(value)) }
    public init(floatLiteral value: Double) { self = JSONValue(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(elements.map { (key: $0.0, value: $0.1) })
    }
}

extension JSONValue {
    public init(_ value: String) { self = .string(value) }
    public init(_ value: Bool) { self = .bool(value) }
    public init(_ value: Int) { self = .number(String(value)) }
    public init(_ value: Int64) { self = .number(String(value)) }

    /// Doubles that hold whole numbers are written without a fraction (`3`, not `3.0`), and
    /// values JSON can't represent (NaN, infinity) become `null`.
    public init(_ value: Double) {
        guard value.isFinite else { self = .null; return }
        if value == value.rounded(), abs(value) < 9_007_199_254_740_992 {
            self = .number(String(Int64(value)))
        } else {
            self = .number(String(value))
        }
    }

    /// An object from pairs, dropping `nil` values (optional fields are omitted, not `null`).
    public static func object(dropNils pairs: [(String, JSONValue?)]) -> JSONValue {
        .object(pairs.compactMap { pair in pair.1.map { (key: pair.0, value: $0) } })
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var intValue: Int? {
        guard case let .number(n) = self else { return nil }
        if let i = Int(n) { return i }
        if let d = Double(n), d == d.rounded(), abs(d) < 9_007_199_254_740_992 { return Int(d) }
        return nil
    }

    public var int64Value: Int64? {
        guard case let .number(n) = self else { return nil }
        if let i = Int64(n) { return i }
        if let d = Double(n), d == d.rounded(), abs(d) < 9_007_199_254_740_992 { return Int64(d) }
        return nil
    }

    /// Object keys and values as a dictionary (the last value wins for repeated keys).
    public var dictionaryValue: [String: JSONValue]? {
        guard case let .object(pairs) = self else { return nil }
        var result: [String: JSONValue] = [:]
        for pair in pairs { result[pair.key] = pair.value }
        return result
    }

    /// Strings of a string array, skipping anything that isn't a string.
    public var stringArrayValue: [String]? {
        arrayValue?.compactMap(\.stringValue)
    }

    /// Follows a path of object keys: `value[path: "toolCall", "_meta", "gemini-cli"]`.
    public subscript(path keys: String...) -> JSONValue? {
        var current: JSONValue? = self
        for key in keys { current = current?[key] }
        return current
    }

    /// Compact single-line text, safe to frame as one line (newlines inside strings are escaped).
    public var compactText: String { JSONFormatter.string(from: self, style: .compact) }

    /// Merges `other`'s keys into this object, replacing keys both have.
    public func merging(_ other: JSONValue) -> JSONValue {
        guard let pairs = other.objectValue else { return self }
        var result = self
        for pair in pairs { result = result.setting(pair.key, to: pair.value) }
        return result
    }
}

// MARK: - Codable

// A pure value: strings, numbers, arrays and objects of the same.
extension JSONValue: @unchecked Sendable {}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .number(String(i))
        } else if let d = try? container.decode(Double.self) {
            self = JSONValue(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            // Keyed containers don't keep order; sort so the result is at least stable.
            self = .object(o.keys.sorted().map { (key: $0, value: o[$0]!) })
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(b): try container.encode(b)
        case let .number(n):
            if let i = Int64(n) { try container.encode(i) } else { try container.encode(Double(n) ?? 0) }
        case let .string(s): try container.encode(s)
        case let .array(a): try container.encode(a)
        case let .object(pairs):
            var dict: [String: JSONValue] = [:]
            for pair in pairs { dict[pair.key] = pair.value }
            try container.encode(dict)
        }
    }
}

/// Shared coders for control-plane models: dates are seconds since 1970 everywhere, so the
/// app, the CLI, the daemon and the database agree without time-zone or format surprises.
public enum ControlPlaneCoding {
    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}

public struct JSONConversionError: Error, CustomStringConvertible {
    public let description: String
}

extension JSONValue {
    /// Converts any `Encodable` model into a `JSONValue`.
    public init<T: Encodable>(encoding value: T) throws {
        let data = try ControlPlaneCoding.encoder.encode(value)
        self = try JSONParser.parse(String(decoding: data, as: UTF8.self))
    }

    /// Decodes a `Decodable` model from this value.
    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let data = Data(compactText.utf8)
        do {
            return try ControlPlaneCoding.decoder.decode(type, from: data)
        } catch {
            throw JSONConversionError(description: "Couldn't read \(T.self): \(error)")
        }
    }
}
