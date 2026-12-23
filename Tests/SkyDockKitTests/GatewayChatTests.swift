import Foundation
import Testing
@testable import SkyDockKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let config = GatewayConfig(enabled: false, providers: [
    GatewayProvider(preset: GatewayPresets.preset("groq")!, models: ["llama-x"]),
    GatewayProvider(preset: GatewayPresets.preset("anthropic")!, models: ["claude-x"]),
    GatewayProvider(preset: GatewayPresets.preset("ollama")!, models: ["qwen"]),
], routes: [
    GatewayRoute(name: "smart", targets: [GatewayTarget(provider: "anthropic", model: "claude-x")]),
])

private func event(_ seq: Int, _ kind: SessionEventKind, _ payload: JSONValue) -> SessionEvent {
    SessionEvent(sessionID: "c", seq: seq, kind: kind, payload: payload)
}

private func sse(_ json: String) -> String { "data: \(json)\n\n" }

@Suite struct GatewayChatTests {
    @Test func namesModelsAndTheirFamilies() {
        #expect(GatewayChat.label(forModel: nil) == "Auto")
        #expect(GatewayChat.label(forModel: "skydock/auto") == "Auto")
        #expect(GatewayChat.label(forModel: "skydock/local") == "Local")
        #expect(GatewayChat.label(forModel: "skydock/smart") == "smart")
        #expect(GatewayChat.label(forModel: "openrouter/meta/llama") == "meta/llama")
        #expect(GatewayChat.label(forModel: "gpt-4o") == "gpt-4o")

        #expect(GatewayChat.family(forModel: "skydock/smart", in: config) == .claude)
        #expect(GatewayChat.family(forModel: "groq/llama-x", in: config) == .gpt)
        #expect(GatewayChat.family(forModel: nil, in: config) == .gpt)
        #expect(GatewayChat.firstProvider(forModel: "skydock/local", in: config)?.id == "ollama")

        let models = GatewayChat.models(config)
        #expect(models.first?.id == "skydock/smart")
        #expect(models.contains { $0.id == "skydock/auto" && $0.name == "Auto" && $0.detail == "SkyDock" })
        #expect(models.contains { $0.id == "groq/llama-x" && $0.name == "llama-x" && $0.detail == "Groq" })

        let chat = ChatSession(title: "t", provider: .gpt, transport: .llm, workspacePath: "", model: "groq/llama-x")
        #expect(chat.agentName == "llama-x")
        #expect(chat.projectName == ChatSession.noFolder)
        #expect(!chat.hasFolder)
        #expect(ChatSession(title: "t", provider: .claude, workspacePath: "/Users/me/app").projectName == "app")
    }

