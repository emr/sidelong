import XCTest
@testable import Sidelong

/// The turns of the last week, put together from what the sessions say while the app runs.
final class AgentHistoryTests: XCTestCase {
    private typealias Turn = AgentHistory.Turn
    private let start = utc("2026-01-02T09:00:00Z")
    private var history = AgentHistory()

    private func at(_ minutes: Double) -> Date { start + minutes * 60 }

    private func session(_ state: RuntimeSession.State, since: Date?, id: String = "a", source: RuntimeSession.Source = .local,
                         agent: String = "Garden") -> RuntimeSession {
        RuntimeSession(id: id, source: source, agent: agent, title: nil, state: state, since: since, folder: nil)
    }

    private func host(_ sessions: [RuntimeSession]) -> RuntimeHost {
        RuntimeHost(id: "mac", name: "Mac", isOnline: true, sessions: sessions)
    }

    private func see(_ sessions: RuntimeSession..., now: Date) { history.update([host(sessions)], now: now) }

    private func past(_ s: RuntimeSession) -> [Turn] { history.past(of: s, on: host([])) }

    func testTurnsEndWhenTheAgentStops() {
        see(session(.running, since: at(0)), now: at(1))
        XCTAssertEqual(past(session(.running, since: at(0))), [], "it still runs")
        see(session(.needsYou, since: at(10)), now: at(11))
        see(session(.running, since: at(12)), now: at(13))
        see(session(.done, since: at(20)), now: at(21))
        XCTAssertEqual(past(session(.done, since: at(20))), [Turn(start: at(0), end: at(10)), Turn(start: at(12), end: at(20))])
    }

    /// Some tools only tell when the agent last did something.
    func testAMovingSinceIsOneTurn() {
        for minute in stride(from: 0.0, to: 40, by: 1) { see(session(.running, since: at(minute)), now: at(minute + 0.1)) }
        let s = session(.running, since: at(39))
        XCTAssertEqual(past(s), [])
        XCTAssertEqual(history.start(of: s, on: host([])), at(0))
    }

    /// The last reply of a Claude Projects thread can be from long before the turn.
    func testAThreadWorksSinceItWasSeenWorking() {
        let s = session(.running, since: at(-90), source: .claudeProjects)
        see(s, now: at(0))
        see(s, now: at(5))
        XCTAssertEqual(history.start(of: s, on: host([])), at(0))
    }

    func testOutOfSightForAWhile() {
        see(session(.running, since: at(0)), now: at(1))
        see(now: at(2))
        XCTAssertEqual(past(session(.running, since: at(0))), [Turn(start: at(0), end: at(2))])
        see(session(.running, since: at(0)), now: at(3))
        XCTAssertEqual(past(session(.running, since: at(0))), [])
    }

    func testOldTurnsGo() {
        see(session(.running, since: at(0)), now: at(1))
        see(session(.done, since: at(10)), now: at(11))
        see(now: at(7 * 24 * 60 + 9))
        XCTAssertEqual(past(session(.done, since: at(10))).count, 1)
        see(now: at(7 * 24 * 60 + 11))
        XCTAssertEqual(history, AgentHistory())
    }

    func testHowLongItWaitedForTheUser() throws {
        see(session(.needsYou, since: at(10)), now: at(11))
        XCTAssertEqual(waits(), [Turn(start: at(10))])
        XCTAssertEqual(history.finished, AgentHistory(), "it's asked again after a restart")
        see(session(.needsYou, since: at(12)), now: at(13))
        see(session(.running, since: at(20)), now: at(21))
        see(session(.needsYou, since: at(30)), now: at(31))
        see(now: at(35))
        XCTAssertEqual(waits(), [Turn(start: at(10), end: at(21)), Turn(start: at(30), end: at(35))])
        history = try JSONDecoder().decode(AgentHistory.self, from: JSONEncoder().encode(history.finished))
        XCTAssertEqual(waits().count, 2)
        XCTAssertEqual(history.gone(besides: []).first?.waits, waits())
    }

    private func waits() -> [Turn] { history.waits(of: session(.done, since: nil), on: host([])) }

