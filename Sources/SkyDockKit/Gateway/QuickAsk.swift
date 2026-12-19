import Foundation

/// Quick Ask: one question to a model through the gateway, from any app, with the text selected
/// there as context. Each question becomes a chat with no folder, so it can go on in the Agents
/// window.
public enum QuickAsk {
    /// The most selected text sent with a question.
    public static let maxSelection = 20_000

    /// Text selected in another app.
    public struct Selection: Equatable, Sendable {
        public var text: String
        public var appName: String?

        public init(text: String, appName: String?) {
            self.text = text
            self.appName = appName
        }

        /// Trimmed and cut to `maxSelection`; nil when there's nothing in it.
        public init?(raw: String?, appName: String?) {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            self.init(text: trimmed.count > QuickAsk.maxSelection ? String(trimmed.prefix(QuickAsk.maxSelection)) + "\n…" : trimmed,
                      appName: appName)
        }

        public var lineCount: Int { text.split(separator: "\n", omittingEmptySubsequences: false).count }

        /// "Selected text from Xcode · 14 lines".
        public var summary: String {
            let lines = lineCount == 1 ? "1 line" : "\(lineCount) lines"
            return "Selected text" + (appName.map { " from \($0)" } ?? "") + " · " + lines
        }
    }

    /// What the model is sent: the selection in a fence it can't close, then the question.
    public static func prompt(question: String, selection: Selection?) -> String {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let selection else { return question }
        var fence = "```"
        while selection.text.contains(fence) { fence += "`" }
        let source = selection.appName.map { "I selected this in \($0):" } ?? "I selected this:"
        return "\(source)\n\n\(fence)\n\(selection.text)\n\(fence)\n\n\(question)"
    }

    /// The chat's title: the question, not the selection in front of it.
    public static func title(question: String) -> String {
        ChatSession.title(fromPrompt: question)
    }

    /// The answer to the last question so far: its text (saved parts, then what is still
    /// streaming) and why it stopped short, if it did.
    public struct Answer: Equatable, Sendable {
        public var text: String
        public var problem: String?

        public init(text: String = "", problem: String? = nil) {
            self.text = text
            self.problem = problem
        }
    }

    public static func answer(items: [TranscriptItem], liveText: String) -> Answer {
        let start = items.lastIndex { if case .user = $0.content { return true } else { return false } }
        var parts: [String] = []
        var problem: String?
        for item in items[(start.map { $0 + 1 } ?? items.startIndex)...] {
            switch item.content {
            case let .assistant(text): parts.append(text)
            case let .error(message), let .turnEnd(message): problem = message
            default: break
            }
        }
        let live = liveText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !live.isEmpty { parts.append(liveText) }
        return Answer(text: parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines), problem: problem)
    }
    /// The answer's start as one plain line, for VoiceOver to read when it's in: no Markdown marks,
    /// whitespace folded, cut at a word near `limit` characters.
    public static func preview(_ text: String, limit: Int = 200) -> String {
        let marks = CharacterSet(charactersIn: "#*_`>|~")
        let plain = String(String.UnicodeScalarView(text.unicodeScalars.filter { !marks.contains($0) }))
        let words = plain.split(whereSeparator: { $0.isWhitespace })
        var line = ""
        for word in words {
            if !line.isEmpty, line.count + 1 + word.count > limit { return line + "…" }
            line += (line.isEmpty ? "" : " ") + word
        }
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }
}
