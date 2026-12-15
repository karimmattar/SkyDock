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
        try store.saveProviderSettings(ProviderSettings(provider: .gpt, defaultModel: "gpt-small"))
        #expect(try store.providerSettings(.gpt).defaultModel == "gpt-small")
        let automation = Automation(name: "Nightly", provider: .antigravity, workspacePath: "/w", promptTemplate: "Go", model: "haiku")
        try store.saveAutomation(automation)
        #expect(try store.automation(id: automation.id)?.model == "haiku")
        // Deleting still cascades.
        try store.deleteSession(id: "old")
        #expect(try store.events(sessionID: "old").isEmpty)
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
}
