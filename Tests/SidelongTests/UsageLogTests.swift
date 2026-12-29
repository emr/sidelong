import XCTest
@testable import Sidelong

/// Every tool's log format, with made-up sessions.
final class UsageLogTests: XCTestCase {
    private var home: FakeHome!

    override func setUpWithError() throws { home = try FakeHome() }

    private func scan(_ log: any UsageLog) -> [UsageEntry] {
        let scanner = UsageScanner(logs: [log])
        scanner.read()
        return scanner.entries
    }

    private func check(_ e: UsageEntry?, _ model: String, _ project: String, _ tokens: [Int], line: UInt = #line) {
        XCTAssertEqual(e?.model, model, line: line)
        XCTAssertEqual(e?.project, project, line: line)
        XCTAssertEqual(e.map { [$0.input, $0.cacheWrite, $0.cacheRead, $0.output] }, tokens, line: line)
    }

    func testClaudeCodeKeepsTheMostCompleteCopy() throws {
        func line(_ output: Int) -> String {
            #"{"type":"assistant","timestamp":"2026-01-02T03:04:05.678Z","cwd":"/Users/me/atlas-web/.claude/worktrees/agent-1","requestId":"r1","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":10,"cache_read_input_tokens":300,"cache_creation":{"ephemeral_5m_input_tokens":20,"ephemeral_1h_input_tokens":5},"output_tokens":\#(output)}}}"#
        }
        try home.write("projects/-Users-me-atlas-web/a.jsonl", line(1) + "\n" + line(40))
        try home.write("projects/-Users-me-atlas-web/b.jsonl", line(40) + "\n" + #"{"type":"assistant","message":{"model":"<synthetic>","usage":{"input_tokens":9}}}"# + "\n{\"cut off")
        let all = scan(ClaudeCodeLog(root: home.folder("projects")))
        XCTAssertEqual(all.count, 1)
        check(all.first, "claude-opus-5-5", "atlas-web", [10, 25, 300, 40])
        XCTAssertEqual(all[0].timestamp.timeIntervalSince(utc("2026-01-02T03:04:05Z")), 0.678, accuracy: 0.001)
    }

    private func codex(_ total: [Int], _ last: [Int]) -> String {
        func usage(_ n: [Int]) -> String { #"{"input_tokens":\#(n[0]),"cached_input_tokens":\#(n[1]),"output_tokens":\#(n[2]),"total_tokens":\#(n[0] + n[2])}"# }
        return #"{"timestamp":"2026-01-02T10:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":\#(usage(total)),"last_token_usage":\#(usage(last))}}}"#
    }

    func testCodexCountsEachRequestOnceAcrossForks() throws {
        let context = #"{"timestamp":"2026-01-02T09:59:00.000Z","type":"turn_context","payload":{"model":"gpt-5.2-codex","cwd":"/Users/me/recipe-box"}}"#
        func meta(_ id: String, _ parent: String?) -> String {
            #"{"timestamp":"2026-01-02T09:59:00.000Z","type":"session_meta","payload":{"id":"\#(id)","cwd":"/Users/me/recipe-box"\#(parent.map { #","forked_from_id":"\#($0)""# } ?? "")}}"#
        }
        let first = codex([100, 60, 10], [100, 60, 10]), second = codex([300, 160, 30], [200, 100, 20])
        // The second event repeats the first (only the rate limits changed).
        try home.write("sessions/2026/01/02/rollout-a.jsonl", [meta("a", nil), context, first, first, second].joined(separator: "\n"))
        try home.write("sessions/2026/01/02/rollout-b.jsonl",
                       [meta("b", "a"), meta("a", nil), context, first, second, codex([350, 200, 35], [50, 40, 5])].joined(separator: "\n"))
        let all = scan(CodexLog(root: home.url))
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all.map(\.totalTokens).reduce(0, +), 110 + 220 + 55)
        check(all.first { $0.output == 20 }, "gpt-5.2-codex", "recipe-box", [100, 0, 100, 20])
    }

    func testCodexPrefersUsageRecords() throws {
        try home.write("archived_sessions/rollout-a.jsonl", [
            #"{"type":"session_meta","payload":{"id":"a","cwd":"/Users/me/recipe-box"}}"#,
            #"{"type":"turn_context","payload":{"model":"gpt-6"}}"#,
            #"{"timestamp":"2026-01-02T10:00:00Z","type":"token_usage_record","payload":{"response_id":"r1","usage":{"input_tokens":100,"cached_input_tokens":50,"cache_write_input_tokens":20,"output_tokens":7}}}"#,
            codex([100, 50, 7], [100, 50, 7]),
        ].joined(separator: "\n"))
        let all = scan(CodexLog(root: home.url))
        XCTAssertEqual(all.count, 1)
        check(all.first, "gpt-6", "recipe-box", [30, 20, 50, 7])
    }

    func testGeminiReadsBothFormats() throws {
        let message = #"{"id":"m1","timestamp":"2026-01-02T10:00:00.000Z","type":"gemini","content":"Hi","model":"gemini-3-pro","tokens":{"input":100,"output":5,"cached":40,"thoughts":3,"tool":0,"total":108}}"#
        try home.write("tide-tables/.project_root", "/Users/me/tide-tables\n")
        try home.write("tide-tables/chats/session-1.jsonl", #"{"sessionId":"s1","projectHash":"x"}"# + "\n" + message + "\n" + message)
        try home.write("tide-tables/chats/s1/sub.jsonl", #"{"sessionId":"s2"}"# + "\n" + message)
        try home.write("old/chats/session-0.json", #"{"sessionId":"s0","messages":[\#(message)]}"#)
        let all = scan(GeminiLog(root: home.url))
        XCTAssertEqual(all.map(\.project).sorted(), ["Gemini CLI", "tide-tables", "tide-tables"])
        check(all.first { $0.project == "tide-tables" }, "gemini-3-pro", "tide-tables", [60, 0, 40, 8])
    }

    func testQwen() throws {
        try home.write("-Users-me-birdwatch/chats/s1.jsonl", #"{"uuid":"u1","sessionId":"s1","timestamp":"2026-01-02T10:00:00.000Z","type":"assistant","cwd":"/Users/me/birdwatch","model":"qwen3-coder-plus","usageMetadata":{"promptTokenCount":100,"candidatesTokenCount":5,"thoughtsTokenCount":3,"cachedContentTokenCount":40,"totalTokenCount":108}}"#)
        check(scan(QwenLog(root: home.url)).first, "qwen3-coder-plus", "birdwatch", [60, 0, 40, 8])
    }

    func testCopilot() throws {
        try home.database("session-store.db", """
            CREATE TABLE sessions (id TEXT, cwd TEXT, repository TEXT, summary TEXT);
            CREATE TABLE assistant_usage_events (id INTEGER PRIMARY KEY, session_id TEXT, model TEXT, input_tokens INTEGER, output_tokens INTEGER,
                cache_read_tokens INTEGER, cache_write_tokens INTEGER, reasoning_tokens INTEGER, created_at TEXT);
            INSERT INTO sessions VALUES ('s1', '/Users/me/garden-planner', 'me/garden-planner', NULL);
            INSERT INTO assistant_usage_events VALUES (1, 's1', 'claude-sonnet-5.6', 100, 9, 60, 10, 2, '2026-01-02 10:00:00');
            """)
        let e = scan(CopilotLog(root: home.url)).first
        check(e, "claude-sonnet-5.6", "garden-planner", [30, 10, 60, 9])
        XCTAssertEqual(e?.timestamp, utc("2026-01-02T10:00:00Z"))
    }

    func testOpenCodeCountsMigratedMessagesOnce() throws {
        let tokens = #""tokens":{"input":10,"output":4,"reasoning":1,"cache":{"read":30,"write":2}}"#
        try home.database("opencode.db", """
            CREATE TABLE session (id TEXT, directory TEXT); CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT);
            CREATE TABLE session_v2 (id TEXT, directory TEXT); CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, time_created INTEGER, data TEXT);
            INSERT INTO session VALUES ('s1', '/Users/me/paper-lantern'); INSERT INTO session_v2 VALUES ('s1', '/Users/me/paper-lantern');
            INSERT INTO message VALUES ('m1', 's1', 1767348000000, '{"role":"assistant","modelID":"claude-opus-5-5",\(tokens)}');
            INSERT INTO message VALUES ('m0', 's1', 1767348000000, '{"role":"user"}');
            INSERT INTO message VALUES ('mx', 's1', 1767348000000, 'broken');
            INSERT INTO session_message VALUES ('m1', 's1', 'assistant', 1767348000000, '{"model":{"id":"claude-opus-5-5"},\(tokens)}');
            """)
        let all = scan(OpenCodeLog(root: home.url))
        XCTAssertEqual(all.count, 1)
        check(all.first, "claude-opus-5-5", "paper-lantern", [10, 2, 30, 5])
        XCTAssertEqual(all.first?.timestamp, utc("2026-01-02T10:00:00Z"))
    }

    func testGrokCountsForkedTurnsOnceAndSubagentsNotAtAll() throws {
        func session(_ id: String, _ kind: String, _ turns: [(String, String)]) throws {
            let folder = "sessions/%2FUsers%2Fme%2Fatlas-web/\(id)"
            try home.write("\(folder)/summary.json", #"{"info":{"id":"\#(id)","cwd":"/Users/me/atlas-web"},"session_kind":"\#(kind)","current_model_id":"grok-5"}"#)
            try home.write("\(folder)/updates.jsonl", turns.map { prompt, copied in
                #"{"timestamp":\#(copied),"params":{"_meta":{"agentTimestampMs":1767348000000},"update":{"sessionUpdate":"turn_completed","prompt_id":"\#(prompt)","usage":{"inputTokens":50,"cachedReadTokens":20,"outputTokens":3}}}}"#
            }.joined(separator: "\n"))
        }
        try session("s1", "parent", [("p1", "1767348000")])
        try session("s2", "fork", [("p1", "1769940000"), ("p2", "1769940000")])
        try session("s3", "subagent", [("p3", "1767348000")])
        let all = scan(GrokLog(root: home.url))
        XCTAssertEqual(all.count, 2)
        check(all.first, "grok-5", "atlas-web", [30, 0, 20, 3])
        XCTAssertEqual(all.map(\.timestamp), [utc("2026-01-02T10:00:00Z"), utc("2026-01-02T10:00:00Z")])
    }

    func testQwenCountsABranchOnce() throws {
        for id in ["s1", "s2"] {
            try home.write("p/chats/\(id).jsonl", #"{"uuid":"u1","sessionId":"\#(id)","timestamp":"2026-01-02T10:00:00.000Z","type":"assistant","model":"qwen4","usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":5,"totalTokenCount":15}}"#)
        }
        XCTAssertEqual(scan(QwenLog(root: home.url)).count, 1)
    }

    func testKimiCountsAForkOnce() throws {
        func line(_ time: Int) -> String { #"{"type":"usage.record","time":\#(time),"model":"k","usage":{"inputOther":10,"output":3}}"# }
        try home.write("sessions/wd/s1/agents/main/wire.jsonl", line(1767348000000))
        try home.write("sessions/wd/s2/agents/main/wire.jsonl", line(1767348000000) + "\n" + line(1767348000001))
        XCTAssertEqual(scan(KimiLog(root: home.url)).count, 2)
    }

    func testOpenCodeCountsAForkOnce() throws {
        let data = #"{"model":{"id":"claude-opus-5-5"},"tokens":{"input":10,"output":4,"cache":{"read":30}}}"#
        try home.database("opencode.db", """
            CREATE TABLE session_v2 (id TEXT, directory TEXT); CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, time_created INTEGER, data TEXT);
            INSERT INTO session_v2 VALUES ('s1', '/Users/me/a'), ('s2', '/Users/me/a');
            INSERT INTO session_message VALUES ('m1', 's1', 'assistant', 1767348000000, '\(data)'), ('m2', 's2', 'assistant', 1767348000000, '\(data)'),
                ('m3', 's2', 'assistant', 1767348009000, '\(data)');
            """)
        XCTAssertEqual(scan(OpenCodeLog(root: home.url)).count, 2)
    }

    func testCodexCountsNestedForksAndSubagentsOnce() throws {
        let one = codex([100, 60, 10], [100, 60, 10]), two = codex([300, 160, 30], [200, 100, 20]), three = codex([350, 200, 35], [50, 40, 5])
        func meta(_ id: String, _ more: String = "") -> String { #"{"type":"session_meta","payload":{"id":"\#(id)","cwd":"/Users/me/a"\#(more)}}"# }
        let b = meta("b", #","forked_from_id":"a""#)
        let spawned = meta("d", #","source":{"subagent":{"thread_spawn":{"parent_thread_id":"a","depth":1}}}"#)
        try home.write("sessions/2026/01/02/rollout-a.jsonl", [meta("a"), one].joined(separator: "\n"))
        try home.write("sessions/2026/01/02/rollout-b.jsonl", [b, meta("a"), one, two].joined(separator: "\n"))
        try home.write("sessions/2026/01/02/rollout-c.jsonl", [meta("c", #","forked_from_id":"b""#), b, meta("a"), one, two, three].joined(separator: "\n"))
        try home.write("sessions/2026/01/02/rollout-d.jsonl", [spawned, meta("a"), one].joined(separator: "\n"))
        XCTAssertEqual(scan(CodexLog(root: home.url)).map(\.totalTokens).sorted(), [55, 110, 220])
    }

    func testCodexCopiesOfARecordedSession() throws {
        let record = #"{"timestamp":"2026-01-02T10:00:00Z","type":"token_usage_record","payload":{"response_id":"r1","model":"gpt-6","usage":{"input_tokens":100,"cached_input_tokens":60,"output_tokens":10}}}"#
        let old = codex([40, 0, 4], [40, 0, 4]), event = codex([140, 60, 14], [100, 60, 10])
        let a = #"{"type":"session_meta","payload":{"id":"a","cwd":"/Users/me/a"}}"#
        // The event comes before the record of the same request, and what an older version logged stays.
        try home.write("sessions/2026/01/02/rollout-a.jsonl", [a, old, event, record].joined(separator: "\n"))
        try home.write("sessions/2026/01/02/rollout-b.jsonl", [
            #"{"type":"session_meta","payload":{"id":"b","forked_from_id":"a","cwd":"/Users/me/a"}}"#, a, old, event, record,
            record.replacingOccurrences(of: "r1", with: "r2"),
        ].joined(separator: "\n"))
        XCTAssertEqual(scan(CodexLog(root: home.url)).map(\.totalTokens).sorted(), [44, 110, 110])
    }

    func testALockedDatabaseKeepsWhatWasRead() throws {
        final class Flaky: UsageLog, @unchecked Sendable {
            let tool = AITool.goose
            let file: URL
            var isLocked = false
            init(_ file: URL) { self.file = file }
            func files() -> [URL] { [file] }
            func parse(_ file: URL) -> [UsageEntry]? { isLocked ? nil : [entry("1", at: Date(), model: "m", cwd: nil, input: 1, output: 1)!] }
        }
        let log = Flaky(try home.write("a.db", "1")), scanner = UsageScanner(logs: [log], pause: 0)
        scanner.read()
        XCTAssertEqual(scanner.entries.count, 1)
        log.isLocked = true
        try home.write("a.db", "12")
        scanner.read()
        XCTAssertEqual(scanner.entries.count, 1)
        XCTAssertEqual(scanner.version, 1)
        // A real one that can't be read.
        XCTAssertNil(GooseLog(root: home.url).parse(try home.write("broken.db", String(repeating: "not a database ", count: 100))))
    }

    func testAmp() throws {
        try home.write("T-1.json", #"{"id":"T-1","env":{"initial":{"trees":[{"uri":"file:///Users/me/birdwatch"}]}},"messages":[{"role":"user","messageId":0},{"role":"assistant","messageId":1,"usage":{"cacheReadInputTokens":80,"cacheCreationInputTokens":8}}],"usageLedger":{"events":[{"id":"e1","timestamp":"2026-01-02T10:00:00Z","model":"claude-opus-5-5","tokens":{"input":5,"output":6},"toMessageId":1}]}}"#)
        check(scan(AmpLog(root: home.url)).first, "claude-opus-5-5", "birdwatch", [5, 8, 80, 6])
    }

    func testDroidSpreadsTheSessionOverItsAnswers() throws {
        try home.write("-Users-me-birdwatch/s1.settings.json", #"{"model":"custom:gpt-5.2-[Proxy]-0","tokenUsage":{"inputTokens":101,"outputTokens":10,"cacheCreationTokens":0,"cacheReadTokens":4,"thinkingTokens":1}}"#)
        try home.write("-Users-me-birdwatch/s1.jsonl", [
            #"{"type":"session_start","id":"s1","cwd":"/Users/me/birdwatch"}"#,
            #"{"type":"message","timestamp":"2026-01-02T10:00:00Z","message":{"role":"assistant","content":[]}}"#,
            #"{"type":"message","timestamp":"2026-01-03T10:00:00Z","message":{"role":"assistant","content":[]}}"#,
        ].joined(separator: "\n"))
        let all = scan(DroidLog(root: home.url))
        XCTAssertEqual(all.map(\.input).reduce(0, +), 101)
        XCTAssertEqual(all.map(\.output).reduce(0, +), 11)
        check(all.first, "gpt-5.2", "birdwatch", [50, 0, 2, 5])
    }

    func testGoose() throws {
        try home.database("sessions.db", """
            CREATE TABLE sessions (id TEXT, working_dir TEXT, created_at TEXT, updated_at TEXT, accumulated_input_tokens INTEGER, accumulated_output_tokens INTEGER, model_config_json TEXT);
            CREATE TABLE usage_ledger (id INTEGER, session_id TEXT, created_timestamp INTEGER, model TEXT, input_tokens INTEGER, output_tokens INTEGER, cache_read_tokens INTEGER, cache_write_tokens INTEGER);
            INSERT INTO sessions VALUES ('new', '/Users/me/atlas-web', '2026-01-02 09:00:00', '2026-01-02 10:00:00', 100, 5, '{"model_name":"gpt-6"}');
            INSERT INTO sessions VALUES ('old', '/Users/me/recipe-box', '2025-12-01 09:00:00', '2025-12-01 10:00:00', 70, 7, '{"model_name":"gpt-5"}');
            INSERT INTO usage_ledger VALUES (1, 'new', 1767348000, NULL, 100, 5, 60, 10);
            """)
        let all = scan(GooseLog(root: home.url))
        XCTAssertEqual(all.count, 2)
        check(all.first, "gpt-5", "recipe-box", [70, 0, 0, 7])
        check(all.last, "gpt-6", "atlas-web", [30, 10, 60, 5])
    }

    func testKimi() throws {
        try home.write("sessions/wd_tide-tables_0123456789ab/session_1/state.json", #"{"workDir":"/Users/me/tide-tables"}"#)
        try home.write("sessions/wd_tide-tables_0123456789ab/session_1/agents/main/wire.jsonl", [
            #"{"type":"llm.request","time":1767348000000,"model":"kimi-k3","modelAlias":"default"}"#,
            #"{"type":"usage.record","time":1767348000000,"model":"default","usage":{"inputOther":10,"output":3,"inputCacheRead":50,"inputCacheCreation":4}}"#,
        ].joined(separator: "\n"))
        check(scan(KimiLog(root: home.url)).first, "kimi-k3", "tide-tables", [10, 4, 50, 3])
    }

    func testToolsThatAreNotInstalled() {
        let none = home.folder("missing")
        for log in [CodexLog(root: none), GeminiLog(root: none), CopilotLog(root: none), OpenCodeLog(root: none), GooseLog(root: none)] as [any UsageLog] {
            XCTAssertTrue(scan(log).isEmpty)
        }
    }

    func testScannerReadsAFileAgainWhenItGrows() throws {
        func line(_ id: String) -> String {
            #"{"type":"usage.record","time":176734800000\#(id),"model":"k","usage":{"inputOther":10,"output":\#(id)}}"# + "\n"
        }
        let path = "sessions/wd/s/agents/main/wire.jsonl"
        let scanner = UsageScanner(logs: [KimiLog(root: home.url)], pause: 0)
        func count(_ tools: Set<AITool>? = nil) -> Int { scanner.read(tools); return scanner.entries.count }
        try home.write(path, line("1"))
        XCTAssertEqual(count(), 1)
        try home.write(path, line("1") + line("2"))
        XCTAssertEqual(count([.codex]), 1)
        XCTAssertEqual(count([.kimi]), 2)
    }

    // MARK: Reading only what's new

    /// Claude Code's, and how much of it was read.
    private final class CountingLog: GrowingUsageLog, @unchecked Sendable {
        let log: ClaudeCodeLog
        var tool: AITool { log.tool }
        private(set) var bytes: [Int] = []
        init(_ root: URL) { log = ClaudeCodeLog(root: root) }
        func files() -> [URL] { log.files() }
        func parse(_ lines: Data, of file: URL) -> [UsageEntry] {
            bytes.append(lines.count)
            return log.parse(lines, of: file)
        }
    }

    private func request(_ id: String, _ day: String = "2026-01-02") -> String {
        #"{"type":"assistant","timestamp":"\#(day)T03:04:05Z","cwd":"/Users/me/atlas-web","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":1}}}"# + "\n"
    }

    func testOnlyNewLinesOfATranscriptAreRead() throws {
        let log = CountingLog(home.url), scanner = UsageScanner(logs: [log], pause: 0)
        func ids() -> [String] { scanner.read(); return scanner.entries.map { String($0.key.dropFirst("claude-code:".count).prefix(2)) }.sorted() }
        let one = request("m1"), two = request("m2"), three = request("m3")
        try home.write("a.jsonl", one)
        XCTAssertEqual(ids(), ["m1"])
        XCTAssertEqual(ids(), ["m1"])
        XCTAssertEqual(log.bytes, [one.utf8.count], "nothing has changed")
        XCTAssertEqual(scanner.version, 1)
        // The last line is still being written.
        try home.write("a.jsonl", one + two + String(three.dropLast(20)))
        XCTAssertEqual(ids(), ["m1", "m2"])
        try home.write("a.jsonl", one + two + three)
        XCTAssertEqual(ids(), ["m1", "m2", "m3"])
        XCTAssertEqual(log.bytes, [one.utf8.count, two.utf8.count + three.utf8.count - 20, three.utf8.count])
        XCTAssertEqual(scanner.version, 3)
        // A line without a request is no news.
        try home.write("a.jsonl", one + two + three + "{\"type\":\"user\"}\n")
        XCTAssertEqual(ids(), ["m1", "m2", "m3"])
        XCTAssertEqual(scanner.version, 3)
        // Another file in its place, longer than the one before, and one that's shorter.
        try home.write("a.jsonl", request("n1") + request("n2") + request("n3") + request("n4") + request("n5"))
        XCTAssertEqual(ids(), ["n1", "n2", "n3", "n4", "n5"])
        try home.write("a.jsonl", request("n1"))
        XCTAssertEqual(ids(), ["n1"])
        try FileManager.default.removeItem(at: home.folder("a.jsonl"))
        XCTAssertEqual(ids(), [])
        XCTAssertEqual(scanner.version, 6)
    }

    func testWhatIsTooOldIsLeftOut() throws {
        let log = CountingLog(home.url), scanner = UsageScanner(logs: [log], pause: 0)
        let old = try home.write("old.jsonl", request("m1", "2025-10-01"))
        try FileManager.default.setAttributes([.modificationDate: utc("2025-10-01T04:00:00Z")], ofItemAtPath: old.path)
        try home.write("new.jsonl", request("m2", "2025-10-01") + request("m3"))
        scanner.read(since: utc("2025-12-01T00:00:00Z"))
        XCTAssertEqual(scanner.entries.map(\.timestamp), [utc("2026-01-02T03:04:05Z")])
        XCTAssertEqual(log.bytes.count, 1, "the old file isn't even read")
    }

    func testOpenCodeLeavesOutWhatIsTooOld() throws {
        let data = #"{"model":{"id":"claude-opus-5-5"},"tokens":{"input":10,"output":4}}"#
        try home.database("opencode.db", """
            CREATE TABLE session_v2 (id TEXT, directory TEXT); CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, time_created INTEGER, data TEXT);
            INSERT INTO session_v2 VALUES ('s1', '/Users/me/a');
            INSERT INTO session_message VALUES ('m1', 's1', 'assistant', 1767348000000, '\(data)'), ('m2', 's1', 'assistant', 1767348009000, '\(data)');
            """)
        let log = OpenCodeLog(root: home.url), file = try XCTUnwrap(log.files().first)
        XCTAssertEqual(log.parse(file, since: utc("2026-01-02T10:00:09Z"))?.map(\.timestamp), [utc("2026-01-02T10:00:09Z")])
        XCTAssertEqual(log.parse(file)?.count, 2)
    }
}
