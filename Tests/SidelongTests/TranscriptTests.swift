import XCTest
@testable import Sidelong

/// What each tool's session files say it's doing, with made-up sessions.
final class TranscriptTests: XCTestCase {
    private var home: FakeHome!

    override func setUpWithError() throws { home = try FakeHome() }

    private func read(_ reader: any TranscriptReader) -> Transcript? {
        reader.files().sorted { $0.path < $1.path }.flatMap { reader.read($0) ?? [] }.first
    }

    func testCodex() throws {
        let path = "sessions/2026/01/02/rollout-a.jsonl"
        let running = [
            #"{"timestamp":"2026-01-02T10:00:00Z","type":"session_meta","payload":{"id":"a","cwd":"/Users/me/atlas-web","source":"cli"}}"#,
            #"{"timestamp":"2026-01-02T10:00:01Z","type":"event_msg","payload":{"type":"task_started"}}"#,
            #"{"timestamp":"2026-01-02T10:00:01Z","type":"event_msg","payload":{"type":"user_message","message":"Fix the map"}}"#,
            #"{"timestamp":"2026-01-02T10:00:05Z","type":"response_item","payload":{"type":"function_call","name":"exec_command","call_id":"c1","arguments":"{\"cmd\":\"npm test\"}"}}"#,
        ]
        try home.write(path, running.joined(separator: "\n"))
        var t = read(CodexTranscripts(root: home.url))
        XCTAssertEqual(t?.cwd, "/Users/me/atlas-web")
        XCTAssertEqual(t?.lastPrompt, "Fix the map")
        XCTAssertEqual(t?.pending.map(\.summary), ["Bash: npm test"])
        XCTAssertEqual(t?.turnOver, false)
        try home.write(path, (running + [
            #"{"timestamp":"2026-01-02T10:00:09Z","type":"response_item","payload":{"type":"function_call_output","call_id":"c1","output":"ok"}}"#,
            #"{"timestamp":"2026-01-02T10:00:10Z","type":"event_msg","payload":{"type":"agent_message","message":"Changed it.\n\nThe **map** works."}}"#,
            #"{"timestamp":"2026-01-02T10:00:11Z","type":"event_msg","payload":{"type":"task_complete"}}"#,
        ]).joined(separator: "\n"))
        t = read(CodexTranscripts(root: home.url))
        XCTAssertEqual(t?.turnOver, true)
        XCTAssertEqual(t?.lastReply, "The map works.")
        XCTAssertEqual(t?.lastActivity, utc("2026-01-02T10:00:11Z"))
    }

    func testCodexItemsAndCustomClients() throws {
        try home.write("sessions/2026/01/02/rollout-a.jsonl", [
            #"{"timestamp":"2026-01-02T10:00:00Z","type":"session_meta","payload":{"id":"a","cwd":"/Users/me/atlas-web","source":{"custom":"my-client"}}}"#,
            #"{"timestamp":"2026-01-02T10:00:01Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","content":[{"type":"text","text":"Fix the map"}]}}}"#,
            #"{"timestamp":"2026-01-02T10:00:02Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"AgentMessage","content":[{"type":"Text","text":"It works."}]}}}"#,
        ].joined(separator: "\n"))
        let t = read(CodexTranscripts(root: home.url))
        XCTAssertEqual(t?.lastPrompt, "Fix the map")
        XCTAssertEqual(t?.lastReply, "It works.")
    }

