import Foundation

/// Colours code blocks in agents' answers: keywords, strings, comments, numbers and type names
/// for the languages agents write most. A small lexer, not a parser: it never fails, and the
/// pieces it returns always add up to the code it was given.
public enum SyntaxHighlighter {
    public enum Kind: String, Equatable, Sendable {
        case keyword, string, comment, number, type
    }

    /// A run of the code, coloured as `kind` (nil: plain).
    public struct Segment: Equatable, Sendable {
        public var text: String
        public var kind: Kind?

        public init(_ text: String, _ kind: Kind? = nil) {
            self.text = text
            self.kind = kind
        }
    }

    /// Longer code shows plain: colouring it would hold up the transcript.
    public static let maxLength = 40_000

    /// The pieces of `code`, or nil when its language isn't known (or it is too long).
    public static func segments(_ code: String, language: String) -> [Segment]? {
        guard code.utf8.count <= maxLength, let spec = Spec.named(language) else { return nil }
        var lexer = Lexer(code: code, spec: spec)
        return lexer.run()
    }

    // MARK: Languages

    struct Spec {
        var keywords: Set<String>
        var lineComments: [String] = ["//"]
        var blockComment: (open: String, close: String)? = ("/*", "*/")
        var quotes: Set<Unicode.Scalar> = ["\"", "'"]
        /// `"""` (Swift, Python, Kotlin) and `'''` (Python) strings run across lines.
        var tripleQuotes = false
        /// Capitalised words are type names (not in shell, SQL or YAML).
        var capitalizedTypes = true
        /// Keywords match in any case (SQL).
        var caseInsensitive = false

        static func named(_ raw: String) -> Spec? {
            let name = raw.lowercased().trimmingCharacters(in: .whitespaces)
            switch name {
            case "swift": return swift
            case "js", "javascript", "jsx", "mjs", "cjs", "ts", "typescript", "tsx": return javascript
            case "py", "python", "python3": return python
            case "go", "golang": return go
            case "rs", "rust": return rust
            case "java", "kotlin", "kt", "kts", "scala": return jvm
            case "c", "h", "cpp", "c++", "cc", "hpp", "objc", "objective-c", "m", "mm", "cs", "csharp", "c#": return cFamily
            case "sh", "bash", "zsh", "shell", "console", "shellscript", "fish": return shell
            case "rb", "ruby": return ruby
            case "json", "jsonc", "json5": return json
            case "yaml", "yml", "toml", "ini": return yaml
            case "sql", "sqlite", "postgres", "postgresql", "mysql": return sql
            case "php": return php
            default: return nil
            }
        }

        static let swift = Spec(keywords: [
            "actor", "any", "as", "associatedtype", "async", "await", "break", "case", "catch", "class", "continue",
            "default", "defer", "deinit", "do", "else", "enum", "extension", "fallthrough", "false", "fileprivate", "final",
            "for", "func", "guard", "if", "import", "in", "init", "inout", "internal", "is", "lazy", "let", "mutating", "nil",
            "nonisolated", "open", "operator", "override", "private", "protocol", "public", "repeat", "required", "rethrows",
            "return", "self", "Self", "some", "static", "struct", "subscript", "super", "switch", "throw", "throws", "true",
            "try", "typealias", "var", "weak", "unowned", "where", "while",
        ], quotes: ["\""], tripleQuotes: true)

        static let javascript = Spec(keywords: [
            "abstract", "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger", "declare",
            "default", "delete", "do", "else", "enum", "export", "extends", "false", "finally", "for", "from", "function",
            "get", "if", "implements", "import", "in", "instanceof", "interface", "keyof", "let", "namespace", "new", "null",
            "of", "private", "protected", "public", "readonly", "return", "set", "static", "super", "switch", "this",
            "throw", "true", "try", "type", "typeof", "undefined", "var", "void", "while", "with", "yield",
        ], quotes: ["\"", "'", "`"])

        static let python = Spec(keywords: [
            "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del",
            "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "match",
            "case", "nonlocal", "not", "or", "pass", "raise", "return", "self", "try", "while", "with", "yield",
        ], lineComments: ["#"], blockComment: nil, tripleQuotes: true)

        static let go = Spec(keywords: [
            "break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough", "false", "for", "func",
            "go", "goto", "if", "import", "interface", "iota", "map", "nil", "package", "range", "return", "select",
            "struct", "switch", "true", "type", "var",
        ], quotes: ["\"", "'", "`"])

