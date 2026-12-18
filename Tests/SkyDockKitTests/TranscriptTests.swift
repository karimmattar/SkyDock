import Foundation
import Testing
@testable import SkyDockKit

/// How the app turns a chat's events and live output into what it shows.
@Suite struct TranscriptTests {
    private func event(_ seq: Int, _ kind: SessionEventKind, _ payload: JSONValue) -> SessionEvent {
        SessionEvent(sessionID: "chat", seq: seq, kind: kind, payload: payload)
    }

    @Test func savedTextReplacesWhatStreamed() {
        var transcript = TranscriptBuilder()
        transcript.apply(event(0, .userPrompt, ["text": "Hi", "attachments": [["path": "/tmp/a.png", "name": "a.png"]]]))
        transcript.appendLive(kind: "text", text: "Hel")
        transcript.appendLive(kind: "text", text: "lo")
        transcript.appendLive(kind: "thought", text: "thinking")
        #expect(transcript.liveText == "Hello")

        transcript.apply(event(1, .textChunk, ["text": "Hel"]))
        #expect(transcript.liveText == "lo")
        transcript.apply(event(2, .textChunk, ["text": "lo"]))
        #expect(transcript.liveText.isEmpty)
        // Consecutive chunks are one reply.
        #expect(transcript.items.count == 2)
        #expect(transcript.items[0].content == .user(text: "Hi", attachments: ["a.png"]))
        #expect(transcript.items[1].content == .assistant("Hello"))

        // Text that doesn't match what streamed (a reconnect) clears the live buffer.
        transcript.appendLive(kind: "text", text: "abc")
        transcript.apply(event(3, .textChunk, ["text": "xyz"]))
        #expect(transcript.liveText.isEmpty)
        #expect(transcript.items[1].content == .assistant("Helloxyz"))

        transcript.apply(event(4, .turnEnd, ["stopReason": "end_turn"]))
        #expect(transcript.liveThought.isEmpty)
        #expect(transcript.items.count == 2)
    }

    @Test func ignoresEventsItAlreadyHas() {
        var transcript = TranscriptBuilder()
        let first = transcript.apply(event(5, .info, ["message": "Forked"]))
        let repeated = transcript.apply(event(5, .info, ["message": "Forked"]))
        let older = transcript.apply(event(2, .error, ["message": "old"]))
        #expect(first)
        #expect(!repeated)
        #expect(!older)
        #expect(transcript.items.count == 1)
        #expect(transcript.lastSeq == 5)
    }

