import XCTest
@testable import Sidelong

/// GitHub Copilot's sessions, from made-up files.
final class CopilotTests: XCTestCase {
    private var home: FakeHome!
    private var reader: CopilotTranscripts { CopilotTranscripts(root: home.url) }

    override func setUpWithError() throws { home = try FakeHome() }

    private func event(_ type: String, _ second: Int, _ data: String = "{}", _ more: String = "") -> String {
        #"{"type":"\#(type)","timestamp":"2026-01-02T10:00:\#(String(format: "%02d", second))Z","data":\#(data)\#(more)}"# + "\n"
    }

    /// The session after these events.
    private func read(_ events: String...) throws -> Transcript {
        try home.write("session-state/s1/workspace.yaml", "id: s1\ncwd: /Users/me/birdwatch\nclient_name: vscode-agent-host\nname: Add a bird\nuser_named: false\n")
        let file = try home.write("session-state/s1/events.jsonl", events.joined())
        XCTAssertEqual(reader.files().map { $0.resolvingSymlinksInPath().path }, [file.path])
        return try XCTUnwrap(reader.read(file)?.first)
    }

    private lazy var start = event("user.message", 0, #"{"content":"Add a bird"}"#) + event("assistant.turn_start", 1)
    private lazy var calling = event("assistant.message", 2, #"{"content":"","toolRequests":[{"toolCallId":"c"}]}"#)
        + event("tool.execution_start", 3, #"{"toolCallId":"c","toolName":"bash","arguments":{"command":"make"}}"#)
    private let request = #"{"requestId":"r","permissionRequest":{"kind":"shell","toolCallId":"c","fullCommandText":"make"}}"#

    func testATurnHasSeveralSteps() throws {
        var t = try read(start, calling)
        XCTAssertEqual(t.title, "Add a bird")
        XCTAssertEqual(t.cwd, "/Users/me/birdwatch")
        XCTAssertEqual(t.lastPrompt, "Add a bird")
        XCTAssertEqual(t.pending.map(\.summary), ["Bash: make"])
        XCTAssertEqual(t.turnOver, false)
        let step = event("tool.execution_complete", 4, #"{"toolCallId":"c"}"#) + event("assistant.turn_end", 5)
        t = try read(start, calling, step)
        XCTAssertEqual(t.turnOver, false)
        t = try read(start, calling, step, event("assistant.turn_start", 6), event("assistant.message", 7, #"{"content":"Done.","toolRequests":[]}"#), event("assistant.turn_end", 8))
        XCTAssertEqual(t.turnOver, true)
        XCTAssertEqual(t.lastReply, "Done.")
        XCTAssertNil(t.failure)
    }

    func testApprovals() throws {
        var t = try read(start, calling, event("permission.requested", 4, request))
        XCTAssertEqual(t.asked, [.init(id: "r", kind: .approval, text: "Bash: make", since: utc("2026-01-02T10:00:04Z"))])
        t = try read(start, calling, event("permission.requested", 4, request), event("permission.completed", 5, #"{"requestId":"r"}"#))
        XCTAssertEqual(t.asked, [])
        XCTAssertEqual(t.turnOver, false)
        t = try read(start, calling, event("permission.requested", 4, #"{"requestId":"r","resolvedByHook":true,"permissionRequest":{}}"#))
        XCTAssertEqual(t.asked, [])
    }

    func testAQuestionIsAToolCall() throws {
        let asking = event("tool.execution_start", 3, #"{"toolCallId":"q","toolName":"ask_user","arguments":{"message":"Which bird?"}}"#)
        XCTAssertEqual(try read(start, asking).asked.map(\.text), ["Which bird?"])
        XCTAssertEqual(try read(start, asking, event("tool.execution_complete", 4, #"{"toolCallId":"q"}"#)).asked, [])
    }

    func testAnErrorIsAFailure() throws {
        let t = try read(start, event("assistant.turn_end", 2), event("session.error", 3, #"{"errorType":"quota","message":"Out of credits"}"#), event("session.shutdown", 4))
        XCTAssertEqual(t.turnOver, true)
        XCTAssertEqual(t.failure, "Out of credits")
        XCTAssertEqual(t.lastEvent, .limited)
        XCTAssertEqual(try read(start, event("session.error", 3, #"{"errorType":"query","message":"No connection"}"#), event("assistant.turn_end", 4)).lastEvent, .failed)
        XCTAssertEqual(try read(start, event("abort", 3), event("assistant.turn_end", 4)).lastEvent, .interrupted)
        for (code, end) in ["user_weekly_rate_limited": AgentSession.LastEvent.limited, "rate_limited": .failed] {
            XCTAssertEqual(try read(start, event("session.error", 3, #"{"errorType":"rate_limit","errorCode":"\#(code)","message":"Wait"}"#)).lastEvent, end)
        }
    }

    /// A helper in the background goes on after the turn.
    func testATurnEndsWithItsHelpers() throws {
        let helper = #","agentId":"h""#
        let turn = start + event("subagent.started", 2, #"{"executionMode":"background"}"#, helper)
            + event("assistant.message", 3, #"{"content":"I'll tell you when it's done."}"#) + event("assistant.turn_end", 4)
        let step = event("assistant.message", 5, #"{"toolRequests":[{"toolCallId":"c"}]}"#, helper) + event("assistant.turn_end", 5, "{}", helper)
        var t = try read(turn, step)
        XCTAssertEqual(t.turnOver, false)
        XCTAssertEqual(t.lastActivity, utc("2026-01-02T10:00:05Z"))
        let done = event("subagent.completed", 6, "{}", helper)
        t = try read(turn, done)
        XCTAssertEqual(t.lastEvent, .turnEnd)
        XCTAssertEqual(t.lastActivity, utc("2026-01-02T10:00:06Z"))
        XCTAssertEqual(try read(turn, done, event("assistant.turn_start", 7)).turnOver, false, "it tells what the helper did")
        XCTAssertEqual(try read(turn, step, event("subagent.completed", 6, #"{"cancelled":true}"#, helper)).lastEvent, .interrupted)
        XCTAssertEqual(try read(start, event("subagent.started", 2, #"{"executionMode":"sync"}"#, helper), event("assistant.turn_end", 4)).turnOver, true)
        // One that the agent waited for can go on in the background, which only its next answer tells.
        let inFront = event("subagent.started", 2, #"{"executionMode":"sync"}"#, helper) + event("assistant.turn_start", 2, "{}", helper)
        XCTAssertEqual(try read(start, inFront, event("assistant.turn_end", 4)).turnOver, false)
        XCTAssertEqual(try read(start, inFront, done, event("assistant.turn_end", 7)).turnOver, true)

        // It works on when the agent writes to it, and says only with its answer that it's done.
        let more = event("user.message", 7, #"{"source":"agent-s1"}"#, helper) + event("assistant.turn_start", 7, "{}", helper)
        XCTAssertEqual(try read(turn, done, more).turnOver, false)
        t = try read(turn, done, more, event("assistant.message", 9, #"{"content":"Found it."}"#, helper) + event("assistant.turn_end", 9, "{}", helper))
        XCTAssertEqual(t.turnOver, true)
        XCTAssertEqual(t.lastReply, "I'll tell you when it's done.")
        // After a crash, nothing says that it's done.
        let next = event("session.resume", 10) + event("user.message", 11, #"{"content":"Now another"}"#) + event("assistant.turn_start", 11)
        XCTAssertEqual(try read(turn, next, event("assistant.turn_end", 12)).lastEvent, .turnEnd)
    }

    func testSubagentsAndSkillsDontCount() throws {
        let t = try read(start, event("user.message", 2, #"{"content":"<skill>","source":"skill-pdf"}"#),
                         event("assistant.turn_end", 3, "{}", #","agentId":"a1""#))
        XCTAssertEqual(t.lastPrompt, "Add a bird")
        XCTAssertEqual(t.turnOver, false)
    }

    func testTheProcessThatHasItOpen() throws {
        let t = try read(start)
        XCTAssertNil(reader.complete([t]).first?.process)
        XCTAssertEqual(reader.complete([t]).first?.isOpen, false)
        try home.write("session-state/s1/inuse.4711.lock", "4711\n")
        try home.write("session-state/s1/inuse.4711.hold", "")
        XCTAssertEqual(reader.complete([t]).first?.process?.pid, 4711)
        XCTAssertNil(reader.complete([t]).first?.isOpen)
    }
}
