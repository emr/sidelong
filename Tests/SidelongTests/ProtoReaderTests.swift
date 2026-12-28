import XCTest
@testable import Sidelong

/// A protocol buffer in SQL: x'0a03…'.
struct Proto {
    private(set) var hex = ""

    private static func number(_ n: Int) -> String { n < 128 ? String(format: "%02x", n) : String(format: "%02x", n & 127 | 128) + number(n >> 7) }
    private func field(_ field: Int, _ hex: String) -> Proto {
        Proto(hex: self.hex + Self.number(field << 3 | 2) + Self.number(hex.count / 2) + hex)
    }
    func with(_ field: Int, _ n: Int) -> Proto { Proto(hex: hex + Self.number(field << 3) + Self.number(n)) }
    func with(_ field: Int, _ text: String) -> Proto { self.field(field, Self.hex(text)) }
    func with(_ field: Int, _ message: Proto) -> Proto { self.field(field, message.hex) }
    func with(_ field: Int, hash: String) -> Proto { self.field(field, hash) }
    static func hex(_ text: String) -> String { text.utf8.map { String(format: "%02x", $0) }.joined() }
    var sql: String { "x'\(hex)'" }
}

final class ProtoMessageTests: XCTestCase {
    func testReadsFields() {
        let m = ProtoMessage(hex: Proto().with(1, 300).with(2, "one").with(2, "two").with(3, Proto().with(4, "in")).with(200, 0).hex)
        XCTAssertEqual(m.int(1), 300)
        XCTAssertEqual(m.string(2), "two")
        XCTAssertEqual(m.hex(2), ["6f6e65", "74776f"])
        XCTAssertEqual(m[3].string(4), "in")
        XCTAssertTrue(m.has(200))
        XCTAssertFalse(m.has(5))
        XCTAssertNil(m[5].string(1))
    }

    func testStopsAtWhatIsBroken() {
        for hex in ["0a", "0aff", "0aff01", "08", "08ffffffffffffffffffffffff", "00", "0b", "09aa", "zz", "0a7f41", "ffffffffffffffffff01", "0affffffffffffffffff01"] {
            let m = ProtoMessage(hex: hex)
            XCTAssertNil(m.string(1), hex)
            XCTAssertNil(m.int(1), hex)
        }
        XCTAssertEqual(ProtoMessage(hex: "0801" + "0aff").int(1), 1)
        XCTAssertNil(ProtoMessage(hex: "08ffffffffffffffffff01").int(1))    // larger than any number here
    }
}

/// Antigravity, and what was Cursor, from made-up databases.
final class ProtoReaderTests: XCTestCase {
    private var home: FakeHome!

    override func setUpWithError() throws { home = try FakeHome() }

    // MARK: Antigravity

    private struct Step { let kind: Int, status: Int, body: Proto; var tool: (name: String, input: String)? = nil, run = "r1" }

    private func antigravity(_ steps: [Step], end: Proto? = nil, title: String = "'Lanterns', NULL") throws -> Transcript? {
        home = try FakeHome()
        let rows = steps.enumerated().map { i, s in
            var about = Proto().with(1, Proto().with(1, 1767348000 + i)).with(12, s.run)
            if let tool = s.tool { about = about.with(4, Proto().with(1, "c\(i)").with(2, tool.name).with(3, tool.input)) }
            return "INSERT INTO steps VALUES (\(i), \(s.kind), \(s.status), \(about.sql), \(s.body.with(5, about).sql), 0);"
        }
        try home.database("conversations/s1.db", """
            CREATE TABLE steps (idx INTEGER, step_type INTEGER, status INTEGER, metadata BLOB, step_payload BLOB, step_format INTEGER);
            CREATE TABLE executor_metadata (idx INTEGER, data BLOB);
            CREATE TABLE trajectory_metadata_blob (id TEXT, data BLOB);
            INSERT INTO trajectory_metadata_blob VALUES ('main', \(Proto().with(6, "s1").with(7, "file:///Users/me/paper%20lantern").sql));
            \(rows.joined()) \(end.map { "INSERT INTO executor_metadata VALUES (0, \($0.sql));" } ?? "")
            """)
        try home.database("conversation_summaries.db", """
            CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, parent_conversation_id TEXT);
            INSERT INTO conversation_summaries VALUES ('s1', \(title));
            """)
        let reader = AntigravityTranscripts(root: home.url)
        return reader.complete(reader.files().flatMap { reader.read($0) ?? [] }).first
    }

