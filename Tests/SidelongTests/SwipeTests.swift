import SwiftUI
import XCTest
@testable import Sidelong

/// Swiping cards away, and what becomes of them.
final class SwipeTests: XCTestCase {
    private let now = utc("2026-01-02T12:00:00Z")

    private func moved(_ tracker: SwipeTracker, _ steps: [(CGFloat, CGFloat)]) -> SwipeTracker {
        var t = tracker
        for (i, s) in steps.enumerated() { t.move(s.0, s.1, at: Double(i) / 60) }
        return t
    }

    func testAcrossOrAlong() {
        XCTAssertEqual(moved(.finger, [(6, 1), (5, 0)]).way, .open, "it may still be a tap")
        XCTAssertEqual(moved(.finger, [(6, 1), (9, 1)]).way, .across)
        XCTAssertEqual(moved(.finger, [(-20, 5)]).way, .across)
        XCTAssertEqual(moved(.finger, [(12, 10), (3, 0)]).way, .along, "the pile scrolls more often than a card goes")
        XCTAssertEqual(moved(.finger, [(1, 15), (90, 0)]).way, .along, "it stays what it was")
        XCTAssertEqual(moved(.trackpad, [(1, 0)]).way, .open)
        XCTAssertEqual(moved(.trackpad, [(1, 0), (2, 0)]).way, .across)
        XCTAssertEqual(moved(.trackpad, [(0, -2)]).way, .along)
    }

    func testWhatTakesACardAway() {
        func isAway(_ t: SwipeTracker, after rest: TimeInterval = 0) -> Bool { SwipeTracker.isAway(x: t.x, end: t.end(at: 9.0 / 60 + rest).x, width: 400) }
        let slow = Array(repeating: (CGFloat(2), CGFloat(0)), count: 10), fast = Array(repeating: (CGFloat(20), CGFloat(1)), count: 10)
        XCTAssertFalse(isAway(moved(.finger, slow)))
        XCTAssertTrue(isAway(moved(.finger, fast)), "thrown")
        XCTAssertTrue(isAway(moved(.finger, fast), after: 1), "pulled half off")
        XCTAssertFalse(isAway(moved(.finger, fast.map { ($0.0 * 0.6, $0.1) }), after: 1), "it came to rest before that")
        XCTAssertFalse(isAway(moved(.finger, fast.map { (-$0.0, $0.1) })), "to the left")
        XCTAssertFalse(isAway(moved(.finger, fast + [(-60, 0), (-60, 0)])), "and back")
    }

    func testACardThatStaysGivesWayALittle() {
        XCTAssertEqual(SwipeTracker.place(120, canLeave: true), 120)
        XCTAssertLessThan(SwipeTracker.place(120, canLeave: false), 40)
        XCTAssertGreaterThan(SwipeTracker.place(-120, canLeave: true), -40)
        XCTAssertEqual(SwipeTracker.place(0, canLeave: false), 0)
    }

    @MainActor
    func testARowIsHitBeforeItsCard() {
        typealias Target = Swipes.Target
        let back = Target(frame: CGRect(x: 10, y: 100, width: 400, height: 100)), front = Target(frame: CGRect(x: 10, y: 210, width: 400, height: 300))
        let row = Target(frame: CGRect(x: 20, y: 150, width: 380, height: 90), isRow: true, card: back, clear: { nil })
        let other = Target(frame: CGRect(x: 20, y: 300, width: 380, height: 50), isRow: true, card: front)
        let hidden = Target(frame: CGRect(x: 20, y: 110, width: 380, height: 30), isRow: true, card: nil, clear: { nil })
        func hit(_ y: CGFloat) -> Target? { Swipes.hit([hidden, row, other, back, front], at: CGPoint(x: 100, y: y)) }
        XCTAssertTrue(hit(170) === row)
        XCTAssertTrue(hit(120) === back, "a closed card doesn't show its rows")
        XCTAssertTrue(hit(230) === front, "the row goes on under the next card")
        XCTAssertTrue(hit(320) === front, "a row that can't go")
        XCTAssertNil(hit(205))
    }

    @MainActor
    func testACardGoesOnce() {
        let swipes = Swipes()
        var cleared = 0, undos = 0
        swipes.didClear = { _ in undos += 1 }
        let back: Undo = {}
        let card = Swipes.Target(frame: CGRect(x: 0, y: 0, width: 400, height: 100), clear: {
            cleared += 1
            return back
        })
        swipes.clear(card)
        swipes.clear(card)
        XCTAssertEqual([cleared, undos], [1, 1])
        XCTAssertNil(Swipes.hit([card], at: CGPoint(x: 10, y: 10)), "it still has its place while it leaves")
        swipes.clear(Swipes.Target(clear: { nil }))
        XCTAssertEqual(undos, 1, "nothing to take back")
    }

    @MainActor
    func testUnderARowThatLeavesTheCardIsNotMeant() {
        let card = Swipes.Target(frame: CGRect(x: 0, y: 0, width: 400, height: 300), clear: { nil })
        let row = Swipes.Target(frame: CGRect(x: 10, y: 50, width: 380, height: 50), isRow: true, card: card, clear: { nil })
        let next = Swipes.Target(frame: CGRect(x: 10, y: 110, width: 380, height: 50), isRow: true, card: card, clear: { nil })
        func hit(_ y: CGFloat) -> Swipes.Target? { Swipes.hit([card, row, next], at: CGPoint(x: 100, y: y)) }
        Swipes().clear(row)
        XCTAssertNil(hit(70))
        XCTAssertTrue(hit(130) === next)
        XCTAssertTrue(hit(20) === card)
    }

