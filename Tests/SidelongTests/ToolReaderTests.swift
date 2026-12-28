import XCTest
@testable import Sidelong

/// The readers of tools that tell more than one line at a time, from made-up files.
final class ToolReaderTests: XCTestCase {
    private var home: FakeHome!

    override func setUpWithError() throws { home = try FakeHome() }

    private func one(_ reader: any TranscriptReader) throws -> Transcript {
        let file = try XCTUnwrap(reader.files().first)
        return try XCTUnwrap(reader.complete(try XCTUnwrap(reader.read(file))).first)
    }

    // MARK: OpenCode and Kilo Code

    /// Kilo Code with a session whose agent's last message has this data and these parts, and one without a prompt.
    private func kilo(_ message: String, _ parts: String...) throws -> Transcript {
        let file = "kilo-\(UUID().uuidString).db"
        try home.database(file, """
            CREATE TABLE session (id TEXT, parent_id TEXT, title TEXT, directory TEXT, time_updated INTEGER);
            CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT);
            CREATE TABLE part (id TEXT, message_id TEXT, time_created INTEGER, data TEXT);
            INSERT INTO session VALUES ('s1', NULL, 'Paint it', '/Users/me/paper-lantern', 2), ('empty', NULL, 'New session - 1', '/Users/me/paper-lantern', 3);
            INSERT INTO message VALUES ('m1', 's1', 1767348000000, '{"role":"user"}'), ('m2', 's1', 1767348001000, '\(message)');
            INSERT INTO part VALUES ('p1', 'm1', 1, '{"type":"text","text":"Paint the lantern"}'), ('p2', 'm1', 2, '{"type":"text","synthetic":true,"text":"x"}');
            \(parts.map { "INSERT INTO part VALUES ('p', 'm2', 3, '\($0)');" }.joined())
            """)
        let reader = OpenCodeTranscripts(log: OpenCodeLog(tool: .kilo, name: "kilo", root: home.url))
        XCTAssertTrue(reader.files().contains { $0.lastPathComponent == file })
        return try XCTUnwrap(reader.read(home.folder(file))?.first)
    }

