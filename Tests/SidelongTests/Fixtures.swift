import Foundation
import XCTest
@testable import Sidelong
#if canImport(SQLite3)
import SQLite3
#endif

/// A made-up home folder for one test.
final class FakeHome {
    let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("sidelong-\(UUID().uuidString)")

    /// XCTest keeps every test, and with it the test's home folder, until the process ends. So that's when they're deleted.
    private static var all: [URL] = {
        atexit { for url in FakeHome.all { try? FileManager.default.removeItem(at: url) } }
        return []
    }()

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        Self.all.append(url)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func folder(_ path: String) -> URL { url.appendingPathComponent(path) }

    @discardableResult
    func write(_ path: String, _ text: String) throws -> URL {
        let file = folder(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    @discardableResult
    func database(_ path: String, _ sql: String) throws -> URL {
        let file = try write(path, "")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        sqlite3_close(db)
        return file
    }
}

func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
func json(_ text: String) -> JSONObject { JSONFile.object(text)! }
