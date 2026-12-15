import Foundation

/// One entry in a chat's transcript, built from its saved events and live output.
public struct TranscriptItem: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case user(text: String, attachments: [String])
        case assistant(String)
        case thought(String)
        case tool(ToolEntry)
        case plan([PlanLine])
        case permission(PermissionRequest, decision: String?, decidedBy: String?)
        case error(String)
        case info(String)
        /// A turn that ended some other way than finishing (stopped, hit a limit, refused).
        case turnEnd(String)
    }

    public var id: String
    public var content: Content

    public init(id: String, content: Content) {
        self.id = id
        self.content = content
    }
}

/// A tool call as the transcript shows it.
public struct ToolEntry: Equatable, Sendable {
    public var callID: String
    public var title: String
    public var kind: String?
    public var status: String?
    public var locations: [String]
    public var output: String?

    public init(json: JSONValue) {
        callID = json["toolCallId"]?.stringValue ?? UUID().uuidString
        title = json["title"]?.stringValue ?? "Tool"
        kind = json["kind"]?.stringValue
        status = json["status"]?.stringValue
        locations = json["locations"]?.stringArrayValue ?? []
        output = json["output"]?.stringValue
    }

    /// Takes the newer fields of a progress update.
    public mutating func merge(_ json: JSONValue) {
        if let title = json["title"]?.stringValue, !title.isEmpty { self.title = title }
        if let kind = json["kind"]?.stringValue { self.kind = kind }
        if let status = json["status"]?.stringValue { self.status = status }
        if let locations = json["locations"]?.stringArrayValue, !locations.isEmpty { self.locations = locations }
        if let output = json["output"]?.stringValue { self.output = output }
    }
}

public struct PlanLine: Equatable, Sendable {
    public var content: String
    public var status: String

    public init(content: String, status: String) {
        self.content = content
        self.status = status
    }
}

/// Folds a chat's events, in order, into transcript items, and keeps the text that is still
/// streaming (sent live before the service saves it as an event).
public struct TranscriptBuilder: Equatable, Sendable {
    public private(set) var items: [TranscriptItem] = []
    public private(set) var liveText = ""
    public private(set) var liveThought = ""
    /// The last event applied; older or repeated events are ignored.
    public private(set) var lastSeq = -1

    public init() {}

    /// Starts again from a snapshot: saved events plus the text not saved yet.
    public mutating func reset(events: [SessionEvent], liveText: String = "", liveThought: String = "") {
        self = TranscriptBuilder()
        events.forEach { apply($0) }
        self.liveText = liveText
        self.liveThought = liveThought
    }

    /// Streamed text ("text") or thinking ("thought").
    public mutating func appendLive(kind: String, text: String) {
        if kind == "thought" { liveThought += text } else { liveText += text }
    }

    /// A tool call's progress (title or status changed) before its result is saved.
    public mutating func updateTool(_ call: JSONValue) {
        guard let callID = call["toolCallId"]?.stringValue, let index = toolIndex(callID),
              case var .tool(entry) = items[index].content else { return }
        entry.merge(call)
        items[index].content = .tool(entry)
    }

