import Foundation
import SkyDockKit

/// The shared context tables: tasks, memory, artifacts and handoffs (schema version 4).
extension Store {
    // MARK: Tasks

    private func task(from r: SQLiteDatabase.Row) -> AgentTask? {
        guard let id = r.string("id") else { return nil }
        return AgentTask(id: id, title: r.string("title") ?? "Task", workspacePath: r.string("workspace_path"),
                         status: r.string("status").flatMap(AgentTask.Status.init(rawValue:)) ?? .active,
                         createdAt: r.date("created_at") ?? Date(), updatedAt: r.date("updated_at") ?? Date())
    }

    public func saveTask(_ t: AgentTask) throws {
        try upsert("tasks", ["id", "title", "workspace_path", "status", "created_at", "updated_at"],
                   [.text(t.id), .text(t.title), text(t.workspacePath), .text(t.status.rawValue), time(t.createdAt),
                    time(t.updatedAt)])
    }

    public func task(id: String) throws -> AgentTask? {
        try db.query("SELECT * FROM tasks WHERE id = ?", [.text(id)]).first.flatMap(task(from:))
    }

    public func tasks(workspacePath: String? = nil, limit: Int = 100) throws -> [AgentTask] {
        if let workspacePath {
            return try db.query("SELECT * FROM tasks WHERE workspace_path = ? ORDER BY updated_at DESC LIMIT ?",
                                [.text(workspacePath), .int(Int64(max(1, limit)))]).compactMap(task(from:))
        }
        return try db.query("SELECT * FROM tasks ORDER BY updated_at DESC LIMIT ?", [.int(Int64(max(1, limit)))])
            .compactMap(task(from:))
    }

    /// The chats working on one task, oldest first.
    public func sessions(taskID: String) throws -> [ChatSession] {
        try db.query("SELECT * FROM sessions WHERE task_id = ? ORDER BY created_at", [.text(taskID)])
            .compactMap(session(from:))
    }

    // MARK: Memory

    /// One place a note can live: a scope and the folder or task it belongs to.
    public struct MemoryPlace: Equatable, Sendable {
        public var scope: MemoryScope
        public var scopeID: String

        public init(_ scope: MemoryScope, _ scopeID: String) {
            self.scope = scope
            self.scopeID = scope == .global ? "global" : scopeID
        }

        public static let global = MemoryPlace(.global, "global")
    }

    public enum MemoryError: Error, LocalizedError, Equatable {
        case invalid(String)
        case conflict(current: Int)
        case notFound

        public var errorDescription: String? {
            switch self {
            case let .invalid(message): return message
            case let .conflict(current):
                return "The note changed since you read it (it's at version \(current) now). Read it again, then write."
            case .notFound: return "No such note"
            }
        }
    }

    private func memory(from r: SQLiteDatabase.Row) -> MemoryEntry? {
        guard let id = r.string("id"), let scope = r.string("scope").flatMap(MemoryScope.init(rawValue:)) else { return nil }
        return MemoryEntry(id: id, scope: scope, scopeID: r.string("scope_id") ?? "", key: r.string("mem_key") ?? "",
                           content: r.string("content") ?? "",
                           tags: decodeJSON(r.string("tags_json"), as: [String].self) ?? [],
                           source: r.string("source") ?? "user", sourceSessionID: r.string("source_session"),
                           pinned: r.bool("pinned"), version: Int(r.int("version") ?? 1), deletedAt: r.date("deleted_at"),
                           createdAt: r.date("created_at") ?? Date(), updatedAt: r.date("updated_at") ?? Date())
    }

