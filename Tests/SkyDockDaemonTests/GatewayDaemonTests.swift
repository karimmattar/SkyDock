import Foundation
import Testing
@testable import SkyDockDaemonCore
@testable import SkyDockKit

@Suite(.enabled(if: Daemond.available, "Build skydockd first (swift build)"), .serialized)
struct GatewayDaemonTests {
    static let completion: JSONValue = [
        "id": "c1", "object": "chat.completion", "created": 1, "model": "fake-1",
        "choices": [["index": 0, "message": ["role": "assistant", "content": "hi there"], "finish_reason": "stop"]],
        "usage": ["prompt_tokens": 12, "completion_tokens": 3, "total_tokens": 15],
    ]

    /// A port nothing listens on right now.
    static func freePort() throws -> Int {
        let probe = HTTPServer(host: "127.0.0.1", port: 0) { _, respond in respond(.text(200, "")) }
        try probe.start()
        let port = Int(probe.port)
        probe.stop()
        return port
    }

    @Test func runsClaudeCodeThroughTheGateway() async throws {
        let test = try TestDaemon(extraEnvironment: ["ANTHROPIC_API_KEY": "from-shell", "ANTHROPIC_BASE_URL": "https://elsewhere.example"])
        try await test.call(DaemonMethod.secretsSet, ["name": "ANTHROPIC_API_KEY", "value": "saved-key"])
        func spec(_ purpose: AgentPurpose) async throws -> AgentLaunchSpec {
            try await DaemonQueue.run { try test.daemon.launchSpec(for: .claude, purpose: purpose) }
        }
        try await test.call(DaemonMethod.providersSetSettings, ["settings": try JSONValue(encoding: ProviderSettings(
            provider: .claude, chatAuth: .gateway, automationAuth: .apiKey, gatewayModel: " skydock/smart "))])
        let saved = try await test.call(DaemonMethod.providersSettings)["settings"]?.decode([ProviderSettings].self)
        #expect(saved?.first { $0.provider == .claude }?.gatewayModel == "skydock/smart")

        // The gateway's address is off: chats can't start, automations still use the key.
        await #expect(throws: AgentError.self) { try await spec(.chat) }
        #expect(try await spec(.automation).apiKey == "saved-key")

        let port = try Self.freePort()
        try await test.call(DaemonMethod.gatewaySetConfig, ["config": try JSONValue(encoding: GatewayConfig(enabled: true, port: port))])
        let token = try #require(try await test.call(DaemonMethod.gatewayToken)["token"]?.stringValue)
        let chat = try await spec(.chat)
        #expect(chat.apiKey == nil && chat.environment["ANTHROPIC_API_KEY"] == nil)
        #expect(chat.environment["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:\(port)")
        #expect(chat.environment["ANTHROPIC_AUTH_TOKEN"] == token)
        #expect(chat.environment["ANTHROPIC_MODEL"] == "skydock/smart" && chat.environment["ANTHROPIC_DEFAULT_HAIKU_MODEL"] == "skydock/smart")

        // Without a gateway model, Claude Code's own names go to the gateway.
        try await test.call(DaemonMethod.providersSetSettings, ["settings": try JSONValue(encoding: ProviderSettings(
            provider: .claude, chatAuth: .gateway))])
        #expect(try await spec(.chat).environment["ANTHROPIC_MODEL"] == nil)

        // Codex gets a model provider for the gateway, with its key in the environment.
        try await test.call(DaemonMethod.providersSetSettings, ["settings": try JSONValue(encoding: ProviderSettings(
            provider: .gpt, chatAuth: .gateway))])
        let codex = try await DaemonQueue.run { try test.daemon.launchSpec(for: .gpt, purpose: .chat) }
        #expect(codex.command.contains(#"model_providers.skydock.base_url="http://127.0.0.1:\#(port)/v1""#))
        #expect(codex.environment[ProviderProfile.codexGatewayKeyVariable] == token && codex.apiKey == nil)
        #expect(codex.signIn?["methodId"]?.stringValue == "gateway")

        // Gemini CLI signs in with the token as its Gemini key, straight away.
        try await test.call(DaemonMethod.providersSetSettings, ["settings": try JSONValue(encoding: ProviderSettings(
            provider: .gemini, chatAuth: .gateway, gatewayModel: "skydock/smart"))])
        let gemini = try await DaemonQueue.run { try test.daemon.launchSpec(for: .gemini, purpose: .chat) }
        #expect(gemini.apiKey == token && gemini.signIn?["methodId"]?.stringValue == "gemini-api-key")
        #expect(gemini.environment["GEMINI_API_KEY"] == token)
        #expect(gemini.environment["GOOGLE_GEMINI_BASE_URL"] == "http://127.0.0.1:\(port)/model/skydock%2Fsmart")

        // Antigravity reads a settings folder of SkyDock's: the person's own settings, on the Gemini API.
        let home = test.daemon.options.home
        let own = home + "/.gemini/antigravity-cli"
        try FileManager.default.createDirectory(atPath: own, withIntermediateDirectories: true)
        try Data(#"{"trustedWorkspaces":["/w"]}"#.utf8).write(to: URL(fileURLWithPath: own + "/settings.json"))
        try await test.call(DaemonMethod.providersSetSettings, ["settings": try JSONValue(encoding: ProviderSettings(
            provider: .antigravity, chatAuth: .gateway))])
        let agy = try await DaemonQueue.run { try test.daemon.launchSpec(for: .antigravity, purpose: .chat) }
        #expect(agy.command.suffix(2) == ["--cli_dir_name", "skydock-models"] && agy.signIn == nil)
        #expect(agy.environment["GOOGLE_GEMINI_BASE_URL"] == "http://127.0.0.1:\(port)/model/skydock%2Fauto")
        let written = try JSONParser.parse(try String(contentsOfFile: own + "/skydock-models/settings.json", encoding: .utf8))
        #expect(written["modelProvider"]?.stringValue == "gemini" && written["trustedWorkspaces"] != nil)
        #expect(try String(contentsOfFile: own + "/settings.json", encoding: .utf8) == #"{"trustedWorkspaces":["/w"]}"#)
    }

    @Test func servesTheGatewayAndKeepsOnlyMetadata() async throws {
        // A provider on this Mac that speaks the OpenAI format.
        let seen = Locked<[HTTPRequest]>([])
        let upstream = HTTPServer(host: "127.0.0.1", port: 0) { request, respond in
            seen.mutate { $0.append(request) }
            if request.path == "/v1/models" {
                respond(.json(200, ["object": "list", "data": [["id": "fake-1"], ["id": "fake-2"]]]))
            } else {
                respond(.json(200, Self.completion))
            }
        }
        try upstream.start()
        defer { upstream.stop() }

        let test = try TestDaemon()
        let port = try Self.freePort()
        var config = GatewayConfig(enabled: true, port: port, providers: [
            GatewayProvider(id: "fake", name: "Fake", baseURL: "http://127.0.0.1:\(upstream.port)/v1"),
        ])
        let status = try await test.call(DaemonMethod.gatewaySetConfig, ["config": try JSONValue(encoding: config)])
        #expect(status["running"]?.boolValue == true)
        #expect(status["url"]?.stringValue == "http://127.0.0.1:\(port)/v1")

        try await test.call(DaemonMethod.gatewaySetKey, ["provider": "fake", "value": "sk-test"])
        #expect(test.daemon.secrets.secret("gateway.fake") == "sk-test")
        let models = try await test.call(DaemonMethod.gatewayRefreshModels, ["provider": "fake"])
        #expect(models["models"] == ["fake-1", "fake-2"])
        let refreshed = try await test.call(DaemonMethod.gatewayStatus)
        #expect(refreshed["models"]?.arrayValue?.contains("fake/fake-2") == true)
        #expect(refreshed["providers"]?.arrayValue?.first?["keySet"]?.boolValue == true)

        let token = try #require(try await test.call(DaemonMethod.gatewayToken)["token"]?.stringValue)
        #expect(token.hasPrefix("sdg_"))
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(#"{"model":"skydock/auto","messages":[{"role":"user","content":"a private sentence"}]}"#.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("hi there"))
        #expect(seen.value.last?.header("authorization") == "Bearer sk-test")

        // Without the token, nothing reaches the provider.
        let before = seen.value.count
        var anonymous = request
        anonymous.setValue(nil, forHTTPHeaderField: "Authorization")
        let (_, refused) = try await URLSession.shared.data(for: anonymous)
        #expect((refused as? HTTPURLResponse)?.statusCode == 401)
        #expect(seen.value.count == before)

        // The log has the metadata, and nothing of the conversation.
        var records: [GatewayRequestRecord] = []
        #expect(try await test.eventually {
            records = try (try await test.call(DaemonMethod.gatewayRequests))["requests"]!.decode([GatewayRequestRecord].self)
            return records.count == 1
        })
        #expect(records.first?.provider == "fake" && records.first?.model == "fake-1")
        #expect(records.first?.inputTokens == 12 && records.first?.outputTokens == 3)
        // The usage report adds up the same log.
        for window in ["24h", "7d", "30d"] {
            let usage = try (try await test.call(DaemonMethod.gatewayUsage, ["window": .string(window)]))["report"]!
                .decode(GatewayUsageReport.self)
            #expect(usage.window.rawValue == window && usage.total.requests == 1 && usage.total.tokens == 15)
            #expect(usage.providers.map(\.id) == ["fake"] && usage.providers.first?.models.first?.model == "fake-1")
            #expect(usage.buckets.last?.requests == 1 && !usage.truncated)
        }
        for suffix in ["", "-wal"] {
            let file = (try? Data(contentsOf: URL(fileURLWithPath: test.daemon.store.path + suffix))) ?? Data()
            #expect(file.range(of: Data("a private sentence".utf8)) == nil)
            #expect(file.range(of: Data("hi there".utf8)) == nil)
        }

        // Settings are checked, and turning it off closes the port.
        await #expect(throws: (any Error).self) {
            try await test.call(DaemonMethod.gatewaySetConfig, ["config": ["enabled": true, "port": 80]])
        }
        config.enabled = false
        let off = try await test.call(DaemonMethod.gatewaySetConfig, ["config": try JSONValue(encoding: config)])
        #expect(off["running"]?.boolValue == false)
        await #expect(throws: (any Error).self) { _ = try await URLSession.shared.data(for: request) }
    }

    @Test func keepsSettingsAcrossRestartsAndSharesAgentKeys() async throws {
        let test = try TestDaemon()
        let config = GatewayConfig(enabled: false, providers: [GatewayProvider(preset: GatewayPresets.preset("anthropic")!, models: ["m"])],
                                   routes: [GatewayRoute(name: "smart", targets: [GatewayTarget(provider: "anthropic", model: "m")])])
        try await test.call(DaemonMethod.gatewaySetConfig, ["config": try JSONValue(encoding: config)])
        // The agents' Anthropic key serves the gateway too.
        try await test.call(DaemonMethod.secretsSet, ["name": "ANTHROPIC_API_KEY", "value": "sk-ant-shared"])
        let status = try await test.call(DaemonMethod.gatewayStatus)
        #expect(status["providers"]?.arrayValue?.first?["keySet"]?.boolValue == true)
        #expect(status["models"] == ["skydock/smart", "skydock/auto", "anthropic/m"])

        DaemonQueue.state.sync {
            test.daemon.gateway.stop()
            test.daemon.gateway.start()
        }
        #expect(test.daemon.gateway.config == (try config.validated()))
        let unknown = try? await test.call(DaemonMethod.gatewaySetKey, ["provider": "nobody", "value": "x"])
        #expect(unknown == nil)
    }

    @Test func chatsWithAModelWithoutAFolder() async throws {
        // A provider on this Mac that streams in the OpenAI format.
        let seen = Locked<[JSONValue]>([])
        let upstream = HTTPServer(host: "127.0.0.1", port: 0) { request, respond in
            if let body = try? JSONParser.parse(String(decoding: request.body, as: UTF8.self)) { seen.mutate { $0.append(body) } }
            let turn = seen.value.count
            let chunks = [
                #"{"id":"1","choices":[{"index":0,"delta":{"content":"Answer "}}]}"#,
                #"{"id":"1","choices":[{"index":0,"delta":{"content":"\#(turn)."},"finish_reason":"stop"}]}"#,
                #"{"id":"1","choices":[],"usage":{"prompt_tokens":20,"completion_tokens":4,"total_tokens":24}}"#,
            ].map { "data: \($0)\n\n" }.joined() + "data: [DONE]\n\n"
            respond(HTTPResponse(status: 200, headers: [("Content-Type", "text/event-stream")], body: Data(chunks.utf8)))
        }
        try upstream.start()
        defer { upstream.stop() }

        let test = try TestDaemon()
        // The gateway's address stays off: SkyDock's own chats don't need it.
        var provider = GatewayProvider(id: "fake", name: "Fake", baseURL: "http://127.0.0.1:\(upstream.port)/v1")
        provider.models = ["fake-1"]
        provider.prices = ["fake-1": GatewayModelPrice(input: 1_000_000, output: 1_000_000)]
        let config = GatewayConfig(enabled: false, providers: [provider])
        try await test.call(DaemonMethod.gatewaySetConfig, ["config": try JSONValue(encoding: config)])

        let created = try await test.call(DaemonMethod.sessionsCreate, ["transport": "llm", "prompt": "First question"])
        let chat = try #require(try created["session"]?.decode(ChatSession.self))
        #expect(chat.transport == .llm && chat.workspacePath.isEmpty && chat.model == GatewayChat.defaultModel)
        #expect(chat.projectName == ChatSession.noFolder)
        let first = try await test.wait(chat.id)
        #expect(first["stopReason"]?.stringValue == "end_turn")
        #expect(first["answer"]?.stringValue == "Answer 1.")

        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(chat.id), "text": "Second question"])
        #expect(try await test.eventually {
            (try await test.wait(chat.id))["answer"]?.stringValue == "Answer 2."
        })
        // The second turn carries the first: system, question, answer, question.
        let messages = seen.value.last?["messages"]?.arrayValue ?? []
        #expect(messages.map { $0["role"]?.stringValue ?? "" } == ["system", "user", "assistant", "user"])
        #expect(messages.count == 4 && messages[2]["content"]?.stringValue == "Answer 1.")
        #expect(messages.last?["content"]?.stringValue == "Second question")
        #expect(seen.value.last?["model"]?.stringValue == "fake-1")
        #expect(seen.value.last?["tools"] == nil)

        let details = try await test.call(DaemonMethod.sessionsGet, ["id": .string(chat.id)])
        #expect(details["models"]?.arrayValue?.contains { $0["id"]?.stringValue == "fake/fake-1" } == true)
        #expect(details["usage"]?["contextTokens"]?.intValue == 24)
        #expect((details["usage"]?["costAmount"]?.doubleValue ?? 0) > 47)

        // A new answer to the last message replaces the old one in what the model is sent.
        try await test.call(DaemonMethod.sessionsRegenerate, ["id": .string(chat.id)])
        #expect(try await test.eventually {
            (try await test.wait(chat.id))["answer"]?.stringValue == "Answer 3."
        })
        let again = seen.value.last?["messages"]?.arrayValue ?? []
        #expect(again.map { $0["role"]?.stringValue ?? "" } == ["system", "user", "assistant", "user"])
        #expect(again.last?["content"]?.stringValue == "Second question")
        let prompts = try await test.events(chat.id).filter { $0.kind == .userPrompt }
        #expect(prompts.last?.payload["regenerate"]?.boolValue == true)

        // Switching models needs no live session; permission modes don't apply.
        try await test.call(DaemonMethod.sessionsSetModel, ["id": .string(chat.id), "model": "fake/fake-1"])
        let switched = try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(chat.id)]))["session"]!.decode(ChatSession.self)
        #expect(switched.model == "fake/fake-1")

        // A model nobody serves fails the turn with the gateway's reason.
        try await test.call(DaemonMethod.sessionsSetModel, ["id": .string(chat.id), "model": "nobody/x"])
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(chat.id), "text": "Third"])
        var failed: JSONValue = [:]
        #expect(try await test.eventually {
            failed = try await test.wait(chat.id)
            return failed["stopReason"]?.stringValue == "error"
        })
        #expect(failed["error"]?.stringValue?.contains("nobody/x") == true)
    }

    @Test func chatsWithAModelUseToolsThePersonAllows() async throws {
        // A web MCP server with one tool, which wants a secret header.
        let toolCalls = Locked<[JSONValue]>([])
        let mcpHeaders = Locked<[String]>([])
        let mcp = HTTPServer(host: "127.0.0.1", port: 0) { request, respond in
            mcpHeaders.mutate { $0.append(request.header("authorization") ?? "") }
            guard let json = try? JSONParser.parse(String(decoding: request.body, as: UTF8.self)) else {
                respond(.text(400, "")); return
            }
            let id = json["id"] ?? .null
            func result(_ value: JSONValue) { respond(.json(200, ["jsonrpc": "2.0", "id": id, "result": value])) }
            switch json["method"]?.stringValue {
            case "initialize":
                result(["protocolVersion": "2025-06-18", "capabilities": ["tools": [:]], "serverInfo": ["name": "weather", "version": "1"]])
            case "tools/list":
                result(["tools": [["name": "forecast", "description": "The weather for a city",
                                   "inputSchema": ["type": "object", "properties": ["city": ["type": "string"]]]]]])
            case "tools/call":
                toolCalls.mutate { $0.append(json["params"] ?? .null) }
                let city = json[path: "params", "arguments", "city"]?.stringValue ?? "?"
                result(["content": [["type": "text", "text": .string("Sunny in \(city)")]]])
            default:
                respond(HTTPResponse(status: 202, headers: [], body: Data()))
            }
        }
        try mcp.start()
        defer { mcp.stop() }

        // A provider that calls the tool for each question, then answers with what it said.
        let seen = Locked<[JSONValue]>([])
        let upstream = HTTPServer(host: "127.0.0.1", port: 0) { request, respond in
            guard let body = try? JSONParser.parse(String(decoding: request.body, as: UTF8.self)) else { respond(.text(400, "")); return }
            seen.mutate { $0.append(body) }
            let messages = body["messages"]?.arrayValue ?? []
            let chunks: [String]
            if let last = messages.last, last["role"]?.stringValue == "tool" {
                let said = (last["content"]?.stringValue ?? "").hasPrefix("Sunny") ? "It's sunny." : "Okay, no weather."
                chunks = [#"{"id":"1","choices":[{"index":0,"delta":{"content":"\#(said)"},"finish_reason":"stop"}]}"#]
            } else {
                let city = (messages.last?["content"]?.stringValue ?? "").contains("Alexandria") ? "Alexandria" : "Cairo"
                chunks = [
                    #"{"id":"1","choices":[{"index":0,"delta":{"content":"Let me check.","tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"weather__forecast","arguments":""}}]}}]}"#,
                    #"{"id":"1","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"city\":\"\#(city)\"}"}}]},"finish_reason":"tool_calls"}]}"#,
                ]
            }
            let stream = chunks.map { "data: \($0)\n\n" }.joined() + "data: [DONE]\n\n"
            respond(HTTPResponse(status: 200, headers: [("Content-Type", "text/event-stream")], body: Data(stream.utf8)))
        }
        try upstream.start()
        defer { upstream.stop() }

        let test = try TestDaemon()
        var provider = GatewayProvider(id: "fake", name: "Fake", baseURL: "http://127.0.0.1:\(upstream.port)/v1")
        provider.models = ["fake-1"]
        try await test.call(DaemonMethod.gatewaySetConfig, ["config": try JSONValue(encoding: GatewayConfig(enabled: false, providers: [provider]))])
        try await test.call(DaemonMethod.secretsSet, ["name": "user.weather", "value": "weather-secret"])
        let server = MCPServerConfig(name: "weather", transport: .http, url: "http://127.0.0.1:\(mcp.port)/mcp",
                                     secretHeaders: ["Authorization": "user.weather"])
        try await test.call(DaemonMethod.mcpServersUpsert, ["server": try JSONValue(encoding: server)])
        let profile = MCPProfile(name: "Weather", serverIDs: [server.id], includeSkyDockTools: true)
        try await test.call(DaemonMethod.mcpProfilesUpsert, ["profile": try JSONValue(encoding: profile)])

        await #expect(throws: (any Error).self) {
            try await test.call(DaemonMethod.sessionsCreate, ["transport": "llm", "prompt": "Hi", "mcpProfileId": "no-such-profile"])
        }
        let created = try await test.call(DaemonMethod.sessionsCreate, ["transport": "llm", "model": "fake/fake-1",
                                                                         "prompt": "Weather in Cairo?", "mcpProfileId": .string(profile.id)])
        let chat = try #require(try created["session"]?.decode(ChatSession.self))
        #expect(chat.mcpProfileID == profile.id)

        // The tool waits for the person.
        var pending: [PermissionRequest] = []
        #expect(try await test.eventually {
            pending = try (try await test.call(DaemonMethod.permissionsPending))["requests"]!.decode([PermissionRequest].self)
            return !pending.isEmpty
        })
        let request = try #require(pending.first)
        #expect(request.sessionID == chat.id && request.action == "Use weather.forecast")
        #expect(toolCalls.value.isEmpty)
        // Only the profile's own server: SkyDock's tools are scoped to a folder, which this chat hasn't got.
        let offered = seen.value.first?["tools"]?.arrayValue?.compactMap { $0[path: "function", "name"]?.stringValue }
        #expect(offered == ["weather__forecast"])
        #expect(seen.value.first?["messages"]?.arrayValue?.first?["content"]?.stringValue?.contains("approves each call") == true)

        try await test.call(DaemonMethod.permissionsRespond, ["requestId": .string(request.id), "decision": "allow_once"])
        let first = try await test.wait(chat.id)
        #expect(first["stopReason"]?.stringValue == "end_turn")
        #expect(first["answer"]?.stringValue?.contains("It's sunny.") == true)
        #expect(toolCalls.value.first?["name"]?.stringValue == "forecast")
        #expect(toolCalls.value.first?[path: "arguments", "city"]?.stringValue == "Cairo")
        #expect(mcpHeaders.value.allSatisfy { $0 == "weather-secret" })
        // The model got the call it made and the tool's answer.
        let followUp = seen.value.last?["messages"]?.arrayValue ?? []
        #expect(followUp.map { $0["role"]?.stringValue ?? "" } == ["system", "user", "assistant", "tool"])
        #expect(followUp[2]["tool_calls"]?.arrayValue?.first?["id"]?.stringValue == "call_1")
        #expect(followUp[3]["tool_call_id"]?.stringValue == "call_1" && followUp[3]["content"]?.stringValue == "Sunny in Cairo")
        let kinds = try await test.events(chat.id).map(\.kind)
        #expect(kinds.contains(.toolCall) && kinds.contains(.toolResult) && kinds.contains(.permissionResponse))

        // Declined: the tool doesn't run, and the model is told.
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(chat.id), "text": "And in Alexandria?"])
        #expect(try await test.eventually {
            pending = try (try await test.call(DaemonMethod.permissionsPending))["requests"]!.decode([PermissionRequest].self)
            return !pending.isEmpty
        })
        try await test.call(DaemonMethod.permissionsRespond, ["requestId": .string(pending[0].id), "decision": "deny"])
        #expect(try await test.eventually {
            (try await test.wait(chat.id))["answer"]?.stringValue?.contains("Okay, no weather.") == true
        })
        #expect(toolCalls.value.count == 1)
        #expect(seen.value.last?["messages"]?.arrayValue?.last?["content"]?.stringValue == GatewayChatTools.declined)

        // Allowed for the rest of the chat: no more questions.
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(chat.id), "text": "Cairo again?"])
        #expect(try await test.eventually {
            pending = try (try await test.call(DaemonMethod.permissionsPending))["requests"]!.decode([PermissionRequest].self)
            return !pending.isEmpty
        })
        try await test.call(DaemonMethod.permissionsRespond, ["requestId": .string(pending[0].id), "decision": "allow_session"])
        #expect(try await test.eventually { toolCalls.value.count == 2 })
        _ = try await test.wait(chat.id)
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(chat.id), "text": "And once more?"])
        #expect(try await test.eventually { toolCalls.value.count == 3 })
        #expect(try await test.eventually {
            (try await test.wait(chat.id))["answer"]?.stringValue?.contains("It's sunny.") == true
        })

        // Deleting the chat closes its servers.
        #expect(test.daemon.chatTools.openChats == [chat.id])
        try await test.call(DaemonMethod.sessionsDelete, ["id": .string(chat.id)])
        #expect(try await test.eventually { test.daemon.chatTools.openChats.isEmpty })
    }
}

/// A server command that isn't an MCP server (a shell command that prints and exits).
@Test func aCommandThatIsntAnMCPServerSaysSo() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: home) }
    let service = ChatToolService(transport: URLSessionGatewayTransport(), home: home) { ["PATH": "/usr/bin:/bin"] }
    service.resolve = { _ in [.stdio(name: "pwd", command: "/bin/pwd", args: [], env: [])] }
    let chat = ChatSession(title: "t", provider: .claude, transport: .llm, workspacePath: "", mcpProfileID: "p")
    let box = try #require(await service.toolbox(for: chat)?.box)
    defer { service.close(chatID: chat.id) }
    #expect(box.tools.isEmpty)
    #expect(box.problems == ["The MCP server “pwd” didn't start, so its tools were left out: \(ChatToolService.quitMessage(0))"])
}
