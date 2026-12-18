import Foundation
import SkyDockKit

/// The agent hub's database: the single source of truth for chats, their events, MCP servers
/// and profiles, automations and their runs, remote agents, provider settings and the shared
/// context agents pass between them (tasks, memory, artifacts and handoffs).
///
/// SQLite in WAL mode at `~/Library/Application Support/SkyDock/skydock.db`, readable only by
/// the person (0600). Secrets never go in here: only the names of Keychain items. Deleted rows
/// are overwritten (`secure_delete`), so a removed note or chat doesn't linger in free pages.
public final class Store: @unchecked Sendable {
    let db: SQLiteDatabase
    public let path: String
    public static let schemaVersion = 7
    /// Version 1's list of providers, taken out in version 3: the service checks provider names
    /// itself, so a new agent needs no migration.
    static let providerCheck = "CHECK(provider IN ('claude','gpt','gemini'))"
    /// Version 1's list of chat transports, taken out of `sessions` in version 6 (chats through
    /// the gateway are `llm`); the service checks transports itself.
    static let transportCheck = "CHECK(transport IN ('acp','a2a'))"

    public init(path: String) throws {
        self.path = path
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        db = try SQLiteDatabase(path: path)
        try db.execute("PRAGMA journal_mode=WAL")
        try db.execute("PRAGMA foreign_keys=ON")
        try db.execute("PRAGMA synchronous=NORMAL")
        try db.execute("PRAGMA secure_delete=ON")
        // Nothing SkyDock stores needs SQL functions run from the schema itself.
        try db.execute("PRAGMA trusted_schema=OFF")
        artifactsFolder = (folder as NSString).appendingPathComponent("artifacts")
        try migrate()
        hasFullTextSearch = (try? ensureMemorySearchIndex()) ?? false
        Self.tightenPermissions(path)
    }

    /// Artifact bodies over `ArtifactRecord.inlineLimit` live here, one 0600 file each.
    let artifactsFolder: String
    /// Whether this SQLite has full-text search (FTS5); memory search falls back to LIKE without it.
    var hasFullTextSearch = false