    /// Applies a saved event. Returns false for one already applied.
    @discardableResult
    public mutating func apply(_ event: SessionEvent) -> Bool {
        guard event.seq > lastSeq else { return false }
        lastSeq = event.seq
        let id = "e\(event.seq)"
        let payload = event.payload
        switch event.kind {
        case .userPrompt:
            let names = (payload["attachments"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue ?? $0["path"]?.stringValue }
            items.append(TranscriptItem(id: id, content: .user(text: payload["text"]?.stringValue ?? "", attachments: names)))
            liveText = ""
            liveThought = ""
        case .textChunk:
            let text = payload["text"]?.stringValue ?? ""
            Self.consume(&liveText, text)
            if let last = items.last, case let .assistant(existing) = last.content {
                items[items.count - 1].content = .assistant(existing + text)
            } else {
                items.append(TranscriptItem(id: id, content: .assistant(text)))
            }
        case .thoughtChunk:
            let text = payload["text"]?.stringValue ?? ""
            Self.consume(&liveThought, text)
            if let last = items.last, case let .thought(existing) = last.content {
                items[items.count - 1].content = .thought(existing + text)
            } else {
                items.append(TranscriptItem(id: id, content: .thought(text)))
            }
        case .toolCall:
            items.append(TranscriptItem(id: id, content: .tool(ToolEntry(json: payload))))
        case .toolResult:
            if let callID = payload["toolCallId"]?.stringValue, let index = toolIndex(callID),
               case var .tool(entry) = items[index].content {
                entry.merge(payload)
                items[index].content = .tool(entry)
            } else {
                items.append(TranscriptItem(id: id, content: .tool(ToolEntry(json: payload))))
            }
        case .plan:
            let lines = (payload["entries"]?.arrayValue ?? []).map {
                PlanLine(content: $0["content"]?.stringValue ?? "", status: $0["status"]?.stringValue ?? "pending")
            }
            // A plan update replaces the plan shown earlier in the same turn.
            let lastPrompt = items.lastIndex { if case .user = $0.content { return true } else { return false } } ?? -1
            if let index = items.lastIndex(where: { if case .plan = $0.content { return true } else { return false } }), index > lastPrompt {
                items[index].content = .plan(lines)
            } else {
                items.append(TranscriptItem(id: id, content: .plan(lines)))
            }
        case .permissionRequest:
            if let request = try? payload.decode(PermissionRequest.self) {
                items.append(TranscriptItem(id: id, content: .permission(request, decision: nil, decidedBy: nil)))
            }
        case .permissionResponse:
            let requestID = payload["requestId"]?.stringValue
            if let index = items.lastIndex(where: {
                if case let .permission(request, _, _) = $0.content { return request.id == requestID } else { return false }
            }), case let .permission(request, _, _) = items[index].content {
                items[index].content = .permission(request, decision: payload["decision"]?.stringValue,
                                                   decidedBy: payload["decidedBy"]?.stringValue)
            }
        case .error:
            items.append(TranscriptItem(id: id, content: .error(event.text ?? "Something went wrong.")))
        case .info:
            items.append(TranscriptItem(id: id, content: .info(event.text ?? "")))
        case .turnEnd:
            liveText = ""
            liveThought = ""
            let reason = payload["stopReason"]?.stringValue ?? "end_turn"
            if reason != "end_turn" && reason != "error" {
                items.append(TranscriptItem(id: id, content: .turnEnd(reason)))
            }
        }
        return true
    }

    private func toolIndex(_ callID: String) -> Int? {
        items.lastIndex { if case let .tool(entry) = $0.content { return entry.callID == callID } else { return false } }
    }

    /// Removes text that was just saved from the live buffer.
    private static func consume(_ live: inout String, _ saved: String) {
        if live.hasPrefix(saved) { live.removeFirst(saved.count) } else { live = "" }
    }

    /// The transcript as Markdown, for copying.
    public var markdown: String {
        items.compactMap { item -> String? in
            switch item.content {
            case let .user(text, attachments):
                return "**You:** " + text + (attachments.isEmpty ? "" : "\n_Attached: \(attachments.joined(separator: ", "))_")
            case let .assistant(text): return text
            case let .tool(entry): return "> \(entry.title) — \(entry.status ?? "pending")"
            case let .error(message): return "> Error: \(message)"
            default: return nil
            }
        }.joined(separator: "\n\n")
    }
}

/// Grouping for chat lists.
public enum ChatGrouping {
    public struct Group: Equatable {
        public let title: String
        public let chats: [ChatSession]
    }