    func testWhatItSaidAtTheEnd() {
        func says(_ words: String?, _ state: RuntimeSession.State, since minutes: Double, _ title: String) {
            var s = titled(session(state, since: at(minutes)), title)
            s.said = words
            s.activity = "Last prompt: Hurry up"
            see(s, now: at(minutes + 1))
        }
        says("Looking for it", .running, since: 0, "Fix the clock")
        says("It's the spring.", .done, since: 5, "Fix the clock")
        says("Shall I order one?", .needsYou, since: 6, "Fix the clock")
        XCTAssertEqual(past(session(.done, since: nil)).map(\.said), ["It's the spring."])
        says("Changing it", .running, since: 10, "Fix the clock")
        XCTAssertEqual(past(session(.done, since: nil)).map(\.said), [nil], "only the end counts")
        says("It ticks.", .done, since: 15, "Fix the clock")
        says("Mixing the color", .running, since: 20, "Paint the fence")
        XCTAssertEqual(past(session(.done, since: nil)).map(\.said), [nil, "It ticks."])
        says("I also cleaned up.", .done, since: 40, "Paint the fence")
        XCTAssertEqual(past(session(.done, since: nil)).map(\.said), [nil, "It ticks.", "I also cleaned up."])
        says("Something else, much later.", .done, since: 90, "Paint the fence")
        XCTAssertEqual(past(session(.done, since: nil)).last?.said, "I also cleaned up.", "from a turn that nobody saw")
    }

    func testTheToolsOwnWordsCount() {
        var s = session(.running, since: at(0))
        s.local = AgentSession(id: "tool", tool: .claudeCode, cwd: "/tmp", project: "tmp", status: .busy, since: at(0), lastReply: "Let me look.")
        see(s, now: at(1))
        XCTAssertNil(history.all(of: s, on: host([])).last?.said)
        s.state = .background
        s.since = at(5)
        s.local?.lastReply = String(repeating: "Done. ", count: 100)
        see(s, now: at(6))
        XCTAssertEqual(past(s).last?.said?.count, 300)
    }

    /// The process `pid` runs the tool's session `session`.
    private func process(_ session: String, started: Double, since minutes: Double, id: String = "claude-code:42", source: RuntimeSession.Source = .local,
                         agent: String = "fence") -> RuntimeSession {
        var s = self.session(.running, since: at(minutes), id: id, source: source, agent: agent)
        s.local = AgentSession(id: "claude-code:42", tool: .claudeCode, sessionId: session, cwd: "/tmp", project: "fence", started: at(started),
                               status: .busy, since: at(minutes))
        return s
    }

    /// A later process with the same id is another session. A new conversation in the same process isn't.
    func testAProcessIdUsedAgain() {
        see(process("one", started: 0, since: 0), now: at(1))
        see(now: at(10))
        let cleared = process("two", started: 0, since: 12)
        see(cleared, now: at(13))
        XCTAssertEqual(past(cleared).count, 1)
        let next = process("three", started: 20, since: 20, agent: "pond")
        see(next, now: at(21))
        XCTAssertEqual(past(next), [])
        XCTAssertEqual(history.gone(besides: next.historyIds(on: host([]))).map(\.agent.name), ["fence"])
    }

    /// The process behind an Orca chat was started again, or was known by another id before an update of Sidelong.
    func testAnAgentWithAnotherProcessKeepsAllItsTurns() {
        see(session(.running, since: at(0), id: "claude-code:42"), now: at(1))
        see(process("one", started: 0, since: 0, id: "orca-chat", source: .orca), now: at(2))
        see(now: at(30))
        see(process("one", started: 40, since: 40, id: "orca-chat", source: .orca), now: at(41))
        see(now: at(200))
        XCTAssertEqual(history.gone(besides: []).filter { $0.agent.ids.contains("orca-chat") }.map { $0.turns.map(\.start) }, [[at(0), at(40)]])
    }

    /// Multica's line for a run is read later than the run's own session.
    func testARunIsNoAgentOfItsOwn() {
        see(process("one", started: 0, since: 0), now: at(1))
        let run = process("one", started: 0, since: 0, id: "run 1", source: .multica, agent: "Garden")
        see(run, now: at(2))
        see(process("one", started: 0, since: 0), now: at(3))       // the run is over, its process isn't
        see(now: at(10))
        XCTAssertEqual(history.gone(besides: []).map(\.agent.name), ["Garden"])
    }

    func testAnAgentThatIsGoneKeepsItsNameAndTitles() {
        see(titled(session(.running, since: at(0), id: "run 1", source: .multica), "Fix the clock"), now: at(1))
        see(now: at(10))
        see(titled(session(.running, since: at(20), id: "run 2", source: .multica), "Paint the fence"), now: at(21))
        see(session(.running, since: at(20), id: "other", agent: "Other"), now: at(30))
        let gone = history.gone(besides: session(.running, since: nil, id: "other").historyIds(on: host([])))
        XCTAssertEqual(gone.map(\.agent.name), ["Garden"])
        XCTAssertEqual(gone.first?.turns, [Turn(start: at(0), end: at(10), title: "Fix the clock"), Turn(start: at(20), end: at(30), title: "Paint the fence")])
    }

    private func titled(_ s: RuntimeSession, _ title: String) -> RuntimeSession {
        RuntimeSession(id: s.id, source: s.source, agent: s.agent, title: title, state: s.state, since: s.since, folder: nil)
    }