    /// The database and its WAL files are the person's alone.
    static func tightenPermissions(_ path: String) {
        for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: path + suffix) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path + suffix)
        }
    }

    /// The tables as SkyDock 2.0 created them (version 1); later versions change them in `migrate()`.
    static let version1Schema = """
        CREATE TABLE IF NOT EXISTS mcp_profiles(
            id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE, server_ids_json TEXT NOT NULL DEFAULT '[]',
            include_skydock INTEGER NOT NULL DEFAULT 1, is_default INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS mcp_servers(
            id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE,
            transport TEXT NOT NULL CHECK(transport IN ('stdio','http')),
            command TEXT, args_json TEXT NOT NULL DEFAULT '[]', env_json TEXT NOT NULL DEFAULT '{}',
            secret_env_json TEXT NOT NULL DEFAULT '{}', url TEXT, headers_json TEXT NOT NULL DEFAULT '{}',
            secret_headers_json TEXT NOT NULL DEFAULT '{}', enabled INTEGER NOT NULL DEFAULT 1,
            created_at REAL NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS a2a_agents(
            id TEXT PRIMARY KEY, name TEXT NOT NULL, card_url TEXT NOT NULL, endpoint_url TEXT,
            provider TEXT NOT NULL CHECK(provider IN ('claude','gpt','gemini')),
            auth_secret TEXT, protocol_version TEXT, description TEXT, skills_json TEXT NOT NULL DEFAULT '[]',
            streaming INTEGER NOT NULL DEFAULT 0, enabled INTEGER NOT NULL DEFAULT 1,
            created_at REAL NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS sessions(
            id TEXT PRIMARY KEY, title TEXT NOT NULL,
            provider TEXT NOT NULL CHECK(provider IN ('claude','gpt','gemini')),
            transport TEXT NOT NULL CHECK(transport IN ('acp','a2a')),
            external_id TEXT, workspace_path TEXT NOT NULL, permission_mode TEXT,
            mcp_profile_id TEXT REFERENCES mcp_profiles(id) ON DELETE SET NULL,
            status TEXT NOT NULL CHECK(status IN ('idle','running','awaiting_approval','error')),
            origin TEXT NOT NULL DEFAULT 'user', parent_id TEXT,
            a2a_agent_id TEXT REFERENCES a2a_agents(id) ON DELETE SET NULL,
            archived INTEGER NOT NULL DEFAULT 0, last_message TEXT, last_error TEXT,
            created_at REAL NOT NULL, updated_at REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS sessions_updated ON sessions(updated_at DESC);
        CREATE TABLE IF NOT EXISTS session_events(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            seq INTEGER NOT NULL, kind TEXT NOT NULL, payload_json TEXT NOT NULL, ts REAL NOT NULL,
            UNIQUE(session_id, seq));
        CREATE TABLE IF NOT EXISTS automations(
            id TEXT PRIMARY KEY, name TEXT NOT NULL,
            provider TEXT NOT NULL CHECK(provider IN ('claude','gpt','gemini')),
            transport TEXT NOT NULL CHECK(transport IN ('acp','a2a')),
            a2a_agent_id TEXT REFERENCES a2a_agents(id) ON DELETE SET NULL,
            workspace_path TEXT NOT NULL, prompt_template TEXT NOT NULL,
            trigger_type TEXT NOT NULL CHECK(trigger_type IN ('manual','cron','hotkey','fsevent','webhook')),
            trigger_config_json TEXT NOT NULL DEFAULT '{}',
            mcp_profile_id TEXT REFERENCES mcp_profiles(id) ON DELETE SET NULL,
            permission_mode TEXT, permission_policy TEXT NOT NULL,
            allowed_tools_json TEXT NOT NULL DEFAULT '[]', isolation TEXT NOT NULL,
            timeout_sec INTEGER NOT NULL, enabled INTEGER NOT NULL DEFAULT 1, exposed INTEGER NOT NULL DEFAULT 0,
            last_run_at REAL, created_at REAL NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS automation_runs(
            id TEXT PRIMARY KEY, automation_id TEXT NOT NULL REFERENCES automations(id) ON DELETE CASCADE,
            session_id TEXT, trigger TEXT NOT NULL, status TEXT NOT NULL, started_at REAL NOT NULL,
            finished_at REAL, summary TEXT, worktree_path TEXT, error TEXT);
        CREATE INDEX IF NOT EXISTS runs_by_automation ON automation_runs(automation_id, started_at DESC);
        CREATE TABLE IF NOT EXISTS provider_settings(
            provider TEXT PRIMARY KEY, custom_command_json TEXT, default_mode TEXT, updated_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    """

    func migrate() throws {
        let version = try db.query("PRAGMA user_version").first?.int("user_version") ?? 0
        guard version < Self.schemaVersion else { return }
        // Rebuilding a table (version 3) with foreign keys on would cascade its DROP to the rows
        // that point at it (a chat's events). The switch only works outside a transaction.
        let rebuilding = version < 6
        if rebuilding { try db.execute("PRAGMA foreign_keys=OFF") }
        defer { if rebuilding { try? db.execute("PRAGMA foreign_keys=ON") } }
        try db.transaction {
            if version < 1 {
                try db.execute(Self.version1Schema)
            }
            if version < 2 {
                // Models (a chat's, an automation's, each provider's default) and whether a chat's title is the person's own.
                try db.execute("""
                ALTER TABLE sessions ADD COLUMN model TEXT;
                ALTER TABLE sessions ADD COLUMN custom_title INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE provider_settings ADD COLUMN default_model TEXT;
                ALTER TABLE automations ADD COLUMN model TEXT;
                """)
            }
            if version < 3 {
                // SQLite can't drop a CHECK in place: copy each table into one without it.
                for table in ["a2a_agents", "sessions", "automations"] {
                    guard let sql = try db.query("SELECT sql FROM sqlite_master WHERE type='table' AND name=?",
                                                 [.text(table)]).first?.string("sql"),
                          sql.contains(Self.providerCheck) else { continue }
                    let rebuilt = sql.replacingOccurrences(of: " " + Self.providerCheck, with: "")
                        .replacingOccurrences(of: "CREATE TABLE \(table)(", with: "CREATE TABLE \(table)_v3(")
                    guard rebuilt.hasPrefix("CREATE TABLE \(table)_v3(") else {
                        throw SQLiteDatabase.Error(code: 1, message: "Unexpected schema for \(table)")
                    }
                    try db.execute(rebuilt)
                    try db.execute("INSERT INTO \(table)_v3 SELECT * FROM \(table); DROP TABLE \(table); "
                                   + "ALTER TABLE \(table)_v3 RENAME TO \(table);")
                }
                try db.execute("CREATE INDEX IF NOT EXISTS sessions_updated ON sessions(updated_at DESC);")
                if !(try db.query("PRAGMA foreign_key_check")).isEmpty {
                    throw SQLiteDatabase.Error(code: 1, message: "The upgraded database has broken references")
                }
            }
            if version < 4 {
                try db.execute(Self.version4Schema)
            }
            if version < 5 {
                try db.execute(Self.version5Schema)
            }
            if version < 6 {
                try rebuild("sessions", removing: Self.transportCheck)
                try db.execute("""
                CREATE INDEX IF NOT EXISTS sessions_updated ON sessions(updated_at DESC);
                CREATE INDEX IF NOT EXISTS sessions_task ON sessions(task_id);
                """)
                if !(try db.query("PRAGMA foreign_key_check")).isEmpty {
                    throw SQLiteDatabase.Error(code: 1, message: "The upgraded database has broken references")
                }
            }
            if version < 7 {
                // The gateway model an agent's requests go to when it runs through the gateway.
                try db.execute("ALTER TABLE provider_settings ADD COLUMN gateway_model TEXT;")
            }
            try db.execute("PRAGMA user_version=\(Self.schemaVersion)")
        }
    }

    /// Copies a table into one without `check` (SQLite can't drop a CHECK in place). Foreign keys
    /// must be off, or dropping the old table would cascade to the rows that point at it.
    private func rebuild(_ table: String, removing check: String) throws {
        guard let sql = try db.query("SELECT sql FROM sqlite_master WHERE type='table' AND name=?",
                                     [.text(table)]).first?.string("sql"),
              sql.contains(check) else { return }
        var rebuilt = sql.replacingOccurrences(of: " " + check, with: "")
        // A table renamed before (version 3) is stored as CREATE TABLE "name"(.
        guard let header = rebuilt.range(of: #"^CREATE TABLE\s+["`]?\#(table)["`]?\s*\("#, options: .regularExpression) else {
            throw SQLiteDatabase.Error(code: 1, message: "Unexpected schema for \(table)")
        }
        rebuilt.replaceSubrange(header, with: "CREATE TABLE \(table)_rebuilt(")
        try db.execute(rebuilt)
        try db.execute("INSERT INTO \(table)_rebuilt SELECT * FROM \(table); DROP TABLE \(table); "
                       + "ALTER TABLE \(table)_rebuilt RENAME TO \(table);")
    }

    /// Version 4: shared context (tasks, memory, artifacts, handoffs), which sign-in each provider
    /// uses for chats and automations, and automation budgets.
    static let version4Schema = """
        ALTER TABLE sessions ADD COLUMN task_id TEXT;
        CREATE INDEX IF NOT EXISTS sessions_task ON sessions(task_id);
        ALTER TABLE provider_settings ADD COLUMN chat_auth TEXT NOT NULL DEFAULT 'auto';
        ALTER TABLE provider_settings ADD COLUMN automation_auth TEXT NOT NULL DEFAULT 'auto';
        ALTER TABLE automations ADD COLUMN max_cost_usd REAL;
        CREATE TABLE IF NOT EXISTS tasks(
            id TEXT PRIMARY KEY, title TEXT NOT NULL, workspace_path TEXT,
            status TEXT NOT NULL DEFAULT 'active', created_at REAL NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS memory_entries(
            seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE,
            scope TEXT NOT NULL CHECK(scope IN ('global','workspace','task')), scope_id TEXT NOT NULL,
            mem_key TEXT NOT NULL, content TEXT NOT NULL, tags_json TEXT NOT NULL DEFAULT '[]',
            source TEXT NOT NULL, source_session TEXT, pinned INTEGER NOT NULL DEFAULT 0,
            version INTEGER NOT NULL DEFAULT 1, deleted_at REAL,
            created_at REAL NOT NULL, updated_at REAL NOT NULL,
            UNIQUE(scope, scope_id, mem_key));
        CREATE INDEX IF NOT EXISTS memory_by_scope ON memory_entries(scope, scope_id, updated_at DESC);
        CREATE TABLE IF NOT EXISTS artifacts(
            id TEXT PRIMARY KEY, scope TEXT NOT NULL CHECK(scope IN ('workspace','task')), scope_id TEXT NOT NULL,
            name TEXT NOT NULL, kind TEXT NOT NULL, mime_type TEXT NOT NULL, summary TEXT NOT NULL,
            body_text TEXT, file_name TEXT, size_bytes INTEGER NOT NULL, line_count INTEGER NOT NULL,
            sha256 TEXT NOT NULL, source TEXT NOT NULL, source_session TEXT, created_at REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS artifacts_by_scope ON artifacts(scope, scope_id, created_at DESC);
        CREATE TABLE IF NOT EXISTS handoffs(
            id TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
            from_session_id TEXT, to_session_id TEXT, capsule_json TEXT NOT NULL, created_at REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS handoffs_by_task ON handoffs(task_id, created_at DESC);
    """

    /// The full-text index over memory. Built on its own (not in the migration) so a SQLite without
    /// FTS5 still opens the database; then search uses LIKE.
    ///
    /// The note writes keep it in step themselves (`indexMemory`), not triggers: with
    /// `trusted_schema` off, a trigger may write only to a virtual table its module marks
    /// innocuous, and the SQLite in macOS 13 to 15 doesn't mark FTS5 so. Every note write there
    /// failed with "unsafe use of virtual table". Databases from before this change lose those
    /// triggers here.
    private func ensureMemorySearchIndex() throws -> Bool {
        try db.execute("""
        DROP TRIGGER IF EXISTS memory_fts_insert;
        DROP TRIGGER IF EXISTS memory_fts_delete;
        DROP TRIGGER IF EXISTS memory_fts_update;
        """)
        if try !db.query("SELECT name FROM sqlite_master WHERE name = 'memory_fts'").isEmpty { return true }
        do {
            try db.transaction {
                try db.execute("""
                CREATE VIRTUAL TABLE memory_fts USING fts5(mem_key, content, tags_json, content='memory_entries',
                    content_rowid='seq', tokenize='porter unicode61');
                INSERT INTO memory_fts(memory_fts) VALUES('rebuild');
                """)
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: Helpers

    /// `INSERT … ON CONFLICT(key) DO UPDATE`. Unlike `INSERT OR REPLACE`, it never deletes the
    /// existing row, so `ON DELETE CASCADE` / `SET NULL` on rows that point at it don't fire
    /// (replacing a chat would otherwise wipe its events). `created_at` keeps its first value.
    func upsert(_ table: String, _ columns: [String], key: String = "id", _ values: [SQLiteDatabase.Value]) throws {
        let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ",")
        let updates = columns.filter { $0 != key && $0 != "created_at" }.map { "\($0)=excluded.\($0)" }
        try db.run("INSERT INTO \(table)(\(columns.joined(separator: ","))) VALUES(\(placeholders)) "
                   + "ON CONFLICT(\(key)) DO UPDATE SET \(updates.joined(separator: ","))", values)
    }

    func text(_ s: String?) -> SQLiteDatabase.Value { s.map { .text($0) } ?? .null }
    func time(_ d: Date?) -> SQLiteDatabase.Value { d.map { .double($0.timeIntervalSince1970) } ?? .null }
    func flag(_ b: Bool) -> SQLiteDatabase.Value { .int(b ? 1 : 0) }

    func jsonText<T: Encodable>(_ value: T) -> SQLiteDatabase.Value {
        .text((try? JSONValue(encoding: value).compactText) ?? "null")
    }

    func decodeJSON<T: Decodable>(_ text: String?, as type: T.Type) -> T? {
        guard let text, let value = try? JSONParser.parse(text) else { return nil }
        return try? value.decode(type)
    }

    // MARK: Sessions

    private static let sessionColumns = ["id", "title", "provider", "transport", "external_id", "workspace_path",
                                         "permission_mode", "mcp_profile_id", "status", "origin", "parent_id",
                                         "a2a_agent_id", "archived", "last_message", "last_error", "created_at",
                                         "updated_at", "model", "custom_title", "task_id"]

    private func sessionValues(_ s: ChatSession) -> [SQLiteDatabase.Value] {
        [.text(s.id), .text(s.title), .text(s.provider.rawValue), .text(s.transport.rawValue), text(s.externalID),
         .text(s.workspacePath), text(s.permissionMode), text(s.mcpProfileID), .text(s.status.rawValue),
         .text(s.origin.rawValue), text(s.parentID), text(s.a2aAgentID), flag(s.archived), text(s.lastMessage),
         text(s.lastError), time(s.createdAt), time(s.updatedAt), text(s.model), flag(s.customTitle), text(s.taskID)]
    }

    func session(from r: SQLiteDatabase.Row) -> ChatSession? {
        guard let id = r.string("id"), let provider = r.string("provider").flatMap(AgentProvider.init(rawValue:)) else { return nil }
        return ChatSession(id: id, title: r.string("title") ?? "Chat", provider: provider,
                           transport: r.string("transport").flatMap(AgentTransport.init(rawValue:)) ?? .acp,
                           externalID: r.string("external_id"), workspacePath: r.string("workspace_path") ?? "",
                           permissionMode: r.string("permission_mode"), model: r.string("model"),
                           mcpProfileID: r.string("mcp_profile_id"),
                           status: r.string("status").flatMap(ChatStatus.init(rawValue:)) ?? .idle,
                           origin: r.string("origin").flatMap(SessionOrigin.init(rawValue:)) ?? .user,
                           parentID: r.string("parent_id"), a2aAgentID: r.string("a2a_agent_id"),
                           archived: r.bool("archived"), lastMessage: r.string("last_message"),
                           lastError: r.string("last_error"), customTitle: r.bool("custom_title"),
                           taskID: r.string("task_id"), createdAt: r.date("created_at") ?? Date(),
                           updatedAt: r.date("updated_at") ?? Date())
    }

    /// Inserts or replaces a chat.
    public func saveSession(_ s: ChatSession) throws {
        try upsert("sessions", Self.sessionColumns, sessionValues(s))
    }

    public func session(id: String) throws -> ChatSession? {
        try db.query("SELECT * FROM sessions WHERE id = ?", [.text(id)]).first.flatMap(session(from:))
    }

    public func sessions(includeArchived: Bool = false, query: String? = nil, provider: AgentProvider? = nil,
                         limit: Int = 500) throws -> [ChatSession] {
        var sql = "SELECT * FROM sessions WHERE 1=1"
        var values: [SQLiteDatabase.Value] = []
        if !includeArchived { sql += " AND archived = 0" }
        if let query, !query.isEmpty {
            // The conversation too: your messages and the answers.
            sql += " AND (title LIKE ? ESCAPE '\\' OR workspace_path LIKE ? ESCAPE '\\' OR last_message LIKE ? ESCAPE '\\'"
                + " OR id IN (SELECT session_id FROM session_events WHERE kind IN ('user_prompt','text_chunk')"
                + " AND payload_json LIKE ? ESCAPE '\\'))"
            let escaped = query.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            values += Array(repeating: .text("%\(escaped)%"), count: 3)
            // Stored as JSON: quotes, backslashes and line breaks in the query are escaped there too.
            let jsonText = String(JSONValue.string(query).compactText.dropFirst().dropLast())
            let escapedJSON = jsonText.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            values.append(.text("%\(escapedJSON)%"))
        }
        if let provider {
            sql += " AND provider = ?"
            values.append(.text(provider.rawValue))
        }
        sql += " ORDER BY updated_at DESC LIMIT ?"
        values.append(.int(Int64(max(1, limit))))
        return try db.query(sql, values).compactMap(session(from:))
    }

    public func deleteSession(id: String) throws {
        try db.run("DELETE FROM sessions WHERE id = ?", [.text(id)])
    }

    /// Chats that were running when the daemon stopped can't still be running.
    public func markInterruptedSessions(message: String) throws -> Int {
        try db.run("UPDATE sessions SET status = 'idle', last_error = ?, updated_at = ? WHERE status IN ('running','awaiting_approval')",
                   [.text(message), time(Date())])
        return db.changes
    }

    // MARK: Events

    @discardableResult
    public func appendEvent(_ e: SessionEvent) throws -> SessionEvent {
        try db.run("INSERT INTO session_events(session_id, seq, kind, payload_json, ts) VALUES(?,?,?,?,?)",
                   [.text(e.sessionID), .int(Int64(e.seq)), .text(e.kind.rawValue), .text(e.payload.compactText), time(e.ts)])
        var stored = e
        stored.id = db.lastInsertRowID
        return stored
    }

    private func event(from r: SQLiteDatabase.Row) -> SessionEvent? {
        guard let sessionID = r.string("session_id"), let kind = r.string("kind").flatMap(SessionEventKind.init(rawValue:)) else {
            return nil
        }
        return SessionEvent(id: r.int("id") ?? 0, sessionID: sessionID, seq: Int(r.int("seq") ?? 0), kind: kind,
                            payload: r.json("payload_json") ?? [:], ts: r.date("ts") ?? Date())
    }

    /// Events after `afterSeq`, oldest first.
    public func events(sessionID: String, afterSeq: Int = -1, limit: Int = 500) throws -> [SessionEvent] {
        try db.query("SELECT * FROM session_events WHERE session_id = ? AND seq > ? ORDER BY seq ASC LIMIT ?",
                     [.text(sessionID), .int(Int64(afterSeq)), .int(Int64(max(1, limit)))]).compactMap(event(from:))
    }

    /// The last `limit` events, oldest first.
    public func recentEvents(sessionID: String, limit: Int) throws -> [SessionEvent] {
        try db.query("SELECT * FROM (SELECT * FROM session_events WHERE session_id = ? ORDER BY seq DESC LIMIT ?) ORDER BY seq ASC",
                     [.text(sessionID), .int(Int64(max(1, limit)))]).compactMap(event(from:))
    }

    public func maxSeq(sessionID: String) throws -> Int {
        Int(try db.query("SELECT COALESCE(MAX(seq), -1) AS m FROM session_events WHERE session_id = ?", [.text(sessionID)])
            .first?.int("m") ?? -1)
    }

    /// Copies a chat's history into another (forks keep the conversation so far).
    public func copyEvents(from source: String, to target: String) throws {
        try db.run("""
        INSERT INTO session_events(session_id, seq, kind, payload_json, ts)
        SELECT ?, seq, kind, payload_json, ts FROM session_events WHERE session_id = ? ORDER BY seq
        """, [.text(target), .text(source)])
    }

    // MARK: MCP

    private func server(from r: SQLiteDatabase.Row) -> MCPServerConfig? {
        guard let id = r.string("id"), let name = r.string("name"),
              let transport = r.string("transport").flatMap(MCPServerTransport.init(rawValue:)) else { return nil }
        return MCPServerConfig(id: id, name: name, transport: transport, command: r.string("command"),
                               args: decodeJSON(r.string("args_json"), as: [String].self) ?? [],
                               env: decodeJSON(r.string("env_json"), as: [String: String].self) ?? [:],
                               secretEnv: decodeJSON(r.string("secret_env_json"), as: [String: String].self) ?? [:],
                               url: r.string("url"),
                               headers: decodeJSON(r.string("headers_json"), as: [String: String].self) ?? [:],
                               secretHeaders: decodeJSON(r.string("secret_headers_json"), as: [String: String].self) ?? [:],
                               enabled: r.bool("enabled"), createdAt: r.date("created_at") ?? Date(),
                               updatedAt: r.date("updated_at") ?? Date())
    }

    public func saveMCPServer(_ s: MCPServerConfig) throws {
        try upsert("mcp_servers", ["id", "name", "transport", "command", "args_json", "env_json", "secret_env_json", "url", "headers_json", "secret_headers_json", "enabled", "created_at", "updated_at"], [.text(s.id), .text(s.name), .text(s.transport.rawValue), text(s.command), jsonText(s.args), jsonText(s.env),
              jsonText(s.secretEnv), text(s.url), jsonText(s.headers), jsonText(s.secretHeaders), flag(s.enabled),
              time(s.createdAt), time(s.updatedAt)])
    }

    public func mcpServers() throws -> [MCPServerConfig] {
        try db.query("SELECT * FROM mcp_servers ORDER BY name COLLATE NOCASE").compactMap(server(from:))
    }

    public func deleteMCPServer(id: String) throws {
        try db.transaction {
            try db.run("DELETE FROM mcp_servers WHERE id = ?", [.text(id)])
            // Drop it from every profile that lists it.
            for profile in try mcpProfiles() where profile.serverIDs.contains(id) {
                var updated = profile
                updated.serverIDs.removeAll { $0 == id }
                updated.updatedAt = Date()
                try saveMCPProfile(updated)
            }
        }
    }

    private func profile(from r: SQLiteDatabase.Row) -> MCPProfile? {
        guard let id = r.string("id"), let name = r.string("name") else { return nil }
        return MCPProfile(id: id, name: name, serverIDs: decodeJSON(r.string("server_ids_json"), as: [String].self) ?? [],
                          includeSkyDockTools: r.bool("include_skydock"), isDefault: r.bool("is_default"),
                          createdAt: r.date("created_at") ?? Date(), updatedAt: r.date("updated_at") ?? Date())
    }

    public func saveMCPProfile(_ p: MCPProfile) throws {
        try db.transaction {
            if p.isDefault { try db.run("UPDATE mcp_profiles SET is_default = 0 WHERE id != ?", [.text(p.id)]) }
            try upsert("mcp_profiles", ["id", "name", "server_ids_json", "include_skydock", "is_default", "created_at", "updated_at"], [.text(p.id), .text(p.name), jsonText(p.serverIDs), flag(p.includeSkyDockTools), flag(p.isDefault),
                  time(p.createdAt), time(p.updatedAt)])
        }
    }

    public func mcpProfiles() throws -> [MCPProfile] {
        try db.query("SELECT * FROM mcp_profiles ORDER BY is_default DESC, name COLLATE NOCASE").compactMap(profile(from:))
    }

    public func mcpProfile(id: String) throws -> MCPProfile? {
        try db.query("SELECT * FROM mcp_profiles WHERE id = ?", [.text(id)]).first.flatMap(profile(from:))
    }

    public func deleteMCPProfile(id: String) throws {
        try db.run("DELETE FROM mcp_profiles WHERE id = ?", [.text(id)])
    }

    /// The profile new chats use when none is chosen; created on first use.
    public func defaultMCPProfile() throws -> MCPProfile {
        if let existing = try mcpProfiles().first(where: \.isDefault) { return existing }
        let profile = MCPProfile(name: "Coding Default", serverIDs: [], includeSkyDockTools: true, isDefault: true)
        try saveMCPProfile(profile)
        return profile
    }

    // MARK: Automations

    private func automation(from r: SQLiteDatabase.Row) -> Automation? {
        guard let id = r.string("id"), let provider = r.string("provider").flatMap(AgentProvider.init(rawValue:)) else { return nil }
        return Automation(id: id, name: r.string("name") ?? "Automation", provider: provider,
                          transport: r.string("transport").flatMap(AgentTransport.init(rawValue:)) ?? .acp,
                          a2aAgentID: r.string("a2a_agent_id"), workspacePath: r.string("workspace_path") ?? "",
                          promptTemplate: r.string("prompt_template") ?? "",
                          trigger: r.string("trigger_type").flatMap(AutomationTrigger.init(rawValue:)) ?? .manual,
                          triggerConfig: r.json("trigger_config_json") ?? [:], mcpProfileID: r.string("mcp_profile_id"),
                          permissionMode: r.string("permission_mode"), model: r.string("model"),
                          permissionPolicy: r.string("permission_policy").flatMap(PermissionPolicy.init(rawValue:)) ?? .readOnly,
                          allowedTools: decodeJSON(r.string("allowed_tools_json"), as: [String].self) ?? [],
                          isolation: r.string("isolation").flatMap(IsolationMode.init(rawValue:)) ?? .worktree,
                          timeoutSeconds: Int(r.int("timeout_sec") ?? 900), enabled: r.bool("enabled"),
                          exposed: r.bool("exposed"),
                          maxCostUSD: r.double("max_cost_usd").flatMap { $0 > 0 ? $0 : nil }, lastRunAt: r.date("last_run_at"),
                          createdAt: r.date("created_at") ?? Date(), updatedAt: r.date("updated_at") ?? Date())
    }

    public func saveAutomation(_ a: Automation) throws {
        try upsert("automations", ["id", "name", "provider", "transport", "a2a_agent_id", "workspace_path", "prompt_template", "trigger_type", "trigger_config_json", "mcp_profile_id", "permission_mode", "permission_policy", "allowed_tools_json", "isolation", "timeout_sec", "enabled", "exposed", "last_run_at", "created_at", "updated_at", "model", "max_cost_usd"], [.text(a.id), .text(a.name), .text(a.provider.rawValue), .text(a.transport.rawValue), text(a.a2aAgentID),
              .text(a.workspacePath), .text(a.promptTemplate), .text(a.trigger.rawValue), .text(a.triggerConfig.compactText),
              text(a.mcpProfileID), text(a.permissionMode), .text(a.permissionPolicy.rawValue), jsonText(a.allowedTools),
              .text(a.isolation.rawValue),
              .int(Int64(a.timeoutSeconds)), flag(a.enabled), flag(a.exposed), time(a.lastRunAt), time(a.createdAt),
              time(a.updatedAt), text(a.model), a.maxCostUSD.map { .double($0) } ?? .null])
    }

    public func automations() throws -> [Automation] {
        try db.query("SELECT * FROM automations ORDER BY name COLLATE NOCASE").compactMap(automation(from:))
    }

    public func automation(id: String) throws -> Automation? {
        try db.query("SELECT * FROM automations WHERE id = ?", [.text(id)]).first.flatMap(automation(from:))
    }

    public func deleteAutomation(id: String) throws {
        try db.run("DELETE FROM automations WHERE id = ?", [.text(id)])
    }

    private func run(from r: SQLiteDatabase.Row) -> AutomationRun? {
        guard let id = r.string("id"), let automationID = r.string("automation_id") else { return nil }
        return AutomationRun(id: id, automationID: automationID, sessionID: r.string("session_id"),
                             trigger: r.string("trigger") ?? "manual",
                             status: r.string("status").flatMap(AutomationRun.Status.init(rawValue:)) ?? .failed,
                             startedAt: r.date("started_at") ?? Date(), finishedAt: r.date("finished_at"),
                             summary: r.string("summary"), worktreePath: r.string("worktree_path"), error: r.string("error"))
    }

    public func saveRun(_ run: AutomationRun) throws {
        try upsert("automation_runs", ["id", "automation_id", "session_id", "trigger", "status", "started_at", "finished_at", "summary", "worktree_path", "error"], [.text(run.id), .text(run.automationID), text(run.sessionID), .text(run.trigger), .text(run.status.rawValue),
              time(run.startedAt), time(run.finishedAt), text(run.summary), text(run.worktreePath), text(run.error)])
    }

    public func runs(automationID: String? = nil, limit: Int = 50) throws -> [AutomationRun] {
        if let automationID {
            return try db.query("SELECT * FROM automation_runs WHERE automation_id = ? ORDER BY started_at DESC LIMIT ?",
                                [.text(automationID), .int(Int64(limit))]).compactMap(run(from:))
        }
        return try db.query("SELECT * FROM automation_runs ORDER BY started_at DESC LIMIT ?", [.int(Int64(limit))])
            .compactMap(run(from:))
    }

    public func run(id: String) throws -> AutomationRun? {
        try db.query("SELECT * FROM automation_runs WHERE id = ?", [.text(id)]).first.flatMap(run(from:))
    }

    /// The run a chat belongs to, when an automation started it.
    public func run(sessionID: String) throws -> AutomationRun? {
        try db.query("SELECT * FROM automation_runs WHERE session_id = ? ORDER BY started_at DESC LIMIT 1",
                     [.text(sessionID)]).first.flatMap(run(from:))
    }

    /// Runs still marked running when the daemon stopped.
    public func markInterruptedRuns() throws {
        try db.run("UPDATE automation_runs SET status = 'failed', error = 'Interrupted: SkyDock''s agent service stopped', finished_at = ? WHERE status IN ('queued','running')",
                   [time(Date())])
    }

    /// Keeps the most recent `keep` runs of each automation.
    public func pruneRuns(keep: Int = 200) throws {
        try db.run("""
        DELETE FROM automation_runs WHERE id IN (
            SELECT id FROM (SELECT id, ROW_NUMBER() OVER (PARTITION BY automation_id ORDER BY started_at DESC) AS n
                            FROM automation_runs) WHERE n > ?)
        """, [.int(Int64(keep))])
    }

    // MARK: Remote agents

    private func agent(from r: SQLiteDatabase.Row) -> A2AAgentRecord? {
        guard let id = r.string("id"), let provider = r.string("provider").flatMap(AgentProvider.init(rawValue:)) else { return nil }
        return A2AAgentRecord(id: id, name: r.string("name") ?? "Agent", cardURL: r.string("card_url") ?? "",
                              endpointURL: r.string("endpoint_url"), provider: provider, authSecretName: r.string("auth_secret"),
                              protocolVersion: r.string("protocol_version"), description: r.string("description"),
                              skills: decodeJSON(r.string("skills_json"), as: [String].self) ?? [],
                              streaming: r.bool("streaming"), enabled: r.bool("enabled"),
                              createdAt: r.date("created_at") ?? Date(), updatedAt: r.date("updated_at") ?? Date())
    }

    public func saveA2AAgent(_ a: A2AAgentRecord) throws {
        try upsert("a2a_agents", ["id", "name", "card_url", "endpoint_url", "provider", "auth_secret", "protocol_version", "description", "skills_json", "streaming", "enabled", "created_at", "updated_at"], [.text(a.id), .text(a.name), .text(a.cardURL), text(a.endpointURL), .text(a.provider.rawValue),
              text(a.authSecretName), text(a.protocolVersion), text(a.description), jsonText(a.skills), flag(a.streaming),
              flag(a.enabled), time(a.createdAt), time(a.updatedAt)])
    }

    public func a2aAgents() throws -> [A2AAgentRecord] {
        try db.query("SELECT * FROM a2a_agents ORDER BY name COLLATE NOCASE").compactMap(agent(from:))
    }

    public func a2aAgent(id: String) throws -> A2AAgentRecord? {
        try db.query("SELECT * FROM a2a_agents WHERE id = ?", [.text(id)]).first.flatMap(agent(from:))
    }

    public func deleteA2AAgent(id: String) throws {
        try db.run("DELETE FROM a2a_agents WHERE id = ?", [.text(id)])
    }

    // MARK: Provider settings

    public func providerSettings(_ provider: AgentProvider) throws -> ProviderSettings {
        guard let r = try db.query("SELECT * FROM provider_settings WHERE provider = ?", [.text(provider.rawValue)]).first else {
            return ProviderSettings(provider: provider)
        }
        return ProviderSettings(provider: provider, customCommand: decodeJSON(r.string("custom_command_json"), as: [String].self),
                                defaultMode: r.string("default_mode"), defaultModel: r.string("default_model"),
                                chatAuth: r.string("chat_auth").flatMap(AuthSource.init(rawValue:)) ?? .auto,
                                automationAuth: r.string("automation_auth").flatMap(AuthSource.init(rawValue:)) ?? .auto,
                                gatewayModel: r.string("gateway_model"))
    }

    public func saveProviderSettings(_ s: ProviderSettings) throws {
        try upsert("provider_settings", ["provider", "custom_command_json", "default_mode", "default_model", "chat_auth",
                                         "automation_auth", "gateway_model", "updated_at"],
                   key: "provider", [.text(s.provider.rawValue), s.customCommand.map { jsonText($0) } ?? .null,
                                     text(s.defaultMode), text(s.defaultModel), .text(s.chatAuth.rawValue),
                                     .text(s.automationAuth.rawValue), text(s.gatewayModel), time(Date())])
    }

    // MARK: Projects (kept in kv as JSON: few, small, and no migration needed)

    static let projectKeyPrefix = "project:"

    public func project(path: String) throws -> ProjectSettings? {
        decodeJSON(try value(Self.projectKeyPrefix + path), as: ProjectSettings.self)
    }

    public func saveProject(_ project: ProjectSettings) throws {
        if project.isEmpty {
            try setValue(nil, for: Self.projectKeyPrefix + project.path)
            return
        }
        try setValue(try JSONValue(encoding: project).compactText, for: Self.projectKeyPrefix + project.path)
    }

    public func projects() throws -> [ProjectSettings] {
        try db.query("SELECT value FROM kv WHERE substr(key, 1, 8) = ?", [.text(Self.projectKeyPrefix)])
            .compactMap { decodeJSON($0.string("value"), as: ProjectSettings.self) }
            .sorted { $0.path < $1.path }
    }

    // MARK: Key-value

    public func value(_ key: String) throws -> String? {
        try db.query("SELECT value FROM kv WHERE key = ?", [.text(key)]).first?.string("value")
    }

    public func setValue(_ value: String?, for key: String) throws {
        if let value {
            try upsert("kv", ["key", "value"], key: "key", [.text(key), .text(value)])
        } else {
            try db.run("DELETE FROM kv WHERE key = ?", [.text(key)])
        }
    }
}
