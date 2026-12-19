import Foundation

/// A block of an agent's reply, as the chat window draws it. Inline styles (bold, italics,
/// code spans, links) stay in the text for the platform's inline Markdown parser.
public enum MarkdownBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case list([ListItem])
    case quote(String)
    case code(String, language: String)
    case table(header: [String], alignments: [Alignment], rows: [[String]])
    case rule

    public struct ListItem: Equatable, Sendable {
        /// `•` for a bullet, or the number as written (`1.`, `2)`).
        public var marker: String
        public var text: String
        /// 0 for the outer list, 1 for a list inside it…
        public var depth: Int
        /// Task lists (`- [ ]`, `- [x]`): whether it's ticked; nil for ordinary items.
        public var checked: Bool?

        public init(marker: String, text: String, depth: Int = 0, checked: Bool? = nil) {
            self.marker = marker
            self.text = text
            self.depth = depth
            self.checked = checked
        }

        public var isOrdered: Bool { marker != "•" }
    }

    public enum Alignment: Equatable, Sendable {
        case leading, center, trailing
    }
}

/// Splits Markdown into blocks: the subset agents write (CommonMark's common cases plus GitHub
/// tables and task lists). It never fails; text it doesn't recognize stays a paragraph. An
/// unclosed code fence (a reply still streaming) shows what's there as code.
public enum MarkdownParser {
    public static func blocks(_ text: String) -> [MarkdownBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var items: [MarkdownBlock.ListItem] = []
        var indents: [Int] = []
        var blankInList = false

        func flushParagraph() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraph = []
        }
        func flushQuote() {
            let joined = quote.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.quote(joined)) }
            quote = []
        }
        func flushList() {
            if !items.isEmpty { blocks.append(.list(items)) }
            items = []
            indents = []
            blankInList = false
        }
        func flushAll() {
            flushParagraph()
            flushQuote()
            flushList()
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code: ``` or ~~~, closed by the same fence (or the end of the text).
            if let fence = fenceMarker(trimmed) {
                flushAll()
                let language = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                index += 1
                let indent = leadingWidth(line)
                while index < lines.count {
                    let inner = lines[index]
                    if inner.trimmingCharacters(in: .whitespaces).hasPrefix(fence),
                       inner.trimmingCharacters(in: .whitespaces).allSatisfy({ $0 == fence.first }) {
                        break
                    }
                    code.append(dropIndent(inner, upTo: indent))
                    index += 1
                }
                blocks.append(.code(code.joined(separator: "\n"), language: language.split(separator: " ").first.map(String.init) ?? ""))
                index += 1
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                flushQuote()
                if !items.isEmpty { blankInList = true }
                index += 1
                continue
            }

            // Setext headings: a line of === or --- under a paragraph.
            if !paragraph.isEmpty, quote.isEmpty, items.isEmpty, isSetextUnderline(trimmed) {
                let text = paragraph.joined(separator: " ").trimmingCharacters(in: .whitespaces)
                paragraph = []
                blocks.append(.heading(level: trimmed.hasPrefix("=") ? 1 : 2, text: text))
                index += 1
                continue
            }

            if isRule(trimmed) {
                flushAll()
                blocks.append(.rule)
                index += 1
                continue
            }

            if let heading = heading(trimmed) {
                flushAll()
                blocks.append(heading)
                index += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                flushList()
                var body = String(trimmed.dropFirst())
                if body.hasPrefix(" ") { body.removeFirst() }
                quote.append(body)
                index += 1
                continue
            }
            flushQuote()

            if let item = listItem(line) {
                flushParagraph()
                let width = item.indent
                while let last = indents.last, last > width { indents.removeLast() }
                if indents.isEmpty || width > (indents.last ?? 0) { indents.append(width) }
                items.append(MarkdownBlock.ListItem(marker: item.marker, text: item.text,
                                                    depth: min(max(0, indents.count - 1), 6), checked: item.checked))
                blankInList = false
                index += 1
                continue
            }

            // A line that continues the last list item: indented, or right after it.
            if !items.isEmpty, leadingWidth(line) >= 2 || !blankInList {
                items[items.count - 1].text += "\n" + trimmed
                blankInList = false
                index += 1
                continue
            }
            flushList()

            // GitHub tables: a header row, then a separator row of dashes.
            if trimmed.contains("|"), index + 1 < lines.count, let alignments = separatorAlignments(lines[index + 1]) {
                let header = cells(trimmed)
                if header.count == alignments.count || header.count > 1 {
                    flushParagraph()
                    var rows: [[String]] = []
                    index += 2
                    while index < lines.count {
                        let row = lines[index].trimmingCharacters(in: .whitespaces)
                        guard !row.isEmpty, row.contains("|") else { break }
                        rows.append(normalized(cells(row), count: header.count))
                        index += 1
                    }
                    blocks.append(.table(header: header, alignments: normalized(alignments, count: header.count, filler: .leading),
                                         rows: rows))
                    continue
                }
            }

            paragraph.append(trimmed)
            index += 1
        }
        flushAll()
        return blocks
    }

    /// Splits a reply that is still streaming where nothing after can change what comes before:
    /// at a blank line outside a code fence, before a whole line that starts a new block (not a
    /// list item or an indented line, which could join the block above). `blocks(settled) +
    /// blocks(tail)` is always `blocks(text)`, so the settled part can be parsed once and kept
    /// while only the tail is parsed again as words arrive.
    public static func streamingSplit(_ text: String) -> (settled: String, tail: String) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var fence: String?
        var sawBlank = false
        var split = 0
        // The last line may be half written ("1" before "1. "), so it never starts the tail.
        for (index, line) in lines.enumerated().dropLast() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open), trimmed.allSatisfy({ $0 == open.first }) { fence = nil }
                continue
            }
            if trimmed.isEmpty {
                sawBlank = true
                continue
            }
            if sawBlank, leadingWidth(line) < 2, listItem(String(line)) == nil { split = index }
            sawBlank = false
            fence = fenceMarker(trimmed)
        }
        guard split > 0 else { return ("", text) }
        return (lines[..<split].joined(separator: "\n"), lines[split...].joined(separator: "\n"))
    }

    // MARK: Lines

    private static func fenceMarker(_ trimmed: String) -> String? {
        for character in ["`", "~"] {
            let run = trimmed.prefix { String($0) == character }
            if run.count >= 3 { return String(run) }
        }
        return nil
    }

    private static func isSetextUnderline(_ trimmed: String) -> Bool {
        guard let first = trimmed.first, first == "=" || first == "-" else { return false }
        return trimmed.allSatisfy { $0 == first } && (first == "=" || trimmed.count >= 2)
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func heading(_ trimmed: String) -> MarkdownBlock? {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // Closing hashes ("## Title ##").
        while text.hasSuffix("#") { text.removeLast() }
        return .heading(level: hashes, text: text.trimmingCharacters(in: .whitespaces))
    }

    private static func listItem(_ line: String) -> (indent: Int, marker: String, text: String, checked: Bool?)? {
        let indent = leadingWidth(line)
        let body = line.drop { $0 == " " || $0 == "\t" }
        var marker: String
        var rest: Substring
        if let first = body.first, "-*+".contains(first), body.dropFirst().first == " " {
            marker = "•"
            rest = body.dropFirst(2)
        } else {
            let digits = body.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count) else { return nil }
            let after = body.dropFirst(digits.count)
            guard let punctuation = after.first, punctuation == "." || punctuation == ")",
                  after.dropFirst().first == " " else { return nil }
            marker = String(digits) + String(punctuation)
            rest = after.dropFirst(2)
        }
        var text = rest.trimmingCharacters(in: .whitespaces)
        var checked: Bool?
        if marker == "•" {
            let lower = text.lowercased()
            if lower.hasPrefix("[ ] ") || lower == "[ ]" {
                checked = false
                text = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            } else if lower.hasPrefix("[x] ") || lower == "[x]" {
                checked = true
                text = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            }
        }
        return (indent, marker, text, checked)
    }

    /// Columns of leading space (a tab counts as four).
    static func leadingWidth<S: StringProtocol>(_ line: S) -> Int {
        var width = 0
        for character in line {
            if character == " " { width += 1 } else if character == "\t" { width += 4 } else { break }
        }
        return width
    }

    private static func dropIndent(_ line: String, upTo width: Int) -> String {
        guard width > 0 else { return line }
        var dropped = 0
        var result = Substring(line)
        while dropped < width, let first = result.first, first == " " {
            result = result.dropFirst()
            dropped += 1
        }
        return String(result)
    }

    // MARK: Tables

    /// The cells of a table row; pipes escaped as `\|` stay in the text.
    static func cells(_ row: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        var inCode = false
        for character in row {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
                current.append(character)
            } else if character == "`" {
                inCode.toggle()
                current.append(character)
            } else if character == "|" && !inCode {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        cells.append(current)
        var trimmed = cells.map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\|", with: "|") }
        // Outer pipes leave empty cells at the ends.
        if trimmed.count > 1, trimmed.first?.isEmpty == true { trimmed.removeFirst() }
        if trimmed.count > 1, trimmed.last?.isEmpty == true { trimmed.removeLast() }
        return trimmed
    }

    private static func separatorAlignments(_ line: String) -> [MarkdownBlock.Alignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.allSatisfy({ "|:- \t".contains($0) }) else { return nil }
        let parts = cells(trimmed)
        guard !parts.isEmpty else { return nil }
        var alignments: [MarkdownBlock.Alignment] = []
        for part in parts {
            guard part.contains("-") else { return nil }
            let left = part.hasPrefix(":")
            let right = part.hasSuffix(":")
            alignments.append(left && right ? .center : right ? .trailing : .leading)
        }
        // A lone "---" is a rule or a setext underline, not a table.
        guard trimmed.contains("|") else { return nil }
        return alignments
    }

    private static func normalized<T>(_ values: [T], count: Int, filler: T) -> [T] {
        if values.count >= count { return Array(values.prefix(count)) }
        return values + Array(repeating: filler, count: count - values.count)
    }

    private static func normalized(_ values: [String], count: Int) -> [String] {
        normalized(values, count: count, filler: "")
    }
}
