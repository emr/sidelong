import XCTest
@testable import Sidelong

/// Every tool's log format, with made-up sessions.
final class UsageLogTests: XCTestCase {
    private var home: FakeHome!

    override func setUpWithError() throws { home = try FakeHome() }

    private func scan(_ log: any UsageLog) -> [UsageEntry] { UsageScanner(logs: [log]).scan() }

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

    func testGrokUsesTheSessionOnlyWithoutTheRequestLog() throws {
        try home.write("logs/unified.jsonl", [
            #"{"ts":"2026-01-02T10:00:00Z","sid":"s1","msg":"session created","ctx":{"cwd":"/Users/me/atlas-web"}}"#,
            #"{"ts":"2026-01-02T10:00:00Z","sid":"s1","msg":"model changed","ctx":{"model":"grok-5"}}"#,
            #"{"ts":"2026-01-02T10:00:01Z","sid":"s1","msg":"shell.turn.inference_done","ctx":{"loop_index":1,"prompt_tokens":100,"cached_prompt_tokens":70,"completion_tokens":6,"reasoning_tokens":2}}"#,
        ].joined(separator: "\n"))
        for id in ["s1", "s2"] {
            try home.write("sessions/%2FUsers%2Fme%2Fatlas-web/\(id)/summary.json", #"{"info":{"id":"\#(id)","cwd":"/Users/me/atlas-web"},"updated_at":"2026-01-03T10:00:00Z","current_model_id":"grok-5"}"#)
            try home.write("sessions/%2FUsers%2Fme%2Fatlas-web/\(id)/updates.jsonl", #"{"params":{"update":{"sessionUpdate":"turn_completed","prompt_id":"p1","usage":{"inputTokens":50,"cachedReadTokens":20,"outputTokens":3}}}}"#)
        }
        let all = scan(GrokLog(root: home.url))
        XCTAssertEqual(all.count, 2)
        check(all.first, "grok-5", "atlas-web", [30, 0, 70, 6])
        check(all.last, "grok-5", "atlas-web", [30, 0, 20, 3])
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
            #"{"type":"usage.record","time":1767348000000,"model":"k","usage":{"inputOther":10,"output":\#(id)}}"# + "\n"
        }
        let path = "sessions/wd/s/agents/main/wire.jsonl"
        let scanner = UsageScanner(logs: [KimiLog(root: home.url)])
        try home.write(path, line("1"))
        XCTAssertEqual(scanner.scan().count, 1)
        Thread.sleep(forTimeInterval: 0.2)   // reading again waits a multiple of what reading took
        try home.write(path, line("1") + line("2"))
        XCTAssertEqual(scanner.scan([.codex]).count, 1)
        XCTAssertEqual(scanner.scan([.kimi]).count, 2)
    }
}