    /// Writes a note. Writing an existing key (even a deleted one) replaces its content and
    /// bumps its version; `expectedVersion`, when given, must match, so two agents editing the
    /// same note don't overwrite each other silently.
    @discardableResult
    public func writeMemory(place: MemoryPlace, key: String, content: String, tags: [String] = [], source: String,
                            sourceSessionID: String? = nil, pinned: Bool? = nil,
                            expectedVersion: Int? = nil) throws -> MemoryEntry {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = Array(Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty })).sorted()
        if let message = MemoryEntry.validationError(key: key, content: content, tags: tags) {
            throw MemoryError.invalid(message)
        }
        return try db.transaction {
            let now = Date()
            if let current = try memoryEntry(place: place, key: key) {
                let live = current.deletedAt == nil
                if let expectedVersion, live, expectedVersion != current.version {
                    throw MemoryError.conflict(current: current.version)
                }
                var next = current
                next.content = content
                next.tags = tags
                next.source = source
                next.sourceSessionID = sourceSessionID
                next.pinned = pinned ?? current.pinned
                next.version = current.version + 1
                next.deletedAt = nil
                next.updatedAt = now
                try unindexMemory(where: "id = ?", [.text(current.id)])
                try db.run("""
                UPDATE memory_entries SET content = ?, tags_json = ?, source = ?, source_session = ?, pinned = ?,
                    version = ?, deleted_at = NULL, updated_at = ? WHERE id = ?
                """, [.text(content), jsonText(tags), .text(source), text(sourceSessionID), flag(next.pinned),
                      .int(Int64(next.version)), time(now), .text(current.id)])
                try indexMemory(where: "id = ?", [.text(current.id)])
                return next
            }
            if let expectedVersion, expectedVersion > 0 { throw MemoryError.conflict(current: 0) }
            let entry = MemoryEntry(scope: place.scope, scopeID: place.scopeID, key: key, content: content, tags: tags,
                                    source: source, sourceSessionID: sourceSessionID, pinned: pinned ?? false,
                                    createdAt: now, updatedAt: now)
            try db.run("""
            INSERT INTO memory_entries(id, scope, scope_id, mem_key, content, tags_json, source, source_session, pinned,
                version, created_at, updated_at) VALUES(?,?,?,?,?,?,?,?,?,1,?,?)
            """, [.text(entry.id), .text(place.scope.rawValue), .text(place.scopeID), .text(key), .text(content),
                  jsonText(tags), .text(source), text(sourceSessionID), flag(entry.pinned), time(now), time(now)])
            try indexMemory(where: "id = ?", [.text(entry.id)])
            return entry
        }
    }

    // The search index follows each write that changes a note's key, text or tags, in the same
    // transaction (see `ensureMemorySearchIndex` for why not triggers). Deleting and restoring
    // only set `deleted_at`, so a tombstone stays indexed until it's purged; search skips it.

    /// Takes the matching notes out of the search index. Call it before changing or removing them:
    /// an external-content FTS5 index forgets a row by being given its old values.
    private func unindexMemory(where filter: String, _ values: [SQLiteDatabase.Value]) throws {
        guard hasFullTextSearch else { return }
        try db.run("""
        INSERT INTO memory_fts(memory_fts, rowid, mem_key, content, tags_json)
            SELECT 'delete', seq, mem_key, content, tags_json FROM memory_entries WHERE \(filter)
        """, values)
    }

    /// Adds the matching notes to the search index as they now are.
    private func indexMemory(where filter: String, _ values: [SQLiteDatabase.Value]) throws {
        guard hasFullTextSearch else { return }
        try db.run("""
        INSERT INTO memory_fts(rowid, mem_key, content, tags_json)
            SELECT seq, mem_key, content, tags_json FROM memory_entries WHERE \(filter)
        """, values)
    }

    public func memoryEntry(id: String) throws -> MemoryEntry? {
        try db.query("SELECT * FROM memory_entries WHERE id = ?", [.text(id)]).first.flatMap(memory(from:))
    }

    public func memoryEntry(place: MemoryPlace, key: String) throws -> MemoryEntry? {
        try db.query("SELECT * FROM memory_entries WHERE scope = ? AND scope_id = ? AND mem_key = ?",
                     [.text(place.scope.rawValue), .text(place.scopeID), .text(key)]).first.flatMap(memory(from:))
    }

    /// Notes in the given places, narrowest scope first, then most recently changed.
    public func memoryEntries(in places: [MemoryPlace], includeDeleted: Bool = false, pinnedOnly: Bool = false,
                              limit: Int = 200) throws -> [MemoryEntry] {
        guard !places.isEmpty else { return [] }
        var (sql, values) = placeFilter(places)
        sql = "SELECT * FROM memory_entries WHERE \(sql)"
        if !includeDeleted { sql += " AND deleted_at IS NULL" }
        if pinnedOnly { sql += " AND pinned = 1" }
        sql += " ORDER BY \(Self.scopeOrder), pinned DESC, updated_at DESC LIMIT ?"
        values.append(.int(Int64(max(1, limit))))
        return try db.query(sql, values).compactMap(memory(from:))
    }

    /// Every note, for the person's own view (Settings, the CLI).
    public func allMemoryEntries(includeDeleted: Bool = false, limit: Int = 500) throws -> [MemoryEntry] {
        try db.query("SELECT * FROM memory_entries\(includeDeleted ? "" : " WHERE deleted_at IS NULL") "
                     + "ORDER BY \(Self.scopeOrder), pinned DESC, updated_at DESC LIMIT ?", [.int(Int64(max(1, limit)))])
            .compactMap(memory(from:))
    }

    /// Searches every note (the person's own search).
    public func searchAllMemory(_ query: String, limit: Int = 50) throws -> [MemoryEntry] {
        let places = try db.query("SELECT DISTINCT scope, scope_id FROM memory_entries WHERE deleted_at IS NULL").compactMap { row in
            row.string("scope").flatMap(MemoryScope.init(rawValue:)).map { MemoryPlace($0, row.string("scope_id") ?? "") }
        }
        return try searchMemory(query, in: places, limit: limit)
    }

    /// Searches notes in the given places by words in their key, content and tags. Words match
    /// by prefix and stem ("tests" finds "testing"); any word can match, best matches first, and
    /// notes closer to the chat (its task, then its folder) rank above global ones.
    public func searchMemory(_ query: String, in places: [MemoryPlace], limit: Int = 20) throws -> [MemoryEntry] {
        let words = Self.searchWords(query)
        guard !words.isEmpty else { return try memoryEntries(in: places, limit: limit) }
        guard !places.isEmpty else { return [] }
        var (filter, values) = placeFilter(places, prefix: "m.")
        if hasFullTextSearch {
            let match = words.map { "\"\($0)\"*" }.joined(separator: " OR ")
            let sql = """
            SELECT m.* FROM memory_fts JOIN memory_entries m ON m.seq = memory_fts.rowid
            WHERE memory_fts MATCH ? AND m.deleted_at IS NULL AND (\(filter))
            ORDER BY bm25(memory_fts, 3.0, 1.0, 2.0) - (CASE m.scope WHEN 'task' THEN 2.0 WHEN 'workspace' THEN 1.0 ELSE 0 END)
                - m.pinned * 0.5
            LIMIT ?
            """
            values.insert(.text(match), at: 0)
            values.append(.int(Int64(max(1, limit))))
            return try db.query(sql, values).compactMap(memory(from:))
        }
        let likes = words.map { _ in "(m.mem_key LIKE ? ESCAPE '\\' OR m.content LIKE ? ESCAPE '\\' OR m.tags_json LIKE ? ESCAPE '\\')" }
        for word in words {
            let pattern = "%" + Self.escapeLike(word) + "%"
            values += [.text(pattern), .text(pattern), .text(pattern)]
        }
        filter = "(\(filter)) AND (\(likes.joined(separator: " OR ")))"
        values.append(.int(Int64(max(1, limit))))
        return try db.query("""
            SELECT m.* FROM memory_entries m WHERE m.deleted_at IS NULL AND \(filter)
            ORDER BY \(Self.scopeOrder.replacingOccurrences(of: "scope", with: "m.scope")), m.pinned DESC, m.updated_at DESC
            LIMIT ?
            """, values).compactMap(memory(from:))
    }

    /// Deletes a note, leaving a tombstone `restoreMemory` can undo for 30 days.
    public func deleteMemory(id: String) throws {
        try db.run("UPDATE memory_entries SET deleted_at = ?, updated_at = ? WHERE id = ? AND deleted_at IS NULL",
                   [time(Date()), time(Date()), .text(id)])
        if db.changes == 0, try memoryEntry(id: id) == nil { throw MemoryError.notFound }
    }

    public func restoreMemory(id: String) throws {
        try db.run("UPDATE memory_entries SET deleted_at = NULL, updated_at = ? WHERE id = ?", [time(Date()), .text(id)])
        if db.changes == 0 { throw MemoryError.notFound }
    }

    public func pinMemory(id: String, pinned: Bool) throws {
        try db.run("UPDATE memory_entries SET pinned = ?, updated_at = ? WHERE id = ?", [flag(pinned), time(Date()), .text(id)])
        if db.changes == 0 { throw MemoryError.notFound }
    }

    /// Removes tombstones older than `days`.
    public func purgeDeletedMemory(olderThanDays days: Double = 30) throws {
        let expired = "deleted_at IS NOT NULL AND deleted_at < ?"
        let cutoff: [SQLiteDatabase.Value] = [.double(Date().timeIntervalSince1970 - days * 86_400)]
        try db.transaction {
            try unindexMemory(where: expired, cutoff)
            try db.run("DELETE FROM memory_entries WHERE \(expired)", cutoff)
        }
    }

    static let scopeOrder = "CASE scope WHEN 'task' THEN 0 WHEN 'workspace' THEN 1 ELSE 2 END"

    private func placeFilter(_ places: [MemoryPlace], prefix: String = "") -> (String, [SQLiteDatabase.Value]) {
        var values: [SQLiteDatabase.Value] = []
        let clauses = places.map { place -> String in
            values += [.text(place.scope.rawValue), .text(place.scopeID)]
            return "(\(prefix)scope = ? AND \(prefix)scope_id = ?)"
        }
        // Parenthesized, so a condition the caller appends with AND applies to every place.
        return ("(" + clauses.joined(separator: " OR ") + ")", values)
    }

    /// The words of a search, as plain tokens: FTS5 syntax (quotes, `NEAR`, `*`, `-`) in what an
    /// agent typed can't change the query.
    static func searchWords(_ query: String) -> [String] {
        let words = query.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
        var seen = Set<String>()
        return words.filter { $0.count > 1 && seen.insert($0).inserted }.prefix(12).map { $0 }
    }

    static func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    // MARK: Artifacts

    public enum ArtifactError: Error, LocalizedError, Equatable {
        case tooLarge
        case invalid(String)
        case notFound

        public var errorDescription: String? {
            switch self {
            case .tooLarge: return "Artifacts can be at most \(ArtifactRecord.maxBytes / 1_048_576) MB"
            case let .invalid(message): return message
            case .notFound: return "No such artifact"
            }
        }
    }

    private func artifact(from r: SQLiteDatabase.Row) -> ArtifactRecord? {
        guard let id = r.string("id"), let scope = r.string("scope").flatMap(MemoryScope.init(rawValue:)) else { return nil }
        return ArtifactRecord(id: id, scope: scope, scopeID: r.string("scope_id") ?? "", name: r.string("name") ?? "",
                              kind: r.string("kind") ?? "note", mimeType: r.string("mime_type") ?? "text/plain",
                              summary: r.string("summary") ?? "", sizeBytes: Int(r.int("size_bytes") ?? 0),
                              lineCount: Int(r.int("line_count") ?? 0), sha256: r.string("sha256") ?? "",
                              source: r.string("source") ?? "user", sourceSessionID: r.string("source_session"),
                              createdAt: r.date("created_at") ?? Date())
    }

    /// Stores a text artifact. Small bodies go in the database; bigger ones in a 0600 file in
    /// the database's folder, written before the row so a row never points at nothing.
    @discardableResult
    public func saveArtifact(place: MemoryPlace, name: String, kind: String, mimeType: String = "text/markdown",
                             summary: String, body: String, source: String,
                             sourceSessionID: String? = nil) throws -> ArtifactRecord {
        guard place.scope != .global else { throw ArtifactError.invalid("artifacts belong to a folder or a task") }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200, !name.contains(where: \.isNewline) else {
            throw ArtifactError.invalid("name must be one line of at most 200 characters")
        }
        let kind = ArtifactRecord.kinds.contains(kind) ? kind : "note"
        let data = Data(body.utf8)
        guard data.count <= ArtifactRecord.maxBytes else { throw ArtifactError.tooLarge }
        guard !data.isEmpty else { throw ArtifactError.invalid("body is empty") }
        let summary = Format.summarize(summary.isEmpty ? body : summary, limit: 280)
        let record = ArtifactRecord(scope: place.scope, scopeID: place.scopeID, name: name, kind: kind,
                                    mimeType: mimeType, summary: summary, sizeBytes: data.count,
                                    lineCount: body.split(separator: "\n", omittingEmptySubsequences: false).count,
                                    sha256: SkyDockKit.SHA256.hexDigest(data), source: source,
                                    sourceSessionID: sourceSessionID)
        var fileName: String?
        if data.count > ArtifactRecord.inlineLimit {
            fileName = record.id + ".txt"
            try FileManager.default.createDirectory(atPath: artifactsFolder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let path = (artifactsFolder as NSString).appendingPathComponent(fileName!)
            guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw ArtifactError.invalid("Couldn't save the artifact")
            }
        }
        do {
            try db.run("""
            INSERT INTO artifacts(id, scope, scope_id, name, kind, mime_type, summary, body_text, file_name, size_bytes,
                line_count, sha256, source, source_session, created_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, [.text(record.id), .text(place.scope.rawValue), .text(place.scopeID), .text(name), .text(kind),
                  .text(mimeType), .text(summary), fileName == nil ? .text(body) : .null, text(fileName),
                  .int(Int64(record.sizeBytes)), .int(Int64(record.lineCount)), .text(record.sha256), .text(source),
                  text(sourceSessionID), time(record.createdAt)])
        } catch {
            if let fileName { try? FileManager.default.removeItem(atPath: (artifactsFolder as NSString).appendingPathComponent(fileName)) }
            throw error
        }
        return record
    }

    public func artifact(id: String) throws -> ArtifactRecord? {
        try db.query("SELECT * FROM artifacts WHERE id = ?", [.text(id)]).first.flatMap(artifact(from:))
    }

    public func artifacts(in places: [MemoryPlace], limit: Int = 100) throws -> [ArtifactRecord] {
        let places = places.filter { $0.scope != .global }
        guard !places.isEmpty else { return [] }
        var (filter, values) = placeFilter(places)
        values.append(.int(Int64(max(1, limit))))
        return try db.query("SELECT * FROM artifacts WHERE \(filter) ORDER BY created_at DESC LIMIT ?", values)
            .compactMap(artifact(from:))
    }

    /// An artifact's text, checked against the hash it was saved with.
    public func artifactBody(id: String) throws -> String? {
        guard let row = try db.query("SELECT body_text, file_name, sha256 FROM artifacts WHERE id = ?", [.text(id)]).first else {
            return nil
        }
        if let body = row.string("body_text") { return body }
        guard let fileName = row.string("file_name"), !fileName.contains("/"),
              let data = FileManager.default.contents(atPath: (artifactsFolder as NSString).appendingPathComponent(fileName)),
              SkyDockKit.SHA256.hexDigest(data) == row.string("sha256") else {
            throw ArtifactError.invalid("The artifact's file is missing or was changed outside SkyDock")
        }
        return String(decoding: data, as: UTF8.self)
    }

    public func deleteArtifact(id: String) throws {
        let fileName = try db.query("SELECT file_name FROM artifacts WHERE id = ?", [.text(id)]).first?.string("file_name")
        try db.run("DELETE FROM artifacts WHERE id = ?", [.text(id)])
        if db.changes == 0 { throw ArtifactError.notFound }
        if let fileName, !fileName.contains("/") {
            try? FileManager.default.removeItem(atPath: (artifactsFolder as NSString).appendingPathComponent(fileName))
        }
    }

    // MARK: Handoffs

    public func saveHandoff(_ capsule: HandoffCapsule, toSessionID: String?) throws {
        try db.run("""
        INSERT INTO handoffs(id, task_id, from_session_id, to_session_id, capsule_json, created_at) VALUES(?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET to_session_id = excluded.to_session_id
        """, [.text(capsule.handoffID), .text(capsule.taskID), .text(capsule.from.sessionID), text(toSessionID),
              jsonText(capsule), time(capsule.createdAt)])
    }

    public func handoffs(taskID: String) throws -> [HandoffCapsule] {
        try db.query("SELECT capsule_json FROM handoffs WHERE task_id = ? ORDER BY created_at", [.text(taskID)])
            .compactMap { decodeJSON($0.string("capsule_json"), as: HandoffCapsule.self) }
    }
}
