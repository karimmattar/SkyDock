import Foundation
import Testing
@testable import SkyDockDaemonCore
@testable import SkyDockKit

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

/// The built `skydockd`, which doubles as the test agent (`skydockd mock-agent`).
enum Daemond {
    static let path: String? = {
        if let explicit = ProcessInfo.processInfo.environment["SKYDOCKD_PATH"],
           FileManager.default.isExecutableFile(atPath: explicit) { return explicit }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().path
        for candidate in [root + "/.build/debug/skydockd", root + "/.build/arm64-apple-macosx/debug/skydockd",
                          root + "/.build/x86_64-apple-macosx/debug/skydockd"]
            where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return nil
    }()

    static var available: Bool { path != nil }
}

/// A daemon in a throwaway home, with every provider played by the mock agent.
final class TestDaemon {
    let folder = TemporaryFolder()
    let daemon: Daemon
    let workspace: String

    init(extraEnvironment: [String: String] = [:]) throws {
        let agent = Daemond.path! + " mock-agent"
        var environment: [String: String] = [
            "SKYDOCK_HOME": folder.path + "/home",
            "SKYDOCK_SKIP_LOGIN_SHELL": "1",
            "SKYDOCK_ACP_COMMAND_CLAUDE": agent,
            "SKYDOCK_ACP_COMMAND_GPT": agent,
            "SKYDOCK_ACP_COMMAND_GEMINI": agent,
            "SKYDOCK_ACP_COMMAND_ANTIGRAVITY": agent,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": folder.path,
        ]
        environment.merge(extraEnvironment) { _, new in new }
        workspace = folder.path + "/ws"
        try FileManager.default.createDirectory(atPath: workspace, withIntermediateDirectories: true)
        daemon = try Daemon(options: Daemon.Options(environment: environment, home: folder.path, secrets: MemorySecretStore(),
                                                    preventSleep: false, startHTTP: true,
                                                    bridgeCommand: [Daemond.path!, "mcp-stdio"]))
        try daemon.start()
    }

    deinit { daemon.stop() }

    @discardableResult
    func call(_ method: String, _ params: JSONValue = [:]) async throws -> JSONValue {
        try await daemon.handle(method, params, peer: nil)
    }

    func createChat(_ prompt: String = "", provider: String = "claude") async throws -> String {
        let result = try await call(DaemonMethod.sessionsCreate,
                                    ["provider": .string(provider), "workspacePath": .string(workspace), "prompt": .string(prompt)])
        return result[path: "session", "id"]!.stringValue!
    }

    func wait(_ id: String, timeout: Int = 20) async throws -> JSONValue {
        try await call(DaemonMethod.sessionsWait, ["id": .string(id), "timeout": JSONValue(timeout)])
    }

    func events(_ id: String) async throws -> [SessionEvent] {
        try (try await call(DaemonMethod.sessionsEvents, ["id": .string(id)]))["events"]!.decode([SessionEvent].self)
    }

    /// Polls until `condition` holds or `seconds` pass.
    func eventually(_ seconds: Double = 10, _ condition: () async throws -> Bool) async rethrows -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if try await condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return try await condition()
    }
}