    private let prompt = Step(kind: 14, status: 3, body: Proto().with(19, Proto().with(2, "Paint the lantern")))
    private let reply = Step(kind: 15, status: 3, body: Proto().with(20, Proto().with(1, "I looked.\n\nIt is red.")))
    private func ended(_ reason: Int, _ run: String = "r1") -> Proto { Proto().with(1, reason).with(9, run) }

    func testAntigravity() throws {
        var t = try XCTUnwrap(antigravity([prompt, reply], end: ended(4)))
        XCTAssertEqual([t.id, t.cwd, t.title, t.lastPrompt, t.lastReply], ["s1", "/Users/me/paper lantern", "Lanterns", "Paint the lantern", "It is red."])
        XCTAssertEqual(t.lastEvent, .turnEnd)
        XCTAssertEqual(t.lastActivity, utc("2026-01-02T10:00:01Z"))
        // It works on the reply, or on a run that began by itself after the last one.
        t = try XCTUnwrap(antigravity([prompt, reply]))
        XCTAssertEqual(t.turnOver, false)
        t = try XCTUnwrap(antigravity([prompt, reply, Step(kind: 15, status: 8, body: Proto(), run: "r2")], end: ended(4)))
        XCTAssertEqual(t.turnOver, false)
        t = try XCTUnwrap(antigravity([prompt], end: ended(2)))
        XCTAssertEqual(t.lastEvent, .interrupted)
        let error = Step(kind: 17, status: 3, body: Proto().with(24, Proto().with(3, Proto().with(1, "It stopped.").with(2, "Out of credits"))))
        t = try XCTUnwrap(antigravity([prompt, error], end: ended(1)))
        XCTAssertEqual(t.failure, "Out of credits")
        XCTAssertEqual(t.lastEvent, .failed)
        XCTAssertNil(try antigravity([prompt, reply], title: "'Helper', 's0'"))
    }

