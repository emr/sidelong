import XCTest
@testable import Sidelong

/// The turns of the last day, put together from what the sessions say while the app runs.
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
        see(now: at(24 * 60 + 9))
        XCTAssertEqual(past(session(.done, since: at(10))).count, 1)
        see(now: at(24 * 60 + 11))
        XCTAssertEqual(history, AgentHistory())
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

    func testClaudeProjectsStayInMemory() {
        see(session(.running, since: at(0), source: .claudeProjects), now: at(1))
        let done = session(.done, since: at(5), source: .claudeProjects)
        see(done, now: at(6))
        XCTAssertEqual(past(done), [Turn(start: at(1), end: at(5))])
        XCTAssertEqual(history.finished, AgentHistory())
        see(session(.running, since: at(7), id: "b"), now: at(8))
        history.forgetClaudeProjects()
        XCTAssertEqual(history.gone(besides: []).map(\.agent.ids), [["b"]], "turned off")
    }
}
