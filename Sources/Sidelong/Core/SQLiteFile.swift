import Foundation
import SQLite3

/// Another program's SQLite database, opened read-only.
final class SQLiteFile {
    private let db: OpaquePointer
    /// A query failed for another reason than the database's shape, e.g. because it was locked: what's missing may well be
    /// there.
    private(set) var failed = false

    init?(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        // Without a write-ahead log nobody has the database open. A read-only connection can't create the files that go
        // with one, so read the database as a plain file then.
        let mode = FileManager.default.fileExists(atPath: Self.writeAheadLog(of: url).path) ? "mode=ro" : "mode=ro&immutable=1"
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.absoluteString + "?" + mode, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            return nil
        }
        db = handle
        sqlite3_busy_timeout(db, 500)
    }

    deinit { sqlite3_close(db) }

    /// The file next to a database that holds its newest rows, while a program has it open.
    static func writeAheadLog(of file: URL) -> URL { URL(fileURLWithPath: file.path + "-wal") }

    func hasTable(_ name: String) -> Bool {
        !(query("SELECT 1 AS n FROM sqlite_master WHERE type IN ('table', 'view') AND name = ?", [name]) ?? []).isEmpty
    }

    func columns(_ table: String) -> Set<String> {
        Set((query("SELECT name FROM pragma_table_info(?)", [table]) ?? []).compactMap { $0.string("name") })
    }

    private func note(_ result: Int32) -> Int32 {
        if ![SQLITE_OK, SQLITE_ROW, SQLITE_DONE, SQLITE_ERROR].contains(result) { failed = true }
        return result
    }

    /// The rows by column name; nil when the query fails, e.g. because the database has another shape or is locked.
    func query(_ sql: String, _ values: [String] = []) -> [JSONObject]? {
        var statement: OpaquePointer?
        guard note(sqlite3_prepare_v2(db, sql, -1, &statement, nil)) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)   // SQLITE_TRANSIENT
        for (i, v) in values.enumerated() { sqlite3_bind_text(statement, Int32(i + 1), v, -1, copy) }
        let names = (0..<sqlite3_column_count(statement)).map { String(cString: sqlite3_column_name(statement, $0)) }
        var rows: [JSONObject] = []
        while true {
            switch note(sqlite3_step(statement)) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW: break
            default: return nil
            }
            var row: JSONObject = [:]
            for (i, name) in names.enumerated() {
                let i = Int32(i)
                switch sqlite3_column_type(statement, i) {
                case SQLITE_INTEGER: row[name] = NSNumber(value: sqlite3_column_int64(statement, i))
                case SQLITE_FLOAT: row[name] = NSNumber(value: sqlite3_column_double(statement, i))
                case SQLITE_TEXT, SQLITE_BLOB:   // some tools keep JSON text in blobs
                    guard let bytes = sqlite3_column_blob(statement, i) else { continue }
                    row[name] = String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, i))),
                                       as: UTF8.self)
                default: break
                }
            }
            rows.append(row)
        }
    }
}