    /// Orca's id and the tool's are the same agent.
    func testAnAgentWithSeveralIdsIsGoneOnce() {
        see(session(.running, since: at(0), id: "tool"), now: at(1))
        var line = session(.running, since: at(0), id: "line", source: .orca)
        line.local = AgentSession(id: "tool", tool: .claudeCode, cwd: "/tmp", project: "tmp", status: .busy, since: at(0))
        see(line, now: at(9))
        see(now: at(10))
        XCTAssertEqual(history.gone(besides: []).map(\.turns), [[Turn(start: at(0), end: at(10), projects: ["tmp"])]])
        XCTAssertEqual(history.gone(besides: ["tool"]).count, 0)
    }

    func testTheHistoryOfAnEarlierVersion() throws {
        let saved = #"{"turns":{"a":[{"start":0,"end":60}]}}"#
        history = try JSONDecoder().decode(AgentHistory.self, from: Data(saved.utf8))
        XCTAssertEqual(past(session(.done, since: nil)).count, 1)
        XCTAssertEqual(history.gone(besides: []).count, 0, "nobody knows its name")
    }

    /// Orca's line for a session is read later than the session itself.
    func testTheSameAgentUnderAnotherId() {
        see(session(.running, since: at(0), id: "tool"), now: at(1))
        var line = session(.running, since: at(0), id: "line", source: .orca)
        line.local = AgentSession(id: "tool", tool: .claudeCode, cwd: "/tmp", project: "tmp", status: .busy, since: at(0))
        see(session(.done, since: at(5), id: "tool"), now: at(6))
        line.since = at(8)
        see(line, now: at(9))
        XCTAssertEqual(past(line), [Turn(start: at(0), end: at(5))])
    }

    func testRunsOfAMulticaAgentAreOneAgent() {
        see(session(.running, since: at(0), id: "run 1", source: .multica), now: at(1))
        see(now: at(4))
        let next = session(.running, since: at(6), id: "run 2", source: .multica)
        see(next, now: at(7))
        XCTAssertEqual(past(next), [Turn(start: at(0), end: at(4))])
        XCTAssertEqual(past(session(.running, since: nil, source: .multica, agent: "Other")), [])
    }

    /// The next run can begin before anyone looked in between.
    func testRunsThatFollowEachOtherKeepTheirTitles() {
        let first = titled(session(.running, since: at(0), id: "run 1", source: .multica), "Fix the clock")
        let second = titled(session(.running, since: at(20), id: "run 2", source: .multica), "Paint the fence")
        see(first, now: at(1))
        see(first, second, now: at(21))
        see(second, first, now: at(22))
        XCTAssertEqual(history.all(of: first, on: host([])), [Turn(start: at(0), title: "Fix the clock")], "the first of them")
        see(second, now: at(30))
        see(second, now: at(31))
        XCTAssertEqual(history.all(of: second, on: host([])), [Turn(start: at(0), end: at(20), title: "Fix the clock"), Turn(start: at(20), title: "Paint the fence")])
        XCTAssertEqual(history.start(of: second, on: host([])), at(0), "the agent never stopped")
    }

    /// A tool that works out a better title in the middle of a turn.
    func testANewTitleOfTheSameTurn() {
        see(titled(session(.running, since: at(0)), "Clock"), now: at(1))
        see(titled(session(.running, since: at(5)), "Fix the clock"), now: at(6))
        see(now: at(10))
        XCTAssertEqual(past(session(.done, since: nil)), [Turn(start: at(0), end: at(10), title: "Fix the clock")])
    }

    func testEachRunOfAMulticaAgentHasItsOwnStart() {
        let first = session(.running, since: at(0), id: "run 1", source: .multica)
        let second = session(.running, since: at(30), id: "run 2", source: .multica)
        see(first, now: at(1))
        see(first, second, now: at(31))
        see(second, now: at(41))
        XCTAssertEqual(history.start(of: second, on: host([])), at(0), "the agent never stopped")
        XCTAssertEqual(history.since(of: second, on: host([])), at(30))
    }

    func testARestartKeepsOnlyWhatIsKnown() throws {
        see(session(.running, since: at(0)), now: at(1))
        see(session(.done, since: at(5)), session(.running, since: at(3), id: "b"), now: at(6))
        history = try JSONDecoder().decode(AgentHistory.self, from: JSONEncoder().encode(history.finished))
        XCTAssertEqual(past(session(.done, since: at(5))), [Turn(start: at(0), end: at(5))])
        XCTAssertEqual(history, history.finished)
    }