    @Test func foldsToolCallsAndPlans() {
        var transcript = TranscriptBuilder()
        transcript.apply(event(0, .userPrompt, ["text": "Fix it"]))
        transcript.apply(event(1, .toolCall, ["toolCallId": "t1", "title": "Read", "kind": "read", "status": "pending"]))
        transcript.updateTool(["toolCallId": "t1", "title": "Read main.swift", "status": "in_progress"])
        guard case let .tool(running) = transcript.items[1].content else {
            Issue.record("expected a tool")
            return
        }
        #expect(running.title == "Read main.swift")
        #expect(running.status == "in_progress")
        transcript.apply(event(2, .toolResult, ["toolCallId": "t1", "status": "completed", "output": "ok",
                                               "locations": ["/p/main.swift"]]))
        #expect(transcript.items.count == 2)
        guard case let .tool(done) = transcript.items[1].content else {
            Issue.record("expected a tool")
            return
        }
        #expect(done.status == "completed")
        #expect(done.output == "ok")
        #expect(done.locations == ["/p/main.swift"])
        #expect(done.kind == "read")

        // A result whose call was never seen still shows.
        transcript.apply(event(3, .toolResult, ["toolCallId": "t9", "title": "Run tests", "status": "failed"]))
        #expect(transcript.items.count == 3)

        transcript.apply(event(4, .plan, ["entries": [["content": "Read", "status": "completed"], ["content": "Fix", "status": "pending"]]]))
        transcript.apply(event(5, .plan, ["entries": [["content": "Read", "status": "completed"], ["content": "Fix", "status": "completed"]]]))
        #expect(transcript.items.count == 4)
        #expect(transcript.items[3].content == .plan([PlanLine(content: "Read", status: "completed"),
                                                      PlanLine(content: "Fix", status: "completed")]))
        // A new turn gets its own plan.
        transcript.apply(event(6, .userPrompt, ["text": "And tests"]))
        transcript.apply(event(7, .plan, ["entries": [["content": "Test", "status": "pending"]]]))
        #expect(transcript.items.count == 6)
    }

    @Test func recordsPermissionAnswers() throws {
        var transcript = TranscriptBuilder()
        let request = PermissionRequest(id: "r1", sessionID: "chat", provider: .claude, project: "app", action: "Edit: a.swift",
                                        options: [PermissionOption(id: "o1", name: "Allow", kind: "allow_once")],
                                        // Whole seconds: the JSON round trip keeps them exactly.
                                        createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        transcript.apply(event(0, .permissionRequest, try JSONValue(encoding: request)))
        guard case let .permission(shown, decision, _) = transcript.items[0].content else {
            Issue.record("expected a request")
            return
        }
        #expect(shown.action == "Edit: a.swift")
        #expect(decision == nil)
        transcript.apply(event(1, .permissionResponse, ["requestId": "r1", "decision": "allow_once", "decidedBy": "user"]))
        #expect(transcript.items[0].content == .permission(request, decision: "allow_once", decidedBy: "user"))
        #expect(transcript.items.count == 1)
    }

    @Test func showsTurnsThatDidNotFinish() {
        var transcript = TranscriptBuilder()
        transcript.appendLive(kind: "text", text: "partial")
        transcript.apply(event(0, .turnEnd, ["stopReason": "cancelled"]))
        transcript.apply(event(1, .error, ["message": "Boom"]))
        transcript.apply(event(2, .turnEnd, ["stopReason": "error"]))
        #expect(transcript.liveText.isEmpty)
        #expect(transcript.items.map(\.content) == [.turnEnd("cancelled"), .error("Boom")])
    }

    @Test func resetsFromASnapshot() {
        var transcript = TranscriptBuilder()
        transcript.apply(event(0, .userPrompt, ["text": "old"]))
        transcript.reset(events: [event(3, .userPrompt, ["text": "Hi"]), event(4, .textChunk, ["text": "Hey"])],
                         liveText: " there", liveThought: "")
        #expect(transcript.items.count == 2)
        #expect(transcript.liveText == " there")
        #expect(transcript.lastSeq == 4)
        // Events that arrived while loading and are already in the snapshot are skipped.
        let alreadyThere = transcript.apply(event(4, .textChunk, ["text": "Hey"]))
        let new = transcript.apply(event(5, .textChunk, ["text": " there"]))
        #expect(!alreadyThere)
        #expect(new)
        #expect(transcript.items[1].content == .assistant("Hey there"))
        #expect(transcript.liveText.isEmpty)
        #expect(transcript.markdown.contains("**You:** Hi"))
    }

    // MARK: Lists

    private func chat(_ title: String, folder: String, provider: AgentProvider = .claude, updated: Date,
                      last: String? = nil) -> ChatSession {
        ChatSession(title: title, provider: provider, workspacePath: folder, lastMessage: last, updatedAt: updated)
    }

    @Test func ranksChatsForSearch() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let older = chat("Old cache notes", folder: "/p/web", updated: now.addingTimeInterval(-500))
        let prefix = chat("Cache layer", folder: "/p/web", updated: now.addingTimeInterval(-900))
        let inside = chat("Fix the cache", folder: "/p/api", updated: now.addingTimeInterval(-100))
        let project = chat("Deploy", folder: "/p/cache-service", updated: now)
        let content = chat("Refactor", folder: "/p/api", updated: now.addingTimeInterval(-50))
        var archived = chat("Cache bug", folder: "/p/web", updated: now)
        archived.archived = true
        let other = chat("Unrelated", folder: "/p/x", updated: now.addingTimeInterval(-10))
        let all = [older, prefix, inside, project, content, archived, other]
        let ranked = ChatGrouping.ranked(all, query: " cache ", contentMatches: [content.id])
        #expect(ranked.map(\.title) == ["Cache layer", "Fix the cache", "Old cache notes", "Deploy", "Refactor", "Cache bug"])
        #expect(ChatGrouping.ranked(all, query: "", limit: 2).map(\.title) == ["Deploy", "Unrelated"])
    }

    @Test func groupsChatsByProjectAndRecency() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let chats = [
            chat("a", folder: "/p/api", updated: now.addingTimeInterval(-60)),
            chat("b", folder: "/p/web", updated: now.addingTimeInterval(-30)),
            chat("c", folder: "/p/api", updated: now.addingTimeInterval(-86_400 * 1)),
            chat("d", folder: "/p/web", updated: now.addingTimeInterval(-86_400 * 3)),
            chat("e", folder: "/p/old", updated: now.addingTimeInterval(-86_400 * 30)),
        ]
        let projects = ChatGrouping.byProject(chats)
        #expect(projects.map(\.title) == ["web", "api", "old"])
        #expect(projects[0].chats.map(\.title) == ["b", "d"])
        #expect(projects[1].chats.map(\.title) == ["a", "c"])

        let recent = ChatGrouping.byRecency(chats, now: now, calendar: calendar)
        #expect(recent.map(\.title) == ["Today", "Yesterday", "Previous 7 Days", "Earlier"])
        #expect(recent[0].chats.map(\.title) == ["b", "a"])
        #expect(recent[3].chats.map(\.title) == ["e"])
    }

    @Test func searchesChats() {
        let found = chat("Fix login", folder: "/p/web-app", provider: .gemini, updated: Date(), last: "Patched the café form")
        #expect(ChatGrouping.matches(found, query: ""))
        #expect(ChatGrouping.matches(found, query: "LOGIN"))
        #expect(ChatGrouping.matches(found, query: "web-app"))
        #expect(ChatGrouping.matches(found, query: "cafe"))
        #expect(ChatGrouping.matches(found, query: "gemini"))
        #expect(!ChatGrouping.matches(found, query: "billing"))
    }

    @Test func countsForTheIsland() {
        #expect(ChatGrouping.countText(running: 2, waiting: 1) == "2 running · 1 waiting")
        #expect(ChatGrouping.countText(running: 0, waiting: 3) == "3 waiting")
        #expect(ChatGrouping.countText(running: 1, waiting: 0) == "1 running")
        #expect(ChatGrouping.countText(running: 0, waiting: 0).isEmpty)
    }

    // MARK: Editors

    @Test func splitsAndJoinsArguments() {
        #expect(HubText.splitArguments("-y @scope/server  --dir \"/My Files\" ''") == ["-y", "@scope/server", "--dir", "/My Files", ""])
        #expect(HubText.splitArguments("  ").isEmpty)
        let args = ["-y", "a b", "say \"hi\"", "", "plain"]
        #expect(HubText.splitArguments(HubText.joinArguments(args)) == args)
    }

    @Test func readsKeyValuePairs() {
        let pairs = HubText.pairs("TOKEN=user.gh, URL = https://x.example/a=b\nbroken, =nokey")
        #expect(pairs == ["TOKEN": "user.gh", "URL": "https://x.example/a=b"])
        #expect(HubText.pairsText(["B": "2", "A": "1"]) == "A=1, B=2")
    }

    @Test func splitsRepliesIntoProseAndCode() {
        let reply = "Here:\n\n```swift\nlet x = 1\n```\nDone."
        #expect(HubText.blocks(reply) == [.prose("Here:"), .code("let x = 1", language: "swift"), .prose("Done.")])
        // While streaming, an unclosed fence still shows as code.
        #expect(HubText.blocks("Run:\n```\nnpm test") == [.prose("Run:"), .code("npm test", language: "")])
        #expect(HubText.blocks("").isEmpty)
    }
}