        static let rust = Spec(keywords: [
            "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum", "extern", "false", "fn",
            "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return", "self", "Self",
            "static", "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while",
        ], quotes: ["\""])

        static let jvm = Spec(keywords: [
            "abstract", "as", "break", "case", "catch", "class", "companion", "const", "continue", "data", "default", "do",
            "else", "enum", "extends", "false", "final", "finally", "for", "fun", "if", "implements", "import", "in",
            "instanceof", "interface", "is", "new", "null", "object", "override", "package", "private", "protected",
            "public", "return", "sealed", "static", "super", "suspend", "switch", "this", "throw", "throws", "true", "try",
            "val", "var", "void", "when", "while",
        ], tripleQuotes: true)

        static let cFamily = Spec(keywords: [
            "auto", "bool", "break", "case", "catch", "char", "class", "const", "constexpr", "continue", "default",
            "delete", "do", "double", "else", "enum", "extern", "false", "float", "for", "if", "include", "inline", "int",
            "long", "namespace", "new", "nullptr", "NULL", "private", "protected", "public", "return", "short", "signed",
            "sizeof", "static", "struct", "switch", "template", "this", "throw", "true", "try", "typedef", "typename",
            "union", "unsigned", "using", "var", "virtual", "void", "volatile", "while", "@interface", "@implementation",
            "@end", "@property", "nil", "YES", "NO", "self",
        ])

        static let shell = Spec(keywords: [
            "case", "do", "done", "elif", "else", "esac", "export", "fi", "for", "function", "if", "in", "local", "return",
            "then", "until", "while", "echo", "cd", "set", "unset", "source", "exit",
        ], lineComments: ["#"], blockComment: nil, capitalizedTypes: false)

        static let ruby = Spec(keywords: [
            "alias", "and", "begin", "break", "case", "class", "def", "do", "else", "elsif", "end", "ensure",
            "false", "for", "if", "in", "module", "next", "nil", "not", "or", "redo", "require", "rescue", "retry",
            "return", "self", "super", "then", "true", "undef", "unless", "until", "when", "while", "yield",
        ], lineComments: ["#"], blockComment: nil)

        static let json = Spec(keywords: ["true", "false", "null"], quotes: ["\""], capitalizedTypes: false)

        static let yaml = Spec(keywords: ["true", "false", "null", "yes", "no", "on", "off"], lineComments: ["#"],
                               blockComment: nil, capitalizedTypes: false)

        static let sql = Spec(keywords: [
            "add", "all", "alter", "and", "as", "asc", "begin", "between", "by", "case", "check", "commit", "constraint",
            "create", "default", "delete", "desc", "distinct", "drop", "else", "end", "exists", "foreign", "from", "group",
            "having", "if", "in", "index", "inner", "insert", "into", "is", "join", "key", "left", "like", "limit", "not",
            "null", "offset", "on", "or", "order", "outer", "primary", "references", "returning", "right", "rollback",
            "select", "set", "table", "then", "transaction", "union", "unique", "update", "values", "view", "when", "where",
            "with",
        ], lineComments: ["--"], capitalizedTypes: false, caseInsensitive: true)

        static let php = Spec(keywords: [
            "abstract", "array", "as", "break", "case", "catch", "class", "const", "continue", "default", "do", "echo",
            "else", "elseif", "extends", "false", "final", "finally", "fn", "for", "foreach", "function", "if",
            "implements", "include", "interface", "namespace", "new", "null", "private", "protected", "public", "require",
            "return", "static", "switch", "this", "throw", "true", "try", "use", "while",
        ], lineComments: ["//", "#"])
    }

    // MARK: Lexer

    struct Lexer {
        let scalars: [Unicode.Scalar]
        let spec: Spec
        var segments: [Segment] = []
        var plainStart = 0
        var index = 0

        init(code: String, spec: Spec) {
            scalars = Array(code.unicodeScalars)
            self.spec = spec
        }

