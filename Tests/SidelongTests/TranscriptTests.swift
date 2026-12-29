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
        try home.write(path, prompt + "\n" + #"{"type":"turn.ended","time":1767348001000,"turnId":1,"reason":"failed","error":{"message":"Overloaded"}}"#)
        XCTAssertEqual(read(KimiTranscripts(root: home.url))?.failure, "Overloaded")
        try home.write(path, prompt + "\n" + #"{"type":"turn.ended","time":1767348001000,"turnId":1,"reason":"cancelled"}"#)
        XCTAssertEqual(read(KimiTranscripts(root: home.url))?.lastEvent, .interrupted)
        // A turn can be longer than what is read of the log.
        let step = #"{"type":"context.append_loop_event","time":1767348001000,"event":{"type":"tool.result","turnId":"1","result":{"output":"\#(String(repeating: "a", count: 100_000))"}}}"#
        let steps = Array(repeating: step, count: 9).joined(separator: "\n")
        let old = #"{"type":"turn.prompt","time":1767348000000,"input":[{"type":"text","text":"Go on"}]}"#
        for start in ["", old + "\n" + steps + "\n"] {
            try home.write(path, start + prompt + "\n" + steps)
            XCTAssertEqual(read(KimiTranscripts(root: home.url))?.turnOver, false)
            XCTAssertEqual(read(KimiTranscripts(root: home.url))?.lastPrompt, "Go")
        }
        let end = #"{"type":"turn.ended","time":1767348002000,"turnId":1,"reason":"completed"}"#
        for log in [steps + "\n" + end, end + "\n" + steps] {
            try home.write(path, prompt + "\n" + log)
            XCTAssertEqual(read(KimiTranscripts(root: home.url))?.turnOver, true)
            XCTAssertEqual(read(KimiTranscripts(root: home.url))?.lastPrompt, "Go")
        }
        // It's read again and again while it grows.
        let reader = KimiTranscripts(root: home.url)
        var log = ""
        for (line, prompt, isOver) in [(prompt, "Go", false), (steps, "Go", false), (steps, "Go", false), (end, "Go", true), (steps, "Go", true),
                                       (prompt.replacingOccurrences(of: "Go", with: "Rest"), "Rest", false), (steps, "Rest", false)] {
            log += line + "\n"
            try home.write(path, log)
            XCTAssertEqual(read(reader)?.lastPrompt, prompt)
            XCTAssertEqual(read(reader)?.turnOver, isOver)
        }
        try home.write(path, prompt + "\n" + steps)
        XCTAssertEqual(read(reader)?.lastPrompt, "Go", "another file")
        for log in [old, old + "\n" + steps] {
            try home.write(path, log)
            XCTAssertNil(read(KimiTranscripts(root: home.url))?.turnOver)
        }
    }

    func testCodexSaysWhatItAsksAndWhatWentWrong() throws {
        let path = "sessions/2026/01/02/rollout-a.jsonl"
        let start = #"{"timestamp":"2026-01-02T10:00:00Z","type":"session_meta","payload":{"id":"a","cwd":"/Users/me/atlas-web","originator":"Codex Desktop"}}"# + "\n"
            + #"{"timestamp":"2026-01-02T10:00:01Z","type":"event_msg","payload":{"type":"task_started"}}"# + "\n"
            + #"{"timestamp":"2026-01-02T10:00:02Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input","call_id":"c1","arguments":"{\"questions\":[{\"question\":\"Which color?\"}]}"}}"# + "\n"
        try home.write(path, start)
        var t = read(CodexTranscripts(root: home.url))
        XCTAssertEqual(t?.asked, [.init(id: "c1", kind: .answer, text: "Which color?", since: utc("2026-01-02T10:00:02Z"))])
        XCTAssertEqual(t?.app, "chatgpt")
        try home.write(path, start + #"{"timestamp":"2026-01-02T10:00:09Z","type":"response_item","payload":{"type":"function_call_output","call_id":"c1","output":"Red"}}"# + "\n"
            + #"{"timestamp":"2026-01-02T10:00:10Z","type":"event_msg","payload":{"type":"task_complete","error":{"message":"{\"error\":{\"message\":\"No more credits\"}}"}}}"#)
        t = read(CodexTranscripts(root: home.url))
        XCTAssertEqual(t?.asked, [])
        XCTAssertEqual(t?.turnOver, true)
        XCTAssertEqual(t?.failure, "No more credits")
        XCTAssertEqual(t?.lastEvent, .failed)
        try home.write(path, start + #"{"timestamp":"2026-01-02T10:00:10Z","type":"event_msg","payload":{"type":"task_complete","error":{"message":"Wait","codex_error_info":"usage_limit_exceeded"}}}"#)
        XCTAssertEqual(read(CodexTranscripts(root: home.url))?.lastEvent, .limited)
        try home.write(path, start + #"{"timestamp":"2026-01-02T10:00:10Z","type":"event_msg","payload":{"type":"turn_aborted"}}"#)
        XCTAssertEqual(read(CodexTranscripts(root: home.url))?.lastEvent, .interrupted)
    }

    func testKimiSaysWhatItAsks() throws {
        let path = "sessions/wd/s1/agents/main/wire.jsonl"
        let asked = #"{"type":"turn.prompt","time":1767348000000,"turnId":1,"input":[{"type":"text","text":"Go"}]}"# + "\n"
            + #"{"type":"interaction.request","time":1767348001000,"agentId":"main","id":"approval_1","kind":"approval","toolCallId":"c1","request":{"toolCallId":"c1","toolName":"Bash","action":"Running: make","display":{"kind":"command","command":"make","cwd":"/Users/me/atlas-web","description":"Build it"}}}"# + "\n"
        try home.write(path, asked)
        XCTAssertEqual(read(KimiTranscripts(root: home.url))?.asked, [.init(id: "approval_1", kind: .approval, text: "Bash: make", since: utc("2026-01-02T10:00:01Z"))])
        for (display, text) in [#"{"kind":"file_io","operation":"edit","path":"/Users/me/atlas-web/river.svg","before":"a","after":"b"}"#: "Tool: river.svg",
                                #"{"kind":"url_fetch","url":"https://example.com/map"}"#: "Tool: https://example.com/map",
                                #"{"kind":"generic","summary":"Approve Tool","detail":{"query":"rivers"}}"#: "Tool: rivers", #"{"kind":"todo_list","items":[]}"#: "Tool"] {
            try home.write(path, #"{"type":"interaction.request","time":1767348001000,"id":"a","kind":"approval","request":{"toolName":"Tool","display":\#(display)}}"#)
            XCTAssertEqual(read(KimiTranscripts(root: home.url))?.asked.map(\.text), [text])
        }
        try home.write(path, asked + #"{"type":"interaction.resolved","time":1767348002000,"id":"approval_1","response":{"decision":"approved"}}"#)
        XCTAssertEqual(read(KimiTranscripts(root: home.url))?.asked, [])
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

    /// Goose keeps what it delegates as sessions of their own, in the same folder.
    func testGoosesHelpersAreNotSessions() throws {
        let helpers = (0..<30).map { "('h\($0)', 'Chop', '/Users/me/recipe-box', '2026-01-02 11:00:\(10 + $0)', 'sub_agent', 's1')" }
        try home.database("sessions.db", """
            CREATE TABLE sessions (id TEXT, name TEXT, working_dir TEXT, updated_at TEXT, session_type TEXT, parent_session_id TEXT);
            CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id TEXT, role TEXT, content_json TEXT, created_timestamp INTEGER);
            INSERT INTO sessions VALUES ('s1', 'Cook', '/Users/me/recipe-box', '2026-01-02 10:00:00', 'user', NULL), \(helpers.joined(separator: ", "));
            """)
        let reader = GooseTranscripts(root: home.url)
        XCTAssertEqual(reader.files().flatMap { reader.read($0) ?? [] }.map(\.id), ["s1"])
    }

    func testAmp() throws {
        let thread = #"{"id":"T-1","title":"Boats","env":{"initial":{"trees":[{"uri":"file:///Users/me/boats"}]}},"messages":[{"role":"user","content":[{"type":"text","text":"Hi"}]},{"role":"assistant","content":[{"type":"text","text":"Yes"}],"state":{"stopReason":"end_turn"}}]}"#
        try home.write("T-1.json", thread)
        let t = read(AmpTranscripts(root: home.url))
        XCTAssertEqual([t?.title, t?.cwd, t?.lastReply], ["Boats", "/Users/me/boats", "Yes"])
        XCTAssertEqual(t?.turnOver, true)
        XCTAssertNil(AmpTranscripts(root: home.url).read(try home.write("T-1.json", String(thread.dropLast(20)))), "it's being written")
    }

    /// What the summary leaves out, for the card that asks.
    func testWhatExactlyIsAsked() {
        let long = "for f in maps/*.svg; do " + String(repeating: "optimize --very-carefully $f && ", count: 8) + "true; done"
        var t = Transcript(id: "a")
        t.toolStarted("c", "shell", ["command": ["bash", "-lc", long]], at: nil)
        t.ask("c", .approval, nil, at: nil)
        XCTAssertEqual(t.asked.first?.ask?.what?.hasPrefix("for f in"), true)
        XCTAssertEqual(t.asked.first?.ask?.what?.hasSuffix("true; done"), true, "how it ends matters too")
        t.toolStarted("d", "shell", ["cmd": "make"], at: nil)
        t.ask("d", .approval, nil, at: nil)
        XCTAssertEqual(t.asked.map(\.text).last, "Bash: make")
        XCTAssertNil(t.asked.last?.ask, "that's all of it")
        t.toolStarted("e", "edit_file", ["path": "/x/maps/river.svg"], at: nil)
        t.ask("e", .approval, nil, at: nil)
        XCTAssertEqual(t.asked.last?.ask, AgentAsk(what: "/x/maps/river.svg"))
        let line = "make " + String(repeating: "map ", count: 40)
        t.toolStarted("f", "shell", ["cmd": line], at: nil)
        t.ask("f", .approval, nil, at: nil)
        XCTAssertEqual(t.asked.last?.text, "Bash: \(line.trimmingCharacters(in: .whitespaces))", "nothing is cut when there's nothing more to show")
        // Tools write the answers in several ways.
        let question: JSONObject = ["questions": [["question": "Which map?", "options": [["label": "The river"], ["label": "The coast"]]], ["question": "And how?"]]]
        XCTAssertEqual(Transcript.choices(question), AgentAsk(choices: ["The river", "The coast"], more: 1))
        XCTAssertEqual(Transcript.choices(["question": "Which map?", "choices": ["The river", "The coast"]]), AgentAsk(choices: ["The river", "The coast"]))
        func form(_ fields: [String: Any]) -> AgentAsk? { Transcript.choices(["message": "Which map?", "requestedSchema": ["type": "object", "properties": fields]]) }
        let rivers = AgentAsk(choices: ["The river", "The coast"])
        XCTAssertEqual(form(["map": ["type": "string", "enum": ["r", "c"], "enumNames": ["The river", "The coast"]]]), rivers)
        XCTAssertEqual(form(["map": ["type": "string", "enum": ["The river", "The coast"]]]), rivers)
        XCTAssertEqual(form(["map": ["type": "string", "oneOf": [["const": "r", "title": "The river"], ["const": "c", "title": "The coast"]]]]), rivers)
        XCTAssertEqual(form(["maps": ["type": "array", "items": ["enum": ["The river", "The coast"]]]]), rivers)
        XCTAssertNil(form(["map": ["enum": ["a", "b"]], "color": ["enum": ["red", "blue"]]]), "which one is first isn't known")
        XCTAssertNil(Transcript.choices(["question": "Which map?"]))
        // The tool call of a question has nothing that's to be allowed.
        t.toolStarted("q", "ask", ["question": "Which map?", "path": "/x"], at: nil)
        t.ask("q", .answer, "Which map?", at: nil)
        XCTAssertNil(t.asked.last?.ask)
        t.toolStarted("r", "ask", ["questions": []], at: nil)
        t.ask("r", .answer, nil, at: nil)
        XCTAssertEqual(t.asked.last, .init(id: "r", kind: .answer, text: nil, since: nil), "the tool's name is no question")
    }

    /// Some tools only tell that a call waits, not which.
    func testWhichCallIsHeld() {
        var t = Transcript(id: "a")
        XCTAssertNil(t.held)
        t.toolStarted("a", "shell", ["command": "rm -r maps"], at: nil)
        XCTAssertEqual(t.held?.id, "a")
        t.toolStarted("b", "shell", ["command": "ls"], at: nil)
        XCTAssertNil(t.held, "either")
        t.ask(t.held?.id, .approval, nil, at: nil)
        XCTAssertEqual(t.asked, [.init(id: "", kind: .approval, text: nil, since: nil)])
    }

    func testACommandInWords() {
        for (words, summary) in [["bash", "-lc", "npm test"]: "Bash: npm test", ["/bin/zsh", "-c", "npm test"]: "Bash: npm test", ["C:\\x\\Powershell.exe", "-Command", "dir"]: "Bash: dir",
                                 ["cmd", "/c", "dir"]: "Bash: dir", ["rm", "-rf", "maps"]: "Bash: rm -rf maps", ["sh", "make.sh", "all"]: "Bash: sh make.sh all"] {
            XCTAssertEqual(Transcript.summary("shell", ["command": words]), summary)
        }
    }
}