    /// Agents on the other computers have the tool's session too, but this Mac's logs know nothing of them.
    func testWhoWorksOnThisMac() {
        func here(_ s: RuntimeSession, cloud: Bool = false, current: Bool = false) -> Bool {
            var h = RuntimeHost(id: "h", name: "h", isOnline: true, sessions: [s])
            (h.isCloud, h.isCurrent) = (cloud, current)
            history.update([h], now: at(1))
            return history.agent(of: s, on: h).isHere
        }
        var thread = session(.running, since: at(0), id: "thread", source: .claudeProjects)
        XCTAssertFalse(here(thread, cloud: true))
        thread.local = AgentSession(id: "tool", tool: .claudeCode, cwd: "/tmp", project: "tmp", status: .busy, since: at(0))
        XCTAssertTrue(here(thread, cloud: true))
        thread.local = nil
        XCTAssertTrue(here(thread, cloud: true), "its process is gone, its work isn't")
        XCTAssertEqual(history.gone(besides: []).first?.agent.ids, ["cloud|thread", "thread", "tool"])
        var other = session(.running, since: at(0), id: "other")
        other.local = AgentSession(id: "other", tool: .claudeCode, cwd: "/tmp", project: "tmp", status: .busy, since: at(0))
        XCTAssertFalse(here(other))
        XCTAssertTrue(here(other, current: true))
    }

    func testRunsInTwoProjectsAtOnce() {
        func run(_ id: String, _ minutes: Double, _ folder: String) -> RuntimeSession {
            RuntimeSession(id: id, source: .multica, agent: "Garden", title: nil, state: .running, since: at(minutes), folder: folder)
        }
        let runs = [run("run 1", 0, "/Users/me/fence"), run("run 2", 3, "/Users/me/pond")]
        see(runs[0], runs[1], now: at(4))
        see(runs[1], now: at(9))
        XCTAssertEqual(history.all(of: runs[1], on: host([])), [Turn(start: at(0), projects: ["fence", "pond"])])
    }

    func testATurnThatEndedWhileTheMacSlept() {
        see(session(.running, since: at(0)), now: at(1))
        let idle = IdleAgent(id: session(.running, since: at(0)).id, name: "atlas", source: .local, lastActive: at(40))
        var h = host([])
        h.idle = [idle]
        history.update([h], now: at(400))
        XCTAssertEqual(history.worked(idle.session, on: h), 40 * 60)
    }

    /// Multica tells of a run only for a while, and then when its agent worked last.
    func testARunThatEndedWhileTheMacSlept() {
        func see(lastActive: Double, now minutes: Double) {
            var h = host([])
            h.idle = [IdleAgent(id: "agent", name: "Garden", source: .multica, lastActive: at(lastActive))]
            history.update([h], now: at(minutes))
        }
        let run = titled(session(.running, since: at(0), id: "run 1", source: .multica), "Fix the clock")
        self.see(run, now: at(1))
        see(lastActive: 40, now: 400)
        XCTAssertEqual(past(run), [Turn(start: at(0), end: at(40), title: "Fix the clock")])
        self.see(titled(session(.running, since: at(500), id: "run 2", source: .multica), "Paint the fence"), now: at(501))
        see(lastActive: 40, now: 510)
        XCTAssertEqual(past(run).last, Turn(start: at(500), end: at(510), title: "Paint the fence"), "its end isn't told yet")
    }

    func testClaudeProjectsStayInMemory() {
        see(session(.running, since: at(0), source: .claudeProjects), now: at(1))
        let done = session(.done, since: at(5), source: .claudeProjects)
        see(done, now: at(6))
        XCTAssertEqual(past(done), [Turn(start: at(1), end: at(5))])
        // The date of its last reply is from long before it asked.
        see(session(.needsYou, since: at(-90), source: .claudeProjects), now: at(6))
        see(done, now: at(8))
        XCTAssertEqual(history.waits(of: done, on: host([])), [Turn(start: at(6), end: at(8))])
        var ran = done
        ran.local = AgentSession(id: "tool", tool: .claudeCode, cwd: "/tmp", project: "tmp", status: .idle, since: at(5), lastReply: "It ticks.")
        see(ran, now: at(9))
        XCTAssertEqual(past(done).last?.said, "It ticks.")
        XCTAssertEqual(history.finished, AgentHistory())
        see(session(.running, since: at(7), id: "b"), now: at(8))
        history.forget(.claudeProjects)
        XCTAssertEqual(history.gone(besides: []).map(\.agent.ids), [["b"]], "turned off")
        see(session(.done, since: at(9), id: "b"), session(.running, since: at(9), id: "\(CopilotCloud.hostId):t1", source: .copilotCloud), now: at(10))
        XCTAssertEqual(history.gone(besides: []).count, 2)
        history.forget(.copilotCloud)
        XCTAssertEqual(history.gone(besides: []).map(\.agent.ids), [["b"]], "turned off")
    }
}
