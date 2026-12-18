import Foundation

/// A file an agent changed in one tool call: its text before (nil for a new file) and after,
/// as the agent reported them. Kept with the chat so the change can be shown as a diff.
public struct FileDiff: Equatable, Sendable {
    public var path: String
    public var oldText: String?
    public var newText: String?

    /// Each side is kept up to this size; a bigger change shows as its path only.
    public static let maxTextLength = 64_000

    public init(path: String, oldText: String?, newText: String?) {
        self.path = path
        self.oldText = oldText
        self.newText = newText
    }

    /// Reads an ACP `diff` content block, or a saved one.
    public init?(json: JSONValue) {
        guard let path = json["path"]?.stringValue, !path.isEmpty else { return nil }
        self.path = path
        let old = json["oldText"]?.stringValue
        let new = json["newText"]?.stringValue
        if (old?.utf8.count ?? 0) > Self.maxTextLength || (new?.utf8.count ?? 0) > Self.maxTextLength {
            oldText = nil
            newText = nil
        } else {
            oldText = old
            newText = new
        }
    }

    public var json: JSONValue {
        .object(dropNils: [
            ("path", .string(path)),
            ("oldText", oldText.map(JSONValue.string)),
            ("newText", newText.map(JSONValue.string)),
        ])
    }

    /// Whether there's text to compare (a change too big to keep has none).
    public var hasText: Bool { newText != nil || oldText != nil }

    public var isNewFile: Bool { oldText == nil && newText != nil }

    /// The change as lines, with a few lines of context around each edit.
    public func lines(context: Int = 3) -> [LineDiff.Line] {
        LineDiff.lines(old: oldText ?? "", new: newText ?? "", context: context)
    }
}

/// A line-by-line comparison of two texts (longest common subsequence), for showing what an
/// agent changed in a file.
public enum LineDiff {
    public enum Kind: Equatable, Sendable { case same, added, removed, gap }

    public struct Line: Equatable, Sendable {
        public var kind: Kind
        public var text: String
        /// Line numbers in the old and new text, from 1 (nil where the line isn't in that text).
        public var oldNumber: Int?
        public var newNumber: Int?

        public init(_ kind: Kind, _ text: String, old: Int? = nil, new: Int? = nil) {
            self.kind = kind
            self.text = text
            oldNumber = old
            newNumber = new
        }
    }

    /// Lines added and removed.
    public static func counts(_ lines: [Line]) -> (added: Int, removed: Int) {
        (lines.filter { $0.kind == .added }.count, lines.filter { $0.kind == .removed }.count)
    }

    /// Beyond this many lines on a side, the middle of the files is compared as one block
    /// (still correct, just less fine-grained), so a huge file can't stall the transcript.
    static let maxCompared = 2_000

    public static func lines(old: String, new: String, context: Int = 3) -> [Line] {
        let a = split(old), b = split(new)
        // Lines in common at the start and end need no table.
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        let midA = Array(a[prefix..<(a.count - suffix)])
        let midB = Array(b[prefix..<(b.count - suffix)])

        var all: [Line] = []
        for i in 0..<prefix { all.append(Line(.same, a[i], old: i + 1, new: i + 1)) }
        for change in compare(midA, midB) {
            switch change {
            case let .same(i, j): all.append(Line(.same, midA[i], old: prefix + i + 1, new: prefix + j + 1))
            case let .removed(i): all.append(Line(.removed, midA[i], old: prefix + i + 1))
            case let .added(j): all.append(Line(.added, midB[j], new: prefix + j + 1))
            }
        }
        for k in 0..<suffix {
            let i = a.count - suffix + k, j = b.count - suffix + k
            all.append(Line(.same, a[i], old: i + 1, new: j + 1))
        }
        return folded(all, context: context)
    }

    private static func split(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    private enum Change { case same(Int, Int), removed(Int), added(Int) }

    private static func compare(_ a: [String], _ b: [String]) -> [Change] {
        if a.isEmpty { return b.indices.map(Change.added) }
        if b.isEmpty { return a.indices.map(Change.removed) }
        guard a.count <= maxCompared, b.count <= maxCompared else {
            return a.indices.map(Change.removed) + b.indices.map(Change.added)
        }
        // lengths[i][j]: the longest common subsequence of a[i...] and b[j...].
        let width = b.count + 1
        var lengths = [Int32](repeating: 0, count: (a.count + 1) * width)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lengths[i * width + j] = a[i] == b[j]
                    ? lengths[(i + 1) * width + j + 1] + 1
                    : max(lengths[(i + 1) * width + j], lengths[i * width + j + 1])
            }
        }
        var changes: [Change] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                changes.append(.same(i, j))
                i += 1
                j += 1
            } else if lengths[(i + 1) * width + j] >= lengths[i * width + j + 1] {
                changes.append(.removed(i))
                i += 1
            } else {
                changes.append(.added(j))
                j += 1
            }
        }
        while i < a.count { changes.append(.removed(i)); i += 1 }
        while j < b.count { changes.append(.added(j)); j += 1 }
        return changes
    }

    /// Keeps `context` unchanged lines around each change; longer unchanged runs become one gap.
    private static func folded(_ lines: [Line], context: Int) -> [Line] {
        let changed = lines.indices.filter { lines[$0].kind != .same }
        guard !changed.isEmpty else { return [] }
        var keep = [Bool](repeating: false, count: lines.count)
        for index in changed {
            for k in max(0, index - context)...min(lines.count - 1, index + context) { keep[k] = true }
        }
        var result: [Line] = []
        var skipped = 0
        for (index, line) in lines.enumerated() {
            if keep[index] {
                if skipped > 0 {
                    result.append(Line(.gap, skipped == 1 ? "1 unchanged line" : "\(skipped) unchanged lines"))
                    skipped = 0
                }
                result.append(line)
            } else {
                skipped += 1
            }
        }
        if skipped > 0 { result.append(Line(.gap, skipped == 1 ? "1 unchanged line" : "\(skipped) unchanged lines")) }
        return result
    }
}
