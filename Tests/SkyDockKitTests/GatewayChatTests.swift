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
        #expect(GatewayChat.errorMessage(status: 500, body: Data()) == "The gateway answered 500.")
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
