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
    private var server: CodexServer { CodexServer(root: home.url) }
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
                (1, 0, 'a', 'pid:7:x'), (2, 0, 'a', 'pid:41:y'), (1, 0, 'b', 'pid:41:y'), (1, 0, 'c', 'pid:41:y'), (1, 0, 'over', 'pid:41:y'),
                (2, 0, 'elsewhere', 'pid:7:x'), (1, 0, 'odd', 'x');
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

    func testTellsTheStates() throws {
        let cut = Array(#"{"id":2,"result":{"thread":{"status":{"type":"idle"}}}}"#.utf8)
        try serve([message(#"{"id":0,"result":{}}"#), message(#"{"method":"thread/status/changed","id":1,"params":{}}"#), [0x89, 0],
                   message(thread(1, #"{"type":"active","activeFlags":["waitingOnApproval"]}"#)),
                   [0x01, 9] + cut[..<9] + [0x80, UInt8(cut.count - 9)] + cut[9...],
                   message(#"{"id":3,"error":{"code":-32600,"message":"no such thread"}}"#), message(#"{"id":1e300,"result":{}}"#),
                   message(thread(4, #"{"type":"active","activeFlags":[]}"#))])
        XCTAssertEqual(server.states(of: ["a", "b", "c", "d"]), ["a": .waiting(.approval), "b": .idle, "d": .working])
    }

    /// It takes the connection and says nothing.
    func testASilentServerIsLeftAlone() throws {
        try serve([])
        let server = server
        XCTAssertEqual(server.states(of: ["a"]), [:])
        let again = Date()
        XCTAssertEqual(server.states(of: ["a"]), [:])
        XCTAssertLessThan(Date().timeIntervalSince(again), 0.1)
    }

    func testNoServer() {
        XCTAssertEqual(server.states(of: ["a"]), [:])
        XCTAssertEqual(server.pid, 41)
        XCTAssertNil(CodexServer(root: home.folder("none")).pid)
    }

    func testWhichProcessRunsASession() throws {
        XCTAssertEqual(CodexDatabases(root: home.url).files("logs").map(\.lastPathComponent), ["logs_2.sqlite", "logs_1.sqlite"])
        XCTAssertEqual(CodexDatabases(root: home.url).files("state"), [])
        let runners = CodexDatabases(root: home.url).runners(of: ["a", "elsewhere", "unknown", "odd"])
        XCTAssertEqual(runners, ["a": .init(pid: 41, since: Date(timeIntervalSince1970: 2)), "elsewhere": .init(pid: 7, since: Date(timeIntervalSince1970: 2))])
        // Two versions at once.
        try home.database("logs_3.sqlite", """
            CREATE TABLE logs (id INTEGER PRIMARY KEY, ts INTEGER, ts_nanos INTEGER, thread_id TEXT, process_uuid TEXT);
            INSERT INTO logs VALUES (1, 1, 0, 'a', 'pid:5:x'), (2, 9, 0, 'elsewhere', 'pid:5:x');
            """)
        XCTAssertEqual(CodexDatabases(root: home.url).runners(of: ["a", "elsewhere"]).mapValues(\.pid), ["a": 41, "elsewhere": 5])
        try home.database("logs_4.sqlite", "CREATE TABLE logs (id INTEGER PRIMARY KEY, ts INTEGER, thread_id TEXT)")
        XCTAssertEqual(CodexDatabases(root: home.url).runners(of: ["a"]).mapValues(\.pid), ["a": 41], "one that doesn't tell")
    }

    /// While a database can't be read, what it said before stays.
    func testADatabaseThatCantBeRead() throws {
        let state = try home.database("state_5.sqlite", "CREATE TABLE threads (id TEXT, title TEXT); INSERT INTO threads VALUES ('a', 'Fix the map')")
        let reader = CodexTranscripts(root: home.url)
        func look() -> Transcript? { reader.complete([Transcript(id: "a")]).first }
        let before = look()
        XCTAssertEqual(before?.title, "Fix the map")
        XCTAssertEqual(before?.runner?.pid, 41)
        for file in [state, home.folder("logs_2.sqlite")] { try Data(repeating: 7, count: 8192).write(to: file) }
        XCTAssertEqual(look(), before)
        XCTAssertNil(CodexTranscripts(root: home.url).complete([Transcript(id: "a")]).first?.title, "it was never read")
        for file in [state, home.folder("logs_2.sqlite")] { try FileManager.default.removeItem(at: file) }
        XCTAssertNil(look()?.title, "an older version has none")
        XCTAssertNil(look()?.runner)
    }

    /// The logs don't tell that a session waits for an approval, or that it was closed.
    func testStatesOfTheServersSessions() throws {
        try serve([message(thread(1, #"{"type":"active","activeFlags":["waitingOnApproval"]}"#)), message(thread(2, #"{"type":"notLoaded"}"#)),
                   message(thread(3, #"{"type":"active","activeFlags":["waitingOnUserInput"]}"#))])
        let transcripts = ["a", "b", "c", "over", "elsewhere"].map { id in
            var t = Transcript(id: id)
            t.prompt("Go", at: Date(timeIntervalSince1970: 1))
            t.toolStarted("call", "shell", ["command": "make"], at: Date(timeIntervalSince1970: 3))
            if id == "c" { t.ask("call", .answer, "Which map?", at: Date(timeIntervalSince1970: 3)) }
            if id == "over" { t.endTurn(at: nil) }
            return t
        }
        let found = CodexTranscripts(root: home.url).complete(transcripts)
        XCTAssertEqual(found.map(\.runner?.pid), [41, 41, 41, 41, 7])
        XCTAssertEqual(found.map { $0.asked.map(\.text) }, [["Bash: make"], [], ["Which map?"], [], []])
        XCTAssertEqual(found.map(\.turnOver), [false, true, false, true, false])
    }

    func testTheDatabasesCanBeElsewhere() throws {
        try home.database("db/logs_1.sqlite", "CREATE TABLE logs (id INTEGER PRIMARY KEY, ts INTEGER)")
        for line in [#"sqlite_home = "db""#, "sqlite_home='\(home.url.path)/db'   # not here"] {
            try home.write("config.toml", "model = \"x\"\n\(line)\n\n[features]\nx = true\n")
            XCTAssertEqual(CodexDatabases(root: home.url).files("logs").map(\.lastPathComponent), ["logs_1.sqlite"])
        }
        try home.write("config.toml", "[profiles.x]\nsqlite_home = \"db\"\n")
        XCTAssertEqual(CodexDatabases(root: home.url).files("logs").first?.lastPathComponent, "logs_2.sqlite")
        try home.write("config.toml", "log_dir = \"mine\"\nsqlite_home = \"db\"")
        try home.write("mine/logs_7.sqlite", "")
        try home.write("mine/state_7.sqlite", "")
        XCTAssertEqual(CodexDatabases(root: home.url).files("logs").map(\.lastPathComponent), ["logs_7.sqlite", "logs_1.sqlite"])
        XCTAssertEqual(CodexDatabases(root: home.url).files("state"), [], "only the logs are there")
    }

    /// The server tells that a session waits for an approval, but not for which call: a patch can come before what asks for more rights.
    func testAnApprovalOfOneOfSeveralCalls() throws {
        let waits = #"{"type":"active","activeFlags":["waitingOnApproval"]}"#
        try serve([message(thread(1, waits)), message(thread(2, waits))])
        let found = CodexTranscripts(root: home.url).complete(["a", "b"].map { id in
            var t = Transcript(id: id)
            t.prompt("Go", at: Date(timeIntervalSince1970: 1))
            t.toolStarted("1", "exec_command", ["cmd": "make install", "sandbox_permissions": "require_escalated"], at: Date(timeIntervalSince1970: 3))
            if id == "b" { t.toolStarted("2", "apply_patch", [:], at: Date(timeIntervalSince1970: 3)) }
            return t
        })
        XCTAssertEqual(found.map { $0.asked.map(\.text) }, [["Bash: make install"], [nil]])
        XCTAssertEqual(found.map { $0.asked.map(\.kind) }, [[.approval], [.approval]])
    }

    /// The logs come late, and `codex exec` has none: then what the server says isn't about the last prompt.
    func testTheServerIsBehindTheSession() throws {
        let idle = #"{"type":"idle"}"#
        try serve([message(thread(1, idle)), message(thread(2, idle)), message(thread(3, #"{"type":"active","activeFlags":["waitingOnApproval"]}"#))])
        let found = CodexTranscripts(root: home.url).complete([("a", 6), ("b", 60), ("c", 60)].map { id, seconds in
            var t = Transcript(id: id)
            t.prompt("Go", at: Date(timeIntervalSince1970: seconds))
            t.toolStarted("call", "shell", ["command": "make"], at: Date(timeIntervalSince1970: seconds + 60))
            return t
        })
        XCTAssertEqual(found.map(\.runner?.pid), [41, 41, 41])
        XCTAssertEqual(found.map(\.turnOver), [true, false, false])
        XCTAssertEqual(found.map { $0.asked.map(\.text) }, [[], [], ["Bash: make"]])
    }

    func testWhatIsOpen() throws {
        func isOpen() -> Bool? { CodexTranscripts(root: home.url).complete([Transcript(id: "a")]).first?.isOpen }
        XCTAssertNil(isOpen())
        try home.write("thread-writer-locks/b.lock", "")
        XCTAssertEqual(isOpen(), false)
        try home.write("thread-writer-locks/a.lock", "")
        XCTAssertEqual(isOpen(), true)
    }

    func testDoesntAskAServerThatCodexHasntUsed() throws {
        try serve([message(thread(1, #"{"type":"idle"}"#))])
        var t = Transcript(id: "elsewhere")
        t.prompt("Go", at: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(CodexTranscripts(root: home.url).complete([t]).first?.turnOver, false)
        try home.write("app-server-daemon/daemon.pid", "")
        t = Transcript(id: "unknown")
        t.prompt("Go", at: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(CodexTranscripts(root: home.url).complete([t]).first?.turnOver, false)
    }

    func testTitlesAndProjects() throws {
        try home.database("state_5.sqlite", """
            CREATE TABLE projects (id TEXT, name TEXT);
            CREATE TABLE threads (id TEXT, title TEXT, name TEXT, project_id TEXT);
            INSERT INTO projects VALUES ('p', 'Atlas');
            INSERT INTO threads VALUES ('00000000-0000-4000-8000-000000000001', 'Fix the map', 'Map fix', 'p'), ('b', 'Say hi', NULL, NULL);
            """)
        let reader = CodexTranscripts(root: home.url), ids = ["00000000-0000-4000-8000-000000000001", "b", "b"]
        let found = reader.complete(ids.map(Transcript.init(id:)))
        XCTAssertEqual(found.map(\.id), Array(ids[..<2]))
        XCTAssertEqual(found.map(\.title), ["Map fix", "Say hi"])
        XCTAssertEqual(found.map(\.group), ["Atlas", nil])
        XCTAssertEqual(found.map(\.app), ["chatgpt", nil])
        XCTAssertEqual(found.map(\.link), [URL(string: "codex://threads/00000000-0000-4000-8000-000000000001"), nil])
        // An older version's.
        try home.database("state_6.sqlite", "CREATE TABLE threads (id TEXT, title TEXT); INSERT INTO threads VALUES ('b', 'Say hello')")
        XCTAssertEqual(reader.complete([Transcript(id: "b")]).first?.title, "Say hello")
    }
}