    func testKiloCode() throws {
        var t = try kilo(#"{"role":"assistant"}"#, #"{"type":"tool","tool":"bash","callID":"c","state":{"status":"running","input":{"command":"make"}}}"#,
                         #"{"type":"tool","tool":"read","callID":"d","state":{"status":"completed","input":{}}}"#)
        XCTAssertEqual(t.lastPrompt, "Paint the lantern")
        XCTAssertEqual(t.pending.map(\.summary), ["Bash: make"])
        XCTAssertEqual(t.asked, [])
        t = try kilo(#"{"role":"assistant"}"#, #"{"type":"tool","tool":"question","callID":"q","state":{"status":"running","input":{"questions":[{"question":"Which color?"}]}}}"#)
        XCTAssertEqual(t.asked.map(\.text), ["Which color?"])
        t = try kilo(#"{"role":"assistant","finish":"stop","time":{"completed":1767348002000}}"#, #"{"type":"text","text":"It is red."}"#)
        XCTAssertEqual(t.turnOver, true)
        XCTAssertEqual(t.lastReply, "It is red.")
        t = try kilo(#"{"role":"assistant","error":{"name":"APIError","data":{"message":"Out of credits"}},"time":{"completed":1767348002000}}"#)
        XCTAssertEqual(t.failure, "Out of credits")
        t = try kilo(#"{"role":"assistant","error":{"name":"MessageAbortedError","data":{"message":"Aborted"}}}"#)
        XCTAssertEqual(t.lastEvent, .interrupted)
        XCTAssertEqual(t.turnOver, true)
        XCTAssertNil(t.failure)
    }

    // MARK: Cline

    private func cline(_ status: String, _ messages: String..., ended: String = "NULL", lock: Int = 3) throws -> [Transcript] {
        home = try FakeHome()
        try home.database("data/db/sessions.db", """
            CREATE TABLE sessions (session_id TEXT, pid INTEGER, started_at TEXT, ended_at TEXT, status TEXT, cwd TEXT, workspace_root TEXT,
                parent_session_id TEXT, is_subagent INTEGER, prompt TEXT, metadata_json TEXT, updated_at TEXT, status_lock INTEGER);
            INSERT INTO sessions VALUES ('s1', 4711, '2026-01-02T10:00:00.000Z', \(ended), '\(status)', '/Users/me/atlas-web', '/Users/me/atlas-web',
                NULL, 0, '<user_input mode="act">Fix the map</user_input>', '{"title":"Maps"}', '2026-01-02T10:00:09.000Z', \(lock));
            INSERT INTO sessions VALUES ('s3', 1e300, '2026-01-02T10:00:00.000Z', NULL, 'running', '/x', '/x', NULL, 0, 'x', '{}', '2026-01-02T10:00:09.000Z', 0);
            INSERT INTO sessions VALUES ('s2', 4711, '2026-01-02T10:00:00.000Z', NULL, 'running', '/x', '/x', 's1', 1, 'x', '{}', '2026-01-02T10:00:09.000Z', 0);
            """)
        try home.write("data/sessions/s2/s2.messages.json", #"{"messages":[{"role":"user","ts":1,"content":"Help the other one"}]}"#)
        if !messages.isEmpty { try home.write("data/sessions/s1/s1.messages.json", #"{"messages":[\#(messages.joined(separator: ","))]}"#) }
        let reader = ClineTranscripts(root: home.url)
        return reader.complete(reader.files().filter(AgentFiles.exists).flatMap { reader.read($0) ?? [] })
    }

    func testCline() throws {
        let prompt = #"{"role":"user","ts":1767348005000,"content":[{"type":"text","text":"<user_input mode=\"act\">Now the legend</user_input>"}]}"#
        let call = #"{"role":"assistant","ts":1767348006000,"content":[{"type":"tool_use","id":"c","name":"run_commands","input":{"commands":["make","ls"]}}]}"#
        let result = #"{"role":"user","ts":1767348007000,"content":[{"type":"tool_result","tool_use_id":"c"}]}"#
        let question = #"{"role":"assistant","ts":1767348008000,"content":[{"type":"tool_use","id":"q","name":"ask_question","input":{"question":"Which map?"}}]}"#
        let reply = #"{"role":"assistant","ts":1767348008000,"content":[{"type":"text","text":"Done."}]}"#
        let error = #"{"role":"assistant","ts":1767348008000,"metadata":{"displayRole":"error"},"content":[{"type":"text","text":"Out of credits"}]}"#
        var t = try XCTUnwrap(cline("running").first)
        XCTAssertEqual([t.title, t.lastPrompt, t.cwd], ["Maps", "Fix the map", "/Users/me/atlas-web"])
        XCTAssertEqual(t.process, .init(pid: 4711, since: utc("2026-01-02T10:00:00Z")))
        XCTAssertEqual(t.turnOver, false)
        XCTAssertNotNil(t.ran(since: nil), "another process opened it again")
        for messages in [[], [prompt]] {
            t = try XCTUnwrap(messages.isEmpty ? cline("running", lock: 0).first : cline("running", messages[0], lock: 0).first)
            XCTAssertNotNil(t.ran(since: utc("2026-01-02T10:00:00Z")))
            XCTAssertNil(t.ran(since: nil), "its first run crashed")
        }
        t = try XCTUnwrap(cline("pending", prompt, call).first)
        XCTAssertEqual(t.lastPrompt, "Now the legend")
        XCTAssertEqual(t.asked, [.init(id: "c", kind: .approval, text: "Bash: make; ls", since: utc("2026-01-02T10:00:09Z"))])
        let calls = #"{"role":"assistant","ts":1767348006000,"content":[{"type":"tool_use","id":"c","name":"run_commands","input":{"commands":["make"]}},{"type":"tool_use","id":"d","name":"read_files","input":{"path":"/x"}}]}"#
        XCTAssertEqual(try cline("pending", prompt, calls).first?.asked, [.init(id: "", kind: .approval, text: nil, since: utc("2026-01-02T10:00:09Z"))], "either")
        t = try XCTUnwrap(cline("running", prompt, call, result).first)
        XCTAssertEqual(t.pending, [])
        XCTAssertEqual(t.turnOver, false)
        XCTAssertEqual(try cline("running", prompt, call, result, question).first?.asked.map(\.text), ["Which map?"])
        t = try XCTUnwrap(cline("idle", prompt, call, result, reply).first)
        XCTAssertEqual(t.turnOver, true)
        XCTAssertEqual(t.lastReply, "Done.")
        XCTAssertEqual(t.lastEvent, .turnEnd)
        t = try XCTUnwrap(cline("idle", prompt, call, result).first)
        XCTAssertEqual(t.turnOver, true)
        XCTAssertEqual(t.lastEvent, .interrupted)
        XCTAssertEqual(try cline("idle", prompt, error).first?.failure, "Out of credits")
        XCTAssertEqual(try cline("failed", ended: "'2026-01-02T10:00:09.000Z'").count, 0)
    }

    // MARK: Pi and Oh My Pi

    private func pi(_ lines: String...) throws -> Transcript {
        let head = [#"{"type":"title","v":1,"title":"Maps","pad":"   "}"#, #"{"type":"session","version":3,"id":"s1","timestamp":"2026-01-02T10:00:00Z","cwd":"/Users/me/atlas-web"}"#,
                    #"{"type":"message","timestamp":"2026-01-02T10:00:01Z","message":{"role":"user","content":[{"type":"text","text":"Fix the map"}]}}"#]
        try home.write("--Users-me-atlas-web--/2026_s1.jsonl", (head + lines).joined(separator: "\n"))
        try home.write("--Users-me-atlas-web--/2026_s1/helper.jsonl", head[1])
        let reader = PiTranscripts(tool: .ohMyPi, commands: ["omp"], root: home.url)
        XCTAssertEqual(reader.files().count, 1)
        return try one(reader)
    }

    func testPi() throws {
        func assistant(_ stop: String, _ content: String = "", _ more: String = "") -> String {
            #"{"type":"message","timestamp":"2026-01-02T10:00:02Z","message":{"role":"assistant","content":[\#(content)],"stopReason":"\#(stop)"\#(more)}}"#
        }
        let call = assistant("toolUse", #"{"type":"toolCall","id":"c","name":"bash","arguments":{"command":"make"}}"#)
        func custom(_ type: String, _ data: String = #""toolCallId":"c""#) -> String {
            #"{"type":"custom","customType":"\#(type)","data":{\#(data),"toolName":"bash"},"timestamp":"2026-01-02T10:00:03Z"}"#
        }
        let result = #"{"type":"message","timestamp":"2026-01-02T10:00:04Z","message":{"role":"toolResult","toolCallId":"c"}}"#
        var t = try pi(call)
        XCTAssertEqual([t.title, t.lastPrompt, t.cwd], ["Maps", "Fix the map", "/Users/me/atlas-web"])
        XCTAssertEqual(t.pending.map(\.summary), ["Bash: make"])
        XCTAssertEqual(try pi(call, custom("tool_approval_requested")).asked.map(\.text), ["Bash: make"])
        t = try pi(call, custom("tool_approval_requested"), custom("tool_approval_resolved"), result)
        XCTAssertEqual(t.asked, [])
        XCTAssertEqual(t.turnOver, false)
        let inside = custom("tool_approval_requested", #""toolCallId":"d","parentToolCallId":"c""#)
        XCTAssertEqual(try pi(call, inside).asked.map(\.text), ["bash"])
        XCTAssertEqual(try pi(call, inside, result).asked, [])
        XCTAssertEqual(try pi(assistant("toolUse", #"{"type":"toolCall","id":"q","name":"ask","arguments":{"questions":[{"id":"a","question":"Which map?"}]}}"#)).asked.map(\.text), ["Which map?"])
        func form(_ html: String) throws -> Transcript.Question? {
            let input = String(decoding: try JSONSerialization.data(withJSONObject: ["html": html]), as: UTF8.self)
            return try pi(assistant("toolUse", #"{"type":"toolCall","id":"q","name":"ask","arguments":\#(input)}"#)).asked.first
        }
        var asked = try form(#"<form><p>Which map?</p><select name="map"><option value="r">The river</option><option>The coast</select></form>"#)
        XCTAssertEqual(asked?.text, "Which map?")
        XCTAssertEqual(asked?.ask, AgentAsk(choices: ["The river", "The coast"]))
        asked = try form("<form><input name=\"map\"></form>")
        XCTAssertNil(asked?.text)
        XCTAssertNil(asked?.ask)
        t = try pi(call, result, assistant("stop", #"{"type":"text","text":"Done."}"#))
        XCTAssertEqual(t.turnOver, true)
        XCTAssertEqual(t.lastReply, "Done.")
        XCTAssertEqual(try pi(assistant("error", "", #","errorMessage":"Out of credits""#)).failure, "Out of credits")
        XCTAssertEqual(try pi(call, custom("session_exit")).turnOver, true)
    }

    // MARK: Devin

    func testDevin() throws {
        try home.database("sessions.db", """
            CREATE TABLE sessions (id TEXT, working_directory TEXT, title TEXT, last_activity_at INTEGER, main_chain_id INTEGER, hidden INTEGER);
            CREATE TABLE message_nodes (session_id TEXT, node_id INTEGER, parent_node_id INTEGER, chat_message TEXT, created_at INTEGER);
            INSERT INTO sessions VALUES ('s1', '/Users/me/atlas-web', 'Maps', 1767348009, 4, 0), ('s2', '/x', 'x', 1767348009, 1, 1);
            INSERT INTO message_nodes VALUES
                ('s1', 1, NULL, '{"role":"user","content":"Fix the map","metadata":{"is_user_input":true}}', 1767348000),
                ('s1', 2, 1, '{"role":"assistant","content":"An earlier answer"}', 1767348001),
                ('s1', 3, 1, '{"role":"assistant","content":"","tool_calls":[{"id":"c","name":"exec","arguments":{"command":"make"}}]}', 1767348002),
                ('s1', 4, 3, '{"role":"assistant","content":"","tool_calls":[{"id":"q","name":"ask_user_question","arguments":{"questions":[{"question":"Which map?"}]}}]}', 1767348003),
                ('s1', 5, NULL, '{"role":"assistant","content":"A helper''s"}', 1767348004);
            """)
        let reader = DevinTranscripts(root: home.url)
        XCTAssertEqual(reader.read(home.folder("sessions.db"))?.count, 1)
        let t = try one(reader)
        XCTAssertEqual([t.title, t.lastPrompt, t.cwd], ["Maps", "Fix the map", "/Users/me/atlas-web"])
        XCTAssertNil(t.lastReply)
        XCTAssertEqual(t.pending.map(\.summary).first, "Bash: make")
        XCTAssertEqual(t.asked.map(\.text), ["Which map?"])
        XCTAssertEqual(t.lastActivity, utc("2026-01-02T10:00:09Z"))
    }

    // MARK: Grok Build

    private func grok(_ updates: [String], _ events: String...) throws -> Transcript {
        let folder = "sessions/%2FUsers%2Fme%2Fatlas-web/s1"
        try home.write("\(folder)/summary.json", #"{"info":{"id":"s1","cwd":"/Users/me/atlas-web"}}"#)
        try home.write("\(folder)/updates.jsonl", updates.map { #"{"timestamp":1767348000,"params":{"update":{\#($0)}}}"# }.joined(separator: "\n"))
        try home.write("\(folder)/events.jsonl", events.map { #"{"ts":"2026-01-02T10:00:03Z","type":"\#($0)","tool_name":"run_terminal_command"}"# }.joined(separator: "\n"))
        try home.write("active_sessions.json", #"[{"session_id":"s1","pid":4711,"cwd":"/Users/me/atlas-web","opened_at":"2026-01-02T09:00:00.123456789Z"}]"#)
        return try one(GrokTranscripts(root: home.url))
    }

    func testGrokAsksAndFails() throws {
        let prompt = #""sessionUpdate":"user_message_chunk","content":{"type":"text","text":"Fix the map"}"#
        let call = #""sessionUpdate":"tool_call","toolCallId":"c","title":"run_terminal_command","rawInput":{"command":"make"}"#
        var t = try grok([prompt, call], "turn_started", "permission_requested")
        XCTAssertEqual(t.asked, [.init(id: "c", kind: .approval, text: "Bash: make", since: utc("2026-01-02T10:00:03Z"))])
        XCTAssertEqual(t.process?.pid, 4711)
        XCTAssertNil(t.isOpen)
        let reader = GrokTranscripts(root: home.url), read = reader.files().flatMap { reader.read($0) ?? [] }
        try home.write("active_sessions.json", "[]")
        XCTAssertEqual(reader.complete(read).map(\.process), [nil], "it was closed, or is one of `grok -p`")
        XCTAssertEqual(reader.complete(read).map(\.isOpen), [nil], "an older version has no log")
        // Which one it is, its log tells.
        func line(_ session: String, _ pid: Int, _ second: Int, _ message: String = "shell.turn.inference_done") -> String {
            #"{"ts":"2026-01-02T10:00:0\#(second)Z","src":"shell","pid":\#(pid),"sid":"\#(session)","msg":"\#(message)"}"#
        }
        // More than is read of it once more.
        var log = Array(repeating: line("s3", 4, 1), count: 200) + [line("s1", 5, 1), line("s2", 6, 2), #"{"ts":"2026-01-02T10:00:03Z","pid":7,"msg":"startup complete"}"#]
        func known() throws -> Transcript? {
            try home.write("logs/unified.jsonl", log.joined(separator: "\n") + "\n")
            return reader.complete(read).first
        }
        XCTAssertEqual(try known()?.runner, .init(pid: 5, since: utc("2026-01-02T10:00:01Z")))
        log.append(line("s1", 8, 4))
        XCTAssertEqual(try known()?.runner, .init(pid: 8, since: utc("2026-01-02T10:00:04Z")), "another one went on with it")
        XCTAssertNil(try known()?.isOpen)
        log.append(line("s1", 8, 5, "session_end.timings"))
        XCTAssertEqual(try known()?.isOpen, false)
        log = [line("s1", 9, 6)]
        XCTAssertEqual(try known()?.runner?.pid, 9, "a new file")
        XCTAssertNil(try known()?.isOpen)
        try home.write("agent-host/sessions/s1/meta.json", "{}")
        XCTAssertNil(try known()?.runner, "version 2 runs it in the background")
        XCTAssertEqual(reader.terminals(), [])
        try home.write("active_sessions.json", #"[{"session_id":"s1","pid":4711,"opened_at":"2026-01-02T09:00:00Z"},{"session_id":"new","pid":4712,"opened_at":"2026-01-02T09:00:00Z"}]"#)
        XCTAssertEqual(reader.terminals(), [4711, 4712])
        try FileManager.default.removeItem(at: home.folder("active_sessions.json"))
        XCTAssertEqual(reader.terminals(), [], "an older version doesn't tell")
        XCTAssertEqual(try grok([prompt, call], "permission_requested", "permission_resolved").asked, [])
        let sleep = #""sessionUpdate":"tool_call","toolCallId":"s","title":"run_terminal_command","rawInput":{"command":"sleep 9"}"#
        XCTAssertEqual(try grok([prompt, sleep, call], "permission_requested").asked.map(\.text), ["Bash: make"], "it's written down when it asks")
        XCTAssertEqual(try grok([prompt], "permission_requested").asked.map(\.text), [nil])
        t = try grok([prompt, #""sessionUpdate":"tool_call","toolCallId":"q","title":"Ask","_meta":{"x.ai/tool":{"name":"ask_user_question"}},"rawInput":{"questions":[{"question":"Which map?"}]}"#])
        XCTAssertEqual(t.asked.map(\.text), ["Which map?"])
        t = try grok([prompt, #""sessionUpdate":"turn_completed","stop_reason":"error","agent_result":"Out of credits""#], "permission_requested")
        XCTAssertEqual(t.failure, "Out of credits")
        XCTAssertEqual(t.asked, [])
        for (reason, end) in ["end_turn": AgentSession.LastEvent.turnEnd, "cancelled": .interrupted] {
            XCTAssertEqual(try grok([prompt, #""sessionUpdate":"turn_completed","stop_reason":"\#(reason)""#]).lastEvent, end)
        }
    }

    // MARK: Mistral Vibe

    private func vibe(_ status: String, _ journal: String...) throws -> Transcript {
        try home.write("logs/session/unified/s1/listing-summary.json", """
            {"entry":{"session":{"id":"s1","title":"Maps","status":\(status),"updatedAt":1767348009000},"metadata":{"cwd":"/Users/me/atlas-web","parent_session_id":null}}}
            """)
        try home.write("logs/session/unified/s1/journal/0000000000000001.jsonl", journal.joined(separator: "\n"))
        try home.write("logs/session/active/s1.lock.json", #"{"process_id":4711,"acquired_at":"2026-01-02T10:00:00Z"}"#)
        return try one(VibeTranscripts(root: home.url))
    }

    func testMistralVibe() throws {
        func entry(_ body: String) -> String { #"{"type":"projection_delta","payload":{"delta":[{"op":"append_entry","entry":{"updatedAt":1767348005000,\#(body)}}]}}"# }
        func effect(_ status: String, _ name: String, _ input: String) -> String {
            entry(#""id":"e","type":"effect","state":{"status":"\#(status)"},"detail":{"toolName":"\#(name)","input":\#(input)}"#)
        }
        let running = #"{"type":"running"}"#
        let prompt = entry(#""id":"u","type":"message","role":"user","content":[{"type":"text","text":"Fix the map"}]"#)
        let request = #"{"type":"callback_registered","payload":{"callback_id":"a","kind":"approval","routing":{"createdAt":1767348006000,"detail":{"effect":{"toolName":"file_system.bash","input":{"command":"make"}}}}}}"#
        let resolved = #"{"type":"callback_resolved","payload":{"callback_id":"a"}}"#
        var t = try vibe(running, prompt, effect("running", "file_system.bash", #"{"command":"make"}"#), request)
        XCTAssertEqual([t.title, t.lastPrompt, t.cwd], ["Maps", "Fix the map", "/Users/me/atlas-web"])
        XCTAssertEqual(t.process, .init(pid: 4711, since: utc("2026-01-02T10:00:00Z")))
        XCTAssertEqual(t.asked, [.init(id: "a", kind: .approval, text: "Bash: make", since: utc("2026-01-02T10:00:06Z"))])
        t = try vibe(running, prompt, effect("running", "file_system.bash", "{}"), request, resolved, effect("completed", "file_system.bash", "{}"))
        XCTAssertEqual(t.asked, [])
        XCTAssertEqual(t.pending, [])
        XCTAssertEqual(t.turnOver, false)
        XCTAssertEqual(try vibe(running, prompt, effect("running", "ui.ask_user_question", #"{"questions":[{"question":"Which map?"}]}"#)).asked.map(\.text), ["Which map?"])
        func turn(_ status: String) -> String {
            #"{"type":"projection_delta","payload":{"delta":[{"op":"set_envelope","state":{"latestTurn":{"status":"\#(status)"}}}]}}"#
        }
        XCTAssertEqual(try vibe(#"{"type":"idle"}"#, turn("interrupted"), prompt, turn("in_progress")).turnOver, false, "the entry comes a second later")
        let failed = #"{"type":"failed","message":"Out of credits\nMore"}"#
        XCTAssertEqual(try vibe(failed, turn("failed"), prompt, turn("in_progress")).turnOver, false)
        XCTAssertEqual(try vibe(failed, prompt, turn("failed")).failure, "Out of credits")
        for (status, end) in ["completed": AgentSession.LastEvent.turnEnd, "interrupted": .interrupted] {
            t = try vibe(#"{"type":"idle"}"#, prompt, turn(status), effect("cancelled", "file_system.bash", "{}"))
            XCTAssertEqual(t.turnOver, true)
            XCTAssertEqual(t.lastEvent, end)
        }
        XCTAssertEqual(try vibe(#"{"type":"failed","message":"Out of credits\nMore"}"#, prompt).failure, "Out of credits")
        // A turn can be longer than what is read of it.
        let step = entry(#""id":"f","type":"effect","state":{"status":"completed","output":"\#(String(repeating: "a", count: 200_000))"}"#)
        t = try vibe(running, prompt, effect("running", "file_system.bash", "{}"), step, step, step, step)
        XCTAssertEqual(t.lastPrompt, "Fix the map")
        XCTAssertEqual(t.pending, [])
        XCTAssertEqual(t.turnOver, false)
        let next = prompt.replacingOccurrences(of: "Fix the map", with: "And the river").replacingOccurrences(of: "1767348005000", with: "1767348007000")
        t = try vibe(running, prompt, step, step, next, step, step)
        XCTAssertEqual(t.lastPrompt, "And the river")
        XCTAssertEqual(t.turnStarted, utc("2026-01-02T10:00:07Z"))
        // It can go on in a second file.
        let asking = effect("running", "ui.ask_user_question", #"{"questions":[{"question":"Which map?"}]}"#)
        for (rest, isAsking) in [([], true), ([effect("completed", "ui.ask_user_question", "{}")], false), ([effect("completed", "ui.ask_user_question", "{}"), step, step, step], false)] {
            try home.write("logs/session/unified/s1/journal/0000000000000002.jsonl", rest.joined(separator: "\n"))
            t = try vibe(running, prompt, asking)
            XCTAssertEqual(t.lastPrompt, "Fix the map")
            XCTAssertEqual(t.asked.count, isAsking ? 1 : 0)
        }
    }

    func testAToolThatIsntInstalledShowsNothing() {
        let none = home.folder("none")
        for reader in [OpenCodeTranscripts(log: OpenCodeLog(root: none)), ClineTranscripts(root: none), PiTranscripts(tool: .pi, commands: [], root: none),
                       DevinTranscripts(root: none), VibeTranscripts(root: none), CopilotTranscripts(root: none)] as [any TranscriptReader] {
            XCTAssertEqual(reader.files().filter(AgentFiles.exists), [], reader.tool.name)
        }
    }
}
