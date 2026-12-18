import Foundation
import Testing
@testable import SkyDockDaemonCore
@testable import SkyDockKit

/// A folder that's removed when the test ends.
final class TemporaryFolder {
    let path: String

    init() {
        // Short: Unix socket paths are limited to 104 bytes.
        path = NSTemporaryDirectory() + "sd-" + UUID().uuidString.prefix(8).lowercased()
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }
}

@Suite struct StoreTests {
    @Test func upgradesAVersionOneDatabase() throws {
        let folder = TemporaryFolder()
        let path = folder.path + "/old.db"
        do {
            // A SkyDock 2.0 database: version 1's tables, with a chat that has events and an
            // automation that has a run.
            let db = try SQLiteDatabase(path: path)
            try db.execute("PRAGMA foreign_keys=ON")
            try db.execute(Store.version1Schema + "PRAGMA user_version=1;")
            try db.execute("""
            INSERT INTO sessions(id, title, provider, transport, workspace_path, status, created_at, updated_at)
                VALUES('old', 'Old chat', 'gpt', 'acp', '/w', 'idle', 1, 1);
            INSERT INTO session_events(session_id, seq, kind, payload_json, ts) VALUES('old', 0, 'user_prompt', '{"text":"hi"}', 1);
            INSERT INTO automations(id, name, provider, transport, workspace_path, prompt_template, trigger_type,
                permission_policy, isolation, timeout_sec, created_at, updated_at)
                VALUES('nightly', 'Nightly', 'claude', 'acp', '/w', 'Go', 'manual', 'ask', 'none', 60, 1, 1);
            INSERT INTO automation_runs(id, automation_id, trigger, status, started_at) VALUES('run', 'nightly', 'manual', 'succeeded', 1);
            """)
            #expect(throws: (any Error).self) {
                try db.execute("INSERT INTO sessions(id, title, provider, transport, workspace_path, status, created_at, updated_at) "
                               + "VALUES('new', 'New', 'antigravity', 'acp', '/w', 'idle', 1, 1)")
            }
        }
        let store = try Store(path: path)
        #expect(try store.db.query("PRAGMA user_version").first?.int("user_version") == Int64(Store.schemaVersion))
        let old = try #require(try store.session(id: "old"))
        #expect(old.title == "Old chat" && old.model == nil && !old.customTitle)
        // Rebuilding the tables kept what points at them.
        #expect(try store.events(sessionID: "old").count == 1)
        #expect(try store.runs(automationID: "nightly").count == 1)
        #expect(try store.db.query("PRAGMA foreign_keys").first?.int("foreign_keys") == 1)
        #expect(try store.db.query("SELECT name FROM sqlite_master WHERE name='sessions_updated'").count == 1)

