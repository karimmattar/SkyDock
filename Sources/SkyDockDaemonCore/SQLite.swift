import Foundation
import SQLite3
import SkyDockKit

/// A thin wrapper over the system's SQLite. One connection, used from the daemon's state
/// queue only (SQLite is opened in its no-mutex mode for that reason).
final class SQLiteDatabase {
    struct Error: Swift.Error, CustomStringConvertible {
        let code: Int32
        let message: String
        var description: String { "SQLite error \(code): \(message)" }
    }

    private(set) var handle: OpaquePointer?
    let path: String
    private var transactionDepth = 0

    init(path: String) throws {
        self.path = path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "can't open \(path)"
            sqlite3_close(db)
            throw Error(code: rc, message: message)
        }
        handle = db
        sqlite3_busy_timeout(db, 5000)
    }

    deinit { close() }

    func close() {
        if let handle { sqlite3_close_v2(handle) }
        handle = nil
    }

    var lastError: Error {
        Error(code: sqlite3_errcode(handle), message: String(cString: sqlite3_errmsg(handle)))
    }

    func execute(_ sql: String) throws {
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &message) == SQLITE_OK else {
            let text = message.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(message)
            throw Error(code: sqlite3_errcode(handle), message: text)
        }
    }

    enum Value {
        case null
        case int(Int64)
        case double(Double)
        case text(String)
    }

    final class Statement {
        let pointer: OpaquePointer
        unowned let db: SQLiteDatabase

        init(_ pointer: OpaquePointer, db: SQLiteDatabase) {
            self.pointer = pointer
            self.db = db
        }

        deinit { sqlite3_finalize(pointer) }

        func bind(_ values: [Value]) throws {
            sqlite3_reset(pointer)
            sqlite3_clear_bindings(pointer)
            for (index, value) in values.enumerated() {
                let i = Int32(index + 1)
                let rc: Int32
                switch value {
                case .null: rc = sqlite3_bind_null(pointer, i)
                case let .int(v): rc = sqlite3_bind_int64(pointer, i, v)
                case let .double(v): rc = sqlite3_bind_double(pointer, i, v)
                case let .text(v): rc = sqlite3_bind_text(pointer, i, v, -1, SQLITE_TRANSIENT)
                }
                guard rc == SQLITE_OK else { throw db.lastError }
            }
        }

        /// Steps once: true while there is a row.
        func step() throws -> Bool {
            let rc = sqlite3_step(pointer)
            if rc == SQLITE_ROW { return true }
            if rc == SQLITE_DONE { return false }
            throw db.lastError
        }

        func row() -> Row {
            var columns: [String: Value] = [:]
            for i in 0..<sqlite3_column_count(pointer) {
                let name = String(cString: sqlite3_column_name(pointer, i))
                switch sqlite3_column_type(pointer, i) {
                case SQLITE_INTEGER: columns[name] = .int(sqlite3_column_int64(pointer, i))
                case SQLITE_FLOAT: columns[name] = .double(sqlite3_column_double(pointer, i))
                case SQLITE_TEXT: columns[name] = .text(String(cString: sqlite3_column_text(pointer, i)))
                default: columns[name] = .null
                }
            }
            return Row(columns: columns)
        }
    }

    struct Row {
        let columns: [String: Value]

        func string(_ name: String) -> String? {
            switch columns[name] {
            case let .text(s): return s
            case let .int(i): return String(i)
            case let .double(d): return String(d)
            default: return nil
            }
        }

        func int(_ name: String) -> Int64? {
            switch columns[name] {
            case let .int(i): return i
            case let .double(d): return Int64(d)
            case let .text(s): return Int64(s)
            default: return nil
            }
        }

        func double(_ name: String) -> Double? {
            switch columns[name] {
            case let .double(d): return d
            case let .int(i): return Double(i)
            case let .text(s): return Double(s)
            default: return nil
            }
        }

        func bool(_ name: String) -> Bool { (int(name) ?? 0) != 0 }
        func date(_ name: String) -> Date? { double(name).map { Date(timeIntervalSince1970: $0) } }

        func json(_ name: String) -> JSONValue? {
            string(name).flatMap { try? JSONParser.parse($0) }
        }
    }

    func prepare(_ sql: String) throws -> Statement {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw lastError
        }
        return Statement(statement, db: self)
    }

    /// Runs a statement that returns no rows.
    func run(_ sql: String, _ values: [Value] = []) throws {
        let statement = try prepare(sql)
        try statement.bind(values)
        while try statement.step() {}
    }

    /// Runs a query and returns every row.
    func query(_ sql: String, _ values: [Value] = []) throws -> [Row] {
        let statement = try prepare(sql)
        try statement.bind(values)
        var rows: [Row] = []
        while try statement.step() { rows.append(statement.row()) }
        return rows
    }

    var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(handle) }
    var changes: Int { Int(sqlite3_changes(handle)) }

    /// Runs `body` in a transaction. Nested calls become savepoints, so a step that is itself
    /// transactional (saving a profile) can be part of a larger one (deleting a server).
    func transaction<T>(_ body: () throws -> T) throws -> T {
        if sqlite3_get_autocommit(handle) == 0 {
            transactionDepth += 1
            let name = "sp\(transactionDepth)"
            defer { transactionDepth -= 1 }
            try execute("SAVEPOINT \(name)")
            do {
                let result = try body()
                try execute("RELEASE \(name)")
                return result
            } catch {
                try? execute("ROLLBACK TO \(name)")
                try? execute("RELEASE \(name)")
                throw error
            }
        }
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

// `SQLITE_TRANSIENT` is a C macro Swift can't import: SQLite copies the bound text.
let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
