import Foundation
import Testing
@testable import SkyDockKit

/// How agent replies split into blocks for the chat window, and how transcripts fold.
@Suite struct MarkdownTests {
    @Test func headingsParagraphsAndRules() {
        let blocks = MarkdownParser.blocks("# Title\n\nFirst line\nsecond line\n\n---\n\n### Small ###\nSetext\n===")
        #expect(blocks == [
            .heading(level: 1, text: "Title"),
            .paragraph("First line\nsecond line"),
            .rule,
            .heading(level: 3, text: "Small"),
            .heading(level: 1, text: "Setext"),
        ])
        // "#hashtag" isn't a heading.
        #expect(MarkdownParser.blocks("#hashtag") == [.paragraph("#hashtag")])
    }

    @Test func nestedOrderedAndTaskLists() {
        let text = """
        - one
          continues
        - two
            - nested
        1. first
        2) second
        - [x] done
        - [ ] to do
        """
        guard case let .list(items) = MarkdownParser.blocks(text).first else {
            Issue.record("expected a list")
            return
        }
        #expect(items.map(\.text) == ["one\ncontinues", "two", "nested", "first", "second", "done", "to do"])
        #expect(items.map(\.depth) == [0, 0, 1, 0, 0, 0, 0])
        #expect(items[3].marker == "1." && items[4].marker == "2)" && items[3].isOrdered)
        #expect(items[5].checked == true && items[6].checked == false && items[0].checked == nil)
        // Bold at the start of a line isn't a bullet; "* * *" is a rule.
        #expect(MarkdownParser.blocks("**Note:** read this") == [.paragraph("**Note:** read this")])
        #expect(MarkdownParser.blocks("* * *") == [.rule])
    }

    @Test func listEndsAtABlankLineBeforeProse() {
        #expect(MarkdownParser.blocks("- a\n- b\n\nAfter.") == [
            .list([.init(marker: "•", text: "a"), .init(marker: "•", text: "b")]),
            .paragraph("After."),
        ])
    }

    @Test func fencedCodeKeepsItsTextAndLanguage() {
        let text = "Run:\n```swift title=x\nlet a = 1\n\n  indented\n```\n~~~\nraw ``` inside\n~~~"
        #expect(MarkdownParser.blocks(text) == [
            .paragraph("Run:"),
            .code("let a = 1\n\n  indented", language: "swift"),
            .code("raw ``` inside", language: ""),
        ])
        // A reply still streaming: the open fence shows as code.
        #expect(MarkdownParser.blocks("```py\nprint(1)") == [.code("print(1)", language: "py")])
    }

    @Test func quotes() {
        #expect(MarkdownParser.blocks("> one\n> two\n\nthree") == [.quote("one\ntwo"), .paragraph("three")])
    }

    @Test func githubTables() {
        let text = """
        Results:
        | File | Lines | Status |
        |:-----|------:|:------:|
        | `a\\|b.swift` | 12 | ok |
        | c.swift | 3 |
        """
        #expect(MarkdownParser.blocks(text) == [
            .paragraph("Results:"),
            .table(header: ["File", "Lines", "Status"], alignments: [.leading, .trailing, .center],
                   rows: [["`a|b.swift`", "12", "ok"], ["c.swift", "3", ""]]),
        ])
        // As on GitHub, an escaped pipe is a pipe even in code; a pipe in prose isn't a table.
        #expect(MarkdownParser.blocks("a | b") == [.paragraph("a | b")])
    }

    @Test func emptyAndWhitespace() {
        #expect(MarkdownParser.blocks("").isEmpty)
        #expect(MarkdownParser.blocks("\n  \n").isEmpty)
    }

    // MARK: Transcript layout

    private func item(_ id: String, _ content: TranscriptItem.Content) -> TranscriptItem {
        TranscriptItem(id: id, content: content)
    }

    private func tool(_ id: String, _ kind: String, _ status: String = "completed") -> TranscriptItem {
        item(id, .tool(ToolEntry(json: ["toolCallId": .string(id), "title": .string(id), "kind": .string(kind),
                                        "status": .string(status)])))
    }

    @Test func stepsFoldBetweenMessages() {
        let items = [
            item("u", .user(text: "Hi", attachments: [])),
            item("t", .thought("hmm")),
            tool("r1", "read"), tool("r2", "read"), tool("x", "execute", "failed"),
            item("a", .assistant("Done")),
            tool("solo", "edit"),
        ]
        let rows = TranscriptLayout.rows(items)
        #expect(rows.map(\.id) == ["u", "steps-t", "a", "solo"])
        guard case let .steps(_, steps) = rows[1] else {
            Issue.record("expected steps")
            return
        }
        #expect(steps.count == 4)
        #expect(TranscriptLayout.summary(of: steps) == "Read 2 files, ran a command, thought · 1 failed")
        #expect(TranscriptLayout.summary(of: [tool("s", "search"), tool("o", "mcp")]) == "Searched once, used a tool")
    }

    @Test func handoffPromptsAndNoticesFold() {
        var builder = TranscriptBuilder()
        builder.apply(SessionEvent(sessionID: "c", seq: 0, kind: .userPrompt, payload: [
            "text": "## SkyDock handoff…",
            "handoff": ["id": "ho_1", "fromSession": "s1", "fromProvider": "claude", "fromTitle": "Fix", "objective": "Fix it",
                        "instruction": "Review"],
        ]))
        builder.apply(SessionEvent(sessionID: "c", seq: 1, kind: .info, payload: ["message": "Handed off.", "handoffTo": "s2"]))
        #expect(builder.items[0].content == .handoff(HandoffNote(id: "ho_1", fromSessionID: "s1", fromProvider: .claude,
                                                                 fromTitle: "Fix", objective: "Fix it", instruction: "Review"),
                                                     text: "## SkyDock handoff…"))
        #expect(builder.items[1].content == .handoffSent(message: "Handed off.", chatID: "s2"))
        #expect(builder.items[0].date != nil)
        #expect(builder.markdown.contains("Handed over from Claude"))
    }
}

@Suite struct MarkdownStreamingTests {
    /// Every prefix of each reply, as it would stream in, parses the same split or whole.
    @Test func splitsAStreamingReplyWithoutChangingIt() {
        let replies = [
            "# Plan\n\nFirst we read the file.\n\n- one\n- two\n\n  still two\n\n3. three\n\nDone.",
            "Here:\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\nAnd a table:\n\n| a | b |\n|---|:-:|\n| 1 | 2 |\n\n> quoted\n\nend",
            "Title\n=====\n\n1. a\n\n2. b\n\n---\n\n~~~\nopen fence\n\nstill code",
        ]
        for reply in replies {
            for end in reply.indices {
                let text = String(reply[..<end])
                let (settled, tail) = MarkdownParser.streamingSplit(text)
                #expect(MarkdownParser.blocks(settled) + MarkdownParser.blocks(tail) == MarkdownParser.blocks(text),
                        "split \(settled.debugDescription) | \(tail.debugDescription)")
            }
        }
    }

    @Test func settlesAtBlankLinesBeforeNewBlocks() {
        #expect(MarkdownParser.streamingSplit("One.\n\nTwo is com") == ("", "One.\n\nTwo is com"))
        #expect(MarkdownParser.streamingSplit("One.\n\nTwo.\n\nThr") == ("One.\n", "Two.\n\nThr"))
        // Not inside a fence, and not before a list item that could join the list above.
        #expect(MarkdownParser.streamingSplit("```\na\n\nb\n```\nx").settled == "")
        #expect(MarkdownParser.streamingSplit("- a\n\n- b\n\nc").settled == "")
    }
}
