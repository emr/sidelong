import XCTest
@testable import Sidelong

/// Outside the tests, which have a `bind` of their own on a Mac.
private func give(_ socket: Int32, _ path: String) -> Int32 {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
    return withUnsafePointer(to: &address) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}

/// What Codex's own server says of its sessions, from a made-up one.
final class CodexServerTests: XCTestCase {
    private var home: FakeHome!
    private var listener: Int32 = -1
    private var short: URL!

    override func setUpWithError() throws {
        home = try FakeHome()
        // Codex's socket is a link to a short path as well: a longer one than about 100 characters can't be opened.
        short = URL(fileURLWithPath: "/tmp/sidelong-\(UInt32.random(in: 0...(.max)))")
        try home.write("app-server-daemon/daemon.pid", #"{"pid":41}"#)
        try home.database("logs_2.sqlite", """
            CREATE TABLE logs (id INTEGER PRIMARY KEY, ts INTEGER, ts_nanos INTEGER, thread_id TEXT, process_uuid TEXT);
            INSERT INTO logs (ts, ts_nanos, thread_id, process_uuid) VALUES
                (1, 0, 'a', 'pid:7:x'), (2, 0, 'a', 'pid:41:y'), (1, 0, 'b', 'pid:41:y'), (1, 0, 'c', 'pid:41:y'), (2, 0, 'elsewhere', 'pid:7:x');
            """)
        try home.write("logs_1.sqlite", "")
    }

    override func tearDown() {
        if listener >= 0 { close(listener) }
        try? FileManager.default.removeItem(at: short)
    }

    /// Sends the same to every client, whatever it says.
    private func serve(_ messages: [[UInt8]]) throws {
        #if canImport(Darwin)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        listener = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        XCTAssertEqual(give(listener, short.path), 0)
        XCTAssertEqual(listen(listener, 1), 0)
        let folder = home.folder("app-server-control")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("app-server-control.sock"), withDestinationURL: short)
        let open = listener, reply = Array("HTTP/1.1 101 Switching Protocols\r\n\r\n".utf8) + messages.joined()
        Thread.detachNewThread {
            let client = accept(open, nil, nil)
            var buffer = [UInt8](repeating: 0, count: 4096)
            _ = recv(client, &buffer, buffer.count, 0)
            _ = send(client, reply, reply.count, 0)
            while recv(client, &buffer, buffer.count, 0) > 0 {}
            close(client)
        }
    }

    private func message(_ text: String) -> [UInt8] {
        let n = text.utf8.count
        return (n < 126 ? [0x81, UInt8(n)] : [0x81, 126, UInt8(n >> 8), UInt8(n & 0xFF)]) + Array(text.utf8)
    }

    private func thread(_ id: Int, _ status: String) -> String {
        #"{"id":\#(id),"result":{"thread":{"cwd":"\#(String(repeating: "x", count: 200))","status":\#(status)}}}"#
    }

    func testTellsWhoWaits() throws {
        let cut = Array(#"{"id":2,"result":{"thread":{"status":{"type":"idle"}}}}"#.utf8)
        try serve([message(#"{"id":0,"result":{}}"#), message(#"{"method":"thread/status/changed","id":1,"params":{}}"#), [0x89, 0],
                   message(thread(1, #"{"type":"active","activeFlags":["waitingOnApproval"]}"#)),
                   [0x01, 9] + cut[..<9] + [0x80, UInt8(cut.count - 9)] + cut[9...],
                   message(#"{"id":3,"error":{"code":-32600,"message":"thread not loaded"}}"#)])
        let waits = CodexServer(root: home.url).waits(of: ["a", "b", "c", "elsewhere", "unknown"])
        XCTAssertEqual(Set(waits.keys), ["a", "b"])
        XCTAssertEqual(waits["a"], .some(.approval))
        XCTAssertEqual(waits["b"], .some(nil))
    }

    func testDoesntAskAServerThatCodexHasntUsed() throws {
        try serve([])
        XCTAssertTrue(CodexServer(root: home.url).waits(of: ["elsewhere"]).isEmpty)
        try home.write("app-server-daemon/daemon.pid", "")
        XCTAssertTrue(CodexServer(root: home.url).waits(of: ["a"]).isEmpty)
    }

    func testNoServer() {
        XCTAssertTrue(CodexServer(root: home.url).waits(of: ["a"]).isEmpty)
        XCTAssertEqual(CodexServer.newest("logs", in: home.url)?.lastPathComponent, "logs_2.sqlite")
        XCTAssertNil(CodexServer.newest("state", in: home.url))
    }

    func testTitlesAndProjects() throws {
        try home.database("state_5.sqlite", """
            CREATE TABLE projects (id TEXT, name TEXT);
            CREATE TABLE threads (id TEXT, title TEXT, name TEXT, project_id TEXT);
            INSERT INTO projects VALUES ('p', 'Atlas');
            INSERT INTO threads VALUES ('01a2ba19-30d8-7763-b494-2ad30ddbefa3', 'Fix the map', 'Map fix', 'p'), ('b', 'Say hi', NULL, NULL);
            """)
        let reader = CodexTranscripts(root: home.url), ids = ["01a2ba19-30d8-7763-b494-2ad30ddbefa3", "b", "b"]
        let found = reader.complete(ids.map(Transcript.init(id:)))
        XCTAssertEqual(found.map(\.id), Array(ids[..<2]))
        XCTAssertEqual(found.map(\.title), ["Map fix", "Say hi"])
        XCTAssertEqual(found.map(\.group), ["Atlas", nil])
        XCTAssertEqual(found.map(\.app), ["chatgpt", nil])
        XCTAssertEqual(found.map(\.link), [URL(string: "codex://threads/01a2ba19-30d8-7763-b494-2ad30ddbefa3"), nil])
        // An older version's.
        try home.database("state_6.sqlite", "CREATE TABLE threads (id TEXT, title TEXT); INSERT INTO threads VALUES ('b', 'Say hello')")
        XCTAssertEqual(reader.complete([Transcript(id: "b")]).first?.title, "Say hello")
    }
}