@Suite(.enabled(if: Daemond.available, "Build skydockd first (swift build)"), .serialized)
struct DaemonTests {
    @Test func runsAChatAndRecordsEverything() async throws {
        let test = try TestDaemon()
        let id = try await test.createChat("hello there")
        let result = try await test.wait(id)
        #expect(result["stopReason"]?.stringValue == "end_turn")
        #expect(result["answer"]?.stringValue == "Echo: hello there")
        // Waiting after the turn ended reports how it ended, not just "idle".
        let again = try await test.wait(id)
        #expect(again["stopReason"]?.stringValue == "end_turn" && again["answer"]?.stringValue == "Echo: hello there")
        let kinds = try await test.events(id).map(\.kind)
        // Streamed pieces are saved as one text event per run of text.
        #expect(kinds == [.userPrompt, .thoughtChunk, .textChunk, .turnEnd])
        let chat = try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(id)]))["session"]!.decode(ChatSession.self)
        #expect(chat.status == .idle && chat.externalID != nil && chat.title == "hello there")
        #expect(chat.permissionMode == "default")
        #expect(chat.lastMessage == "Echo: hello there")

        // A second turn reuses the warm agent.
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(id), "text": "again"])
        #expect(try await test.wait(id)["answer"]?.stringValue == "Echo: again")
        #expect(await DaemonQueue.run { test.daemon.pool.count } == 1)
        // A busy chat refuses another prompt.
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(id), "text": "sleep 2"])
        await #expect(throws: (any Error).self) {
            try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(id), "text": "too soon"])
        }
        _ = try await test.wait(id)
    }

    @Test func projectsGiveNewChatsTheirAgentModelPermissionsAndInstructions() async throws {
        let test = try TestDaemon()
        try await test.call(DaemonMethod.projectsSet, ["project": [
            "path": .string(test.workspace), "instructions": "  Use pnpm. ", "provider": "gpt", "model": "mock-small",
            "permissionMode": "acceptEdits",
        ]])
        let saved = try await test.call(DaemonMethod.projectsGet, ["path": .string(test.workspace + "/")])
        #expect(saved[path: "project", "instructions"]?.stringValue == "Use pnpm.")
        #expect(try (try await test.call(DaemonMethod.projectsList))["projects"]?.decode([ProjectSettings].self).count == 1)

        // No agent named: the project's, with its model and permissions.
        let created = try await test.call(DaemonMethod.sessionsCreate,
                                          ["workspacePath": .string(test.workspace), "prompt": "hello there"])
        let chat = try #require(try created["session"]?.decode(ChatSession.self))
        #expect(chat.provider == .gpt && chat.model == "mock-small" && chat.permissionMode == "acceptEdits")
        // The agent gets the instructions with the first message; the transcript shows the message as written.
        let answer = try await test.wait(chat.id)["answer"]?.stringValue ?? ""
        #expect(answer.contains("Use pnpm.") && answer.hasSuffix("hello there"))
        #expect(try await test.events(chat.id).first?.payload["text"]?.stringValue == "hello there")
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(chat.id), "text": "again"])
        #expect(try await test.wait(chat.id)["answer"]?.stringValue == "Echo: again")

        // Another agent keeps its own model and permissions; the instructions still apply.
        let claude = try await test.createChat("hi", provider: "claude")
        let other = try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(claude)]))["session"]!.decode(ChatSession.self)
        #expect(other.provider == .claude && other.model == nil && other.permissionMode == "default")
        #expect((try await test.wait(claude))["answer"]?.stringValue?.contains("Use pnpm.") == true)

        // Empty settings remove the project.
        try await test.call(DaemonMethod.projectsSet, ["project": ["path": .string(test.workspace)]])
        #expect(try await test.call(DaemonMethod.projectsGet, ["path": .string(test.workspace)])["project"] == .null)
    }

    @Test func asksForPermissionAndActsOnTheAnswer() async throws {
        let test = try TestDaemon()
        let id = try await test.createChat("please write a file")
        var pending: [PermissionRequest] = []
        #expect(try await test.eventually {
            pending = try (try await test.call(DaemonMethod.permissionsPending))["requests"]!.decode([PermissionRequest].self)
            return !pending.isEmpty
        })
        let request = try #require(pending.first)
        #expect(request.action == "Edit: mock-output.txt" && request.provider == .claude && request.project == "ws")
        let waiting = try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(id)]))["session"]!.decode(ChatSession.self)
        #expect(waiting.status == .awaitingApproval)
        try await test.call(DaemonMethod.permissionsRespond, ["requestId": .string(request.id), "decision": "allow_once"])
        #expect(try await test.wait(id)["answer"]?.stringValue == "I wrote mock-output.txt. ")
        #expect(FileManager.default.fileExists(atPath: test.workspace + "/mock-output.txt"))
        let kinds = try await test.events(id).map(\.kind)
        #expect(kinds.contains(.permissionRequest) && kinds.contains(.permissionResponse) && kinds.contains(.toolResult))

        // Deny: nothing is written.
        try FileManager.default.removeItem(atPath: test.workspace + "/mock-output.txt")
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(id), "text": "narrate, then write it again"])
        #expect(try await test.eventually {
            pending = try (try await test.call(DaemonMethod.permissionsPending))["requests"]!.decode([PermissionRequest].self)
            return !pending.isEmpty
        })
        try await test.call(DaemonMethod.permissionsRespond, ["requestId": .string(pending[0].id), "decision": "deny"])
        // What it said before the tool call and after it are two paragraphs, not one run-on line.
        #expect(try await test.wait(id)["answer"]?.stringValue == "Let me look.\n\nI wasn't allowed to do that. ")
        #expect(!FileManager.default.fileExists(atPath: test.workspace + "/mock-output.txt"))
    }

    @Test func cancellingAnswersPendingPermissions() async throws {
        let test = try TestDaemon()
        let id = try await test.createChat("run something")
        #expect(try await test.eventually {
            !((try await test.call(DaemonMethod.permissionsPending))["requests"]?.arrayValue ?? []).isEmpty
        })
        try await test.call(DaemonMethod.sessionsCancel, ["id": .string(id)])
        #expect(try await test.wait(id)["stopReason"]?.stringValue == "cancelled")
        #expect((try await test.call(DaemonMethod.permissionsPending))["requests"]?.arrayValue?.isEmpty == true)

        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(id), "text": "sleep 20"])
        try await Task.sleep(nanoseconds: 300_000_000)
        try await test.call(DaemonMethod.sessionsCancel, ["id": .string(id)])
        #expect(try await test.wait(id, timeout: 5)["stopReason"]?.stringValue == "cancelled")
    }

    @Test func forksResumesRenamesAndDeletes() async throws {
        let test = try TestDaemon()
        let id = try await test.createChat("remember pineapple")
        _ = try await test.wait(id)
        let fork = try (try await test.call(DaemonMethod.sessionsFork, ["id": .string(id)]))["session"]!.decode(ChatSession.self)
        #expect(fork.parentID == id && fork.externalID != nil && fork.title.hasPrefix("Fork of"))
        #expect(try await test.events(fork.id).first?.text == "remember pineapple")
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(fork.id), "text": "and?"])
        #expect(try await test.wait(fork.id)["answer"]?.stringValue == "Echo: and?")

        try await test.call(DaemonMethod.sessionsSetMode, ["id": .string(id), "mode": "plan"])
        try await test.call(DaemonMethod.sessionsRename, ["id": .string(id), "title": "Fruit"])
        let renamed = try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(id)]))["session"]!.decode(ChatSession.self)
        #expect(renamed.title == "Fruit" && renamed.permissionMode == "plan")
        let resumed = try (try await test.call(DaemonMethod.sessionsResume, ["id": .string(id)]))["session"]!.decode(ChatSession.self)
        #expect(resumed.externalID == renamed.externalID)

        try await test.call(DaemonMethod.sessionsArchive, ["id": .string(fork.id)])
        let listed = try (try await test.call(DaemonMethod.sessionsList))["sessions"]!.decode([ChatSession].self)
        #expect(listed.map(\.id) == [id])
        try await test.call(DaemonMethod.sessionsDelete, ["id": .string(id)])
        await #expect(throws: (any Error).self) { try await test.call(DaemonMethod.sessionsGet, ["id": .string(id)]) }
        #expect(try await test.events(id).isEmpty)
    }

    @Test func continuesAChatTheAgentForgot() async throws {
        let test = try TestDaemon()
        let id = try await test.createChat("the word is pineapple")
        _ = try await test.wait(id)
        // Stop the agent: its sessions are gone, like after a restart.
        await DaemonQueue.run { test.daemon.pool.shutdownAll() }
        try await Task.sleep(nanoseconds: 300_000_000)
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(id), "text": "which word?"])
        let answer = try await test.wait(id)["answer"]?.stringValue ?? ""
        // The mock echoes every text block: the earlier conversation came along as context.
        #expect(answer.contains("pineapple") && answer.contains("which word?"))
        let chat = try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(id)]))["session"]!.decode(ChatSession.self)
        #expect(chat.status == .idle)
    }

    @Test func reportsAgentFailures() async throws {
        let test = try TestDaemon()
        let id = try await test.createChat("please fail")
        let failed = try await test.wait(id)
        #expect(failed["stopReason"]?.stringValue == "error")
        #expect(failed["error"]?.stringValue?.contains("asked to fail") == true)
        let chat = try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(id)]))["session"]!.decode(ChatSession.self)
        #expect(chat.status == .error)

        // An agent that says, as a normal answer, that it can't use its model fails the turn
        // with a message that says how to pick another.
        let refusal = try await test.createChat("please refuse")
        let refused = try await test.wait(refusal)
        #expect(refused["stopReason"]?.stringValue == "error")
        #expect(refused["error"]?.stringValue?.contains("can't use the model “mock-large”") == true)
        let refusedChat = try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(refusal)]))["session"]!
            .decode(ChatSession.self)
        #expect(refusedChat.status == .error)
        #expect(refusedChat.lastError?.contains("model menu") == true)

        let crash = try await test.createChat("crash now")
        let crashed = try await test.wait(crash)
        #expect(crashed["error"]?.stringValue?.contains("stopped unexpectedly") == true)

        // A provider that isn't installed says how to install it. (A command that can't exist, so
        // the test doesn't depend on which adapters this Mac has.)
        let missing = try TestDaemon(extraEnvironment: ["SKYDOCK_ACP_COMMAND_GPT": ""])
        try await missing.call(DaemonMethod.providersSetSettings,
                               ["settings": ["provider": "gpt", "customCommand": ["skydock-test-no-such-adapter"]]])
        let gpt = try await missing.createChat("hi", provider: "gpt")
        let result = try await missing.wait(gpt)
        #expect(result["error"]?.stringValue?.contains("isn't installed") == true)
        // The turn fails before anyone waits; a later wait still reports why.
        let later = try await missing.wait(gpt)
        #expect(later["stopReason"]?.stringValue == "error" && later["error"]?.stringValue?.contains("isn't installed") == true)
    }

    @Test func explainsTurnsTheServiceStopped() async throws {
        let test = try TestDaemon()
        let id = try await test.createChat("sleep 30")
        #expect(try await test.eventually {
            let status = try await test.call(DaemonMethod.sessionsGet, ["id": .string(id)])[path: "session", "status"]?.stringValue
            return status == "running"
        })
        try await Task.sleep(nanoseconds: 300_000_000)  // the agent is into its turn
        test.daemon.stop()
        // Not the agent's last words as it was stopped: what happened and what to do.
        #expect(try await test.eventually {
            try await test.events(id).contains { $0.kind == .error && $0.text == SessionManager.interruptedMessage }
        })
        let events = try await test.events(id)
        #expect(events.allSatisfy { $0.kind != .error || $0.text == SessionManager.interruptedMessage })
        #expect(events.filter { $0.kind == .turnEnd }.count == 1)
        // The next start sets the chat's status; its transcript already says what happened.
        let restarted = try Daemon(options: test.daemon.options)
        try restarted.start()
        defer { restarted.stop() }
        let chat = try #require(try restarted.store.session(id: id))
        #expect(chat.status == .idle && chat.lastError == SessionManager.interruptedMessage)
        #expect(try restarted.store.events(sessionID: id).count == events.count)
    }

    @Test func refusesChatsOutsideAFolder() async throws {
        let test = try TestDaemon()
        await #expect(throws: (any Error).self) {
            try await test.call(DaemonMethod.sessionsCreate, ["provider": "claude", "workspacePath": "/definitely/not/here"])
        }
        await #expect(throws: (any Error).self) {
            try await test.call(DaemonMethod.sessionsCreate, ["provider": "nobody", "workspacePath": .string(test.workspace)])
        }
    }

    @Test func checksProviders() async throws {
        let test = try TestDaemon()
        let checked = try (try await test.call(DaemonMethod.providersCheck, ["provider": "gemini"]))["providers"]!
            .decode([ProviderStatus].self)
        #expect(checked.first?.state == .ready)
        #expect(checked.first?.version == "1.0.0" && checked.first?.protocolVersion == 1)
        #expect(checked.first?.modes.map(\.id).contains("plan") == true)

        let auth = try TestDaemon(extraEnvironment: ["MOCK_REQUIRE_AUTH": "1"])
        let needsKey = try (try await auth.call(DaemonMethod.providersCheck, ["provider": "claude"]))["providers"]!
            .decode([ProviderStatus].self)
        #expect(needsKey.first?.state == .needsAuth)
        // With a key saved, SkyDock signs in for the agent.
        try await auth.call(DaemonMethod.secretsSet, ["name": "ANTHROPIC_API_KEY", "value": "sk-test"])
        let signedIn = try (try await auth.call(DaemonMethod.providersCheck, ["provider": "claude"]))["providers"]!
            .decode([ProviderStatus].self)
        #expect(signedIn.first?.state == .ready && signedIn.first?.hasAPIKey == true)
        let secrets = try await auth.call(DaemonMethod.secretsList)
        #expect(secrets["providers"]?.arrayValue?.first { $0["provider"]?.stringValue == "claude" }?["set"]?.boolValue == true)
        // Only known names can be set, and values are never listed.
        await #expect(throws: (any Error).self) { try await auth.call(DaemonMethod.secretsSet, ["name": "skydock.mcp.token", "value": "x"]) }
        #expect(!secrets.compactText.contains("sk-test"))
    }

    @Test func servesSkyDocksToolsOverMCP() async throws {
        let test = try TestDaemon()
        let endpoint = try await test.call(DaemonMethod.mcpEndpoint)
        let url = try #require(endpoint["url"]?.stringValue.flatMap(URL.init(string:)))
        let token = try #require(endpoint["token"]?.stringValue)

        func call(_ tool: String, _ arguments: JSONValue, token: String) async throws -> JSONValue {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let body: JSONValue = [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(tool), "arguments": arguments],
            ]
            request.httpBody = Data(body.compactText.utf8)
            let (data, _) = try await URLSession.shared.data(for: request)
            return try JSONParser.parse(String(decoding: data, as: UTF8.self))["result"] ?? .null
        }

        // An agent's chat injects SkyDock's server with its own token.
        let parent = try await test.createChat("which mcp servers?")
        #expect(try await test.wait(parent)["answer"]?.stringValue == "MCP servers: skydock. ")
        let chatToken = test.daemon.mcp.token(forChat: parent)
        #expect(test.daemon.mcp.caller(forToken: chatToken, transport: "http")?.chatID == parent)
        #expect(test.daemon.mcp.caller(forToken: "made-up", transport: "http") == nil)

        // Dispatch from that chat: the child is linked to it and its mode is capped.
        let dispatched = try await call("skydock_dispatch_task", [
            "provider": "gemini", "prompt": "second opinion", "permission_mode": "yolo", "wait_seconds": 20,
        ], token: chatToken)
        #expect(dispatched["isError"]?.boolValue == false)
        #expect(dispatched[path: "structuredContent", "answer"]?.stringValue == "Echo: second opinion")
        let childID = try #require(dispatched[path: "structuredContent", "chat_id"]?.stringValue)
        let child = try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(childID)]))["session"]!.decode(ChatSession.self)
        #expect(child.origin == .mcp && child.parentID == parent && child.permissionMode == "default")
        #expect(child.workspacePath == WorkspacePolicy.resolved(test.workspace))

        // Agents may delete chats agents started, never people's.
        let refused = try await call("skydock_delete_chat", ["chat_id": .string(parent)], token: token)
        #expect(refused["isError"]?.boolValue == true)
        let deleted = try await call("skydock_delete_chat", ["chat_id": .string(childID)], token: token)
        #expect(deleted["isError"]?.boolValue == false)

        // Depth limit: a chat two dispatches deep can't dispatch again.
        let level1 = try await call("skydock_create_chat", ["provider": "claude", "workspace_path": .string(test.workspace)], token: chatToken)
        let level1ID = try #require(level1[path: "structuredContent", "chat_id"]?.stringValue)
        let level2 = try await call("skydock_create_chat", ["provider": "claude", "workspace_path": .string(test.workspace)], token: test.daemon.mcp.token(forChat: level1ID))
        let level2ID = try #require(level2[path: "structuredContent", "chat_id"]?.stringValue)
        let level3 = try await call("skydock_create_chat", ["provider": "claude", "workspace_path": .string(test.workspace)], token: test.daemon.mcp.token(forChat: level2ID))
        #expect(level3["isError"]?.boolValue == true)
        #expect(level3[path: "content"]?.arrayValue?.first?["text"]?.stringValue?.contains("limit") == true)

        let listed = try await call("skydock_list_chats", ["limit": 10], token: token)
        #expect((listed[path: "structuredContent", "chats"]?.arrayValue?.count ?? 0) >= 3)
        let notified = try await call("skydock_notify_island", ["title": "Build green"], token: token)
        #expect(notified["isError"]?.boolValue == false)
    }

    @Test func talksOverTheSocket() async throws {
        let test = try TestDaemon()
        let connection = try DaemonConnection.connect(path: test.daemon.socketPath, label: "test")
        let events = Locked<[String]>([])
        connection.peer.onNotification = { method, params in
            if method == "event", let type = params?["type"]?.stringValue { events.mutate { $0.append(type) } }
        }
        connection.start()
        defer { connection.close() }
        let hello = try await connection.peer.call(DaemonMethod.hello, timeout: 5)
        #expect(hello["protocolVersion"]?.intValue == DaemonProtocol.version)
        _ = try await connection.peer.call(DaemonMethod.subscribe, timeout: 5)
        let created = try await connection.peer.call(DaemonMethod.sessionsCreate, params: [
            "provider": "claude", "workspacePath": .string(test.workspace), "prompt": "hi",
        ], timeout: 10)
        let id = try #require(created[path: "session", "id"]?.stringValue)
        _ = try await connection.peer.call(DaemonMethod.sessionsWait, params: ["id": .string(id), "timeout": 20], timeout: 30)
        #expect(await test.eventually { events.value.contains("toast") })
        #expect(events.value.contains("session.updated") && events.value.contains("session.event")
            && events.value.contains("session.delta"))
        let unknown = try? await connection.peer.call("nope", timeout: 5)
        #expect(unknown == nil)

        let mode = (try FileManager.default.attributesOfItem(atPath: test.daemon.socketPath)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
        // A second daemon for the same home refuses to start.
        #expect(throws: Daemon.StartError.self) {
            let twin = try Daemon(options: test.daemon.options)
            try twin.start()
        }
    }
}

