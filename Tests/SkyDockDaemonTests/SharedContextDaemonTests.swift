import Foundation
import Testing
@testable import SkyDockDaemonCore
@testable import SkyDockKit

/// Shared context, handoffs, budgets and sign-in routing, end to end through the daemon.
@Suite(.enabled(if: Daemond.available, "Build skydockd first (swift build)"), .serialized)
struct SharedContextDaemonTests {
    /// Calls one of SkyDock's MCP methods over HTTP with `token`; returns the JSON-RPC message.
    func mcp(_ test: TestDaemon, _ method: String, _ params: JSONValue, token: String) async throws -> JSONValue {
        let endpoint = try await test.call(DaemonMethod.mcpEndpoint)
        let url = try #require(endpoint["url"]?.stringValue.flatMap(URL.init(string:)))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let body: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": params]
        request.httpBody = Data(body.compactText.utf8)
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONParser.parse(String(decoding: data, as: UTF8.self))
    }

    func tool(_ test: TestDaemon, _ name: String, _ arguments: JSONValue, token: String) async throws -> JSONValue {
        try await mcp(test, "tools/call", ["name": .string(name), "arguments": arguments], token: token)["result"] ?? .null
    }

    func chat(_ test: TestDaemon, _ id: String) async throws -> ChatSession {
        try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(id)]))["session"]!.decode(ChatSession.self)
    }

    func waitForRun(_ test: TestDaemon, automation: String, seconds: Double = 40) async throws -> AutomationRun? {
        var latest: AutomationRun?
        _ = try await test.eventually(seconds) {
            let runs = try (try await test.call(DaemonMethod.automationsRuns, ["automationId": .string(automation)]))["runs"]!
                .decode([AutomationRun].self)
            latest = runs.first
            return latest.map { $0.status.isFinished } ?? false
        }
        return latest
    }

    @Test func agentsShareNotesAndArtifactsWithinTheirReach() async throws {
        let test = try TestDaemon()
        let parent = try await test.createChat("which mcp servers?")
        _ = try await test.wait(parent)
        let token = test.daemon.mcp.token(forChat: parent)

        // Notes: an agent writes for its folder or task, never globally, and never secrets.
        let saved = try await tool(test, "skydock_memory_write", ["key": "auth-decision", "content": "Use JWT with 15-minute expiry",
                                                                  "tags": ["auth"]], token: token)
        #expect(saved["isError"]?.boolValue == false)
        #expect(saved[path: "structuredContent", "scope"]?.stringValue == "workspace")
        let global = try await tool(test, "skydock_memory_write", ["key": "k", "content": "x", "scope": "global"], token: token)
        #expect(global["isError"]?.boolValue == true)
        let secret = try await tool(test, "skydock_memory_write", [
            "key": "key", "content": .string("OPENAI_API_KEY=sk-proj-" + String(repeating: "Ab1", count: 15)),
        ], token: token)
        #expect(secret["isError"]?.boolValue == true)
        // Two agents editing one note: the stale write is refused.
        let stale = try await tool(test, "skydock_memory_write", ["key": "auth-decision", "content": "Sessions", "expected_version": 0],
                                   token: token)
        #expect(stale["isError"]?.boolValue == true)

        // A dispatched agent joins the task and finds the notes and artifacts.
        let dispatched = try await tool(test, "skydock_dispatch_task", ["provider": "gpt", "prompt": "review", "wait_seconds": 20],
                                        token: token)
        let childID = try #require(dispatched[path: "structuredContent", "chat_id"]?.stringValue)
        let parentChat = try await chat(test, parent)
        let child = try await chat(test, childID)
        #expect(parentChat.taskID != nil && child.taskID == parentChat.taskID)
        let childToken = test.daemon.mcp.token(forChat: childID)
        let found = try await tool(test, "skydock_memory_search", ["query": "jwt expiry"], token: childToken)
        #expect(found[path: "structuredContent", "notes"]?.arrayValue?.first?["key"]?.stringValue == "auth-decision")
        let taskNote = try await tool(test, "skydock_memory_write", ["key": "review", "content": "Looks good", "scope": "task"],
                                      token: childToken)
        #expect(taskNote["isError"]?.boolValue == false)
        let listed = try await tool(test, "skydock_memory_list", ["scope": "task"], token: token)
        #expect(listed[path: "structuredContent", "notes"]?.arrayValue?.map { $0["key"]?.stringValue } == ["review"])

        let body = (1...1_500).map { "line \($0)" }.joined(separator: "\n")
        let put = try await tool(test, "skydock_artifact_put", ["name": "Review notes", "kind": "review", "body": .string(body),
                                                                "scope": "task"], token: childToken)
        let artifactID = try #require(put[path: "structuredContent", "artifact_id"]?.stringValue)
        let page = try await tool(test, "skydock_artifact_get", ["artifact_id": .string(artifactID), "start_line": 801],
                                  token: token)
        let text = page[path: "content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(text.hasPrefix("line 801\n") && text.contains("line 1500"))

        // Resources: the pinned notes and the task, for agents to read up front.
        let resources = try await mcp(test, "resources/list", [:], token: token)
        let uris = resources[path: "result", "resources"]?.arrayValue?.compactMap { $0["uri"]?.stringValue } ?? []
        #expect(uris == ["skydock://workspace/pinned", "skydock://task/current"])
        let entry = try #require(try await test.call(DaemonMethod.memoryList, ["chatId": .string(parent)])["entries"]?
            .arrayValue?.first { $0["key"]?.stringValue == "auth-decision" })
        try await test.call(DaemonMethod.memoryPin, ["id": entry["id"]!, "pinned": true])
        let pinned = try await mcp(test, "resources/read", ["uri": "skydock://workspace/pinned"], token: childToken)
        #expect(pinned[path: "result", "contents"]?.arrayValue?.first?["text"]?.stringValue?.contains("auth-decision") == true)
        let task = try await mcp(test, "resources/read", ["uri": "skydock://task/current"], token: childToken)
        #expect(task[path: "result", "contents"]?.arrayValue?.first?["text"]?.stringValue?.contains("Review notes") == true)

        // A chat in another folder sees none of it.
        let elsewhere = test.folder.path + "/other"
        try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
        let stranger = try await test.call(DaemonMethod.sessionsCreate, ["provider": "claude", "workspacePath": .string(elsewhere)])
        let strangerID = try #require(stranger[path: "session", "id"]?.stringValue)
        let strangerToken = test.daemon.mcp.token(forChat: strangerID)
        #expect(try await tool(test, "skydock_get_chat", ["chat_id": .string(parent)], token: strangerToken)["isError"]?.boolValue == true)
        let theirList = try await tool(test, "skydock_list_chats", [:], token: strangerToken)
        #expect(theirList[path: "structuredContent", "chats"]?.arrayValue?.map { $0["chat_id"]?.stringValue } == [strangerID])
        #expect(try await tool(test, "skydock_memory_search", ["query": "jwt"], token: strangerToken)[path: "structuredContent", "notes"]?
            .arrayValue?.isEmpty == true)
        #expect(try await tool(test, "skydock_artifact_get", ["artifact_id": .string(artifactID)], token: strangerToken)["isError"]?
            .boolValue == true)
        // It can't start agents outside its folder, or delete chats it didn't start.
        let outside = try await tool(test, "skydock_create_chat", ["provider": "claude", "workspace_path": .string(test.workspace)],
                                     token: strangerToken)
        #expect(outside["isError"]?.boolValue == true)
        #expect(try await tool(test, "skydock_delete_chat", ["chat_id": .string(childID)], token: strangerToken)["isError"]?.boolValue == true)
        // The parent can delete the chat it started.
        #expect(try await tool(test, "skydock_delete_chat", ["chat_id": .string(childID)], token: token)["isError"]?.boolValue == false)
    }

    @Test func handsOffWithACapsule() async throws {
        let test = try TestDaemon()
        let source = try await test.createChat("Fix the login bug")
        _ = try await test.wait(source)
        try await test.call(DaemonMethod.memoryWrite, ["scope": "workspace", "workspacePath": .string(test.workspace),
                                                       "key": "test-command", "content": "make test"])

        let preview = try await test.call(DaemonMethod.sessionsHandoff, ["id": .string(source), "to": "gpt",
                                                                         "instruction": "Review it", "preview": true])
        let markdown = try #require(preview["markdown"]?.stringValue)
        #expect(markdown.contains("**Objective:** Fix the login bug"))
        #expect(markdown.contains("Echo: Fix the login bug"))
        #expect(markdown.contains("**test-command**: make test"))
        #expect(markdown.hasSuffix("Review it"))
        #expect(preview["session"] == nil)
        #expect(try await chat(test, source).taskID == nil)

        let handed = try await test.call(DaemonMethod.sessionsHandoff, ["id": .string(source), "to": "gpt", "instruction": "Review it"])
        let next = try handed["session"]!.decode(ChatSession.self)
        let original = try await chat(test, source)
        #expect(next.provider == .gpt && next.origin == .user && next.parentID == source)
        #expect(next.taskID != nil && next.taskID == original.taskID)
        let answer = try await test.wait(next.id)["answer"]?.stringValue ?? ""
        #expect(answer.hasPrefix("Echo: ## SkyDock handoff (from Claude)"))
        let prompt = try #require(try await test.events(next.id).first { $0.kind == .userPrompt })
        #expect(prompt.payload[path: "handoff", "fromSession"]?.stringValue == source)
        #expect(prompt.payload[path: "handoff", "instruction"]?.stringValue == "Review it")
        #expect(try await test.events(source).contains { $0.payload["handoffTo"]?.stringValue == next.id })

        // Handing the second chat on keeps the original objective, not the capsule text.
        let again = try await test.call(DaemonMethod.sessionsHandoff, ["id": .string(next.id), "to": "claude", "preview": true])
        #expect(again["markdown"]?.stringValue?.contains("**Objective:** Fix the login bug") == true)
        #expect(again["markdown"]?.stringValue?.contains("**Latest request:** Review it") == true)
        await #expect(throws: (any Error).self) {
            try await test.call(DaemonMethod.sessionsHandoff, ["id": .string(source), "to": "nobody"])
        }
    }

    @Test func approvesSkyDocsReadOnlyToolsWithoutAsking() async throws {
        let test = try TestDaemon()
        let id = try await test.createChat("ask skydock for notes")
        let result = try await test.wait(id)
        #expect(result["answer"]?.stringValue == "SkyDock's tool was allowed. ")
        #expect(try await test.events(id).contains {
            $0.kind == .permissionResponse && $0.payload["decidedBy"]?.stringValue == "skydock"
        })
    }

    @Test func unattendedRunsStopAtTheirBudgetAndCantStartAgents() async throws {
        let test = try TestDaemon()
        let capped = Automation(id: "capped", name: "Capped", provider: .claude, workspacePath: test.workspace,
                                promptTemplate: "spend 2.5 then sleep 30", isolation: .none, timeoutSeconds: 120, maxCostUSD: 1)
        try await test.call(DaemonMethod.automationsUpsert, ["automation": try JSONValue(encoding: capped)])
        try await test.call(DaemonMethod.automationsRun, ["id": "capped"])
        let run = try #require(try await waitForRun(test, automation: "capped"))
        #expect(run.status == .failed)
        #expect(run.error?.contains("budget of $1.00") == true)
        let chatID = try #require(run.sessionID)
        #expect(await DaemonQueue.run { test.daemon.sessions.usage(chatID)?.costUSD } == 2.5)
        // The chat window reads it with the chat.
        let opened = try await test.call(DaemonMethod.sessionsGet, ["id": .string(chatID)])
        #expect(try opened["usage"]?.decode(ChatUsage.self).costUSD == 2.5)

        // Its chat is unattended: it can't start chats or automations through SkyDock's tools,
        // and it saves notes for its own run only.
        let token = test.daemon.mcp.token(forChat: chatID)
        let dispatched = try await tool(test, "skydock_dispatch_task", ["provider": "gpt", "prompt": "x"], token: token)
        #expect(dispatched["isError"]?.boolValue == true)
        #expect(try await tool(test, "skydock_run_automation", ["automation": "capped"], token: token)["isError"]?.boolValue == true)
        #expect(try await tool(test, "skydock_memory_write", ["key": "k", "content": "x"], token: token)["isError"]?.boolValue == true)
        #expect(try await tool(test, "skydock_memory_write", ["key": "k", "content": "x", "scope": "task"], token: token)["isError"]?
            .boolValue == false)
    }

    @Test func routesSignInsAndWritesTheTerminalScript() async throws {
        let bin = TemporaryFolder()
        let fake = bin.path + "/claude"
        try "#!/bin/sh\necho signed in\n".write(toFile: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake)
        let test = try TestDaemon(extraEnvironment: ["PATH": bin.path + ":/usr/bin:/bin", "ANTHROPIC_API_KEY": "from-shell"])
        try await test.call(DaemonMethod.secretsSet, ["name": "ANTHROPIC_API_KEY", "value": "saved-key"])

        func spec(_ purpose: AgentPurpose) async throws -> AgentLaunchSpec {
            try await DaemonQueue.run { try test.daemon.launchSpec(for: .claude, purpose: purpose) }
        }
        #expect(try await spec(.chat).apiKey == "saved-key")
        try await test.call(DaemonMethod.providersSetSettings, ["settings": try JSONValue(encoding: ProviderSettings(
            provider: .claude, chatAuth: .subscription, automationAuth: .apiKey))])
        let chatSpec = try await spec(.chat)
        #expect(chatSpec.apiKey == nil && chatSpec.environment["ANTHROPIC_API_KEY"] == nil)
        #expect(try await spec(.automation).apiKey == "saved-key")
        try await test.call(DaemonMethod.secretsSet, ["name": "ANTHROPIC_API_KEY", "value": ""])
        await #expect(throws: AgentError.self) { try await spec(.automation) }

        let signIn = try await test.call(DaemonMethod.providersSignInCommand, ["provider": "claude"])
        #expect(signIn["command"]?.stringArrayValue == [fake, "/login"])
        let path = try #require(signIn["path"]?.stringValue)
        #expect((try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        let script = try String(contentsOfFile: path, encoding: .utf8)
        #expect(script.hasPrefix("#!/bin/sh") && script.contains("'\(fake)' '/login'"))
        await #expect(throws: (any Error).self) {
            try await test.call(DaemonMethod.providersSignInCommand, ["provider": "gemini"])
        }
    }

    @Test func agentFileAccessChecksWhatItOpens() throws {
        let folder = TemporaryFolder()
        let workspace = folder.path + "/ws"
        let outside = folder.path + "/outside"
        try FileManager.default.createDirectory(atPath: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try "inside".write(toFile: workspace + "/a.txt", atomically: true, encoding: .utf8)
        try "secret".write(toFile: outside + "/s.txt", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: workspace + "/link.txt", withDestinationPath: outside + "/s.txt")
        try FileManager.default.createSymbolicLink(atPath: workspace + "/out", withDestinationPath: outside)
        #expect(mkfifo(workspace + "/pipe", 0o600) == 0)

        func read(_ path: String, extras: Set<String> = []) -> Result<JSONValue, JSONRPCError> {
            ACPConnection.readTextFile(["path": .string(path)], workspace: workspace, extras: extras)
        }
        func write(_ path: String, _ content: String = "new") -> Result<JSONValue, JSONRPCError> {
            ACPConnection.writeTextFile(["path": .string(path), "content": .string(content)], workspace: workspace)
        }
        #expect((try? read(workspace + "/a.txt").get())?["content"]?.stringValue == "inside")
        #expect((try? read(workspace + "/link.txt").get()) == nil)       // a link out of the folder
        #expect((try? read(workspace + "/out/s.txt").get()) == nil)      // a folder link out of it
        #expect((try? read(workspace + "/pipe").get()) == nil)           // returns at once, doesn't hang
        #expect((try? read(outside + "/s.txt").get()) == nil)
        let attached = try #require(ACPConnection.realPath(of: outside + "/s.txt", directory: false))
        #expect((try? read(outside + "/s.txt", extras: [attached]).get())?["content"]?.stringValue == "secret")

        try "#!/bin/sh\n".write(toFile: workspace + "/run.sh", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workspace + "/run.sh")
        #expect((try? write(workspace + "/run.sh", "#!/bin/sh\necho hi\n").get()) != nil)
        #expect((try FileManager.default.attributesOfItem(atPath: workspace + "/run.sh")[.posixPermissions] as? NSNumber)?.intValue == 0o755)
        #expect((try? write(workspace + "/deep/new/file.txt").get()) != nil)
        #expect(FileManager.default.fileExists(atPath: workspace + "/deep/new/file.txt"))
        #expect((try? write(workspace + "/link.txt").get()) == nil)
        #expect((try? write(workspace + "/out/new.txt").get()) == nil)
        #expect(try String(contentsOfFile: outside + "/s.txt", encoding: .utf8) == "secret")
        #expect(!FileManager.default.fileExists(atPath: outside + "/new.txt"))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: workspace).filter { $0.contains(".skydock-") }
        #expect(leftovers.isEmpty)
    }
}