        var chat = ChatSession(title: "Mine", provider: .antigravity, workspacePath: "/w", model: "sonnet", customTitle: true)
        try store.saveSession(chat)
        chat = try #require(try store.session(id: chat.id))
        #expect(chat.provider == .antigravity && chat.model == "sonnet" && chat.customTitle)
        // Version 6: chats through the gateway, with no folder.
        try store.saveSession(ChatSession(id: "llm", title: "Ask", provider: .gpt, transport: .llm, workspacePath: "", model: "skydock/auto"))
        #expect(try store.session(id: "llm")?.transport == .llm)
        #expect(try store.db.query("SELECT name FROM sqlite_master WHERE name='sessions_task'").count == 1)
        try store.saveProviderSettings(ProviderSettings(provider: .gpt, defaultModel: "gpt-small"))
        #expect(try store.providerSettings(.gpt).defaultModel == "gpt-small")
        let automation = Automation(name: "Nightly", provider: .antigravity, workspacePath: "/w", promptTemplate: "Go", model: "haiku")
        try store.saveAutomation(automation)
        #expect(try store.automation(id: automation.id)?.model == "haiku")
        // Deleting still cascades.
        try store.deleteSession(id: "old")
        #expect(try store.events(sessionID: "old").isEmpty)
    }

    @Test func searchFindsWordsInTheConversation() throws {
        let folder = TemporaryFolder()
        let store = try Store(path: folder.path + "/search.db")
        let chat = ChatSession(title: "Untitled", provider: .gpt, transport: .llm, workspacePath: "")
        try store.saveSession(chat)
        _ = try store.appendEvent(SessionEvent(sessionID: chat.id, seq: 0, kind: .userPrompt, payload: ["text": "How does QUIC work?"]))
        _ = try store.appendEvent(SessionEvent(sessionID: chat.id, seq: 1, kind: .textChunk, payload: ["text": "It runs on \"UDP\" 100%."]))
        _ = try store.appendEvent(SessionEvent(sessionID: chat.id, seq: 2, kind: .toolCall, payload: ["title": "hidden-word"]))
        try store.saveSession(ChatSession(title: "Other", provider: .claude, workspacePath: "/w"))
        #expect(try store.sessions(query: "quic").map(\.id) == [chat.id])
        #expect(try store.sessions(query: "\"UDP\"").map(\.id) == [chat.id])
        #expect(try store.sessions(query: "100%").map(\.id) == [chat.id])
        #expect(try store.sessions(query: "hidden-word").isEmpty)
        #expect(try store.sessions(query: "Other").count == 1)
    }

    @Test func savingAChatKeepsItsEvents() throws {
        let folder = TemporaryFolder()
        let store = try Store(path: folder.path + "/t.db")
        var chat = ChatSession(title: "One", provider: .claude, workspacePath: "/w")
        try store.saveSession(chat)
        try store.appendEvent(SessionEvent(sessionID: chat.id, seq: 0, kind: .userPrompt, payload: ["text": "hi"]))
        try store.appendEvent(SessionEvent(sessionID: chat.id, seq: 1, kind: .textChunk, payload: ["text": "hello"]))
        // Updating the chat must not delete its events (INSERT OR REPLACE would, through the cascade).
        chat.title = "Renamed"
        chat.status = .running
        try store.saveSession(chat)
        #expect(try store.events(sessionID: chat.id).count == 2)
        #expect(try store.session(id: chat.id)?.title == "Renamed")
        #expect(try store.maxSeq(sessionID: chat.id) == 1)
        #expect(try store.maxSeq(sessionID: "none") == -1)
        // Seq numbers are unique per chat.
        #expect(throws: (any Error).self) {
            try store.appendEvent(SessionEvent(sessionID: chat.id, seq: 1, kind: .info, payload: [:]))
        }
        // Deleting the chat deletes its events.
        try store.deleteSession(id: chat.id)
        #expect(try store.events(sessionID: chat.id).isEmpty)
    }

    @Test func listsSearchesAndRecovers() throws {
        let folder = TemporaryFolder()
        let store = try Store(path: folder.path + "/t.db")
        let a = ChatSession(title: "Fix 100% of tests", provider: .claude, workspacePath: "/w/api", status: .running)
        let b = ChatSession(title: "Docs", provider: .gemini, workspacePath: "/w/site", archived: true)
        try store.saveSession(a)
        try store.saveSession(b)
        #expect(try store.sessions().map(\.id) == [a.id])
        #expect(try store.sessions(includeArchived: true).count == 2)
        #expect(try store.sessions(query: "100%").map(\.id) == [a.id])
        #expect(try store.sessions(includeArchived: false, query: "site").isEmpty)
        #expect(try store.sessions(includeArchived: true, provider: .gemini).map(\.id) == [b.id])
        #expect(try store.markInterruptedSessions(message: "restarted") == 1)
        #expect(try store.session(id: a.id)?.status == .idle)
        #expect(try store.session(id: a.id)?.lastError == "restarted")

        try store.appendEvent(SessionEvent(sessionID: a.id, seq: 0, kind: .userPrompt, payload: ["text": "x"]))
        let fork = ChatSession(title: "Fork", provider: .claude, workspacePath: "/w/api")
        try store.saveSession(fork)
        try store.copyEvents(from: a.id, to: fork.id)
        #expect(try store.events(sessionID: fork.id).first?.text == "x")
    }

    @Test func keepsMCPProfilesConsistent() throws {
        let folder = TemporaryFolder()
        let store = try Store(path: folder.path + "/t.db")
        let defaultProfile = try store.defaultMCPProfile()
        #expect(defaultProfile.isDefault && defaultProfile.includeSkyDockTools)
        #expect(try store.defaultMCPProfile().id == defaultProfile.id)

        let server = MCPServerConfig(name: "github", transport: .http, url: "https://example.com/mcp",
                                     secretHeaders: ["Authorization": "user.github"])
        try store.saveMCPServer(server)
        var profile = MCPProfile(name: "DB read-only", serverIDs: [server.id], isDefault: true)
        try store.saveMCPProfile(profile)
        #expect(try store.mcpProfiles().filter(\.isDefault).map(\.id) == [profile.id])
        // Names are unique.
        #expect(throws: (any Error).self) { try store.saveMCPServer(MCPServerConfig(name: "github", transport: .stdio, command: "x")) }

        // A chat using the profile keeps working when the profile is saved again.
        let chat = ChatSession(title: "c", provider: .gpt, workspacePath: "/w", mcpProfileID: profile.id)
        try store.saveSession(chat)
        profile.name = "DB"
        try store.saveMCPProfile(profile)
        #expect(try store.session(id: chat.id)?.mcpProfileID == profile.id)

        try store.deleteMCPServer(id: server.id)
        #expect(try store.mcpProfile(id: profile.id)?.serverIDs.isEmpty == true)
        #expect(try store.mcpServers().isEmpty)
    }

    @Test func recordsAutomationsAndRuns() throws {
        let folder = TemporaryFolder()
        let store = try Store(path: folder.path + "/t.db")
        var automation = Automation(name: "Nightly", provider: .claude, workspacePath: "/w", promptTemplate: "go",
                                    trigger: .cron, triggerConfig: ["expression": "0 2 * * *"], allowedTools: ["npm test"])
        try store.saveAutomation(automation)
        let run = AutomationRun(automationID: automation.id, trigger: "cron", status: .running)
        try store.saveRun(run)
        // Saving the automation again keeps its runs.
        automation.enabled = false
        try store.saveAutomation(automation)
        #expect(try store.runs(automationID: automation.id).count == 1)
        #expect(try store.automation(id: automation.id)?.allowedTools == ["npm test"])
        #expect(try store.automation(id: automation.id)?.triggerConfig["expression"]?.stringValue == "0 2 * * *")
        try store.markInterruptedRuns()
        #expect(try store.run(id: run.id)?.status == .failed)
        try store.deleteAutomation(id: automation.id)
        #expect(try store.runs(automationID: automation.id).isEmpty)
    }

    @Test func keepsTheDatabasePrivate() throws {
        let folder = TemporaryFolder()
        let path = folder.path + "/db/t.db"
        let store = try Store(path: path)
        try store.setValue("1", for: "k")
        #expect(try store.value("k") == "1")
        try store.setValue(nil, for: "k")
        #expect(try store.value("k") == nil)
        let mode = (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
        let folderMode = (try FileManager.default.attributesOfItem(atPath: folder.path + "/db")[.posixPermissions] as? NSNumber)?.intValue
        #expect(folderMode == 0o700)
        // Opening again doesn't migrate twice.
        _ = try Store(path: path)
    }

    // MARK: Shared context (version 4)

    @Test func upgradesAVersionThreeDatabase() throws {
        let folder = TemporaryFolder()
        let path = folder.path + "/v3.db"
        do {
            let store = try Store(path: path)
            try store.saveSession(ChatSession(id: "kept", title: "Kept", provider: .claude, workspacePath: "/w"))
            // Roll it back to version 3's shape.
            try store.db.execute("""
            DROP TABLE handoffs; DROP TABLE artifacts; DROP TABLE memory_fts; DROP TABLE memory_entries; DROP TABLE tasks;
            DROP INDEX sessions_task; ALTER TABLE sessions DROP COLUMN task_id; ALTER TABLE provider_settings DROP COLUMN chat_auth;
            ALTER TABLE provider_settings DROP COLUMN automation_auth; ALTER TABLE automations DROP COLUMN max_cost_usd;
            ALTER TABLE provider_settings DROP COLUMN gateway_model;
            PRAGMA user_version=3;
            """)
        }
        let store = try Store(path: path)
        #expect(try store.db.query("PRAGMA user_version").first?.int("user_version") == Int64(Store.schemaVersion))
        #expect(store.hasFullTextSearch)
        var chat = try #require(try store.session(id: "kept"))
        #expect(chat.taskID == nil)
        let task = AgentTask(title: "Login", workspacePath: "/w")
        try store.saveTask(task)
        chat.taskID = task.id
        try store.saveSession(chat)
        #expect(try store.sessions(taskID: task.id).map(\.id) == ["kept"])
        try store.saveProviderSettings(ProviderSettings(provider: .claude, chatAuth: .subscription, automationAuth: .gateway,
                                                        gatewayModel: "skydock/fast"))
        let settings = try store.providerSettings(.claude)
        #expect(settings.chatAuth == .subscription && settings.automationAuth == .gateway && settings.gatewayModel == "skydock/fast")
        let automation = Automation(name: "Capped", provider: .claude, workspacePath: "/w", promptTemplate: "Go", maxCostUSD: 3)
        try store.saveAutomation(automation)
        #expect(try store.automation(id: automation.id)?.maxCostUSD == 3)
        let run = AutomationRun(automationID: automation.id, sessionID: "kept", trigger: "manual", status: .running)
        try store.saveRun(run)
        #expect(try store.run(sessionID: "kept")?.id == run.id)
        #expect(try store.db.query("PRAGMA secure_delete").first?.int("secure_delete") == 1)
    }

    @Test func versionsSearchesAndRestoresNotes() throws {
        let folder = TemporaryFolder()
        let store = try Store(path: folder.path + "/m.db")
        let workspace = Store.MemoryPlace(.workspace, "/repo")
        let other = Store.MemoryPlace(.workspace, "/other")
        let first = try store.writeMemory(place: workspace, key: "test-command", content: "Run the tests with pytest -q",
                                          tags: ["Testing", "testing", " ci "], source: "claude")
        #expect(first.version == 1 && first.tags == ["ci", "testing"])
        // Writing the key again is a new version of the same note.
        let second = try store.writeMemory(place: workspace, key: "test-command", content: "Run make test", source: "gpt",
                                           expectedVersion: 1)
        #expect(second.id == first.id && second.version == 2 && second.source == "gpt")
        // The search index follows the new text.
        #expect(try store.searchMemory("pytest", in: [workspace]).isEmpty)
        #expect(try store.searchMemory("make", in: [workspace]).first?.version == 2)
        // A stale version is a conflict, not a silent overwrite.
        #expect(throws: Store.MemoryError.conflict(current: 2)) {
            try store.writeMemory(place: workspace, key: "test-command", content: "x", source: "gemini", expectedVersion: 1)
        }
        #expect(throws: Store.MemoryError.conflict(current: 0)) {
            try store.writeMemory(place: workspace, key: "brand-new", content: "x", source: "gemini", expectedVersion: 3)
        }
        #expect(throws: Store.MemoryError.self) { try store.writeMemory(place: workspace, key: "", content: "x", source: "u") }
        try store.writeMemory(place: other, key: "secret-plan", content: "Only for the other folder", source: "user")
        try store.writeMemory(place: .global, key: "style", content: "Prefer small commits and tested changes", source: "user")

        // Words match by stem and prefix; other folders stay out.
        let found = try store.searchMemory("testing", in: [workspace, .global])
        #expect(found.map(\.key) == ["test-command", "style"])
        #expect(try store.searchMemory("plan", in: [workspace, .global]).isEmpty)
        #expect(try store.searchMemory("comm", in: [.global]).first?.key == "style")
        // Query syntax in what an agent types is just words.
        #expect(try store.searchMemory("\"make\" OR NEAR(* -", in: [workspace]).first?.key == "test-command")
        #expect(Store.searchWords("C++ \"quoted\" a NEAR/2") == ["quoted", "near"])

        // Deleting leaves a tombstone that can be restored; pinned notes list first.
        try store.deleteMemory(id: first.id)
        #expect(try store.memoryEntries(in: [workspace]).isEmpty)
        #expect(try store.searchMemory("make", in: [workspace]).isEmpty)
        #expect(try store.memoryEntries(in: [workspace], includeDeleted: true).count == 1)
        // The same holds when a chat reaches several places (its folder and every chat's notes).
        #expect(try store.memoryEntries(in: [workspace, .global]).map(\.key) == ["style"])
        #expect(try store.memoryEntries(in: [.global, workspace]).map(\.key) == ["style"])
        try store.restoreMemory(id: first.id)
        try store.pinMemory(id: first.id, pinned: true)
        #expect(try store.memoryEntries(in: [workspace], pinnedOnly: true).map(\.key) == ["test-command"])
        #expect(try store.memoryEntries(in: [workspace, .global], pinnedOnly: true).map(\.key) == ["test-command"])
        #expect(try store.memoryEntries(in: [.global, workspace], pinnedOnly: true).map(\.key) == ["test-command"])
        #expect(throws: Store.MemoryError.notFound) { try store.pinMemory(id: "mem_nope", pinned: true) }
        // A deleted note written again comes back as the next version.
        try store.deleteMemory(id: first.id)
        let revived = try store.writeMemory(place: workspace, key: "test-command", content: "Back", source: "user")
        #expect(revived.version == 3 && revived.deletedAt == nil)
        #expect(try store.allMemoryEntries().count == 3)
        #expect(try store.searchAllMemory("folder").first?.key == "secret-plan")

        // Old tombstones are purged.
        try store.deleteMemory(id: revived.id)
        try store.db.run("UPDATE memory_entries SET deleted_at = 1 WHERE id = ?", [.text(revived.id)])
        try store.purgeDeletedMemory()
        #expect(try store.memoryEntry(id: revived.id) == nil)
        #expect(try store.searchMemory("back", in: [workspace]).isEmpty)

        // The index matches the notes exactly after all of that (FTS5 checks it against the table).
        #expect(store.hasFullTextSearch)
        try store.db.execute("INSERT INTO memory_fts(memory_fts, rank) VALUES('integrity-check', 1)")
        // No trigger writes to it: with trusted_schema off, the SQLite in macOS 13 to 15 refuses that.
        #expect(try store.db.query("SELECT name FROM sqlite_master WHERE type = 'trigger'").isEmpty)
    }

    @Test func dropsTheOldSearchTriggers() throws {
        let folder = TemporaryFolder()
        let path = folder.path + "/old.db"
        // A database from before the change, with the triggers that kept the index in step.
        do {
            let store = try Store(path: path)
            try store.db.execute("""
            CREATE TRIGGER memory_fts_insert AFTER INSERT ON memory_entries BEGIN
                INSERT INTO memory_fts(rowid, mem_key, content, tags_json) VALUES(new.seq, new.mem_key, new.content, new.tags_json);
            END;
            """)
        }
        let store = try Store(path: path)
        #expect(try store.db.query("SELECT name FROM sqlite_master WHERE type = 'trigger'").isEmpty)
        // Each note is indexed once, not once by the trigger and again by the write.
        try store.writeMemory(place: .global, key: "k", content: "unique words here", source: "user")
        try store.db.execute("INSERT INTO memory_fts(memory_fts, rank) VALUES('integrity-check', 1)")
        #expect(try store.searchMemory("unique", in: [.global]).count == 1)
    }

    @Test func keepsArtifactsInlineOrInPrivateFiles() throws {
        let folder = TemporaryFolder()
        let store = try Store(path: folder.path + "/a.db")
        let place = Store.MemoryPlace(.task, "tsk_1")
        let small = try store.saveArtifact(place: place, name: "Plan", kind: "plan", summary: "", body: "1. Read\n2. Fix",
                                           source: "claude", sourceSessionID: "c1")
        #expect(small.lineCount == 2 && small.summary == "1. Read 2. Fix" && small.kind == "plan")
        #expect(try store.artifactBody(id: small.id) == "1. Read\n2. Fix")
        let bigBody = String(repeating: "log line\n", count: 10_000)
        let big = try store.saveArtifact(place: place, name: "Build log", kind: "weird", summary: "The build", body: bigBody,
                                         source: "gpt")
        #expect(big.kind == "note")
        let file = folder.path + "/artifacts/\(big.id).txt"
        #expect(FileManager.default.fileExists(atPath: file))
        #expect((try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try store.artifactBody(id: big.id) == bigBody)
        #expect(try store.artifacts(in: [place]).map(\.id) == [big.id, small.id])
        // A file changed behind SkyDock's back isn't served.
        try Data("tampered".utf8).write(to: URL(fileURLWithPath: file))
        #expect(throws: Store.ArtifactError.self) { try store.artifactBody(id: big.id) }
        try store.deleteArtifact(id: big.id)
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(throws: Store.ArtifactError.self) {
            try store.saveArtifact(place: .global, name: "X", kind: "note", summary: "", body: "x", source: "u")
        }
        #expect(throws: Store.ArtifactError.self) {
            try store.saveArtifact(place: place, name: "two\nlines", kind: "note", summary: "", body: "x", source: "u")
        }

        // Handoffs are kept per task and go when the task does.
        let task = AgentTask(id: "tsk_1", title: "T")
        try store.saveTask(task)
        let capsule = HandoffCapsule(taskID: task.id, from: .init(provider: .claude, sessionID: "c1", title: "A"), to: .gpt,
                                     objective: "O", workspace: .init(root: "/r"), nextInstruction: "Go")
        try store.saveHandoff(capsule, toSessionID: "c2")
        #expect(try store.handoffs(taskID: task.id).map(\.handoffID) == [capsule.handoffID])
        try store.db.run("DELETE FROM tasks WHERE id = ?", [.text(task.id)])
        #expect(try store.handoffs(taskID: task.id).isEmpty)
    }
}
