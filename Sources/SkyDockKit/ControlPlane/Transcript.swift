import Foundation

/// One entry in a chat's transcript, built from its saved events and live output.
public struct TranscriptItem: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case user(text: String, attachments: [String])
        /// The opening message of a chat another agent handed over: SkyDock's capsule.
        case handoff(HandoffNote, text: String)
        case assistant(String)
        case thought(String)
        case tool(ToolEntry)
        case plan([PlanLine])
        case permission(PermissionRequest, decision: String?, decidedBy: String?)
        case error(String)
        case info(String)
        /// This chat's work moved to another chat (`chatID`).
        case handoffSent(message: String, chatID: String)
        /// A turn that ended some other way than finishing (stopped, hit a limit, refused).
        case turnEnd(String)
    }

    public var id: String
    public var content: Content
    /// When it started (its first event).
    public var date: Date?

    public init(id: String, content: Content, date: Date? = nil) {
        self.id = id
        self.content = content
        self.date = date
    }

    /// Tool calls and thoughts: the steps between what the person asked and the answer.
    public var isStep: Bool {
        switch content {
        case .tool, .thought: return true
        default: return false
        }
    }
}

/// Where a handed-over chat came from (the `handoff` part of its first prompt).
public struct HandoffNote: Equatable, Sendable {
    public var id: String?
    public var fromSessionID: String?
    public var fromProvider: AgentProvider?
    public var fromTitle: String?
    public var objective: String?
    public var instruction: String?

    public init(id: String? = nil, fromSessionID: String? = nil, fromProvider: AgentProvider? = nil, fromTitle: String? = nil,
                objective: String? = nil, instruction: String? = nil) {
        self.id = id
        self.fromSessionID = fromSessionID
        self.fromProvider = fromProvider
        self.fromTitle = fromTitle
        self.objective = objective
        self.instruction = instruction
    }

    public init(json: JSONValue) {
        self.init(id: json["id"]?.stringValue, fromSessionID: json["fromSession"]?.stringValue,
                  fromProvider: json["fromProvider"]?.stringValue.flatMap(AgentProvider.init(rawValue:)),
                  fromTitle: json["fromTitle"]?.stringValue, objective: json["objective"]?.stringValue,
                  instruction: json["instruction"]?.stringValue)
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
    /// File changes with their text, shown as diffs.
    public var diffs: [FileDiff]

    public init(json: JSONValue) {
        callID = json["toolCallId"]?.stringValue ?? UUID().uuidString
        title = json["title"]?.stringValue ?? "Tool"
        kind = json["kind"]?.stringValue
        status = json["status"]?.stringValue
        locations = json["locations"]?.stringArrayValue ?? []
        output = json["output"]?.stringValue
        diffs = (json["diffs"]?.arrayValue ?? []).compactMap(FileDiff.init(json:))
    }

    /// Takes the newer fields of a progress update.
    public mutating func merge(_ json: JSONValue) {
        if let title = json["title"]?.stringValue, !title.isEmpty { self.title = title }
        if let kind = json["kind"]?.stringValue { self.kind = kind }
        if let status = json["status"]?.stringValue { self.status = status }
        if let locations = json["locations"]?.stringArrayValue, !locations.isEmpty { self.locations = locations }
        if let output = json["output"]?.stringValue { self.output = output }
        let diffs = (json["diffs"]?.arrayValue ?? []).compactMap(FileDiff.init(json:))
        if !diffs.isEmpty { self.diffs = diffs }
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
    /// Where a chat with a model answered the same message again.
    public static let regeneratedNote = "↻ New answer"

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
            let text = payload["text"]?.stringValue ?? ""
            if let meta = payload["handoff"], meta.objectValue != nil {
                items.append(TranscriptItem(id: id, content: .handoff(HandoffNote(json: meta), text: text), date: event.ts))
            } else if payload["regenerate"]?.boolValue == true {
                // The same message sent again for a new answer: a note, not a second bubble.
                items.append(TranscriptItem(id: id, content: .info(Self.regeneratedNote), date: event.ts))
            } else {
                items.append(TranscriptItem(id: id, content: .user(text: text, attachments: names), date: event.ts))
            }
            liveText = ""
            liveThought = ""
        case .textChunk:
            let text = payload["text"]?.stringValue ?? ""
            Self.consume(&liveText, text)
            if let last = items.last, case let .assistant(existing) = last.content {
                items[items.count - 1].content = .assistant(existing + text)
            } else {
                items.append(TranscriptItem(id: id, content: .assistant(text), date: event.ts))
            }
        case .thoughtChunk:
            let text = payload["text"]?.stringValue ?? ""
            Self.consume(&liveThought, text)
            if let last = items.last, case let .thought(existing) = last.content {
                items[items.count - 1].content = .thought(existing + text)
            } else {
                items.append(TranscriptItem(id: id, content: .thought(text), date: event.ts))
            }
        case .toolCall:
            items.append(TranscriptItem(id: id, content: .tool(ToolEntry(json: payload)), date: event.ts))
        case .toolResult:
            if let callID = payload["toolCallId"]?.stringValue, let index = toolIndex(callID),
               case var .tool(entry) = items[index].content {
                entry.merge(payload)
                items[index].content = .tool(entry)
            } else {
                items.append(TranscriptItem(id: id, content: .tool(ToolEntry(json: payload)), date: event.ts))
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
                items.append(TranscriptItem(id: id, content: .plan(lines), date: event.ts))
            }
        case .permissionRequest:
            if let request = try? payload.decode(PermissionRequest.self) {
                items.append(TranscriptItem(id: id, content: .permission(request, decision: nil, decidedBy: nil), date: event.ts))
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
            items.append(TranscriptItem(id: id, content: .error(event.text ?? "Something went wrong."), date: event.ts))
        case .info:
            if let target = payload["handoffTo"]?.stringValue {
                items.append(TranscriptItem(id: id, content: .handoffSent(message: event.text ?? "Handed off.", chatID: target),
                                            date: event.ts))
            } else {
                items.append(TranscriptItem(id: id, content: .info(event.text ?? ""), date: event.ts))
            }
        case .turnEnd:
            liveText = ""
            liveThought = ""
            let reason = payload["stopReason"]?.stringValue ?? "end_turn"
            if reason != "end_turn" && reason != "error" {
                items.append(TranscriptItem(id: id, content: .turnEnd(reason), date: event.ts))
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
            case let .handoff(note, _):
                let from = note.fromProvider?.displayName ?? "another agent"
                return "**Handed over from \(from):** " + (note.instruction ?? note.objective ?? "")
            case let .assistant(text): return text
            case let .handoffSent(message, _): return "> " + message
            case let .tool(entry): return "> \(entry.title) — \(entry.status ?? "pending")"
            case let .error(message): return "> Error: \(message)"
            default: return nil
            }
        }.joined(separator: "\n\n")
    }
}

/// How the chat window lays out a transcript: runs of steps (tool calls and thoughts) fold
/// into one row, so the conversation reads as requests and answers with the work in between.
public enum TranscriptLayout {
    public enum Row: Identifiable, Equatable, Sendable {
        case item(TranscriptItem)
        /// Consecutive steps. Its id is its first step's, so it keeps its place as steps arrive.
        case steps(id: String, items: [TranscriptItem])

