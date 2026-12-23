import Foundation
import Testing
@testable import SkyDockKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession lives here on Linux
#endif

/// The agent hub's protocol code: JSON-RPC, ACP, MCP, A2A, schedules, templates and policies.
@Suite struct ControlPlaneProtocolTests {
    // MARK: JSON-RPC

    @Test func parsesJSONRPCMessages() throws {
        let request = try JSONParser.parse(#"{"jsonrpc":"2.0","id":7,"method":"session/new","params":{"cwd":"/x"}}"#)
        guard case let .request(id, method, params)? = JSONRPCMessage.parse(request) else {
            Issue.record("not a request")
            return
        }
        #expect(id == .int(7))
        #expect(method == "session/new")
        #expect(params?["cwd"]?.stringValue == "/x")
        #expect(JSONRPCMessage.parse(request)?.id == .int(7))

        let notification = try JSONParser.parse(#"{"jsonrpc":"2.0","method":"session/cancel","params":{}}"#)
        guard case .notification? = JSONRPCMessage.parse(notification) else {
            Issue.record("not a notification")
            return
        }
        let error = try JSONParser.parse(#"{"jsonrpc":"2.0","id":"a","error":{"code":-32000,"message":"auth"}}"#)
        guard case let .errorResponse(_, parsed)? = JSONRPCMessage.parse(error) else {
            Issue.record("not an error")
            return
        }
        #expect(parsed.code == JSONRPCError.authRequiredCode)
        #expect(JSONRPCMessage.parse(try JSONParser.parse("[1,2]")) == nil)
    }

    @Test func peersTalkOverPipes() async throws {
        var aToB: [Int32] = [0, 0]
        var bToA: [Int32] = [0, 0]
        #expect(pipe(&aToB) == 0)
        #expect(pipe(&bToA) == 0)
        let a = JSONRPCPeer(readFD: bToA[0], writeFD: aToB[1], label: "a")
        let b = JSONRPCPeer(readFD: aToB[0], writeFD: bToA[1], label: "b")
        let received = Locked<[String]>([])
        b.onRequest = { method, params, reply in
            if method == "add" {
                let sum = (params?["x"]?.intValue ?? 0) + (params?["y"]?.intValue ?? 0)
                reply(.success(["sum": JSONValue(sum)]))
            } else {
                reply(.failure(.methodNotFound(method)))
            }
        }
        b.onNotification = { method, _ in received.mutate { $0.append(method) } }
        a.start()
        b.start()
        defer {
            a.close()
            b.close()
        }

        let result = try await a.call("add", params: ["x": 2, "y": 40], timeout: 5)
        #expect(result["sum"]?.intValue == 42)
        await #expect(throws: JSONRPCError.self) { try await a.call("nope", timeout: 5) }
        a.notify("ping")
        for _ in 0..<50 where received.value.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(received.value == ["ping"])

        // Replies keep working from a blocking caller too.
        let sync = try a.callSync("add", params: ["x": 1, "y": 1], timeout: 5)
        #expect(sync["sum"]?.intValue == 2)
    }

    @Test func pendingCallsFailWhenThePeerCloses() async throws {
        var aToB: [Int32] = [0, 0]
        var bToA: [Int32] = [0, 0]
        #expect(pipe(&aToB) == 0)
        #expect(pipe(&bToA) == 0)
        let a = JSONRPCPeer(readFD: bToA[0], writeFD: aToB[1], label: "a")
        let b = JSONRPCPeer(readFD: aToB[0], writeFD: bToA[1], label: "b")
        b.onRequest = { _, _, _ in }   // never answers
        a.start()
        b.start()
        Task {
            try? await Task.sleep(nanoseconds: 100_000_000)
            b.close()
        }
        await #expect(throws: JSONRPCError.self) { try await a.call("hang", timeout: 10) }
        a.close()
    }

    #if canImport(Darwin)
    /// A command that quits without reading (not an MCP server, say) breaks the pipe. That ends
    /// the connection, not the process: test runners don't ignore SIGPIPE, as skydockd does.
    @Test func writingToAProgramThatQuitClosesTheConnection() async throws {
        var toProgram: [Int32] = [0, 0]
        var fromProgram: [Int32] = [0, 0]
        #expect(pipe(&toProgram) == 0 && pipe(&fromProgram) == 0)
        defer { close(fromProgram[1]) }
        close(toProgram[0])
        let peer = JSONRPCPeer(readFD: fromProgram[0], writeFD: toProgram[1], label: "quit")
        await #expect(throws: JSONRPCError.self) { try await peer.call("initialize", timeout: 5) }
        #expect(peer.isClosed)
    }
    #endif

    // MARK: ACP

    @Test func readsAgentCapabilities() throws {
        let result = try JSONParser.parse("""
        {"protocolVersion":1,"agentInfo":{"name":"claude-agent-acp","version":"0.9.0"},
         "agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true,"embeddedContext":true},
           "mcpCapabilities":{"http":true},"sessionCapabilities":{"resume":{},"fork":{},"delete":{}}},
         "authMethods":[{"id":"claude-ai-login","name":"Log in","type":"terminal"},{"id":"api-key","name":"Key"}]}
        """)
        let info = ACP.AgentInfo(initializeResult: result)
        #expect(info.protocolVersion == 1)
        #expect(info.name == "claude-agent-acp")
        #expect(info.loadSession && info.promptImage && info.promptEmbeddedContext && info.mcpHTTP)
        #expect(!info.mcpSSE && !info.promptAudio)
        #expect(info.canResume && info.canFork && info.canDelete && !info.canClose && !info.canList)
        #expect(info.authMethods.map(\.type) == ["terminal", "agent"])

        let claude = ProviderCatalog.profile(for: .claude)
        #expect(claude.authMethod(from: info.authMethods, hasAPIKey: true) == "api-key")
        #expect(claude.authMethod(from: info.authMethods, hasAPIKey: false) == nil)
        let terminalOnly = info.authMethods.filter { $0.type == "terminal" }
        #expect(claude.authMethod(from: terminalOnly, hasAPIKey: true) == nil)
    }

    @Test func geminiSignsInWithTheKeyInMeta() {
        let gemini = ProviderCatalog.profile(for: .gemini)
        let params = gemini.authenticateParams(methodID: "gemini-api-key", apiKey: "k-123")
        #expect(params[path: "_meta", "api-key"]?.stringValue == "k-123")
        #expect(gemini.environment(apiKey: "k")["GOOGLE_CLOUD_PROJECT"] == "")
        #expect(gemini.environment(apiKey: nil).isEmpty)
        #expect(ProviderCatalog.profile(for: .gpt).environment(apiKey: "o")["CODEX_API_KEY"] == "o")
    }

    @Test func claudeAndCodexRunThroughTheGateway() throws {
        let claude = try #require(ProviderCatalog.profile(for: .claude)
            .gatewayLaunch(origin: "http://127.0.0.1:4141", token: "t", model: "skydock/smart"))
        #expect(claude.environment["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:4141" && claude.environment["ANTHROPIC_AUTH_TOKEN"] == "t")
        #expect(claude.environment["ANTHROPIC_DEFAULT_OPUS_MODEL"] == "skydock/smart" && claude.environment["ANTHROPIC_MODEL"] == "skydock/smart")
        #expect(claude.arguments.isEmpty)
        #expect(ProviderCatalog.profile(for: .claude).gatewayLaunch(origin: "o", token: "t", model: "  ")?.environment["ANTHROPIC_MODEL"] == nil)

        let codex = try #require(ProviderCatalog.profile(for: .gpt)
            .gatewayLaunch(origin: "http://127.0.0.1:4141", token: "t", model: "skydock/fast"))
        #expect(codex.environment == [ProviderProfile.codexGatewayKeyVariable: "t"])
        // The base URL names the model (Codex asks for its own names); Codex signs in to it as a gateway.
        #expect(codex.arguments == [
            "-c", #"model_provider="skydock""#, "-c", #"model_providers.skydock.name="SkyDock gateway""#,
            "-c", #"model_providers.skydock.base_url="http://127.0.0.1:4141/model/skydock%2Ffast/v1""#,
            "-c", #"model_providers.skydock.env_key="SKYDOCK_GATEWAY_KEY""#,
            "-c", #"model_providers.skydock.wire_api="responses""#,
        ])
        #expect(codex.signIn?["methodId"]?.stringValue == "gateway")
        #expect(codex.signIn?[path: "_meta", "gateway", "baseUrl"]?.stringValue == "http://127.0.0.1:4141/model/skydock%2Ffast/v1")
        #expect(codex.signIn?[path: "_meta", "gateway", "headers", "Authorization"]?.stringValue == "Bearer t")
        #expect(ACP.initializeParams(version: "1")[path: "clientCapabilities", "auth", "_meta", "gateway"]?.boolValue == true)
        // Gemini CLI and Antigravity speak the Gemini API: the base URL names the model (Auto when
        // none is picked, since they also call internal models), and the token is their key.
        let gemini = try #require(ProviderCatalog.profile(for: .gemini).gatewayLaunch(origin: "http://127.0.0.1:4141", token: "t", model: nil))
        #expect(gemini.environment["GOOGLE_GEMINI_BASE_URL"] == "http://127.0.0.1:4141/model/skydock%2Fauto")
        #expect(gemini.environment["GEMINI_API_KEY"] == "t" && gemini.apiKey == "t" && gemini.arguments.isEmpty)
        #expect(gemini.signIn?["methodId"]?.stringValue == "gemini-api-key" && gemini.signIn?[path: "_meta", "api-key"]?.stringValue == "t")
        let agy = try #require(ProviderCatalog.profile(for: .antigravity).gatewayLaunch(origin: "o", token: "t", model: "skydock/smart"))
        #expect(agy.environment["GOOGLE_GEMINI_BASE_URL"] == "o/model/skydock%2Fsmart")
        #expect(agy.arguments == ["--cli_dir_name", "skydock-models"] && agy.writesAntigravitySettings)
        let settings = ProviderProfile.antigravitySettings(from: try JSONParser.parse(#"{"trustedWorkspaces":["/w"]}"#))
        #expect(settings["modelProvider"]?.stringValue == "gemini" && settings["trustedWorkspaces"]?.arrayValue?.count == 1)
        #expect(ProviderProfile.antigravitySettings(from: nil) == ["modelProvider": "gemini"])
        #expect(AgentProvider.allCases.allSatisfy { AuthSource.options(for: $0).contains(.gateway) })
        #expect(ProviderCatalog.profile(for: .claude).ownGatewayModelsTitle == "Claude Agent's own models")
        #expect(ProviderCatalog.profile(for: .gemini).ownGatewayModelsTitle.hasPrefix("Auto"))
        // Settings saved before the gateway decode without a gateway model.
        let old = try JSONParser.parse(#"{"provider":"claude","chatAuth":"auto","automationAuth":"api_key"}"#).decode(ProviderSettings.self)
        #expect(old.gatewayModel == nil && !old.usesGateway)
        let routed = ProviderSettings(provider: .claude, chatAuth: .gateway, gatewayModel: "skydock/smart")
        #expect(try JSONValue(encoding: routed).decode(ProviderSettings.self) == routed)
    }

    @Test func normalizesSessionUpdates() throws {
        func update(_ text: String) throws -> ACP.Update { ACP.normalize(update: try JSONParser.parse(text)) }
        #expect(try update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hi"}}"#) == .agentText("Hi"))
        #expect(try update(#"{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Hmm"}}"#) == .thought("Hmm"))
        #expect(try update(#"{"sessionUpdate":"current_mode_update","currentModeId":"plan"}"#) == .modeChanged("plan"))
        #expect(try update(#"{"sessionUpdate":"session_info_update","title":"Fix auth"}"#) == .titleChanged("Fix auth"))
        #expect(try update(#"{"sessionUpdate":"usage_update","used":10}"#) == .usage(ChatUsage(contextTokens: 10)))
        #expect(try update(#"{"sessionUpdate":"usage_update","used":5,"size":200000,"cost":{"amount":0.42,"currency":"USD"}}"#)
            == .usage(ChatUsage(contextTokens: 5, contextSize: 200_000, costAmount: 0.42, costCurrency: "USD")))
        #expect(try update(#"{"sessionUpdate":"config_option_update","configOptions":[{"id":"mode","category":"mode","currentValue":"agent"}]}"#)
            == .configChanged(mode: "agent", model: nil))
        #expect(try update(#"{"sessionUpdate":"config_option_update","configOptions":[{"id":"model","category":"model","currentValue":"sonnet"},{"id":"effort","category":"thought_level","currentValue":"high"}]}"#)
            == .configChanged(mode: nil, model: "sonnet"))
        #expect(try update(#"{"sessionUpdate":"config_option_update","configOptions":[{"id":"effort","category":"thought_level","currentValue":"high"}]}"#)
            == .ignored)

        let tool = try update("""
        {"sessionUpdate":"tool_call_update","toolCallId":"t1","status":"completed","title":"Edit a.swift","kind":"edit",
         "locations":[{"path":"/w/a.swift","line":3}],
         "content":[{"type":"content","content":{"type":"text","text":"done"}},{"type":"diff","path":"/w/a.swift","newText":"x"}]}
        """)
        guard case let .toolCallUpdate(call) = tool else {
            Issue.record("not a tool update")
            return
        }
        #expect(call.id == "t1" && call.status == "completed" && call.kind == "edit")
        #expect(call.locations == ["/w/a.swift:3"])
        #expect(call.output == "done")
        #expect(call.diffPaths == ["/w/a.swift"])

        guard case let .plan(entries) = try update(#"{"sessionUpdate":"plan","entries":[{"content":"Read","status":"completed"}]}"#) else {
            Issue.record("not a plan")
            return
        }
        #expect(entries.first?.content == "Read" && entries.first?.priority == "medium")
    }

    @Test func summarizesPermissionRequests() throws {
        let run = ACP.permissionSummary(toolCall: try JSONParser.parse(#"{"kind":"execute","rawInput":{"command":"pytest tests/auth"}}"#))
        #expect(run.action == "Run: pytest tests/auth")
        let edit = ACP.permissionSummary(toolCall: try JSONParser.parse(#"{"kind":"edit","rawInput":{"file_path":"/w/src/auth.py"}}"#))
        #expect(edit.action == "Edit: auth.py")
        let gemini = ACP.permissionSummary(toolCall: try JSONParser.parse("""
        {"title":"create_issue","kind":"other","_meta":{"gemini-cli":{"mcp":{"serverName":"github","toolName":"create_issue"}}}}
        """))
        #expect(gemini.action == "Use github.create_issue")
        let codex = ACP.permissionSummary(toolCall: try JSONParser.parse(#"{"kind":"execute","rawInput":{"command":["git","status"]}}"#))
        #expect(codex.action == "Run: git status")
        #expect(ACP.permissionSummary(toolCall: [:]).action == "Use a tool")
        let plan = ACP.permissionSummary(toolCall: try JSONParser.parse(
            ##"{"kind":"switch_mode","title":"Approve Plan","rawInput":{"plan":"# Add subtract\n\n## Context\n- calc.py has add only"}}"##))
        #expect(plan.action == "Approve Plan")
        #expect(plan.detail == "Add subtract Context calc.py has add only")

        let options = ACP.permissionOptions(try JSONParser.parse("""
        {"options":[{"optionId":"a","name":"Allow","kind":"allow_once"},{"optionId":"r","name":"Reject","kind":"reject_once"}]}
        """))
        let request = PermissionRequest(sessionID: "s", provider: .claude, project: "p", action: "x", options: options)
        #expect(request.option(for: .allowOnce)?.id == "a")
        #expect(request.option(for: .allowSession)?.id == "a")    // no "always": falls back to once
        #expect(request.option(for: .deny)?.id == "r")
        #expect(ACP.permissionResponse(optionID: "a")[path: "outcome", "optionId"]?.stringValue == "a")
        #expect(ACP.permissionResponse(optionID: nil)[path: "outcome", "outcome"]?.stringValue == "cancelled")
    }

    @Test func extractsWhatAToolCallTouches() throws {
        let codex = ACP.toolFacts(toolCall: try JSONParser.parse(#"{"rawInput":{"command":["bash","-lc","npm test"]}}"#))
        #expect(codex.command == "npm test")
        let edit = ACP.toolFacts(toolCall: try JSONParser.parse(#"{"rawInput":{"file_path":"/w/a"},"locations":[{"path":"/w/a"},{"path":"/w/b"}]}"#))
        #expect(edit.paths == ["/w/a", "/w/b"])
    }

    @Test func readsSessionSetupModes() throws {
        let classic = ACP.SessionSetup(result: try JSONParser.parse("""
        {"sessionId":"s1","modes":{"currentModeId":"default","availableModes":[{"id":"default","name":"Default"},{"id":"bypassPermissions","name":"Bypass"}]}}
        """), unrestricted: ["bypassPermissions"])
        #expect(classic.sessionID == "s1" && classic.currentModeID == "default")
        #expect(classic.modes.map(\.isUnrestricted) == [false, true])
        #expect(classic.modeConfigOptionID == nil)

        let options = ACP.SessionSetup(result: try JSONParser.parse("""
        {"sessionId":"s2","configOptions":[{"id":"mode","category":"mode","currentValue":"read-only",
          "options":[{"value":"read-only","name":"Read only"},{"value":"agent","name":"Agent"}]}]}
        """))
        #expect(options.modeConfigOptionID == "mode")
        #expect(options.modes.map(\.id) == ["read-only", "agent"])
        #expect(options.currentModeID == "read-only")
        #expect(options.models.isEmpty && options.modelConfigOptionID == nil)
    }

    @Test func readsSessionSetupModels() throws {
        // Codex: a "model" config option (which lists the configured model) and the older `models`.
        let codex = ACP.SessionSetup(result: try JSONParser.parse("""
        {"sessionId":"c1","models":{"currentModelId":"big[medium]","availableModels":[{"modelId":"small[low]","name":"Small (low)"}]},
         "configOptions":[{"id":"model","name":"Model","category":"model","type":"select","currentValue":"big",
           "options":[{"value":"big","name":"Big","description":null},{"value":"small","name":"Small","description":"Fast"}]},
          {"id":"mode","category":"mode","type":"select","currentValue":"agent","options":[{"value":"agent","name":"Agent"}]}]}
        """))
        #expect(codex.modelConfigOptionID == "model")
        #expect(codex.models.map(\.id) == ["big", "small"])
        #expect(codex.models.last?.detail == "Fast" && codex.models.first?.detail == nil)
        #expect(codex.currentModelID == "big")
        #expect(codex.currentModeID == "agent")

        // Older agents: only `models`, picked with session/set_model.
        let older = ACP.SessionSetup(result: try JSONParser.parse("""
        {"sessionId":"o1","models":{"currentModelId":"m2","availableModels":[{"modelId":"m1","name":"One","description":"First"},{"modelId":"m2","name":"Two"}]}}
        """))
        #expect(older.modelConfigOptionID == nil)
        #expect(older.models == [AgentModelInfo(id: "m1", name: "One", detail: "First"), AgentModelInfo(id: "m2", name: "Two")])
        #expect(older.currentModelID == "m2")

        // Grouped options are flattened; an option without a category but with id "model" counts.
        let grouped = ACP.SessionSetup(result: try JSONParser.parse("""
        {"sessionId":"g1","configOptions":[{"id":"model","type":"select","currentValue":"b",
          "options":[{"group":"fast","name":"Fast","options":[{"value":"a","name":"A"}]},{"group":"smart","name":"Smart","options":[{"value":"b","name":"B"}]}]}]}
        """))
        #expect(grouped.models.map(\.id) == ["a", "b"] && grouped.currentModelID == "b")
        #expect(AgentModelInfo.name(of: "b", in: grouped.models) == "B")
        #expect(AgentModelInfo.name(of: "zzz", in: grouped.models) == "zzz")
    }

    @Test func chatsFromOlderBuildsDecode() throws {
        let chat = try JSONParser.parse("""
        {"id":"x1","title":"Old","provider":"claude","transport":"acp","workspacePath":"/w","status":"idle","origin":"user",
         "archived":false,"createdAt":1700000000,"updatedAt":1700000000}
        """).decode(ChatSession.self)
        #expect(chat.model == nil && chat.customTitle == false && chat.title == "Old")
        var named = chat
        named.model = "sonnet"
        named.customTitle = true
        let back = try JSONValue(encoding: named).decode(ChatSession.self)
        #expect(back.model == "sonnet" && back.customTitle)

        let status = try JSONParser.parse(#"{"provider":"gpt","state":"ready","installHint":"npm i"}"#).decode(ProviderStatus.self)
        #expect(status.models.isEmpty && status.currentModel == nil && status.command.isEmpty)
    }

    @Test func injectsOnlyServersTheAgentTakes() {
        let servers: [ACP.ResolvedMCPServer] = [
            .stdio(name: "fs", command: "/usr/local/bin/mcp-fs", args: ["--root", "/w"], env: [("TOKEN", "t")]),
            .http(name: "skydock", url: "http://127.0.0.1:1/mcp", headers: [("Authorization", "Bearer x")]),
        ]
        var agent = ACP.AgentInfo()
        let stdioOnly = ACP.mcpServersJSON(servers, agent: agent).arrayValue ?? []
        #expect(stdioOnly.count == 1)
        #expect(stdioOnly.first?["type"] == nil)            // ACP v1 stdio entries carry no type
        #expect(stdioOnly.first?["env"]?.arrayValue?.first?["name"]?.stringValue == "TOKEN")
        agent.mcpHTTP = true
        let both = ACP.mcpServersJSON(servers, agent: agent).arrayValue ?? []
        #expect(both.count == 2)
        #expect(both.last?["type"]?.stringValue == "http")
        #expect(both.last?["headers"]?.arrayValue?.first?["value"]?.stringValue == "Bearer x")
    }

    // MARK: Policies

    @Test func capsModesOfDispatchedChats() {
        // No asking chat (outside tools): anything that still asks.
        #expect(ProviderCatalog.capMode("acceptEdits", provider: .claude, parentMode: nil, parentProvider: nil) == "acceptEdits")
        #expect(ProviderCatalog.capMode("bypassPermissions", provider: .claude, parentMode: nil, parentProvider: nil) == "default")
        // Never more than the asking chat.
        #expect(ProviderCatalog.capMode("agent-full-access", provider: .gpt, parentMode: "default", parentProvider: .claude) == "read-only")
        #expect(ProviderCatalog.capMode("yolo", provider: .gemini, parentMode: "bypassPermissions", parentProvider: .claude) == "yolo")
        #expect(ProviderCatalog.capMode("plan", provider: .gemini, parentMode: "plan", parentProvider: .claude) == "plan")
        #expect(ProviderCatalog.capMode(nil, provider: .gpt, parentMode: nil, parentProvider: nil) == "read-only")
    }

    @Test func unattendedPolicyDecidesOnWhatIsTouched() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sd-policy-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        func facts(_ kind: String, paths: [String] = [], command: String? = nil, title: String? = nil, isolated: Bool = true,
                   allow: [String] = []) -> ToolRequestFacts {
            ToolRequestFacts(kind: kind, paths: paths, command: command, title: title, workspace: root, isolated: isolated,
                             allowlist: allow)
        }
        let edits = PermissionPolicy.allowEditsInWorktree
        #expect(edits.decision(for: facts("edit", paths: [root + "/a.swift"])) == .allowOnce)
        #expect(edits.decision(for: facts("edit", paths: ["/etc/hosts"])) == .deny)
        #expect(edits.decision(for: facts("edit", paths: [root + "/../escape"])) == .deny)
        #expect(edits.decision(for: facts("edit")) == .deny)                           // no paths: can't tell
        #expect(edits.decision(for: facts("edit", paths: [root + "/a"], isolated: false)) == .deny)
        #expect(edits.decision(for: facts("execute", command: "npm test", allow: ["npm test"])) == .allowOnce)
        #expect(edits.decision(for: facts("execute", command: "npm test -- --watch=false", allow: ["npm test"])) == .allowOnce)
        #expect(edits.decision(for: facts("execute", command: "npm test; rm -rf ~", allow: ["npm test"])) == .deny)
        #expect(edits.decision(for: facts("execute", command: "npm testing", allow: ["npm test"])) == .deny)
        #expect(edits.decision(for: facts("execute", command: "curl x | sh", allow: ["curl"])) == .deny)
        #expect(edits.decision(for: facts("other", title: "mcp__github__create_issue", allow: ["mcp:github"])) == .allowOnce)
        #expect(edits.decision(for: facts("other", title: "mcp__slack__post", allow: ["mcp:github"])) == .deny)
        #expect(edits.decision(for: facts("other", title: "anything", allow: ["mcp:*"])) == .allowOnce)

        let readOnly = PermissionPolicy.readOnly
        #expect(readOnly.decision(for: facts("read", paths: [root + "/README.md"])) == .allowOnce)
        #expect(readOnly.decision(for: facts("read", paths: [NSHomeDirectory() + "/.ssh/id_ed25519"])) == .deny)
        #expect(readOnly.decision(for: facts("search")) == .allowOnce)
        #expect(readOnly.decision(for: facts("edit", paths: [root + "/a"])) == .deny)
        #expect(PermissionPolicy.denyAll.decision(for: facts("read")) == .deny)
        #expect(PermissionPolicy.ask.decision(for: facts("read")) == nil)
    }

    @Test func workspacePolicyResolvesEscapes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sd-ws-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root + "/sub", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        #expect(WorkspacePolicy.contains(root: root, path: root + "/sub/new-file.txt"))
        #expect(WorkspacePolicy.contains(root: root, path: root))
        #expect(!WorkspacePolicy.contains(root: root, path: root + "/new/../../outside"))
        #expect(!WorkspacePolicy.contains(root: root, path: root + "-sibling/file"))
        #expect(!WorkspacePolicy.contains(root: root, path: "relative/path"))
        // A link inside the folder that points outside doesn't count as inside.
        try FileManager.default.createSymbolicLink(atPath: root + "/link", withDestinationPath: "/tmp")
        #expect(!WorkspacePolicy.contains(root: root, path: root + "/link/x"))
        #expect(WorkspacePolicy.slug("Nightly Review: API!") == "nightly-review-api")
        #expect(WorkspacePolicy.slug("???") == "run")
    }

    // MARK: Schedules and templates

    @Test func parsesCronSchedules() throws {
        #expect(throws: CronSchedule.ParseError.self) { try CronSchedule("61 * * * *") }
        #expect(throws: CronSchedule.ParseError.self) { try CronSchedule("* * *") }
        #expect(throws: CronSchedule.ParseError.self) { try CronSchedule("*/0 * * * *") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func date(_ text: String) -> Date {
            let formatter = ISO8601DateFormatter()
            return formatter.date(from: text)!
        }
        let weekdays = try CronSchedule("0 9 * * 1-5")
        // Friday 2026-12-11 10:00 → Monday 09:00.
        #expect(weekdays.nextFire(after: date("2026-12-11T10:00:00Z"), calendar: calendar) == date("2026-12-14T09:00:00Z"))
        let every15 = try CronSchedule("*/15 * * * *")
        #expect(every15.nextFire(after: date("2026-12-15T10:07:30Z"), calendar: calendar) == date("2026-12-15T10:15:00Z"))
        #expect(every15.nextFire(after: date("2026-12-15T10:15:00Z"), calendar: calendar) == date("2026-12-15T10:30:00Z"))
        let named = try CronSchedule("30 8 * jan,jul mon")
        #expect(named.nextFire(after: date("2026-12-15T00:00:00Z"), calendar: calendar) == date("2027-01-04T08:30:00Z"))
        let daily = try CronSchedule("@daily")
        #expect(daily.nextFire(after: date("2026-12-15T23:59:59Z"), calendar: calendar) == date("2026-12-16T00:00:00Z"))
        // Day of month OR day of week when both are restricted (Vixie cron).
        let either = try CronSchedule("0 0 1 * 1")
        #expect(either.nextFire(after: date("2026-12-15T00:00:00Z"), calendar: calendar) == date("2026-12-21T00:00:00Z"))
    }

    @Test func describesCommonSchedules() throws {
        let uk = Locale(identifier: "en_GB")
        func summary(_ expression: String) throws -> String? { try CronSchedule(expression).summary(locale: uk) }
        #expect(try summary("0 9 * * 1-5") == "Weekdays at 09:00")
        #expect(try summary("30 18 * * *") == "Every day at 18:30")
        #expect(try summary("@daily") == "Every day at 00:00")
        #expect(try summary("0 10 * * sat,sun") == "Weekends at 10:00")
        #expect(try summary("0 8 * * 1") == "Mondays at 08:00")
        #expect(try summary("0 8 * * 0,3,5") == "Wednesdays, Fridays and Sundays at 08:00")
        #expect(try summary("0 0 1 * *") == "Monthly on day 1 at 00:00")
        #expect(try summary("*/15 * * * *") == "Every 15 minutes")
        #expect(try summary("0 * * * *") == "Every hour")
        #expect(try summary("5 * * * *") == "Every hour at :05")
        #expect(try summary("* * * * *") == "Every minute")
        // Unusual schedules keep their expression.
        #expect(try summary("0 9 * jan *") == nil)
        #expect(try summary("0 9-17 * * 1-5") == nil)
        #expect(try summary("0 0 1 * 1") == nil)
        #expect(try summary("0,20,45 * * * *") == nil)
        let us = try CronSchedule("0 18 * * 1-5").summary(locale: Locale(identifier: "en_US"))
        #expect(us?.hasPrefix("Weekdays at 6:00") == true)
    }

    @Test func rendersPromptTemplatesInOnePass() {
        let values = PromptTemplate.standardValues(now: Date(timeIntervalSince1970: 0), workspace: "/w/api", automation: "Review",
                                                   trigger: "cron", input: "{{workspace}}", changedFiles: ["a", "b"],
                                                   timeZone: TimeZone(identifier: "UTC")!)
        let text = PromptTemplate.render("{{ project }} on {{date}} ({{trigger}}): {{input}} {{unknown}}\n{{changed_files}}",
                                         values: values)
        #expect(text == "api on 1970-01-01 (cron): {{workspace}} {{unknown}}\na\nb")
        #expect(PromptTemplate.render("open {{ never closed", values: values) == "open {{ never closed")
    }

    @Test func mergesTheLoginEnvironment() {
        let output = Data("noise from rc files\n".utf8) + Data((LoginEnvironment.marker + "\0").utf8)
            + Data("PATH=/opt/homebrew/bin:/usr/bin\0SHLVL=2\0FOO=a=b\0CLAUDECODE=1\0".utf8)
        let captured = LoginEnvironment.parse(output)
        #expect(captured?["FOO"] == "a=b")
        let merged = LoginEnvironment.merge(captured: captured, current: ["PATH": "/usr/bin"], home: "/Users/x",
                                            pinnedBin: "/Users/x/.skydock/bin")
        #expect(merged["SHLVL"] == nil && merged["CLAUDECODE"] == nil)
        let path = merged["PATH"]!.split(separator: ":").map(String.init)
        #expect(path.first == "/Users/x/.skydock/bin")
        #expect(path.filter { $0 == "/usr/bin" }.count == 1)
        #expect(path.contains("/Users/x/.local/bin"))
        #expect(LoginEnvironment.parse(Data("no marker".utf8)) == nil)
        #expect(LoginEnvironment.resolve("tool", path: "/a:/b", isExecutable: { $0 == "/b/tool" }) == "/b/tool")
        #expect(LoginEnvironment.resolve("rel/tool", path: "/a", isExecutable: { _ in true }) == nil)
        #expect(LoginEnvironment.captureArguments(shell: "/bin/zsh", interactive: true).contains("-ilc"))
    }

    // MARK: Models

    @Test func decodesRecordsWithDefaults() throws {
        let automation = try JSONParser.parse(#"{"name":"Lint","provider":"gemini","promptTemplate":"lint {{project}}","workspacePath":"/w"}"#)
            .decode(Automation.self)
        #expect(!automation.id.isEmpty)
        #expect(automation.trigger == .manual && automation.isolation == .worktree && automation.permissionPolicy == .readOnly)
        #expect(automation.allowedTools.isEmpty && automation.timeoutSeconds == 900 && automation.enabled)
        #expect(automation.validationError() == nil)
        var bad = automation
        bad.permissionPolicy = .allowEditsInWorktree
        bad.isolation = .none
        #expect(bad.validationError() != nil)
        bad = automation
        bad.trigger = .cron
        bad.triggerConfig = ["expression": "nope"]
        #expect(bad.validationError() != nil)

        let server = try JSONParser.parse(#"{"name":"github","transport":"http","url":"https://api.example.com/mcp"}"#)
            .decode(MCPServerConfig.self)
        #expect(server.validationError() == nil && server.enabled)
        #expect(MCPServerConfig(name: "bad name!", transport: .stdio, command: "x").validationError() != nil)
        #expect(MCPServerConfig(name: "local", transport: .stdio).validationError() != nil)

        // What's encoded decodes to the same thing.
        var fixed = automation
        fixed.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        fixed.updatedAt = fixed.createdAt
        fixed.allowedTools = ["npm test", "mcp:github"]
        let round = try JSONValue(encoding: fixed).decode(Automation.self)
        #expect(round == fixed)
        #expect(ChatSession.title(fromPrompt: "  Fix the login bug\nsecond line") == "Fix the login bug")
        #expect(ChatSession.title(fromPrompt: "   ") == "New chat")
        #expect(AgentProvider(loose: "OpenAI") == .gpt && AgentProvider(loose: "google") == .gemini)
    }

    // MARK: A2A

    @Test func readsAgentCardsOfBothVersions() throws {
        let cardURL = URL(string: "https://agents.example.com/.well-known/agent-card.json")!
        let v1 = A2A.parseCard(try JSONParser.parse("""
        {"name":"Reviewer","supportedInterfaces":[{"url":"https://agents.example.com/grpc","protocolBinding":"GRPC"},
          {"url":"/a2a","protocolBinding":"JSONRPC","protocolVersion":"1.0"}],
         "capabilities":{"streaming":true},"skills":[{"id":"review","name":"Code review"}]}
        """), cardURL: cardURL)
        #expect(v1?.endpointURL == "https://agents.example.com/a2a")
        #expect(v1?.dialect == .v1 && v1?.streaming == true && v1?.skills.first?.name == "Code review")

        let v03 = A2A.parseCard(try JSONParser.parse(#"{"name":"Old","url":"https://old.example.com/rpc","protocolVersion":"0.3.0"}"#),
                                cardURL: cardURL)
        #expect(v03?.dialect == .v03 && v03?.endpointURL == "https://old.example.com/rpc")
        #expect(A2A.parseCard(try JSONParser.parse(#"{"name":"No endpoint"}"#), cardURL: cardURL) == nil)
        #expect(A2A.cardURLs(for: "https://x.example.com/").map(\.absoluteString)
            == ["https://x.example.com/.well-known/agent-card.json", "https://x.example.com/.well-known/agent.json"])
        #expect(A2A.cardURLs(for: "file:///etc/passwd").isEmpty)
        #expect(A2A.Dialect.v1.headers.contains { $0.0 == "A2A-Version" && $0.1 == "1.0" })
    }

    @Test func readsTaskEventsOfBothVersions() throws {
        guard case let .task(task)? = A2A.parseEvent(try JSONParser.parse("""
        {"task":{"id":"t1","contextId":"c1","status":{"state":"TASK_STATE_INPUT_REQUIRED","message":{"role":"ROLE_AGENT","parts":[{"text":"Which branch?"}]}},
          "artifacts":[{"artifactId":"a","parts":[{"text":"partial"}]}]}}
        """)) else {
            Issue.record("not a task")
            return
        }
        #expect(task.state == .inputRequired && task.state.isInterrupted && !task.state.isTerminal)
        #expect(task.statusText == "Which branch?" && task.artifacts.first?.text == "partial")

        guard case let .status(_, _, state, _)? = A2A.parseEvent(try JSONParser.parse("""
        {"kind":"status-update","taskId":"t1","status":{"state":"completed"}}
        """)) else {
            Issue.record("not a status")
            return
        }
        #expect(state == .completed)
        guard case let .message(text, _, _)? = A2A.parseEvent(try JSONParser.parse("""
        {"kind":"message","role":"agent","parts":[{"kind":"text","text":"Hello"}]}
        """)) else {
            Issue.record("not a message")
            return
        }
        #expect(text == "Hello")
        #expect(A2A.TaskState(raw: "cancelled") == .canceled)
        #expect(A2A.TaskState.authRequired.wireValue(.v1) == "TASK_STATE_AUTH_REQUIRED")

        let task03 = A2A.taskJSON(id: "r", contextID: "c", state: .completed, message: nil, artifactText: "done", dialect: .v03)
        #expect(task03["kind"]?.stringValue == "task")
        #expect(task03[path: "status", "state"]?.stringValue == "completed")
    }

    @Test func readsServerSentEvents() {
        var parser = SSEParser()
        #expect(parser.feed(": keep-alive") == nil)
        #expect(parser.feed("data: {\"a\":") == nil)
        #expect(parser.feed("data: 1}") == nil)
        #expect(parser.feed("") == "{\"a\":\n1}")
        #expect(parser.feed("") == nil)
        #expect(parser.feed("data:x") == nil)
        #expect(parser.finish() == "x")
    }
}

/// SkyDock's own MCP server, through its handler and over real HTTP.
@Suite struct SkyDockMCPTests {
    final class Backend: SkyDockMCPBackend, @unchecked Sendable {
        let calls = Locked<[(String, MCPCaller)]>([])
        func callTool(_ name: String, arguments: JSONValue, caller: MCPCaller) async -> MCPToolOutput {
            calls.mutate { $0.append((name, caller)) }
            return MCPToolOutput(text: "ok \(name)", structured: ["echo": arguments])
        }
    }

    @Test func answersBothProtocolEras() async throws {
        let backend = Backend()
        let caller = MCPCaller(chatID: "c1", transport: "http")
        let initialize = await SkyDockMCP.handle(try JSONParser.parse("""
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}
        """), caller: caller, backend: backend, appVersion: "9")
        #expect(initialize?[path: "result", "protocolVersion"]?.stringValue == "2025-06-18")
        #expect(initialize?[path: "result", "serverInfo", "name"]?.stringValue == "skydock")

        let discover = await SkyDockMCP.handle(try JSONParser.parse(#"{"jsonrpc":"2.0","id":2,"method":"server/discover"}"#),
                                               caller: caller, backend: backend, appVersion: "9")
        #expect(discover?[path: "result", "supportedVersions"]?.stringArrayValue?.first == SkyDockMCP.currentVersion)

        let list = await SkyDockMCP.handle(try JSONParser.parse(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#),
                                           caller: caller, backend: backend, appVersion: "9")
        let tools = list?[path: "result", "tools"]?.arrayValue ?? []
        #expect(tools.count == SkyDockMCP.tools.count)
        let delete = tools.first { $0["name"]?.stringValue == "skydock_delete_chat" }
        #expect(delete?[path: "annotations", "destructiveHint"]?.boolValue == true)

        let missing = await SkyDockMCP.handle(try JSONParser.parse("""
        {"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"skydock_get_chat","arguments":{}}}
        """), caller: caller, backend: backend, appVersion: "9")
        #expect(missing?[path: "result", "isError"]?.boolValue == true || missing?["error"] != nil)
        #expect(backend.calls.value.isEmpty)

        let call = await SkyDockMCP.handle(try JSONParser.parse("""
        {"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"skydock_get_chat","arguments":{"chat_id":"x"}}}
        """), caller: caller, backend: backend, appVersion: "9")
        #expect(call?[path: "result", "content"]?.arrayValue?.first?["text"]?.stringValue == "ok skydock_get_chat")
        #expect(call?[path: "result", "structuredContent", "echo", "chat_id"]?.stringValue == "x")
        #expect(backend.calls.value.first?.1.chatID == "c1")

        // A backend without resources lists none and reads none.
        let resources = await SkyDockMCP.handle(try JSONParser.parse(#"{"jsonrpc":"2.0","id":6,"method":"resources/list"}"#),
                                                caller: caller, backend: backend, appVersion: "9")
        #expect(resources?[path: "result", "resources"]?.arrayValue?.isEmpty == true)
        let read = await SkyDockMCP.handle(try JSONParser.parse("""
        {"jsonrpc":"2.0","id":7,"method":"resources/read","params":{"uri":"skydock://workspace/pinned"}}
        """), caller: caller, backend: backend, appVersion: "9")
        #expect(read?[path: "error", "code"]?.intValue == -32002)
        let unknown = await SkyDockMCP.handle(try JSONParser.parse(#"{"jsonrpc":"2.0","id":8,"method":"prompts/list"}"#),
                                              caller: caller, backend: backend, appVersion: "9")
        #expect(unknown?[path: "error", "code"]?.intValue == JSONRPCError.methodNotFoundCode)
        #expect(await SkyDockMCP.handle(try JSONParser.parse(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#),
                                        caller: caller, backend: backend, appVersion: "9") == nil)
    }

    @Test func guardsTheHTTPEndpoint() async throws {
        let backend = Backend()
        let token = "secret-token-1234567890"
        let server = HTTPServer(host: "127.0.0.1", port: 0) { request, respond in
            Task {
                respond(await MCPHTTPEndpoint.handle(request, port: 0, authenticate: { $0 == token ? MCPCaller(chatID: nil, transport: "http") : nil },
                                                     backend: backend, appVersion: "9"))
            }
        }
        try server.start()
        defer { server.stop() }
        let url = URL(string: "http://127.0.0.1:\(server.port)/mcp")!

        func post(_ body: String, headers: [String: String] = [:], bearer: String? = token) async throws -> (Int, JSONValue?) {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, try? JSONParser.parse(String(decoding: data, as: UTF8.self)))
        }
        let list = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
        #expect(try await post(list, bearer: nil).0 == 401)
        #expect(try await post(list, bearer: "wrong").0 == 401)
        #expect(try await post(list, headers: ["Origin": "https://evil.example"]).0 == 403)
        #expect(try await post(list, headers: ["Origin": "http://localhost:3000"]).0 == 200)
        #expect(try await post(list, headers: ["MCP-Protocol-Version": "1999-01-01"]).1?[path: "error", "code"]?.intValue == -32022)
        let current = SkyDockMCP.currentVersion
        let modern = #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"\#(current)"}}}"#
        #expect(try await post(modern, headers: ["MCP-Protocol-Version": current, "Mcp-Method": "tools/list"]).0 == 200)
        #expect(try await post(modern, headers: ["MCP-Protocol-Version": current, "Mcp-Method": "tools/call"]).1?[path: "error", "code"]?.intValue == -32020)
        #expect(try await post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#).0 == 202)
        #expect(try await post("not json").0 == 400)

        var get = URLRequest(url: url)
        get.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: get)
        #expect((response as? HTTPURLResponse)?.statusCode == 405)
    }

    @Test func comparesTokensSafely() {
        #expect(MCPHTTPEndpoint.constantTimeEquals("abc", "abc"))
        #expect(!MCPHTTPEndpoint.constantTimeEquals("abc", "abd"))
        #expect(!MCPHTTPEndpoint.constantTimeEquals("abc", "abcd"))
        #expect(MCPHTTPEndpoint.bearerToken("Bearer  xyz ") == "xyz")
        #expect(MCPHTTPEndpoint.bearerToken("Basic xyz") == nil)
        #expect(MCPHTTPEndpoint.isLocalOrigin("http://127.0.0.1:8080", port: 1))
        #expect(!MCPHTTPEndpoint.isLocalOrigin("http://127.0.0.1.evil.com", port: 1))
    }

    @Test func outsideAppsCanNameTheFolderForNotesAndArtifacts() {
        // Apps outside SkyDock's chats have no folder of their own, so saving a note for a
        // folder needs workspace_path. The schemas forbid undeclared arguments, so each of these
        // tools must declare it, or strict clients can never send it.
        let needsFolder = ["skydock_memory_search", "skydock_memory_list", "skydock_memory_write",
                           "skydock_memory_delete", "skydock_artifact_put", "skydock_artifact_list"]
        for name in needsFolder {
            let tool = SkyDockMCP.tools.first { $0.name == name }
            #expect(tool?.inputSchema[path: "properties", "workspace_path", "type"]?.stringValue == "string", "\(name)")
            #expect(tool?.inputSchema["additionalProperties"]?.boolValue == false, "\(name)")
        }
    }
}

/// A value shared between test closures.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func mutate(_ change: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&stored)
    }
}

@Suite struct AdapterCatalogTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// What ships in Resources/Adapters is what `npm ci` installs: an exact version, locked, and
    /// every package fetched from the npm registry and checked against its SHA-512.
    @Test func lockfilesMatchThePinnedVersions() throws {
        for provider in AgentProvider.allCases {
            guard let adapter = AdapterCatalog.adapter(for: provider) else { continue }
            let folder = Self.root.appendingPathComponent("Resources/Adapters/\(provider.rawValue)")
            let manifest = try JSONParser.parse(String(contentsOf: folder.appendingPathComponent("package.json"), encoding: .utf8))
            let version = try #require(AdapterCatalog.pinnedVersion(manifest: manifest, package: adapter.package))
            #expect(!version.isEmpty && version.allSatisfy { $0.isNumber || $0 == "." }, "\(provider): \(version) isn't exact")
            let lock = try JSONParser.parse(String(contentsOf: folder.appendingPathComponent("package-lock.json"), encoding: .utf8))
            #expect(lock["lockfileVersion"]?.intValue == 3)
            #expect(lock["packages"]?[""]?["dependencies"]?[adapter.package]?.stringValue == version)
            let entry = try #require(lock["packages"]?["node_modules/\(adapter.package)"])
            #expect(entry["version"]?.stringValue == version)
            #expect(AdapterCatalog.binScript(packageJSON: entry, bin: adapter.bin) != nil)
            for (path, package) in lock["packages"]?.objectValue ?? [] where !path.isEmpty {
                #expect(package["integrity"]?.stringValue?.hasPrefix("sha512-") == true, "\(provider) \(path)")
                #expect(package["resolved"]?.stringValue?.hasPrefix("https://registry.npmjs.org/") == true, "\(provider) \(path)")
            }
        }
        // Antigravity's CLI comes from Google's installer and updates itself.
        #expect(AdapterCatalog.adapter(for: .antigravity) == nil)
    }

    @Test func readsNodeVersionsAndBinScripts() throws {
        #expect(AdapterCatalog.nodeMajor("v24.14.1\n") == 24)
        #expect(AdapterCatalog.nodeMajor("v26.15.0") == 26)
        #expect(AdapterCatalog.nodeMajor("24.1.0") == nil && AdapterCatalog.nodeMajor("") == nil)
        #expect(AdapterCatalog.nodeFolderName(arch: "arm64") == "node-v\(AdapterCatalog.nodeVersion)-darwin-arm64")
        #expect(AdapterCatalog.nodeArchiveURL(arch: "x64").absoluteString
            == "https://nodejs.org/dist/v\(AdapterCatalog.nodeVersion)/node-v\(AdapterCatalog.nodeVersion)-darwin-x64.tar.gz")
        #expect(AdapterCatalog.nodeChecksums.values.allSatisfy { $0.count == 64 })

        let gemini = try JSONParser.parse(#"{"bin":{"gemini":"bundle/gemini.js"}}"#)
        #expect(AdapterCatalog.binScript(packageJSON: gemini, bin: "gemini") == "bundle/gemini.js")
        #expect(AdapterCatalog.binScript(packageJSON: gemini, bin: "other") == nil)
        let single = try JSONParser.parse(#"{"bin":"./dist/index.js"}"#)
        #expect(AdapterCatalog.binScript(packageJSON: single, bin: "anything") == "dist/index.js")
        for unsafe in [#"{"bin":"/usr/bin/env"}"#, #"{"bin":"../../evil.js"}"#, #"{"bin":{"x":"dist/../../evil.js"}}"#] {
            #expect(AdapterCatalog.binScript(packageJSON: try JSONParser.parse(unsafe), bin: "x") == nil)
        }

        var status = AdapterStatus(source: .skydock, installedVersion: "1.0.0", testedVersion: "1.1.0")
        #expect(status.needsInstall)
        status.installedVersion = "1.1.0"
        #expect(!status.needsInstall)
        #expect(!AdapterStatus(source: .system).needsInstall)
    }

    @Test func knowsAntigravity() {
        #expect(AgentProvider(loose: "agy") == .antigravity && AgentProvider(loose: "Antigravity") == .antigravity)
        let profile = ProviderCatalog.profile(for: .antigravity)
        #expect(profile.candidates == [["agy", "acp"]] && profile.unrestrictedModes.isEmpty)
        #expect(profile.apiKeySecret == ProviderCatalog.profile(for: .gemini).apiKeySecret)
        // Dispatching to Antigravity never gives more than the asking chat has.
        #expect(ProviderCatalog.capMode("auto", provider: .antigravity, parentMode: "plan", parentProvider: .claude) == "default")
        #expect(ProviderCatalog.capMode("plan", provider: .antigravity, parentMode: "default", parentProvider: .gemini) == "plan")
        #expect(ProviderCatalog.capMode("auto", provider: .antigravity, parentMode: "bypassPermissions",
                                        parentProvider: .claude) == "auto")
        #expect(ProviderProfile.looksLikeRetiredSignIn(
            "This client is no longer supported for Gemini Code Assist for individuals. Please migrate to the Antigravity suite"))
        #expect(!ProviderProfile.looksLikeRetiredSignIn("Rate limit exceeded"))
    }
}

@Suite struct ModelRefusalTests {
    @Test func spotsAgentsThatCantUseTheirModel() {
        #expect(ModelRefusal.model(in: """
            Warning: Model metadata for `gpt-6-astra` not found. Defaulting to fallback metadata.

            The 'gpt-6-astra' model is not supported when using Codex with a ChatGPT account.
            """) == "gpt-6-astra")
        #expect(ModelRefusal.model(in: "The model `gpt-9` does not exist or you do not have access to it.") == "gpt-9")
        #expect(ModelRefusal.model(in: "There's an issue with the selected model (claude-old). It may not exist.")
                == "claude-old")
        #expect(ModelRefusal.model(in: "models/gemini-0 is not found for API version v1beta") == "gemini-0")
    }

    @Test func leavesRealAnswersAlone() {
        #expect(ModelRefusal.model(in: "") == nil)
        #expect(ModelRefusal.model(in: "Done: the tests pass and the model is cached.") == nil)
        // A long answer that quotes a refusal is a real reply, not one.
        let long = String(repeating: "Here is what I changed. ", count: 30)
            + "The 'x' model is not supported when using Codex with a ChatGPT account."
        #expect(ModelRefusal.model(in: long) == nil)
    }

    @Test func saysHowToPickAnotherModel() {
        let message = ModelRefusal.message(provider: .gpt, model: "gpt-6-astra")
        #expect(message.contains("Codex can't use the model “gpt-6-astra”"))
        #expect(message.contains("skydock providers model gpt <model>"))
    }
}