    func testKimiLogsTheEndOfATurn() throws {
        let path = "sessions/wd/s1/agents/main/wire.jsonl"
        let prompt = #"{"type":"turn.prompt","time":1767348000000,"turnId":1,"input":[{"type":"text","text":"Go"}]}"#
        try home.write(path, prompt)
        XCTAssertEqual(read(KimiTranscripts(root: home.url))?.turnOver, false)
        try home.write(path, prompt + "\n" + #"{"type":"turn.ended","time":1767348001000,"turnId":1,"reason":"completed"}"#)
        XCTAssertEqual(read(KimiTranscripts(root: home.url))?.turnOver, true)
        try home.write(path, #"{"type":"turn.prompt","time":1767348000000,"input":[{"type":"text","text":"Go"}]}"#)
        XCTAssertNil(read(KimiTranscripts(root: home.url))?.turnOver)
    }

    func testCodexSubagentsAreNotSessions() throws {
        try home.write("sessions/2026/01/02/rollout-b.jsonl", #"{"type":"session_meta","payload":{"id":"b","cwd":"/x","source":{"subagent":"review"}}}"#)
        XCTAssertNil(read(CodexTranscripts(root: home.url)))
    }

    func testGemini() throws {
        try home.write("p/.project_root", "/Users/me/tide-tables")
        let start = #"{"sessionId":"s1"}"# + "\n" + #"{"id":"1","timestamp":"2026-01-02T10:00:00Z","type":"user","content":[{"text":"Hi"}]}"# + "\n"
        let calling = #"{"id":"2","timestamp":"2026-01-02T10:00:01Z","type":"gemini","content":"","toolCalls":[{"id":"c","name":"read_file","args":{"absolute_path":"/Users/me/tide-tables/a.txt"},"status":"executing"}]}"# + "\n"
        try home.write("p/chats/session-1.jsonl", start + calling)
        XCTAssertEqual(read(GeminiTranscripts(root: home.url))?.pending.map(\.summary), ["read_file: a.txt"])
        try home.write("p/chats/session-1.jsonl", start + calling + calling.replacingOccurrences(of: "executing", with: "success")
            + #"{"id":"3","timestamp":"2026-01-02T10:00:03Z","type":"gemini","content":"Done"}"#)
        let t = read(GeminiTranscripts(root: home.url))
        XCTAssertEqual(t?.turnOver, true)
        XCTAssertEqual(t?.pending, [])
        XCTAssertEqual(t?.cwd, "/Users/me/tide-tables")
    }

    func testCopilot() throws {
        try home.write("session-state/s1/workspace.yaml", "id: s1\ncwd: /Users/me/birdwatch\nname: Add a bird\n")
        try home.write("session-state/s1/events.jsonl", [
            #"{"type":"user.message","timestamp":"2026-01-02T10:00:00Z","data":{"content":"Add a bird"}}"#,
            #"{"type":"assistant.turn_start","timestamp":"2026-01-02T10:00:01Z","data":{}}"#,
            #"{"type":"tool.execution_start","timestamp":"2026-01-02T10:00:02Z","data":{"toolCallId":"c","toolName":"bash","arguments":{"command":"make"}}}"#,
        ].joined(separator: "\n"))
        let t = read(CopilotTranscripts(root: home.url))
        XCTAssertEqual(t?.title, "Add a bird")
        XCTAssertEqual(t?.cwd, "/Users/me/birdwatch")
        XCTAssertEqual(t?.pending.map(\.summary), ["Bash: make"])
    }

    func testOpenCode() throws {
        try home.database("opencode.db", """
            CREATE TABLE session (id TEXT, parent_id TEXT, title TEXT, directory TEXT, time_updated INTEGER);
            CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT);
            INSERT INTO session VALUES ('s1', NULL, 'Paint it', '/Users/me/paper-lantern', 2), ('sub', 's1', 'x', '/Users/me/paper-lantern', 3);
            INSERT INTO message VALUES ('m1', 's1', 1767348000000, '{"role":"user"}');
            INSERT INTO message VALUES ('m2', 's1', 1767348001000, '{"role":"assistant","finish":"tool-calls","time":{"completed":1767348002000}}');
            """)
        var t = read(OpenCodeTranscripts(root: home.url))
        XCTAssertEqual(t?.title, "Paint it")
        XCTAssertEqual(t?.turnOver, false)
        XCTAssertEqual(t?.lastActivity, utc("2026-01-02T10:00:02Z"))
        try home.database("opencode-2.db", """
            CREATE TABLE session (id TEXT, parent_id TEXT, title TEXT, directory TEXT, time_updated INTEGER);
            CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT);
            INSERT INTO session VALUES ('s1', NULL, 'Paint it', '/Users/me/paper-lantern', 2);
            INSERT INTO message VALUES ('m2', 's1', 1767348001000, '{"role":"assistant","finish":"stop","time":{"completed":1767348002000}}');
            """)
        t = OpenCodeTranscripts(root: home.url).read(home.folder("opencode-2.db"))?.first
        XCTAssertEqual(t?.turnOver, true)
    }

    func testGrok() throws {
        func update(_ body: String) -> String { #"{"timestamp":1767348000,"params":{"update":{\#(body)}}}"# }
        try home.write("sessions/%2FUsers%2Fme%2Fatlas-web/s1/summary.json", #"{"info":{"id":"s1","cwd":"/Users/me/atlas-web"},"generated_title":"Maps"}"#)
        try home.write("sessions/%2FUsers%2Fme%2Fatlas-web/s1/updates.jsonl", [
            update(#""sessionUpdate":"user_message_chunk","content":{"type":"text","text":"Go"}"#),
            update(#""sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"All "}"#),
            update(#""sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"good"}"#),
            update(#""sessionUpdate":"turn_completed""#),
        ].joined(separator: "\n"))
        let t = read(GrokTranscripts(root: home.url))
        XCTAssertEqual(t?.lastReply, "All good")
        XCTAssertEqual(t?.turnOver, true)
        XCTAssertEqual(t?.title, "Maps")
    }

    func testGoose() throws {
        try home.database("sessions.db", """
            CREATE TABLE sessions (id TEXT, name TEXT, working_dir TEXT, updated_at TEXT);
            CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id TEXT, role TEXT, content_json TEXT, created_timestamp INTEGER);
            INSERT INTO sessions VALUES ('s1', 'Cook', '/Users/me/recipe-box', '2026-01-02 10:00:00');
            INSERT INTO messages VALUES (1, 's1', 'user', '[{"type":"text","text":"Cook"}]', 1767348000);
            INSERT INTO messages VALUES (2, 's1', 'assistant', '[{"type":"toolRequest","id":"c","toolCall":{"value":{"name":"developer__shell","arguments":{"command":"ls"}}}}]', 1767348001);
            """)
        let t = read(GooseTranscripts(root: home.url))
        XCTAssertEqual(t?.pending.map(\.summary), ["Bash: ls"])
        XCTAssertEqual(t?.lastPrompt, "Cook")
    }

    // MARK: Which transcripts are open sessions

    private let now = utc("2026-01-02T10:00:00Z")

    private func transcript(_ id: String, _ cwd: String, _ secondsAgo: TimeInterval, over: Bool?) -> Transcript {
        var t = Transcript(id: id)
        t.prompt("Go", at: now.addingTimeInterval(-secondsAgo))
        t.cwd = cwd; t.turnOver = over
        return t
    }

    private func sessions(_ transcripts: [Transcript], _ running: [ToolProcess]) -> [AgentSession] {
        TranscriptSource.sessions(.codex, transcripts, running, now: now, home: "/Users/me")
    }

    func testAProcessHasTheLatestSessionOfItsFolder() {
        let started = now.addingTimeInterval(-3600)
        let found = sessions([transcript("new", "/Users/me/a", 5, over: false), transcript("old", "/Users/me/a", 900, over: true),
                              transcript("other", "/Users/me/b", 5, over: false)],
                             [ToolProcess(pid: 7, cwd: "/Users/me/a", started: started)])
        XCTAssertEqual(found.map(\.id), ["codex:new"])
        XCTAssertEqual(found.first?.pid, 7)
        XCTAssertEqual(found.first?.status, .busy)
    }

    func testAnOldTranscriptIsNotANewProcess() {
        XCTAssertTrue(sessions([transcript("old", "/Users/me/a", 900, over: true)],
                               [ToolProcess(pid: 7, cwd: "/Users/me/a", started: now.addingTimeInterval(-60))]).isEmpty)
    }

    func testAnAppRunsSessionsAnywhere() {
        let found = sessions([transcript("a", "/Users/me/a", 60, over: true), transcript("b", "/Users/me/b", 7200, over: true)],
                             [ToolProcess(pid: 7, cwd: "/", started: now.addingTimeInterval(-90000))])
        XCTAssertEqual(found.map(\.id), ["codex:a"])
        XCTAssertEqual(found.first?.pid, 7)
        // Of two apps, it can be either.
        let two = [7, 8].map { ToolProcess(pid: $0, cwd: "/", started: now.addingTimeInterval(-90000)) }
        XCTAssertNil(sessions([transcript("a", "/Users/me/a", 60, over: true)], two).first?.pid)
    }

    func testASilentTurnWasStopped() {
        let process = [ToolProcess(pid: 7, cwd: "/Users/me/a", started: now.addingTimeInterval(-90000))]
        XCTAssertEqual(sessions([transcript("a", "/Users/me/a", 1200, over: false)], process).first?.status, .idle)
        XCTAssertEqual(sessions([transcript("a", "/Users/me/a", 30, over: nil)], process).first?.status, .busy)
    }
}