    @MainActor
    func testAHiddenCardComesBackWithNews() throws {
        let saved = try JSONEncoder().encode(ClearedCards.Hidden(news: ["week"], until: now + 3600))
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("week"), "what it said isn't written down")
        let hidden = try JSONDecoder().decode(ClearedCards.Hidden.self, from: saved)
        XCTAssertTrue(hidden.hides(["week"], now: now))
        XCTAssertTrue(hidden.hides([], now: now))
        XCTAssertFalse(hidden.hides(["week", "5h"], now: now))
        XCTAssertFalse(hidden.hides(["week"], now: now + 3600))
    }

    func testALimitIsNewsAgainInItsNextWindow() {
        func limit(_ reset: Date?) -> UsageLimit { UsageLimit(id: "5h", tool: .claudeCode, label: "5h", resetsAt: reset) }
        for minutes in [0.0, 30] {
            let reset = now + minutes * 60
            XCTAssertEqual(limit(reset - 70).window, limit(reset + 70).window, "the time of a reset wanders a little")
        }
        XCTAssertNotEqual(limit(now).window, limit(now + 5 * 3600).window)
        XCTAssertEqual(limit(nil).window, limit(nil).key)
    }

    func testTheNextDayBeginsAtFour() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(ClearedCards.nextDay(after: now, in: calendar), utc("2026-01-03T04:00:00Z"))
        XCTAssertEqual(ClearedCards.nextDay(after: utc("2026-01-03T01:00:00Z"), in: calendar), utc("2026-01-03T04:00:00Z"))
    }

    // MARK: What's asked

    func testTheCommandBehindADescription() {
        let command = "npm test -- --watch=false"
        XCTAssertEqual(AgentText.ask("Bash", ["command": command, "description": "Run the tests"])?.what, command)
        XCTAssertNil(AgentText.ask("Bash", ["command": command]), "the summary has it already")
        XCTAssertEqual(AgentText.ask("Bash", ["command": "cd web\nnpm test"])?.what, "cd web\nnpm test")
        XCTAssertEqual(AgentText.ask("Edit", ["file_path": "/tmp/atlas/README.md"])?.what, "/tmp/atlas/README.md")
        XCTAssertNil(AgentText.ask("WebSearch", ["query": "tides"]))
        let long = AgentText.ask("Bash", ["command": "cat > notes.txt" + String(repeating: " word", count: 200) + " && rm -rf build", "description": "Write notes"])?.what
        XCTAssertEqual(long?.count, 423)
        XCTAssertEqual(long?.hasPrefix("cat > notes.txt word"), true)
        XCTAssertEqual(long?.hasSuffix(" && rm -rf build"), true, "how it ends matters as much")
        let lines = (1...30).map { "echo \($0)" }.joined(separator: "\n")
        XCTAssertEqual(AgentText.ask("Bash", ["command": lines])?.what?.components(separatedBy: "\n").suffix(5), ["…", "echo 27", "echo 28", "echo 29", "echo 30"])
    }

    func testWhatItAsksOfSeveral() {
        func tail(_ lines: String...) -> ClaudeCodeSource.Tail { ClaudeCodeSource.parse(Data(lines.joined(separator: "\n").utf8)) }
        func use(_ id: String, _ name: String, _ input: String) -> String {
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
        }
        let agent = use("a", "Task", #"{"description":"Look around"}"#)
        let push = use("p", "Bash", #"{"command":"git push","description":"Publish"}"#), test = use("t", "Bash", #"{"command":"npm test","description":"Run the tests"}"#)
        let done = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"p","content":"ok"}]}}"#
        let both = tail(agent, push, test)
        XCTAssertEqual(both.asks?.ask?.what, "git push", "one after the other, and a subagent never asks")
        XCTAssertEqual(both.asks?.summary, "Bash: Publish")
        XCTAssertEqual(both.pendingTool, "Bash: Run the tests")
        XCTAssertEqual(tail(agent, push, test, done).asks?.ask?.what, "npm test")
        XCTAssertEqual(tail(agent).asks?.summary, "Subagent: Look around")
    }

    func testTheChoicesOfAQuestion() {
        let input: [String: Any] = ["questions": [["question": "Which one?", "options": [["label": "The first", "description": "Quick"], ["label": "The second"]]]]]
        XCTAssertEqual(AgentText.ask("AskUserQuestion", input), AgentAsk(choices: ["The first", "The second"]))
        XCTAssertNil(AgentText.ask("AskUserQuestion", ["questions": [["question": "What?"]]]))
        let two: [String: Any] = ["questions": [["question": "Which?", "options": [["label": "This"]]], ["question": "Now?", "options": [["label": "Yes"]]]]]
        XCTAssertEqual(AgentText.ask("AskUserQuestion", two), AgentAsk(choices: ["This"], more: 1))
    }
}