@Suite(.enabled(if: Daemond.available, "Build skydockd first (swift build)"), .serialized)
struct AutomationTests {
    /// A git repository with one commit (unsigned: it's a throwaway).
    static func makeRepository(at path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try "hello\n".write(toFile: path + "/README.md", atomically: true, encoding: .utf8)
        for arguments in [["init", "-q"], ["add", "README.md"],
                          ["-c", "user.email=test@example.com", "-c", "user.name=Test", "-c", "commit.gpgsign=false",
                           "commit", "-q", "-m", "init"]] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = URL(fileURLWithPath: path)
            process.environment = ["PATH": "/usr/bin:/bin", "HOME": path, "GIT_CONFIG_NOSYSTEM": "1",
                                   "GIT_CONFIG_GLOBAL": "/dev/null"]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw AgentError.invalid("git \(arguments) failed") }
        }
    }

    func waitForRun(_ test: TestDaemon, automation: String, seconds: Double = 30) async throws -> AutomationRun? {
        var latest: AutomationRun?
        _ = try await test.eventually(seconds) {
            let runs = try (try await test.call(DaemonMethod.automationsRuns, ["automationId": .string(automation)]))["runs"]!
                .decode([AutomationRun].self)
            latest = runs.first
            return latest.map { $0.status.isFinished && ($0.status != .succeeded || $0.sessionID != nil) } ?? false
        }
        return latest
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/git")))
    func runsInAWorktreeAndKeepsItOnlyWhenChanged() async throws {
        let test = try TestDaemon()
        let repository = test.folder.path + "/repo"
        try Self.makeRepository(at: repository)
        let automation = Automation(id: "nightly", name: "Nightly review", provider: .claude, workspacePath: repository,
                                    promptTemplate: "Review {{project}}: please write a file ({{input}})", trigger: .webhook,
                                    permissionPolicy: .allowEditsInWorktree, isolation: .worktree, timeoutSeconds: 60)
        try await test.call(DaemonMethod.automationsUpsert, ["automation": try JSONValue(encoding: automation)])
        let list = try await test.call(DaemonMethod.automationsList)
        let entry = try #require(list["automations"]?.arrayValue?.first)
        let hook = try #require(entry["webhookURL"]?.stringValue.flatMap(URL.init(string:)))
        let hookToken = try #require(entry["webhookToken"]?.stringValue)

        var request = URLRequest(url: hook)
        request.httpMethod = "POST"
        request.httpBody = Data("from CI".utf8)
        request.setValue("Bearer wrong", forHTTPHeaderField: "Authorization")
        let (_, refused) = try await URLSession.shared.data(for: request)
        #expect((refused as? HTTPURLResponse)?.statusCode == 401)
        request.setValue("Bearer \(hookToken)", forHTTPHeaderField: "Authorization")
        let (_, accepted) = try await URLSession.shared.data(for: request)
        #expect((accepted as? HTTPURLResponse)?.statusCode == 202)

        let run = try #require(try await waitForRun(test, automation: "nightly"))
        #expect(run.status == .succeeded && run.trigger == "webhook")
        // The policy let the edit through inside the worktree; the repository itself is untouched.
        #expect(!FileManager.default.fileExists(atPath: repository + "/mock-output.txt"))
        var kept: AutomationRun?
        #expect(try await test.eventually {
            kept = try (try await test.call(DaemonMethod.automationsRuns, ["automationId": "nightly"]))["runs"]!
                .decode([AutomationRun].self).first
            return kept?.worktreePath.map { FileManager.default.fileExists(atPath: $0 + "/mock-output.txt") } ?? false
        })
        let events = try await test.events(try #require(run.sessionID))
        #expect(events.first { $0.kind == .userPrompt }?.text == "Review repo: please write a file (from CI)")
        #expect(events.contains { $0.kind == .permissionResponse && $0.payload["decidedBy"]?.stringValue == "policy" })
        let worktree = try #require(kept?.worktreePath)
        try await test.call(DaemonMethod.automationsDiscardWorktree, ["runId": .string(run.id)])
        #expect(!FileManager.default.fileExists(atPath: worktree))

        // A run that changes nothing leaves no worktree behind.
        var quiet = automation
        quiet.id = "quiet"
        quiet.name = "Quiet"
        quiet.trigger = .manual
        quiet.promptTemplate = "just look"
        try await test.call(DaemonMethod.automationsUpsert, ["automation": try JSONValue(encoding: quiet)])
        try await test.call(DaemonMethod.automationsRun, ["id": "Quiet"])
        let quietRun = try #require(try await waitForRun(test, automation: "quiet"))
        #expect(quietRun.status == .succeeded)
        #expect(try await test.eventually {
            let runs = try (try await test.call(DaemonMethod.automationsRuns, ["automationId": "quiet"]))["runs"]!
                .decode([AutomationRun].self)
            return runs.first?.worktreePath == nil
        })
        // Its name and the start of its id find it too, as `skydock automation runs|delete` pass them.
        for reference in ["Quiet", "quie"] {
            let runs = try (try await test.call(DaemonMethod.automationsRuns, ["automationId": .string(reference)]))["runs"]!
                .decode([AutomationRun].self)
            #expect(runs.map(\.id) == [quietRun.id], "\(reference)")
        }
        await #expect(throws: (any Error).self) { try await test.call(DaemonMethod.automationsRuns, ["automationId": "nobody"]) }
        let deleted = try await test.call(DaemonMethod.automationsDelete, ["id": "QUIET"])
        #expect(deleted["id"]?.stringValue == "quiet")
        await #expect(throws: (any Error).self) { try await test.call(DaemonMethod.automationsDelete, ["id": "quiet"]) }
    }

    @Test func readOnlyRunsAreRefusedEditsAndTimeOut() async throws {
        let test = try TestDaemon()
        let reader = Automation(id: "reader", name: "Reader", provider: .gemini, workspacePath: test.workspace,
                                promptTemplate: "please write a file", permissionPolicy: .readOnly, isolation: .none,
                                timeoutSeconds: 60)
        try await test.call(DaemonMethod.automationsUpsert, ["automation": try JSONValue(encoding: reader)])
        try await test.call(DaemonMethod.automationsRun, ["id": "reader"])
        let run = try #require(try await waitForRun(test, automation: "reader"))
        #expect(run.status == .succeeded && run.summary == "I wasn't allowed to do that.")
        #expect(!FileManager.default.fileExists(atPath: test.workspace + "/mock-output.txt"))

        let slow = Automation(id: "slow", name: "Slow", provider: .claude, workspacePath: test.workspace,
                              promptTemplate: "sleep 60", isolation: .none, timeoutSeconds: Automation.minimumTimeout)
        try await test.call(DaemonMethod.automationsUpsert, ["automation": try JSONValue(encoding: slow)])
        try await test.call(DaemonMethod.automationsRun, ["id": "slow"])
        // One run at a time.
        await #expect(throws: (any Error).self) { try await test.call(DaemonMethod.automationsRun, ["id": "slow"]) }
        let timedOut = try #require(try await waitForRun(test, automation: "slow", seconds: 50))
        #expect(timedOut.status == .timedOut)
    }

    @Test func validatesAutomations() async throws {
        let test = try TestDaemon()
        let missingFolder = Automation(name: "X", provider: .claude, workspacePath: "/nope/nope", promptTemplate: "x")
        await #expect(throws: (any Error).self) {
            try await test.call(DaemonMethod.automationsUpsert, ["automation": try JSONValue(encoding: missingFolder)])
        }
        let notGit = Automation(id: "plain", name: "Plain", provider: .claude, workspacePath: test.workspace, promptTemplate: "x",
                                isolation: .worktree)
        try await test.call(DaemonMethod.automationsUpsert, ["automation": try JSONValue(encoding: notGit)])
        try await test.call(DaemonMethod.automationsRun, ["id": "plain"])
        let run = try #require(try await waitForRun(test, automation: "plain"))
        #expect(run.status == .failed)
        #expect(run.error?.contains("isn't in a git repository") == true)
    }

    @Test func choosesModelsAndKeepsTheTitlesPeopleGive() async throws {
        let test = try TestDaemon()
        func chat(_ id: String) async throws -> ChatSession {
            try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(id)]))["session"]!.decode(ChatSession.self)
        }
        // A model and a title given at the start: the model is used, the agent's title doesn't replace the name.
        let created = try await test.call(DaemonMethod.sessionsCreate, [
            "provider": "claude", "workspacePath": .string(test.workspace), "prompt": "which model? and suggest a title",
            "model": "mock-small", "title": "My review",
        ])
        let named = created[path: "session", "id"]!.stringValue!
        #expect(try await test.wait(named)["answer"]?.stringValue == "Model: mock-small. ")
        var info = try await chat(named)
        #expect(info.title == "My review" && info.customTitle && info.model == "mock-small")
        let models = try (try await test.call(DaemonMethod.sessionsGet, ["id": .string(named)]))["models"]!.decode([AgentModelInfo].self)
        #expect(models.map(\.id) == ["mock-large", "mock-small"])

        // Switching models on the open session.
        try await test.call(DaemonMethod.sessionsSetModel, ["id": .string(named), "model": "mock-large"])
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(named), "text": "which model now?"])
        #expect(try await test.wait(named)["answer"]?.stringValue == "Model: mock-large. ")
        #expect(try await chat(named).model == "mock-large")
        await #expect(throws: (any Error).self) {
            try await test.call(DaemonMethod.sessionsSetModel, ["id": .string(named), "model": "no-such-model"])
        }

        // Without a title, the agent's suggestion is used; a rename then sticks.
        let plain = try await test.createChat("suggest a title")
        _ = try await test.wait(plain)
        info = try await chat(plain)
        #expect(info.title == "Mock title" && !info.customTitle && info.model == "mock-large")
        try await test.call(DaemonMethod.sessionsRename, ["id": .string(plain), "title": "Kept"])
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(plain), "text": "another title please"])
        _ = try await test.wait(plain)
        #expect(try await chat(plain).title == "Kept")

        // The provider's default model applies to new chats; a fork keeps its chat's model.
        try await test.call(DaemonMethod.providersSetSettings, ["settings": ["provider": "claude", "defaultModel": "mock-small"]])
        let defaulted = try await test.createChat("which model?")
        #expect(try await test.wait(defaulted)["answer"]?.stringValue == "Model: mock-small. ")
        let fork = try (try await test.call(DaemonMethod.sessionsFork, ["id": .string(defaulted)]))["session"]!.decode(ChatSession.self)
        #expect(fork.model == "mock-small")
        // The agent starts the fork on its default model; SkyDock puts it back on the chat's.
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(fork.id), "text": "which model now?"])
        #expect(try await test.wait(fork.id)["answer"]?.stringValue == "Model: mock-small. ")
        // A model the agent doesn't offer: the chat stays on the agent's and says so.
        try await test.call(DaemonMethod.providersSetSettings, ["settings": ["provider": "gpt", "defaultModel": "retired-model"]])
        let retired = try await test.createChat("which model?", provider: "gpt")
        #expect(try await test.wait(retired)["answer"]?.stringValue == "Model: mock-large. ")
        #expect(try await chat(retired).model == "mock-large")
        #expect(try await test.events(retired).contains { $0.kind == .info && ($0.text ?? "").contains("retired-model") })
    }

    @Test func aNewSignInRestartsIdleAgents() async throws {
        let test = try TestDaemon()
        let id = try await test.createChat("hello")
        _ = try await test.wait(id)
        #expect(await DaemonQueue.run { test.daemon.pool.count } == 1)
        // A default model doesn't change how the agent starts: it keeps running.
        try await test.call(DaemonMethod.providersSetSettings, ["settings": ["provider": "claude", "defaultModel": "mock-small"]])
        #expect(await DaemonQueue.run { test.daemon.pool.count } == 1)
        // A new sign-in does: the idle agent stops, and the chat carries on with a new one.
        try await test.call(DaemonMethod.providersSetSettings,
                            ["settings": ["provider": "claude", "defaultModel": "mock-small", "chatAuth": "subscription"]])
        #expect(await DaemonQueue.run { test.daemon.pool.count } == 0)
        try await test.call(DaemonMethod.sessionsPrompt, ["id": .string(id), "text": "again"])
        // The mock agent forgets its sessions when it stops, so SkyDock brings the chat so far.
        let answer = try await test.wait(id)["answer"]?.stringValue ?? ""
        #expect(answer.contains("Assistant: Echo: hello") && answer.hasSuffix("again"))
        #expect(await DaemonQueue.run { test.daemon.pool.count } == 1)
    }

    @Test func installsAndRunsSkyDocksAdapter() async throws {
        // A manifest pinning a version, and a stand-in for Node.js and npm: `node --version`
        // answers, `node npm-cli.js ci` lays out the package (or fails on request), and running
        // the adapter script starts the mock agent.
        let scratch = TemporaryFolder()
        let manifests = scratch.path + "/Adapters"
        try FileManager.default.createDirectory(atPath: manifests + "/claude", withIntermediateDirectories: true)
        try #"{"name":"skydock-adapter-claude","private":true,"dependencies":{"@agentclientprotocol/claude-agent-acp":"9.9.9"}}"#
            .write(toFile: manifests + "/claude/package.json", atomically: true, encoding: .utf8)
        try #"{"lockfileVersion":3}"#.write(toFile: manifests + "/claude/package-lock.json", atomically: true, encoding: .utf8)
        let failFlag = scratch.path + "/fail-npm"
        let calls = scratch.path + "/npm-calls"
        let package = "node_modules/@agentclientprotocol/claude-agent-acp"
        let node = scratch.path + "/node"
        try """
        #!/bin/sh
        case "$1" in
          --version) echo v99.1.0 ;;
          *npm-cli.js)
            echo "$@" >> '\(calls)'
            if [ -f '\(failFlag)' ]; then echo "npm error code E404"; echo "npm error 404 Not Found"; exit 1; fi
            mkdir -p \(package)/dist
            printf '{"name":"@agentclientprotocol/claude-agent-acp","version":"9.9.9","bin":{"claude-agent-acp":"dist/index.js"}}' > \(package)/package.json
            echo "// adapter" > \(package)/dist/index.js ;;
          *) exec '\(Daemond.path!)' mock-agent ;;
        esac
        """.write(toFile: node, atomically: true, encoding: .utf8)
        chmod(node, 0o755)
        try "".write(toFile: failFlag, atomically: true, encoding: .utf8)

        let test = try TestDaemon(extraEnvironment: ["SKYDOCK_ACP_COMMAND_CLAUDE": "", "SKYDOCK_ADAPTERS_DIR": manifests,
                                                     "SKYDOCK_NODE": node, "SKYDOCK_NPM_CLI": scratch.path + "/npm-cli.js"])
        // A failed install (here, at start and when asked) says why and leaves nothing half-done.
        // (Until it's installed, a Claude adapter on this Mac's PATH may run instead.)
        func claudeStatus() async throws -> ProviderStatus? {
            try (try await test.call(DaemonMethod.providersStatus))["providers"]!.decode([ProviderStatus].self)
                .first { $0.provider == .claude }
        }
        await #expect(throws: (any Error).self) { try await test.call(DaemonMethod.providersInstall, ["provider": "claude"]) }
        #expect(try await test.eventually { try await claudeStatus()?.adapter?.state == .failed })
        var claude = try await claudeStatus()
        #expect(claude?.adapter?.testedVersion == "9.9.9" && claude?.adapter?.installedVersion == nil)
        #expect(claude?.adapter?.source != .skydock)
        #expect(claude?.adapter?.detail?.contains("E404") == true)
        let adapters = test.folder.path + "/home/adapters/claude"
        #expect(!FileManager.default.fileExists(atPath: adapters + "/current"))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: adapters))?.contains { $0.hasPrefix(".install-") } != true)

        // Installed: run with Node.js, checked, and used for chats.
        try FileManager.default.removeItem(atPath: failFlag)
        let installed = try (try await test.call(DaemonMethod.providersInstall, ["provider": "claude"]))["providers"]!
            .decode([ProviderStatus].self)
        #expect(installed.first?.state == .ready && installed.first?.adapter?.source == .skydock)
        #expect(installed.first?.adapter?.installedVersion == "9.9.9" && installed.first?.adapter?.needsInstall == false)
        #expect(installed.first?.command.first == node && installed.first?.command.last?.hasSuffix("dist/index.js") == true)
        let npmCalls = try String(contentsOfFile: calls, encoding: .utf8)
        #expect(npmCalls.contains("ci --ignore-scripts") && npmCalls.contains("--omit=dev"))
        #expect(try String(contentsOfFile: adapters + "/current", encoding: .utf8) == "9.9.9\n")
        let id = try await test.createChat("hello adapter")
        #expect(try await test.wait(id)["answer"]?.stringValue == "Echo: hello adapter")

        // Up to date: asking again doesn't reinstall; --force does.
        let before = npmCalls.split(separator: "\n").count
        try await test.call(DaemonMethod.providersInstall, ["provider": "claude"])
        #expect(try String(contentsOfFile: calls, encoding: .utf8).split(separator: "\n").count == before)
        try await test.call(DaemonMethod.providersInstall, ["provider": "claude", "force": true])
        #expect(try String(contentsOfFile: calls, encoding: .utf8).split(separator: "\n").count == before + 1)
        claude = try await claudeStatus()
        #expect(claude?.adapter?.source == .skydock && claude?.adapter?.state == .idle)

        // Providers SkyDock doesn't install say so; a command of your own wins over SkyDock's adapter.
        await #expect(throws: (any Error).self) { try await test.call(DaemonMethod.providersInstall, ["provider": "antigravity"]) }
        try await test.call(DaemonMethod.providersSetSettings,
                            ["settings": ["provider": "claude", "customCommand": .array([.string(Daemond.path!), "mock-agent"])]])
        claude = try await claudeStatus()
        #expect(claude?.adapter?.source == .custom)
        try await test.call(DaemonMethod.providersSetAutoInstall, ["enabled": false])
        #expect(try await test.call(DaemonMethod.providersStatus)["autoInstall"]?.boolValue == false)
    }

    @Test func explainsGeminisRetiredGoogleSignIn() async throws {
        let test = try TestDaemon(extraEnvironment: ["MOCK_RETIRED_SIGNIN": "1"])
        let refused = try (try await test.call(DaemonMethod.providersCheck, ["provider": "gemini"]))["providers"]!
            .decode([ProviderStatus].self)
        #expect(refused.first?.state == .needsAuth)
        #expect(refused.first?.detail?.contains("Antigravity") == true)
        // A Gemini API key signs Gemini CLI in, and Antigravity shares it.
        try await test.call(DaemonMethod.secretsSet, ["name": "GEMINI_API_KEY", "value": "test-key"])
        let gemini = try (try await test.call(DaemonMethod.providersCheck, ["provider": "gemini"]))["providers"]!
            .decode([ProviderStatus].self)
        #expect(gemini.first?.state == .ready && gemini.first?.hasAPIKey == true)
        let status = try (try await test.call(DaemonMethod.providersStatus))["providers"]!.decode([ProviderStatus].self)
        #expect(status.first { $0.provider == .antigravity }?.hasAPIKey == true)
        let plain = try TestDaemon()
        let chat = try await plain.createChat("hello antigravity", provider: "agy")
        #expect(try await plain.wait(chat)["answer"]?.stringValue == "Echo: hello antigravity")
    }

    @Test func namesAMissingScriptInterpreter() throws {
        let folder = TemporaryFolder()
        let script = folder.path + "/agent-acp"
        try "#!/nonexistent/node/bin/node\nconsole.log('hi')\n".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        #expect(AgentProcess.missingInterpreter(of: script) == "/nonexistent/node/bin/node")
        do {
            _ = try AgentProcess.spawn([script], environment: [:], cwd: folder.path)
            Issue.record("spawn should fail")
        } catch {
            #expect("\(error)".contains("/nonexistent/node/bin/node, which isn't there any more"))
        }
        let fine = folder.path + "/fine"
        try "#!/bin/sh\necho hi\n".write(toFile: fine, atomically: true, encoding: .utf8)
        #expect(AgentProcess.missingInterpreter(of: fine) == nil)
        #expect(AgentProcess.missingInterpreter(of: folder.path + "/absent") == nil)
    }
}