    func testAntigravityTools() throws {
        let command = ("run_command", #"{"CommandLine":"make"}"#)
        var t = try XCTUnwrap(antigravity([prompt, Step(kind: 21, status: 2, body: Proto(), tool: command)]))
        XCTAssertEqual(t.pending.map(\.summary), ["Bash: make"])
        XCTAssertEqual(t.asked, [])
        // One that waits needn't be the last.
        let done = Step(kind: 8, status: 3, body: Proto(), tool: ("view_file", "{}"))
        let waits = Step(kind: 21, status: 9, body: Proto().with(56, Proto().with(3, Proto().with(1, "x"))), tool: command)
        t = try XCTUnwrap(antigravity([prompt, waits] + Array(repeating: done, count: 12)))
        XCTAssertEqual(t.asked.map(\.kind), [.approval])
        XCTAssertEqual(t.asked.map(\.text), ["Bash: make"])
        let asks = Step(kind: 138, status: 9, body: Proto().with(56, Proto().with(22, Proto().with(1, "x"))),
                        tool: ("ask_question", #"{"questions":[{"question":"Which color?","options":["Red"]}]}"#))
        t = try XCTUnwrap(antigravity([prompt, asks]))
        XCTAssertEqual(t.asked.map(\.kind), [.answer])
        XCTAssertEqual(t.asked.map(\.text), ["Which color?"])
    }

    // MARK: Grok Build 2 and its desktop app

    private func hash(_ n: Int) -> String { String(format: "%064x", n) }

    /// A chat whose last turn has these steps. `list` puts the turns in rows of their own.
    private func host(_ steps: [Proto], run: Proto?, pending: String? = nil, answered: String? = nil, list: Bool = false, parent: String = "",
                      hasTimes: Bool = true) throws -> Transcript? {
        home = try FakeHome()
        var promptBlob = Proto().with(1, "Paint the lantern")
        if hasTimes { promptBlob = promptBlob.with(25, 1_767_348_000_000) }
        var turn = Proto().with(1, hash: hash(1))
        for i in steps.indices { turn = turn.with(2, hash: hash(10 + i)) }
        if let run { turn = turn.with(17, run) }
        var state = Proto()
        if !list { state = state.with(8, hash: hash(3)).with(8, hash: hash(2)) }
        if let pending { state = state.with(4, pending) }
        if let answered { state = state.with(34, answered) }
        let header = #"{"turns":[4,6]}"#
        let root = list ? String(format: "%02x000000", header.utf8.count) + Proto.hex(header) + state.hex : state.hex
        let blobs = [(1, promptBlob.hex), (2, Proto().with(1, turn).hex), (9, root)] + steps.enumerated().map { (10 + $0.offset, $0.element.hex) }
        try home.database("agent-host/sessions/s1/session.sqlite", """
            CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value BLOB);
            \(blobs.map { "INSERT INTO cursorDiskKV VALUES ('agentKv:blob:\(hash($0.0))', x'\($0.1)');" }.joined())
            INSERT INTO cursorDiskKV VALUES ('agentHost:turns:000000000005', x'\(hash(2))00'), ('agentHost:turns:000000000006', x'\(hash(3))00');
            """)
        try home.write("agent-host/sessions/s1/meta.json", #"{"title":"Lanterns","workspacePaths":["/Users/me/paper-lantern"],"latestRootBlobIdHex":"\#(hash(9))"}"#)
        try home.database("agent-host/data.sqlite", """
            CREATE TABLE ItemTable (key TEXT, value BLOB);
            INSERT INTO ItemTable VALUES ('agentHostDaemon:execConfig:s1', '{"parent":{"parentSessionId":"\(parent)"}}');
            """)
        let reader = GrokTranscripts(root: home.url), file = home.folder("agent-host/sessions/s1/session.sqlite")
        let found = try XCTUnwrap(reader.read(file))
        XCTAssertEqual(reader.files().count, parent.isEmpty || parent == "s1" ? 1 : 0)
        try home.write("agent-host/data.sqlite", "It is being written, so there's no telling which are of subagents.")
        XCTAssertNil(reader.read(file))
        XCTAssertEqual(reader.files().count, 1)
        return reader.complete(found).first
    }

    private func run(_ status: Int) -> Proto { Proto().with(1, "run").with(2, status).with(3, 1_767_348_000_000).with(4, 1_767_348_009_000) }

    func testGrokBuild2() throws {
        let said = Proto().with(1, Proto().with(1, "It is red.").with(2, 1_767_348_005_000)), shell = Proto().with(1, Proto().with(1, Proto().with(1, "make")))
        for list in [false, true] {
            var t = try XCTUnwrap(host([Proto().with(2, shell.with(57, "c").with(60, 1_767_348_004_000)), said], run: run(2), list: list))
            XCTAssertEqual([t.id, t.cwd, t.title, t.lastPrompt, t.lastReply], ["s1", "/Users/me/paper-lantern", "Lanterns", "Paint the lantern", "It is red."])
            XCTAssertEqual(t.lastEvent, .turnEnd)
            XCTAssertEqual(t.lastActivity, utc("2026-01-02T10:00:09Z"))
            t = try XCTUnwrap(host([Proto().with(2, shell.with(57, "c"))], run: run(1), list: list))
            XCTAssertEqual(t.pending.map(\.summary), ["Bash: make"])
            XCTAssertEqual(t.turnOver, false)
        }
        XCTAssertEqual(try host([said], run: run(3))?.lastEvent, .failed)
        XCTAssertEqual(try host([said], run: run(4))?.lastEvent, .interrupted)
        XCTAssertNil(try XCTUnwrap(host([said], run: nil)).turnOver)
        XCTAssertNil(try host([said], run: run(2), parent: "s0"))
        XCTAssertNotNil(try host([said], run: run(2), parent: "s1"))
        // One from before they had times isn't new because its file is.
        XCTAssertNil(try host([Proto().with(1, Proto().with(1, "It is red."))], run: nil, hasTimes: false))
    }

    func testGrokBuild2Asks() throws {
        let question = Proto().with(2, Proto().with(1, "q").with(2, "Which color?"))
        var t = try XCTUnwrap(host([Proto().with(2, Proto().with(23, Proto().with(1, question)).with(57, "c"))], run: run(1)))
        XCTAssertEqual(t.asked.map(\.text), ["Which color?"])
        t = try XCTUnwrap(host([Proto().with(2, Proto().with(23, Proto().with(1, question).with(2, Proto().with(1, "Red"))).with(57, "c"))], run: run(1)))
        XCTAssertEqual(t.asked, [])
        let calls = #"{"role":"assistant","content":[{"type":"text","text":"x"},{"type":"tool-call","toolCallId":"c","toolName":"AskQuestion","args":{"questions":[{"prompt":"Which color?"}]}},{"type":"tool-call","toolCallId":"d","toolName":"Shell","args":{"command":"make"}}]}"#
        t = try XCTUnwrap(host([], run: run(1), pending: calls))
        XCTAssertEqual(t.asked.map(\.text), ["Which color?"])
        // The other call of the same reply still runs.
        let answered = Proto().with(2, Proto().with(23, Proto().with(1, question).with(2, Proto().with(1, "Red"))).with(57, "c"))
        for t in [try host([answered], run: run(1), pending: calls), try host([], run: run(1), pending: calls, answered: "c")] {
            XCTAssertEqual(t?.asked, [])
            XCTAssertEqual(t?.pending.map(\.summary), ["Bash: make"])
        }
    }

    // MARK: Cursor

    private let lantern = #","workspaceIdentifier":{"uri":{"fsPath":"/Users/me/paper-lantern"}}"#

    private func cursor(_ status: String, _ last: String, place: String? = nil, header: String = "", generating: String = "", more sql: String = "") throws -> [Transcript] {
        home = try FakeHome()
        let more = (0..<20).map { "INSERT INTO cursorDiskKV VALUES ('bubbleId:s1:x\($0)', '{\"type\":2}');" }.joined()
        try home.database("state.vscdb", """
            CREATE TABLE composerHeaders (composerId TEXT, value TEXT, lastUpdatedAt INTEGER, isArchived INTEGER, isSubagent INTEGER);
            CREATE TABLE cursorDiskKV (key TEXT UNIQUE, value BLOB);
            INSERT INTO composerHeaders VALUES ('s1', '{"name":"Lanterns"\(place ?? lantern)\(header)}', 1767348009000, 0, 0),
                ('old', '{}', 1767048009000, 0, 0), ('gone', '{}', 1767348009000, 1, 0), ('sub', '{}', 1767348009000, 0, 1), ('draft', '{"isDraft":true}', 1767348009000, 0, 0);
            INSERT INTO cursorDiskKV SELECT 'composerData:' || composerId, '{}' FROM composerHeaders WHERE composerId <> 's1';
            INSERT INTO cursorDiskKV VALUES ('composerData:s1', CAST('{"status":"\(status)","generatingBubbleIds":[\(generating)],"fullConversationHeadersOnly":[{"bubbleId":"b0","type":2},{"bubbleId":"b1","type":1},\((0..<20).map { "{\"bubbleId\":\"x\($0)\",\"type\":2}" }.joined(separator: ",")),{"bubbleId":"b2","type":2}]}' AS BLOB)),
                ('bubbleId:s1:b1', '{"type":1,"text":"Paint the lantern","createdAt":"2026-01-02T10:00:00.000Z"}'), ('bubbleId:s1:b2', '\(last)');
            \(more) \(sql)
            """)
        let reader = CursorTranscripts(database: home.folder("state.vscdb"), hosts: [])
        return reader.complete(reader.files().flatMap { reader.read($0) ?? [] })
    }

    func testCursor() throws {
        let said = #"{"type":2,"text":"It is red.","createdAt":"2026-01-02T10:00:05.000Z"}"#
        let all = try cursor("completed", said)
        XCTAssertEqual(all.map(\.id), ["s1"])
        var t = all[0]
        XCTAssertEqual([t.cwd, t.title, t.lastPrompt, t.lastReply, t.app], ["/Users/me/paper-lantern", "Lanterns", "Paint the lantern", "It is red.", "cursor"])
        XCTAssertEqual(t.lastEvent, .turnEnd)
        t = try cursor("aborted", said)[0]
        XCTAssertEqual(t.lastEvent, .interrupted)
        t = try cursor("completed", said, generating: #""b2""#)[0]
        XCTAssertEqual(t.turnOver, false)
        t = try cursor("completed", said, header: #","hasPendingPlan":true"#)[0]
        XCTAssertEqual(t.asked.map(\.text), ["Plan"])
        t.endTurn(unlessSince: utc("2026-01-02T11:00:00Z"))
        XCTAssertEqual(t.asked.map(\.text), ["Plan"], "it still waits after a restart")
        // The date of the chat needn't move while it works.
        t = try cursor("generating", #"{"type":2,"text":"It is red.","createdAt":"2026-01-02T10:20:00.000Z"}"#)[0]
        XCTAssertEqual(t.lastActivity, utc("2026-01-02T10:20:00Z"))
    }

    func testCursorFolders() throws {
        func cwd(_ place: String) throws -> String? { try cursor("completed", "{}", place: #","workspaceIdentifier":\#(place)"#).first?.cwd }
        XCTAssertEqual(try cwd(#"{"configPath":{"fsPath":"/Users/me/lanterns/all.code-workspace"}}"#), "/Users/me/lanterns")
        XCTAssertEqual(try cwd(#"{"configPath":{"fsPath":"/Users/me/Library/Cursor/Workspaces/1767348/workspace.json"}}"#), AgentFiles.home.path)
        XCTAssertEqual(try cwd(#"{"id":"empty-window"}"#), AgentFiles.home.path)
    }

    /// Only the last few are read, but those that wait first.
    func testCursorHasOtherChats() throws {
        let more = (0..<12).map { """
            INSERT INTO composerHeaders VALUES ('n\($0)', '{}', 1767348010000, 0, 0);
            INSERT INTO cursorDiskKV VALUES ('composerData:n\($0)', '{}');
            """ }.joined()
        XCTAssertFalse(try cursor("generating", "{}", more: more).contains { $0.id == "s1" })
        XCTAssertEqual(try cursor("generating", "{}", header: #","hasBlockingPendingActions":true"#, more: more).first?.id, "s1")
        // One that is broken hides no others.
        let broken = """
            INSERT INTO composerHeaders VALUES ('b1', '{"na', 1767348010000, 0, 0), ('b2', '{}', 1767348010000, 0, 0);
            INSERT INTO cursorDiskKV VALUES ('composerData:b1', '{}'), ('composerData:b2', '');
            """
        XCTAssertEqual(try cursor("generating", #"{"type"#, more: broken).map(\.lastPrompt), ["Paint the lantern"])
    }

    func testCursorTools() throws {
        func call(_ name: String, _ status: String, _ input: String, answer: String = "") -> String {
            #"{"type":2,"createdAt":"2026-01-02T10:00:05.000Z","toolFormerData":{"toolCallId":"c","name":"\#(name)","status":"\#(status)","params":"\#(input)","rawArgs":"","additionalData":{"status":"\#(answer)"}}}"#
        }
        let command = call("run_terminal_command_v2", "loading", #"{\"command\":\"make\"}"#)
        var t = try cursor("generating", command)[0]
        XCTAssertEqual(t.pending.map(\.summary), ["Bash: make"])
        XCTAssertEqual(t.asked, [])
        t = try cursor("generating", command, header: #","hasBlockingPendingActions":true"#)[0]
        XCTAssertEqual(t.asked, [.init(id: "c", kind: .approval, text: "Bash: make", since: utc("2026-01-02T10:00:05Z"))])
        t = try cursor("generating", #"{"type":2,"toolFormerData":{"toolCallId":"c","name":"edit_file_v2","status":"loading","params":"{\"relativeWorkspacePath\":\"/a/lamp.svg\"}"}}"#)[0]
        XCTAssertEqual(t.pending.map(\.summary), ["edit_file_v2: lamp.svg"])
        // Calls of a chat that was stopped stay as they were.
        t = try cursor("aborted", command)[0]
        XCTAssertEqual(t.pending, [])
        for header in ["", #","hasBlockingPendingActions":true"#] {
            t = try cursor("generating", call("ask_question", "completed", #"{\"questions\":[{\"prompt\":\"Which color?\"}]}"#, answer: "pending"), header: header)[0]
            XCTAssertEqual(t.asked.map(\.text), ["Which color?"])
            XCTAssertEqual(t.asked.map(\.kind), [.answer])
        }
        for (chat, status) in [("generating", "cancelled"), ("generating", "error"), ("aborted", "completed")] {
            t = try cursor(chat, call("ask_question", status, #"{\"questions\":[{\"prompt\":\"Which color?\"}]}"#, answer: "pending"))[0]
            XCTAssertEqual(t.asked, [])
            XCTAssertEqual(t.lastEvent, chat == "aborted" ? .interrupted : .toolResult)
        }
    }

    /// An app has its sessions wherever they are, and only its own.
    func testAppSessions() {
        let now = utc("2026-01-02T10:00:00Z")
        func chat(_ id: String, app: String?, ago: TimeInterval) -> Transcript {
            var t = Transcript(id: id)
            t.cwd = "/Users/me/\(id)"; t.app = app
            t.endTurn(at: now.addingTimeInterval(-ago))
            return t
        }
        let all = [chat("a", app: "cursor", ago: 60), chat("b", app: "cursor", ago: 7200), chat("c", app: "cursor", ago: 90000), chat("d", app: nil, ago: 60)]
        let app = ToolProcess(pid: 7, cwd: "/", started: now.addingTimeInterval(-3600), kind: .app)
        XCTAssertEqual(TranscriptSource.sessions(.cursor, all, [app], now: now, home: "/Users/me").map(\.sessionId), ["a", "b"])
        XCTAssertEqual(TranscriptSource.sessions(.cursor, all, [], now: now, home: "/Users/me"), [])
    }
}
