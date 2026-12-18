import Testing
@testable import SkyDockKit

@Suite struct FileDiffTests {
    @Test func comparesLines() {
        let old = (1...12).map { "line \($0)" }.joined(separator: "\n") + "\n"
        var newLines = (1...12).map { "line \($0)" }
        newLines[5] = "line six"
        newLines.insert("added", at: 9)
        let lines = LineDiff.lines(old: old, new: newLines.joined(separator: "\n") + "\n", context: 1)
        #expect(lines.map(\.kind) == [.gap, .same, .removed, .added, .same, .gap, .same, .added, .same, .gap])
        #expect(lines[2] == LineDiff.Line(.removed, "line 6", old: 6))
        #expect(lines[3] == LineDiff.Line(.added, "line six", new: 6))
        #expect(lines[7] == LineDiff.Line(.added, "added", new: 10))
        #expect(lines.first?.text == "4 unchanged lines" && lines.last?.text == "2 unchanged lines")
        #expect(LineDiff.counts(lines) == (2, 1))
        #expect(LineDiff.lines(old: "same\n", new: "same\n").isEmpty)
    }

    @Test func newFilesAndBigChanges() {
        let created = FileDiff(json: ["path": "/p/a.txt", "oldText": .null, "newText": "a\nb\n"])!
        #expect(created.isNewFile && created.lines().map(\.kind) == [.added, .added])
        let huge = String(repeating: "x", count: FileDiff.maxTextLength + 1)
        let big = FileDiff(json: ["path": "/p/b.txt", "oldText": "a", "newText": .string(huge)])!
        #expect(!big.hasText)
        #expect(FileDiff(json: ["oldText": "a"]) == nil)
        let many = (0..<(LineDiff.maxCompared + 5)).map(String.init).joined(separator: "\n")
        #expect(LineDiff.counts(LineDiff.lines(old: "start\n" + many, new: "begin\n" + many)) == (1, 1))
    }

    @Test func toolCallsKeepTheirDiffs() {
        let update: JSONValue = [
            "sessionUpdate": "tool_call", "toolCallId": "t1", "title": "Edit a.swift", "kind": "edit",
            "content": [["type": "diff", "path": "/p/a.swift", "oldText": "let a = 1\n", "newText": "let a = 2\n"]],
        ]
        guard case let .toolCall(call) = ACP.normalize(update: update) else {
            Issue.record("not a tool call")
            return
        }
        let entry = ToolEntry(json: call.json)
        #expect(entry.diffs == [FileDiff(path: "/p/a.swift", oldText: "let a = 1\n", newText: "let a = 2\n")])
        #expect(LineDiff.counts(entry.diffs[0].lines()) == (1, 1))
    }
}