        public var id: String {
            switch self {
            case let .item(item): return item.id
            case let .steps(id, _): return id
            }
        }
    }

    /// Runs of at least `minimum` steps become one `.steps` row; everything else stays a row of its own.
    public static func rows(_ items: [TranscriptItem], minimum: Int = 2) -> [Row] {
        var rows: [Row] = []
        var run: [TranscriptItem] = []
        func flush() {
            if run.count >= max(1, minimum), let first = run.first {
                rows.append(.steps(id: "steps-" + first.id, items: run))
            } else {
                rows += run.map(Row.item)
            }
            run = []
        }
        for item in items {
            if item.isStep {
                run.append(item)
            } else {
                flush()
                rows.append(.item(item))
            }
        }
        flush()
        return rows
    }

    /// One line for a run of steps: "Read 3 files, ran 2 commands · 1 failed".
    public static func summary(of items: [TranscriptItem]) -> String {
        var counts: [String: Int] = [:]
        var order: [String] = []
        var failed = 0
        var thought = false
        for item in items {
            switch item.content {
            case let .tool(entry):
                let verb = verbKey(entry.kind)
                if counts[verb] == nil { order.append(verb) }
                counts[verb, default: 0] += 1
                if entry.status == "failed" { failed += 1 }
            case .thought:
                thought = true
            default:
                break
            }
        }
        var parts = order.map { phrase($0, counts[$0] ?? 0) }
        if thought && !parts.contains("thought") { parts.append("thought") }
        guard var text = parts.isEmpty ? nil : parts.joined(separator: ", ") else { return "Worked" }
        text = text.prefix(1).uppercased() + text.dropFirst()
        if failed > 0 { text += " · \(failed) failed" }
        return text
    }

    private static func verbKey(_ kind: String?) -> String {
        switch kind {
        case "read", "edit", "delete", "move", "search", "execute", "fetch", "think": return kind ?? "other"
        default: return "other"
        }
    }

    private static func phrase(_ verb: String, _ count: Int) -> String {
        let one = count == 1
        switch verb {
        case "read": return one ? "read a file" : "read \(count) files"
        case "edit": return one ? "edited a file" : "edited \(count) files"
        case "delete": return one ? "deleted a file" : "deleted \(count) files"
        case "move": return one ? "moved a file" : "moved \(count) files"
        case "search": return one ? "searched once" : "searched \(count) times"
        case "execute": return one ? "ran a command" : "ran \(count) commands"
        case "fetch": return one ? "fetched a page" : "fetched \(count) pages"
        case "think": return "thought"
        default: return one ? "used a tool" : "used \(count) tools"
        }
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
        return [chat.title, chat.projectName, chat.lastMessage ?? "", chat.agentName]
            .contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// Chats for the ⌘K search, best first: a title that starts with the words, then one
    /// that contains them, then a project, agent or last message, then words found only in the
    /// conversation (`contentMatches`); newest first within each. Archived chats come last.
    public static func ranked(_ chats: [ChatSession], query: String, contentMatches: Set<String> = [],
                              limit: Int = 12) -> [ChatSession] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return Array(chats.filter { !$0.archived }.sorted { $0.updatedAt > $1.updatedAt }.prefix(limit))
        }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        func rank(_ chat: ChatSession) -> Int? {
            var rank: Int
            if chat.title.range(of: query, options: options.union(.anchored)) != nil {
                rank = 0
            } else if chat.title.range(of: query, options: options) != nil {
                rank = 1
            } else if matches(chat, query: query) {
                rank = 2
            } else if contentMatches.contains(chat.id) {
                rank = 3
            } else {
                return nil
            }
            if chat.archived { rank += 4 }
            return rank
        }
        return chats.compactMap { chat in rank(chat).map { (chat, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.updatedAt > $1.0.updatedAt }
            .prefix(limit)
            .map(\.0)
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
