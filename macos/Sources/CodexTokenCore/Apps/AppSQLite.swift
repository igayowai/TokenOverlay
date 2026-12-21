import Foundation
import SQLite3

/// The system SQLite, opened read-only (OpenCodeSessions.cs:384-452 used Windows' winsqlite3 the same way).
/// Never writes to another app's database: a WAL database whose app is running has its -wal and -shm files, and is
/// opened with `mode=ro`; one with no -wal file (the app closed cleanly, every row is in the main file) is opened
/// `immutable=1`, because a read-only connection would otherwise create -shm/-wal files beside it.
/// Writing is only for the checks' made-up databases.
final class AppSQLite {
    private let db: OpaquePointer

    private init(_ db: OpaquePointer) { self.db = db }

    deinit { sqlite3_close_v2(db) }

    static func resolvedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    static func openReadOnly(_ path: String) -> AppSQLite? {
        let resolved = resolvedPath(path)
        let pending = FileManager.default.fileExists(atPath: resolved + "-wal")
            || FileManager.default.fileExists(atPath: path + "-wal")
        return open(uri: uri(resolved) + (pending ? "?mode=ro" : "?immutable=1"), flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)
    }

    /// Checks only: creates or opens a scratch database for writing.
    static func openForWriting(_ path: String) -> AppSQLite? {
        open(uri: uri(path), flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_URI)
    }

    private static func open(uri: String, flags: Int32) -> AppSQLite? {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(uri, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            if let handle { sqlite3_close_v2(handle) }
            return nil
        }
        sqlite3_busy_timeout(handle, 200)
        return AppSQLite(handle)
    }

    private static func uri(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#%")
        return "file:" + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path)
    }

    @discardableResult
    func execute(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    enum Value {
        case text(String)
        case int(Int64)
    }

    /// Runs one statement; false when it could not be prepared or stopped before its end.
    @discardableResult
    func query(_ sql: String, _ values: [Value] = [], row: (Row) -> Void) -> Bool {
        queryWhile(sql, values) { r in
            row(r)
            return true
        }
    }

    /// Runs one statement, stopping the SQLite step loop immediately when `row` returns `false`
    /// (still returning `true` for a clean early stop).
    @discardableResult
    func queryWhile(_ sql: String, _ values: [Value] = [], row: (Row) -> Bool) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let text): sqlite3_bind_text(statement, index, text, -1, transient)
            case .int(let number): sqlite3_bind_int64(statement, index, number)
            }
        }
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if !row(Row(statement: statement)) { return true }
            step = sqlite3_step(statement)
        }
        return step == SQLITE_DONE
    }

    struct Row {
        let statement: OpaquePointer

        func long(_ column: Int32) -> Int64? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, column)
        }

        func text(_ column: Int32) -> String? {
            guard sqlite3_column_type(statement, column) != SQLITE_NULL, let bytes = sqlite3_column_text(statement, column) else { return nil }
            return String(cString: bytes)
        }

        func blob(_ column: Int32) -> [UInt8] {
            guard let at = sqlite3_column_blob(statement, column) else { return [] }
            let size = Int(sqlite3_column_bytes(statement, column))
            guard size > 0 else { return [] }
            return Array(UnsafeRawBufferPointer(start: at, count: size))
        }
    }
}