    /// Projects ordered by their latest chat; chats newest first inside each.
    public static func byProject(_ chats: [ChatSession]) -> [Group] {
        var order: [String] = []
        var groups: [String: [ChatSession]] = [:]
        for chat in chats.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let key = chat.projectName
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(chat)
        }
        return order.map { Group(title: $0, chats: groups[$0] ?? []) }
    }

    /// Today, Yesterday, Previous 7 Days, Earlier.
    public static func byRecency(_ chats: [ChatSession], now: Date = Date(), calendar: Calendar = .current) -> [Group] {
        var buckets: [(String, [ChatSession])] = [("Today", []), ("Yesterday", []), ("Previous 7 Days", []), ("Earlier", [])]
        for chat in chats.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let index: Int
            if calendar.isDate(chat.updatedAt, inSameDayAs: now) {
                index = 0
            } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                      calendar.isDate(chat.updatedAt, inSameDayAs: yesterday) {
                index = 1
            } else if now.timeIntervalSince(chat.updatedAt) < 7 * 86_400 {
                index = 2
            } else {
                index = 3
            }
            buckets[index].1.append(chat)
        }
        return buckets.filter { !$0.1.isEmpty }.map { Group(title: $0.0, chats: $0.1) }
    }

    /// Matches title, folder, last message or provider, ignoring case.
    public static func matches(_ chat: ChatSession, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return [chat.title, chat.projectName, chat.lastMessage ?? "", chat.provider.displayName]
            .contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// "2 running · 1 waiting", leaving out zeros.
    public static func countText(running: Int, waiting: Int) -> String {
        var parts: [String] = []
        if running > 0 { parts.append("\(running) running") }
        if waiting > 0 { parts.append("\(waiting) waiting") }
        return parts.joined(separator: " · ")
    }
}

/// Text helpers for the agent hub's editors.
public enum HubText {
    /// Splits arguments like a shell does in simple cases: spaces separate, quotes group.
    public static func splitArguments(_ text: String) -> [String] {
        var args: [String] = []
        var current = ""
        var quote: Character?
        var hasToken = false
        for character in text {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                hasToken = true
            } else if character == " " || character == "\t" || character == "\n" {
                if hasToken || !current.isEmpty { args.append(current); current = ""; hasToken = false }
            } else {
                current.append(character)
            }
        }
        if hasToken || !current.isEmpty { args.append(current) }
        return args
    }

    /// Quotes arguments that need it, so `splitArguments` reads them back the same.
    public static func joinArguments(_ args: [String]) -> String {
        args.map { arg in
            if arg.isEmpty { return "\"\"" }
            guard arg.contains(where: { $0 == " " || $0 == "\t" || $0 == "\"" || $0 == "'" }) else { return arg }
            return arg.contains("\"") ? "'\(arg)'" : "\"\(arg)\""
        }.joined(separator: " ")
    }

    /// `KEY=value` pairs separated by commas or new lines.
    public static func pairs(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for item in text.split(whereSeparator: { $0 == "," || $0 == "\n" }) {
            let parts = item.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty { result[parts[0]] = parts[1] }
        }
        return result
    }

    public static func pairsText(_ pairs: [String: String]) -> String {
        pairs.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
    }

    /// Splits a reply into prose and fenced code blocks.
    public enum Block: Equatable {
        case prose(String)
        case code(String, language: String)
    }

    public static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var prose: [Substring] = []
        var code: [Substring] = []
        var language = ""
        var inCode = false
        func flushProse() {
            let joined = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { blocks.append(.prose(joined)) }
            prose = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    blocks.append(.code(code.joined(separator: "\n"), language: language))
                    code = []
                } else {
                    flushProse()
                    language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                }
                inCode.toggle()
            } else if inCode {
                code.append(line)
            } else {
                prose.append(line)
            }
        }
        // An unclosed fence while streaming: show what's there as code.
        if inCode, !code.isEmpty { blocks.append(.code(code.joined(separator: "\n"), language: language)) }
        flushProse()
        return blocks
    }
}
