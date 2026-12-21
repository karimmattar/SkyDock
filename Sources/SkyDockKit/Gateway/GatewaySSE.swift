import Foundation

/// One Server-Sent Event.
public struct SSEEvent: Equatable, Sendable {
    public var event: String?
    public var data: String

    public init(event: String? = nil, data: String) {
        self.event = event
        self.data = data
    }

    /// The event as it goes on the wire.
    public var encoded: Data {
        var text = ""
        if let event { text += "event: \(event)\n" }
        for line in data.split(separator: "\n", omittingEmptySubsequences: false) { text += "data: \(line)\n" }
        text += "\n"
        return Data(text.utf8)
    }

    public static func data(_ json: JSONValue) -> SSEEvent { SSEEvent(data: json.compactText) }

    public static let done = SSEEvent(data: "[DONE]")
}

/// Reads Server-Sent Events (with event names) from bytes that arrive in arbitrary pieces.
public struct SSEStreamParser {
    /// A single line longer than this is a broken stream, not an event.
    public static let maxLineBytes = 8 * 1_048_576

    private var buffer = Data()
    private var event: String?
    private var dataLines: [String] = []

    public init() {}

    public struct TooLong: Error {}

    /// Feeds bytes and returns the events they complete.
    public mutating func feed(_ bytes: Data) throws -> [SSEEvent] {
        buffer.append(bytes)
        var events: [SSEEvent] = []
        while let newline = buffer.firstIndex(of: 10) {
            var line = buffer[buffer.startIndex..<newline]
            if line.last == 13 { line = line.dropLast() }
            buffer = Data(buffer[buffer.index(after: newline)...])
            if let event = take(String(decoding: line, as: UTF8.self)) { events.append(event) }
        }
        if buffer.count > Self.maxLineBytes { throw TooLong() }
        return events
    }

    /// Ends the stream: a last event without its blank line still counts.
    public mutating func finish() -> [SSEEvent] {
        var events: [SSEEvent] = []
        if !buffer.isEmpty {
            var line = buffer
            if line.last == 13 { line = line.dropLast() }
            buffer = Data()
            if let event = take(String(decoding: line, as: UTF8.self)) { events.append(event) }
        }
        if let event = take("") { events.append(event) }
        return events
    }

    private mutating func take(_ line: String) -> SSEEvent? {
        if line.isEmpty {
            defer { event = nil; dataLines = [] }
            guard !dataLines.isEmpty else { return nil }
            return SSEEvent(event: event, data: dataLines.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "data": dataLines.append(String(value))
        case "event": event = String(value)
        default: break
        }
        return nil
    }
}