    @Test func rebuildsHistoryFromEvents() {
        let events = [
            event(0, .userPrompt, ["text": "One", "attachments": [["path": "/a/b.png", "name": "b.png"]]]),
            event(1, .thoughtChunk, ["text": "hmm"]),
            event(2, .textChunk, ["text": "First "]),
            event(3, .textChunk, ["text": "answer"]),
            event(4, .turnEnd, ["stopReason": "end_turn"]),
            event(5, .userPrompt, ["text": "Failed one"]),
            event(6, .error, ["message": "nope"]),
            event(7, .turnEnd, ["stopReason": "error"]),
            event(8, .userPrompt, ["text": "Two"]),
            event(9, .textChunk, ["text": "Second"]),
        ]
        let turns = GatewayChat.history(events)
        #expect(turns == [GatewayChat.Turn(user: "One\n\n(Attached: b.png)", assistant: "First answer"),
                          GatewayChat.Turn(user: "Two", assistant: "Second")])
    }

    @Test func buildsMessagesWithinTheLimit() {
        let history = [GatewayChat.Turn(user: String(repeating: "a", count: 50), assistant: String(repeating: "b", count: 50)),
                       GatewayChat.Turn(user: "recent", assistant: "reply")]
        let messages = GatewayChat.messages(system: "sys", history: history, prompt: "Now", limit: 60)
        #expect(messages.count == 4)
        #expect(messages[0]["role"]?.stringValue == "system")
        #expect(messages[1]["content"]?.stringValue == "recent")
        #expect(messages[2]["role"]?.stringValue == "assistant")
        #expect(messages[3]["content"]?.stringValue == "Now")

        let withFiles = GatewayChat.messages(system: nil, history: [], context: "User: earlier", prompt: "Look", attachments: [
            .image(name: "a.png", mimeType: "image/png", data: Data([1, 2, 3])),
            .text(name: "notes.md", content: "# Notes"),
            .skipped(name: "big.zip", reason: "only images and text files are sent to models"),
        ])
        #expect(withFiles.count == 1)
        let parts = withFiles[0]["content"]?.arrayValue ?? []
        #expect(parts.count == 2)
        let text = parts.first?["text"]?.stringValue ?? ""
        #expect(text.hasPrefix("(Earlier in this conversation:)\nUser: earlier\n\n(Now:)\nLook"))
        #expect(text.contains("<file name=\"notes.md\">\n# Notes\n</file>"))
        #expect(text.contains("(Attached but not sent: big.zip (only images and text files are sent to models))"))
        #expect(parts.last?[path: "image_url", "url"]?.stringValue == "data:image/png;base64,AQID")

        let request = GatewayChat.request(model: "skydock/auto", messages: withFiles)
        #expect(request["stream"]?.boolValue == true)
        #expect(request[path: "stream_options", "include_usage"]?.boolValue == true)
        // A limit, so OpenRouter doesn't set aside a model's whole maximum output from the credits.
        #expect(request["max_tokens"]?.intValue == GatewayChat.maxAnswerTokens)
    }

    @Test func readsAttachmentsFromDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gwchat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = folder.appendingPathComponent("a.txt")
        try Data("hello".utf8).write(to: text)
        let image = folder.appendingPathComponent("p.png")
        try Data([0x89, 0x50]).write(to: image)
        let binary = folder.appendingPathComponent("x.bin")
        try Data([0, 1]).write(to: binary)

        #expect(GatewayChat.read(ChatAttachment(path: text.path)) == .text(name: "a.txt", content: "hello"))
        #expect(GatewayChat.read(ChatAttachment(path: image.path)) == .image(name: "p.png", mimeType: "image/png", data: Data([0x89, 0x50])))
        if case .skipped = GatewayChat.read(ChatAttachment(path: binary.path)) {} else { Issue.record("binary sent") }
        if case .skipped = GatewayChat.read(ChatAttachment(path: folder.appendingPathComponent("gone.txt").path)) {} else {
            Issue.record("missing file sent")
        }
    }

    @Test func readsStreamedAnswers() {
        var reader = GatewayChat.StreamReader()
        #expect(reader.read(SSEEvent(data: #"{"choices":[{"delta":{"reasoning_content":"Thinking"}}]}"#)) == [.reasoning("Thinking")])
        #expect(reader.read(SSEEvent(data: #"{"choices":[{"delta":{"content":"Hi"}}]}"#)) == [.text("Hi")])
        #expect(reader.sawText)
        #expect(reader.read(SSEEvent(data: #"{"choices":[{"delta":{},"finish_reason":"length"}]}"#)) == [.finished(reason: "length")])
        #expect(reader.read(SSEEvent(data: #"{"choices":[],"usage":{"prompt_tokens":9,"completion_tokens":2}}"#))
                == [.usage(GatewayUsage(input: 9, output: 2))])
        #expect(reader.read(SSEEvent(data: #"{"error":{"message":"overloaded"}}"#)) == [.failure("overloaded")])
        #expect(!reader.done)
        _ = reader.read(.done)
        #expect(reader.done)
        #expect(GatewayChat.stopReason("length") == "max_tokens")
        #expect(GatewayChat.stopReason("stop") == "end_turn")
        #expect(GatewayChat.errorMessage(status: 429, body: Data(#"{"error":{"message":"All busy"}}"#.utf8)) == "All busy")
        #expect(GatewayChat.errorMessage(status: 500, body: Data()) == "The model's provider answered 500.")
    }

    @Test func saysWhatToDoWhenCreditsRunOut() {
        let openRouter = #"{"error":{"message":"OpenRouter: This request requires more credits. To increase, visit https://openrouter.ai/settings/credits"}}"#
        let message = GatewayChat.errorMessage(status: 402, body: Data(openRouter.utf8))
        #expect(message.hasPrefix("OpenRouter: This request requires more credits."))
        #expect(message.contains("Add credits to that account, or choose another model."))
        #expect(message.contains("“:free”"))
        // Other providers get the advice without OpenRouter's free models.
        let deepSeek = GatewayChat.errorMessage(status: 402, body: Data(#"{"error":{"message":"DeepSeek: Insufficient Balance"}}"#.utf8))
        #expect(deepSeek == "DeepSeek: Insufficient Balance\n\nAdd credits to that account, or choose another model.")
    }

    @Test func callsTheEngineWithoutHTTP() async throws {
        let transport = FakeTransport()
        transport.enqueue("api.groq.com", .answer(status: 200, headers: ["Content-Type": "text/event-stream"], chunks: [
            sse(#"{"id":"1","choices":[{"index":0,"delta":{"content":"Hel"}}]}"#),
            sse(#"{"id":"1","choices":[{"index":0,"delta":{"content":"lo"},"finish_reason":"stop"}]}"#),
            sse(#"{"id":"1","choices":[],"usage":{"prompt_tokens":5,"completion_tokens":2,"total_tokens":7}}"#),
            "data: [DONE]\n\n",
        ]))
        let records = Locked<[GatewayRequestRecord]>([])
        // No token: SkyDock's own chats don't need one.
        let engine = GatewayEngine(transport: transport, limiter: GatewayLimiter(), environment: .init(
            config: { config }, key: { $0.id == "groq" ? "gsk" : nil }, token: { nil },
            record: { record in records.mutate { $0.append(record) } }, port: { 0 }))
        let body = GatewayChat.request(model: "groq/llama-x", messages: GatewayChat.messages(system: nil, history: [], prompt: "Hi"))
        let response = await engine.localChatCompletion(body)
        #expect(response.status == 200)
        #expect(response.headers["x-skydock-provider"] == "groq")
        #expect(response.headers["x-skydock-model"] == "llama-x")
        var parser = SSEStreamParser()
        var reader = GatewayChat.StreamReader()
        var deltas: [GatewayChat.Delta] = []
        for try await piece in response.body {
            for event in try parser.feed(piece) { deltas += reader.read(event) }
        }
        for event in parser.finish() { deltas += reader.read(event) }
        #expect(deltas == [.text("Hel"), .text("lo"), .finished(reason: "stop"), .usage(GatewayUsage(input: 5, output: 2))])
        #expect(reader.done)
        // The request is logged like any other, once the engine has finished it.
        for _ in 0..<100 where records.value.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(records.value.first?.outputTokens == 2)

        let missing = await engine.localChatCompletion(GatewayChat.request(model: "nobody/x", messages: [["role": "user", "content": "x"]]))
        #expect(missing.status == 404)
        var data = Data()
        for try await piece in missing.body { data.append(piece) }
        #expect(GatewayChat.errorMessage(status: missing.status, body: data).contains("nobody/x"))
    }

    @Test func stopsTheProviderWhenTheReaderGoesAway() async throws {
        let transport = FakeTransport()
        let many = (0..<200).map { sse(#"{"choices":[{"index":0,"delta":{"content":"word \#($0) "}}]}"#) }
        transport.enqueue("api.groq.com", .answer(status: 200, chunks: many))
        let engine = GatewayEngine(transport: transport, limiter: GatewayLimiter(), environment: .init(
            config: { config }, key: { _ in "gsk" }, token: { nil }, record: { _ in }, port: { 0 }))
        let response = await engine.localChatCompletion(GatewayChat.request(model: "groq/llama-x",
                                                                            messages: [["role": "user", "content": "x"]]))
        var count = 0
        for try await _ in response.body {
            count += 1
            if count == 2 { break }
        }
        #expect(count == 2)
    }
}

@Suite struct GatewayChatRegenerateTests {
    @Test func aNewAnswerReplacesTheOneBefore() {
        let events = [
            event(0, .userPrompt, ["text": "One"]),
            event(1, .textChunk, ["text": "First"]),
            event(2, .userPrompt, ["text": "Two"]),
            event(3, .textChunk, ["text": "Weak answer"]),
            event(4, .userPrompt, ["text": "Two", "regenerate": true]),
            event(5, .textChunk, ["text": "Better answer"]),
        ]
        #expect(GatewayChat.history(events) == [GatewayChat.Turn(user: "One", assistant: "First"),
                                                 GatewayChat.Turn(user: "Two", assistant: "Better answer")])
        // Trying again after a failure keeps the answer before it.
        let retried = [
            event(0, .userPrompt, ["text": "One"]),
            event(1, .textChunk, ["text": "First"]),
            event(2, .userPrompt, ["text": "Two"]),
            event(3, .error, ["message": "busy"]),
            event(4, .userPrompt, ["text": "Two", "regenerate": true]),
            event(5, .textChunk, ["text": "Answer"]),
        ]
        #expect(GatewayChat.history(retried) == [GatewayChat.Turn(user: "One", assistant: "First"),
                                                  GatewayChat.Turn(user: "Two", assistant: "Answer")])

        // While the new answer is asked for, the model is sent the turns before the one it replaces.
        let asking = Array(events.prefix(5))
        #expect(GatewayChat.history(beforeLastPrompt: asking) == [GatewayChat.Turn(user: "One", assistant: "First")])
        #expect(GatewayChat.history(beforeLastPrompt: Array(retried.prefix(5))) == [GatewayChat.Turn(user: "One", assistant: "First")])
        #expect(GatewayChat.history(beforeLastPrompt: Array(events.prefix(3))) == [GatewayChat.Turn(user: "One", assistant: "First")])

        var builder = TranscriptBuilder()
        builder.reset(events: events, liveText: "", liveThought: "")
        let contents = builder.items.map(\.content)
        #expect(contents.filter { if case .user = $0 { return true } else { return false } }.count == 2)
        #expect(contents.contains(.info(TranscriptBuilder.regeneratedNote)))
    }
}

@Suite struct QuickAskTests {
    @Test func buildsThePromptAroundTheSelection() {
        #expect(QuickAsk.Selection(raw: "  \n ", appName: "Xcode") == nil)
        let selection = QuickAsk.Selection(raw: "let a = 1\nlet b = ```x```\n", appName: "Xcode")!
        #expect(selection.summary == "Selected text from Xcode · 2 lines")
        let prompt = QuickAsk.prompt(question: " Why? ", selection: selection)
        #expect(prompt == "I selected this in Xcode:\n\n````\nlet a = 1\nlet b = ```x```\n````\n\nWhy?")
        #expect(QuickAsk.prompt(question: "Hi", selection: nil) == "Hi")
        #expect(QuickAsk.title(question: "Why does this view controller never deinit?\nMore") == "Why does this view controller never deinit?")
        let long = QuickAsk.Selection(raw: String(repeating: "x", count: QuickAsk.maxSelection + 10), appName: nil)!
        #expect(long.text.count == QuickAsk.maxSelection + 2)
        #expect(long.summary == "Selected text · 2 lines")
        #expect(Preferences().quickAskModel == GatewayChat.defaultModel)
    }

    @Test func followsTheAnswerToTheLastQuestion() {
        let items = [
            TranscriptItem(id: "1", content: .user(text: "First", attachments: [])),
            TranscriptItem(id: "2", content: .assistant("Old answer.")),
            TranscriptItem(id: "3", content: .user(text: "Second", attachments: [])),
            TranscriptItem(id: "4", content: .thought("Thinking")),
            TranscriptItem(id: "5", content: .assistant("Part one."))
        ]
        #expect(QuickAsk.answer(items: items, liveText: "") == QuickAsk.Answer(text: "Part one."))
        #expect(QuickAsk.answer(items: items, liveText: "Part two") == QuickAsk.Answer(text: "Part one.\n\nPart two"))
        #expect(QuickAsk.answer(items: Array(items.prefix(3)), liveText: "  ") == QuickAsk.Answer())
        let failed = items + [TranscriptItem(id: "6", content: .error("No provider answered."))]
        #expect(QuickAsk.answer(items: failed, liveText: "").problem == "No provider answered.")
    }

    @Test func previewsTheAnswerAsOnePlainLine() {
        #expect(QuickAsk.preview("## Short\n\n**Yes**, use `let`.") == "Short Yes, use let.")
        let long = Array(repeating: "word", count: 100).joined(separator: " ")
        let preview = QuickAsk.preview(long, limit: 20)
        #expect(preview == "word word word word…")
        #expect(QuickAsk.preview(String(repeating: "x", count: 30), limit: 10) == String(repeating: "x", count: 10) + "…")
        #expect(QuickAsk.preview("") == "")
    }
}