        mutating func run() -> [Segment] {
            while index < scalars.count {
                let c = scalars[index]
                if let comment = spec.lineComments.first(where: starts), !(comment == "#" && isShellVariable) {
                    emit(to: lineEnd(from: index), .comment)
                } else if let block = spec.blockComment, starts(block.open) {
                    let end = find(block.close, from: index + block.open.unicodeScalars.count)
                    emit(to: end.map { $0 + block.close.unicodeScalars.count } ?? scalars.count, .comment)
                } else if spec.quotes.contains(c) {
                    emit(to: stringEnd(quote: c), .string)
                } else if CharacterSet.decimalDigits.contains(c), !previousIsWordCharacter {
                    emit(to: numberEnd(), .number)
                } else if isWordStart(c) {
                    let end = wordEnd(from: index)
                    let word = String(String.UnicodeScalarView(scalars[index..<end]))
                    if isKeyword(word) {
                        emit(to: end, .keyword)
                    } else if spec.capitalizedTypes, let first = word.unicodeScalars.first,
                              CharacterSet.uppercaseLetters.contains(first) {
                        emit(to: end, .type)
                    } else {
                        index = end
                    }
                } else {
                    index += 1
                }
            }
            flushPlain(upTo: scalars.count)
            return segments
        }

        private func isKeyword(_ word: String) -> Bool {
            spec.keywords.contains(word) || (spec.caseInsensitive && spec.keywords.contains(word.lowercased()))
        }

        /// `$#` and `${#array[@]}` in shell aren't comments.
        private var isShellVariable: Bool {
            index > 0 && (scalars[index - 1] == "$" || scalars[index - 1] == "{")
        }

        private var previousIsWordCharacter: Bool {
            index > 0 && isWordCharacter(scalars[index - 1])
        }

        private func isWordStart(_ c: Unicode.Scalar) -> Bool {
            c == "_" || c == "@" || CharacterSet.letters.contains(c)
        }

        private func isWordCharacter(_ c: Unicode.Scalar) -> Bool {
            c == "_" || CharacterSet.alphanumerics.contains(c)
        }

        private func starts(_ token: String) -> Bool { matches(token, at: index) }

        private func matches(_ token: String, at position: Int) -> Bool {
            var i = position
            for scalar in token.unicodeScalars {
                guard i < scalars.count, scalars[i] == scalar else { return false }
                i += 1
            }
            return true
        }

        private func find(_ token: String, from start: Int) -> Int? {
            var i = start
            while i < scalars.count {
                if matches(token, at: i) { return i }
                i += 1
            }
            return nil
        }

        private func lineEnd(from start: Int) -> Int {
            var i = start
            while i < scalars.count, scalars[i] != "\n" { i += 1 }
            return i
        }

        private func wordEnd(from start: Int) -> Int {
            var i = start + 1
            while i < scalars.count, isWordCharacter(scalars[i]) { i += 1 }
            return i
        }

        private func numberEnd() -> Int {
            var i = index + 1
            while i < scalars.count {
                let c = scalars[i]
                if CharacterSet.alphanumerics.contains(c) || c == "_" {
                    i += 1
                } else if c == ".", i + 1 < scalars.count, CharacterSet.decimalDigits.contains(scalars[i + 1]) {
                    i += 1
                } else {
                    break
                }
            }
            return i
        }

        /// A string ends at its closing quote; a plain one also at the end of its line.
        private func stringEnd(quote: Unicode.Scalar) -> Int {
            let triple = String(repeating: String(quote), count: 3)
            if spec.tripleQuotes, quote != "`", matches(triple, at: index) {
                let close = find(triple, from: index + 3)
                return close.map { $0 + 3 } ?? scalars.count
            }
            var i = index + 1
            while i < scalars.count {
                let c = scalars[i]
                if c == "\\" {
                    i += 2
                    continue
                }
                if c == quote { return i + 1 }
                // Template literals and Go raw strings run across lines.
                if c == "\n" && quote != "`" { return i }
                i += 1
            }
            return min(i, scalars.count)
        }

        private mutating func emit(to end: Int, _ kind: Kind) {
            flushPlain(upTo: index)
            let end = max(end, index + 1)
            segments.append(Segment(String(String.UnicodeScalarView(scalars[index..<min(end, scalars.count)])), kind))
            index = min(end, scalars.count)
            plainStart = index
        }

        private mutating func flushPlain(upTo end: Int) {
            guard end > plainStart else { return }
            segments.append(Segment(String(String.UnicodeScalarView(scalars[plainStart..<end]))))
            plainStart = end
        }
    }
}
