import Testing
@testable import SkyDockKit

@Suite struct SyntaxHighlighterTests {
    private func kinds(_ code: String, _ language: String) -> [(String, SyntaxHighlighter.Kind)] {
        (SyntaxHighlighter.segments(code, language: language) ?? []).compactMap { segment in
            segment.kind.map { (segment.text, $0) }
        }
    }

    private func joined(_ code: String, _ language: String) -> String? {
        SyntaxHighlighter.segments(code, language: language)?.map(\.text).joined()
    }

    @Test func coloursSwift() {
        let code = """
            // Loads it
            let count = 42 /* items */
            guard let name: String = "a \\"quoted\\" word" else { return }
            """
        let found = kinds(code, "swift")
        #expect(found.map(\.0) == ["// Loads it", "let", "42", "/* items */", "guard", "let", "String", "\"a \\\"quoted\\\" word\"", "else", "return"])
        #expect(found.map(\.1) == [.comment, .keyword, .number, .comment, .keyword, .keyword, .type, .string, .keyword, .keyword])
        #expect(joined(code, "Swift") == code)
    }

    @Test func coloursOtherLanguages() {
        #expect(kinds("def run(x):  # go\n    return \"\"\"a\nb\"\"\"", "python").map(\.1) == [.keyword, .comment, .keyword, .string])
        #expect(kinds("echo \"$HOME\" ${#items[@]} # done", "bash").map(\.0) == ["echo", "\"$HOME\"", "# done"])
        #expect(kinds("SELECT id FROM users -- all", "sql").map(\.1) == [.keyword, .keyword, .comment])
        #expect(kinds("const s = `a\n${b}`", "ts").map(\.1) == [.keyword, .string])
        #expect(kinds("{\"on\": true, \"n\": 1.5e3}", "json").map(\.1) == [.string, .keyword, .string, .number])
        #expect(kinds("v2 = x1", "go").isEmpty)
    }

    @Test func leavesUnknownAndHugeCodePlain() {
        #expect(SyntaxHighlighter.segments("anything", language: "") == nil)
        #expect(SyntaxHighlighter.segments("anything", language: "klingon") == nil)
        #expect(SyntaxHighlighter.segments(String(repeating: "x", count: SyntaxHighlighter.maxLength + 1), language: "swift") == nil)
    }

    @Test func neverLosesText() {
        let samples = ["\"unterminated", "/* open", "'''", "x = '\\", "🙂 let é = \"ü\"", "", "\n\n", "a@b", "0x1F.5"]
        for sample in samples {
            for language in ["swift", "python", "bash", "sql", "c", "json", "ruby", "rust", "go", "yaml", "php", "kotlin"] {
                #expect(joined(sample, language) == sample, "\(language): \(sample)")
            }
        }
    }
}
