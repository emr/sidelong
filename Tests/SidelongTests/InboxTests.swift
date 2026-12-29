import XCTest
@testable import Sidelong

/// What waits for the user, of made-up agents: questions that come back, and results that stay until they're put away.
final class InboxTests: XCTestCase {
    private let start = utc("2026-01-02T12:00:00Z")
    private let alerts = ClaudeCloud.Waits()
    private var inbox = Inbox()
    private var lastSeen = LastSeen()

    private func session(_ id: String, _ state: RuntimeSession.State, _ minutes: Double = 0, source: RuntimeSession.Source = .local, isRead: Bool = false,
                         isFailed: Bool = false) -> RuntimeSession {
        RuntimeSession(id: id, source: source, agent: "atlas", title: id, state: state, since: start + minutes * 60, said: "Done with \(id).", folder: nil,
                       isRead: isRead, isFailed: isFailed)
    }

    private func mac(_ sessions: [RuntimeSession], idle: [IdleAgent] = []) -> [RuntimeHost] {
        [RuntimeHost(id: "mac", name: "Mac", os: .mac, isCurrent: true, isOnline: true, sessions: sessions, idle: idle)]
    }

    /// The rows are made, some minutes after the start. Each turn took ten minutes, or what's said. `looked`: when this Mac's
    /// sessions were read, if that wasn't now.
    private func see(_ hosts: [RuntimeHost], at minutes: Double, isComplete: Bool = true, looked: Double? = nil, worked: TimeInterval? = 600,
                     read: [String: Date] = [:]) {
        inbox.update(hosts, last: lastSeen, projects: alerts, isComplete: isComplete, looked: looked.map { start + $0 * 60 },
                     now: start + minutes * 60) { _, _ in worked }
        lastSeen.update(hosts, read: read, now: start + minutes * 60) { _, _ in worked }
    }

    private var ids: [String] { inbox.sorted.map(\.id) }

    // MARK: Questions

    func testWhatWasPutOffComesBackLaterEachTime() {
        let asks = session("a", .needsYou)
        func isSeen(_ minutes: Double) -> Bool { inbox.isSeen(asks, projects: alerts, now: start + minutes * 60) }
        XCTAssertFalse(isSeen(1))
        inbox.putOff(asks, projects: alerts, now: start + 60)
        XCTAssertTrue(isSeen(60))
        XCTAssertEqual(inbox.due(now: start + 60 * 60), [])
        XCTAssertFalse(isSeen(61), "after an hour")
        XCTAssertEqual(inbox.due(now: start + 61 * 60).count, 1)
        inbox.putOff(asks, projects: alerts, now: start + 70 * 60)
        XCTAssertTrue(isSeen(70 + 119))
        XCTAssertFalse(isSeen(70 + 120), "after two more")
        see(mac([session("a", .running, 200)]), at: 200)
        see(mac([session("a", .needsYou, 210)]), at: 210)
        XCTAssertFalse(inbox.isSeen(session("a", .needsYou, 210), projects: alerts, now: start + 211 * 60), "the next question")
        inbox.putOff(session("a", .needsYou, 210), projects: alerts, now: start + 211 * 60)
        XCTAssertFalse(inbox.isSeen(session("a", .needsYou, 210), projects: alerts, now: start + 272 * 60), "it starts with an hour again")
    }

    /// It's announced again when it's back.
    func testWhatWasPutOffIsNewsAgain() {
        let asks = session("a", .needsYou)
        inbox.putOff(asks, projects: alerts, now: start + 60)
        XCTAssertNil(inbox.cameBack(asks, now: start + 60 * 60))
        XCTAssertEqual(inbox.cameBack(asks, now: start + 90 * 60), start + 61 * 60)
        inbox.putOff(asks, projects: alerts, now: start + 90 * 60)
        XCTAssertNil(inbox.cameBack(asks, now: start + 120 * 60))
        XCTAssertEqual(inbox.cameBack(asks, now: start + 300 * 60), start + 210 * 60)
        inbox.putOff(asks, wasOpened: true, projects: alerts, now: start + 300 * 60)
        XCTAssertNil(inbox.cameBack(asks, now: start + 24 * 3600), "the user opened it, so they know where it is")
        XCTAssertNil(inbox.cameBack(session("b", .needsYou), now: start + 24 * 3600))
    }

    func testWhatWasReadElsewhereStaysAway() {
        let read = session("a", .needsYou, source: .claudeProjects, isRead: true)
        XCTAssertTrue(inbox.isSeen(read, projects: alerts, now: start + 20 * 3600))
    }

    // MARK: Results

    func testAResultStaysUntilItIsPutAway() {
        see(mac([session("a", .running), session("b", .done, 1)]), at: 1)
        XCTAssertEqual(ids, ["b"])
        XCTAssertTrue(inbox.isNews(session("b", .done, 1)))
        see(mac([session("a", .done, 5)], idle: [IdleAgent(id: "b", name: "atlas", source: .local, lastActive: start + 60)]), at: 100)
        XCTAssertEqual(ids, ["a", "b"], "also when its source no longer calls it new")
        inbox.putAway(session("b", .done, 1))
        see(mac([session("a", .done, 5), session("b", .done, 1)]), at: 101)
        XCTAssertEqual(ids, ["a"])
        XCTAssertFalse(inbox.isNews(session("b", .done, 1)))
        see(mac([session("a", .done, 5), session("b", .running, 101)]), at: 102)
        see(mac([session("a", .done, 5), session("b", .done, 110)]), at: 110)
        XCTAssertEqual(ids, ["b", "a"], "it finished something again")
        see(mac([session("a", .done, 5), session("b", .running, 112)]), at: 112)
        XCTAssertEqual(ids, ["a"], "it goes on, so someone has seen to it")
        see(mac([session("a", .done, 5)]), at: 14 * 60 + 4)
        XCTAssertEqual(ids, ["a"], "over a night")
        see(mac([session("a", .done, 5)]), at: 14 * 60 + 5)
        XCTAssertEqual(ids, [])
    }

    func testAClosedSessionHasNoResult() {
        func done(_ pid: Int32?) -> RuntimeSession {
            var s = session("a", .done, 1)
            s.local = AgentSession(id: "a", tool: .codex, pid: pid, cwd: "", project: "", status: .idle)
            return s
        }
        see(mac([done(7)]), at: 1)
        see(mac([]), at: 2, isComplete: false)
        XCTAssertEqual(ids, ["a"], "not everything has been read yet")
        see([], at: 3)
        XCTAssertEqual(ids, ["a"])
        // One look can miss it, such as while its tool writes the file. The rows can be made several times from that.
        see(mac([]), at: 4)
        see(mac([]), at: 4.5, looked: 4)
        XCTAssertEqual(ids, ["a"])
        XCTAssertFalse(inbox.hasGone(looked: start + 4 * 60))
        XCTAssertTrue(inbox.hasGone(looked: start + 4 * 60 + 3))
        see(mac([done(7)]), at: 4.6)
        see(mac([]), at: 4.7)
        XCTAssertEqual(ids, ["a"], "it was there again in between")
        see(mac([]), at: 4.8)
        XCTAssertEqual(ids, [])
        lastSeen = LastSeen()
        see(mac([done(nil)]), at: 5)
        see(mac([]), at: 35)
        XCTAssertEqual(ids, ["a"], "one in an app isn't listed for long, whoever closes it")
        inbox = Inbox()
        see(mac([session("run", .done, 1, source: .multica)]), at: 5)
        see(mac([]), at: 60)
        XCTAssertEqual(ids, ["run"], "Multica tells of a run only for a while")
        XCTAssertEqual(inbox.results.first?.isThere, true)
    }

    func testAShortTurnIsNoNews() {
        see(mac([session("a", .done, 1)]), at: 1, worked: 40)
        XCTAssertEqual(ids, [])
        see(mac([session("f", .done, 2, isFailed: true), session("b", .done, 2)]), at: 2, worked: 40)
        XCTAssertEqual(ids, ["f"], "an error is")
        inbox = Inbox()
        see(mac([session("c", .done, 1), session("d", .done, 3, isFailed: true), session("e", .done, 4)]), at: 4, worked: nil)
        XCTAssertEqual(ids, ["d", "e", "c"], "what failed first, then the latest")
    }

    func testWhatTheUserStoppedIsNoNews() {
        // They pressed Esc.
        var local = AgentSession(id: "a", tool: .claudeCode, cwd: "", project: "", status: .idle)
        local.lastEvent = .interrupted
        var stopped = session("a", .done, 5)
        stopped.local = local
        see(mac([stopped]), at: 5)
        XCTAssertEqual(ids, [])
        // They opened a dialog of a session that was done, and closed it again.
        see(mac([session("b", .done, 1)]), at: 5)
        XCTAssertEqual(ids, ["b"])
        see(mac([session("b", .needsYou, 6)]), at: 6)
        see(mac([session("b", .done, 6.5)]), at: 7, worked: nil)
        see(mac([session("b", .done, 6.5)]), at: 8, worked: nil)
        XCTAssertEqual(ids, [])
        // It did as they answered, and is done.
        see(mac([session("b", .needsYou, 10)]), at: 10)
        see(mac([session("b", .done, 20)]), at: 20)
        XCTAssertEqual(ids, ["b"])
    }

    func testWhatHappenedBetweenTwoLooks() {
        see(mac([session("a", .done, 0)]), at: 1)
        inbox.putAway(session("a", .done, 0))
        see(mac([session("a", .done, 1.6)]), at: 1.8, worked: nil)
        XCTAssertEqual(ids, [], "a dialog, or an answer that took seconds")
        see(mac([session("a", .done, 1.6)]), at: 2, worked: nil)
        XCTAssertEqual(ids, [])
        // The Mac sleeps.
        see(mac([], idle: [IdleAgent(id: "a", name: "atlas", source: .local, lastActive: start + 200 * 60), IdleAgent(id: "old", name: "atlas", source: .local, lastActive: start + 200 * 60)]),
            at: 400, worked: nil)
        XCTAssertEqual(ids, ["a"], "of the other one nobody knows whether the user has seen it")
        // It asked before the Mac slept, and the user answered on their phone. When the Mac wakes, the rows are made before anything is read.
        for (asked, end) in [("b", 440.0), ("c", 450)] {
            let source: RuntimeSession.Source = asked == "b" ? .orca : .claudeProjects
            see(mac([session(asked, .needsYou, 401, source: source)]), at: 401, read: [asked: start + 401 * 60])
            see(mac([session(asked, .needsYou, 401, source: source)]), at: 499, read: [asked: start + 401 * 60])
            see(mac([session(asked, .done, end, source: source)]), at: 500, worked: nil)
        }
        XCTAssertEqual(ids, ["c", "b", "a"])
    }

    func testWhatIsNoNewsStaysSo() throws {
        see(mac([session("a", .done, 0)]), at: 1)
        inbox.putAway(session("a", .done, 0))
        see(mac([session("a", .done, 1.6)]), at: 1.8, worked: nil)
        inbox = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(inbox.kept))
        lastSeen = LastSeen()
        see(mac([session("a", .done, 1.6)]), at: 3, worked: nil)
        XCTAssertEqual(ids, [], "after a restart")
    }

    func testAThreadInTheTerminalOfThisMac() {
        func thread(_ end: Double, isLocal: Bool = true) -> RuntimeSession {
            var s = session("t", .done, end, source: .claudeProjects)
            s.local = AgentSession(id: "l", tool: .claudeCode, pid: 7, cwd: "", project: "", status: .idle, since: isLocal ? s.since : start, lastActivity: s.since)
            return s
        }
        see(mac([thread(5)]), at: 6)
        XCTAssertEqual(ids, ["t"])
        inbox.putAway(thread(5))
        see(mac([thread(6.5)]), at: 6.6, worked: nil)
        XCTAssertEqual(ids, [], "an answer that took seconds")
        see(mac([thread(7, isLocal: false)]), at: 7.5, worked: nil)
        XCTAssertEqual(ids, ["t"], "in the cloud, it waits to be read")
    }

    func testATurnThatLeftACommandRunning() {
        see(mac([session("a", .running), session("b", .running)]), at: 1)
        see(mac([session("a", .background, 40), session("b", .background, 40)]), at: 40)
        XCTAssertEqual(ids, [])
        // The command stops, or it wakes the agent for a last word.
        see(mac([session("a", .done, 60), session("b", .running, 60)]), at: 60, worked: nil)
        see(mac([session("a", .done, 60), session("b", .done, 60.2)]), at: 60.5, worked: 10)
        XCTAssertEqual(ids, ["b", "a"])
        see(mac([session("c", .running)]), at: 61)
        see(mac([session("c", .background, 62)]), at: 62, worked: 10)
        see(mac([session("c", .done, 70)]), at: 70, worked: nil)
        XCTAssertFalse(ids.contains("c"), "a short one")
        // The user asked something else meanwhile.
        var asked = session("d", .running, 80)
        asked.local = AgentSession(id: "d", tool: .claudeCode, pid: 7, cwd: "", project: "", status: .busy, lastEvent: .prompt)
        see(mac([session("d", .background, 79)]), at: 79)
        see(mac([asked]), at: 80)
        see(mac([session("d", .background, 80.1)]), at: 81, worked: 5)
        see(mac([session("d", .done, 90)]), at: 90, worked: nil)
        XCTAssertFalse(ids.contains("d"))
        // So quick that nobody saw it work on that.
        func said(_ prompt: String, _ state: RuntimeSession.State, _ end: Double) -> RuntimeSession {
            var s = session("q", state, end)
            s.local = AgentSession(id: "q", tool: .claudeCode, pid: 7, cwd: "", project: "", status: .shell, lastEvent: .text, lastPrompt: prompt)
            return s
        }
        see(mac([said("Build it", .background, 81)]), at: 81)
        see(mac([said("Thanks", .running, 82)]), at: 82)
        see(mac([said("Thanks", .background, 82.1)]), at: 82.2, worked: 5)
        see(mac([said("Thanks", .done, 90)]), at: 90, worked: nil)
        XCTAssertFalse(ids.contains("q"))
        see(mac([said("Build it", .background, 90.5)]), at: 90.5)
        see(mac([said("Build it", .running, 91)]), at: 91)
        see(mac([said("Build it", .done, 91.1)]), at: 91.1, worked: 5)
        XCTAssertTrue(ids.contains("q"), "the command woke it")
        // The Mac sleeps while the command wakes the agent of another computer.
        see(mac([session("e", .background, 91)]), at: 91, worked: 10)
        var woken = session("e", .done, 300)
        woken.local = AgentSession(id: "e", tool: .claudeCode, cwd: "", project: "", status: .idle, since: woken.since, lastActivity: woken.since)
        see(mac([woken]), at: 500, worked: nil)
        XCTAssertTrue(ids.contains("e"))
    }

    func testAfterALongSleep() {
        see(mac([session("a", .running)]), at: 0)
        see(mac([]), at: 870)      // its computer hasn't told yet
        see(mac([], idle: [IdleAgent(id: "a", name: "atlas", source: .local, lastActive: start + 540 * 60)]), at: 871, worked: nil)
        XCTAssertEqual(ids, ["a"])
    }

    func testTheRunsOfAMulticaAgent() {
        func run(_ id: String, _ state: RuntimeSession.State, _ minutes: Double, key: String? = nil, title: String? = "Hello") -> RuntimeSession {
            RuntimeSession(id: id, source: .multica, agent: "Planner", key: key, title: title, state: state, since: start + minutes * 60, folder: nil)
        }
        see(mac([run("chat", .done, 1), run("issue", .done, 1, key: "ABC-1"), run("unknown", .done, 1, title: nil)]), at: 1)
        XCTAssertEqual(Set(ids), ["chat", "issue", "unknown"])
        see(mac([run("chat 2", .running, 2)]), at: 2)
        XCTAssertEqual(Set(ids), ["issue", "unknown"], "the user has read what it said before")
        see(mac([run("chat 2", .done, 5), run("chat 3", .done, 9), run("issue 2", .done, 9, key: "ABC-2")]), at: 10)
        XCTAssertEqual(Set(ids), ["issue", "unknown", "chat 3", "issue 2"])
    }

    func testASessionThatWasOnlyOpenedHasNoResult() {
        var opened = session("a", .done, 5)
        opened.local = AgentSession(id: "a", tool: .claudeCode, pid: 7, cwd: "", project: "", started: start + 5 * 60, status: .idle, lastActivity: start - 3600)
        see(mac([opened]), at: 5, worked: nil)
        XCTAssertEqual(ids, [], "what it goes on with is from before")
        opened.local?.lastActivity = start + 5 * 60 + 90
        opened.since = start + 5 * 60 + 90
        lastSeen = LastSeen()
        see(mac([opened]), at: 7, worked: nil)
        XCTAssertEqual(ids, ["a"])
        // Another computer doesn't tell when it was opened.
        for (id, said) in [("b", start - 3600), ("c", nil), ("d", start + 8 * 60 - 2)] as [(String, Date?)] {
            var other = session(id, .done, 8)
            other.local = AgentSession(id: id, tool: .claudeCode, cwd: "", project: "", status: .idle, since: other.since, lastActivity: said)
            see(mac([opened, other]), at: 9, worked: nil)
        }
        XCTAssertEqual(Set(ids), ["a", "d"])
    }

    func testAnErrorWhileAServerStillRuns() {
        see(mac([session("a", .running)]), at: 1)
        see(mac([session("a", .background, 2, isFailed: true), session("b", .background, 2)]), at: 2)
        XCTAssertEqual(ids, ["a"])
        XCTAssertEqual(inbox.results.first?.session.state, .done)
        XCTAssertTrue(inbox.isNews(session("a", .background, 2, isFailed: true)))
        XCTAssertFalse(inbox.isNews(session("b", .background, 2)))
        inbox.putAway(session("a", .background, 2, isFailed: true))
        see(mac([session("a", .background, 2, isFailed: true)]), at: 3)
        XCTAssertEqual(ids, [])
    }

    func testASessionThatGoesOnUnderItsToolsId() {
        func orca(_ id: String, _ state: RuntimeSession.State) -> RuntimeSession {
            var s = session(id, state, 1, source: id == "chat" ? .orca : .local)
            s.local = AgentSession(id: "claude-code:7", tool: .claudeCode, pid: 7, cwd: "", project: "", status: .idle)
            return s
        }
        see(mac([orca("claude-code:7", .done)]), at: 1)
        see(mac([orca("chat", .done)]), at: 2)
        XCTAssertEqual(ids, ["chat"], "once Orca has been read")
        inbox.putAway(orca("chat", .done))
        see(mac([orca("claude-code:7", .done)]), at: 3)
        XCTAssertEqual(ids, [], "Orca has quit")
        inbox.putOff(orca("chat", .needsYou), projects: alerts, now: start + 4 * 60)
        XCTAssertFalse(inbox.isSeen(orca("claude-code:7", .needsYou), projects: alerts, now: start + 65 * 60), "it comes back all the same")
    }

    func testAThreadThatWasReadHasNoResult() {
        var cloud = RuntimeHost(id: ClaudeCloud.hostId, name: "Claude cloud", isCloud: true, isOnline: true)
        cloud.sessions = [session("t", .done, 1, source: .claudeProjects), session("u", .done, 1, source: .claudeProjects), session("v", .done, 1, source: .claudeProjects)]
        see([cloud], at: 2)
        XCTAssertEqual(Set(ids), ["t", "u", "v"])
        cloud.sessions = [session("t", .done, 1, source: .claudeProjects, isRead: true)]
        cloud.idle = [IdleAgent(id: "u", name: "atlas", source: .claudeProjects, lastActive: start + 60, isRead: true)]
        see([cloud], at: 40)
        XCTAssertEqual(ids, [], "and v was resolved")
    }

    func testATaskOfCopilotsCloud() throws {
        func row(_ state: CopilotCloud.Task.State, _ minutes: Double, at now: Double) -> [RuntimeHost] {
            [CopilotCloud.row([.init(id: "t", title: "Water it", repository: "atlas-web", state: state, started: nil, updated: start + minutes * 60,
                                     url: URL(string: "https://github.com/me/atlas-web/tasks/t"))], now: start + now * 60)!]
        }
        let id = "copilot-cloud:t"
        see(row(.working, 0, at: 1), at: 1)
        see(row(.done, 1.5, at: 2), at: 2, worked: 30)
        XCTAssertEqual(ids, [id], "nobody waited for it, however short it was")
        inbox = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(inbox.kept))
        see(row(.done, 1.5, at: 40), at: 40)
        XCTAssertEqual(ids, [id], "over a restart too")
        XCTAssertEqual(inbox.results.first?.session.url?.path, "/me/atlas-web/tasks/t", "and it can be opened")
        // Its list was read five minutes before the dashboard was made, and the task went on in between.
        inbox.putAway(try XCTUnwrap(inbox.results.first).session)
        see(row(.done, 1.5, at: 50), at: 50, read: [id: start + 45 * 60])
        see(row(.done, 48, at: 50.1), at: 50.1, read: [id: start + 50 * 60])
        XCTAssertEqual(ids, [id])
        // Another cloud that has been read says nothing about it.
        see([RuntimeHost(id: ClaudeCloud.hostId, name: "", isCloud: true, isOnline: true)], at: 51)
        XCTAssertEqual(ids, [id])
        see([RuntimeHost(id: CopilotCloud.hostId, name: "", isCloud: true, isOnline: true)], at: 52)
        XCTAssertEqual(ids, [], "archived")
        see(row(.working, 60, at: 60), at: 60)
        see(row(.stopped, 70, at: 70), at: 70)
        XCTAssertEqual(ids, [], "the user stopped it")
        see(row(.done, 80, at: 80), at: 80)
        XCTAssertEqual(ids, [id])
        see(row(.working, 90, at: 90), at: 90)
        see(row(.failed, 91, at: 130), at: 130)
        XCTAssertEqual(ids, [id])
        XCTAssertEqual(inbox.results.first?.session.isFailed, true, "also when it's seen late")
        XCTAssertEqual(inbox.results.first?.session.activity, "Stopped with an error")
        inbox.forget(.copilotCloud)
        XCTAssertEqual(inbox, Inbox(), "turned off")
    }

    // MARK: What was swiped away

    private func swipes(_ sessions: [RuntimeSession] = [], at minutes: Double) -> Int {
        inbox.swipes(sessions, projects: alerts, now: start + minutes * 60).count
    }

    private func bringBack(_ sessions: [RuntimeSession] = [], at minutes: Double) {
        inbox.bringBack(sessions, projects: alerts, now: start + minutes * 60)
    }

    private func wasBroughtBack(_ id: String, _ minutes: Double) -> Bool { inbox.wasBroughtBack([id], since: start + minutes * 60) }

    private func restart() throws {
        inbox = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(inbox.kept))
        lastSeen = LastSeen()
    }

    private func hide(_ ids: String..., at minutes: Double) {
        for id in ids { inbox.hide(session(id, .done, 1), now: start + minutes * 60) }
    }

    func testResultsThatWereSwipedAwayComeBack() {
        let done = ["a", "b", "c", "d"].map { session($0, .done, 1) }
        see(mac(done), at: 1)
        XCTAssertEqual(swipes(at: 1), 0)
        hide("a", "b", at: 2)
        XCTAssertEqual(swipes(at: 2), 1, "they were on one card")
        hide("c", at: 3)
        inbox.putAway(session("d", .done, 1))
        see(mac(done), at: 4)
        XCTAssertEqual(ids, [])
        XCTAssertEqual(swipes(at: 4), 2, "the user opened d")
        bringBack(at: 5)
        XCTAssertEqual(swipes(at: 5), 0)
        see(mac(done), at: 6)
        XCTAssertEqual(ids, ["c", "b", "a"])
        XCTAssertEqual(inbox.results.first?.session.lastWords, "Done with a.")
        hide("a", at: 7)
        XCTAssertEqual(ids, ["c", "b"], "and can go again")
        hide("a", at: 8)
        XCTAssertEqual(swipes(at: 8), 1, "it was gone already")
    }

    func testWhatNoLongerComesBack() {
        let done = ["works", "asks", "opened", "read", "again", "closed", "old"].map { id in
            var s = session(id, .done, 1)
            if id == "closed" { s.local = AgentSession(id: id, tool: .codex, pid: 7, cwd: "", project: "", status: .idle) }
            return s
        }
        see(mac(done), at: 1)
        for (i, s) in done.enumerated() { hide(s.id, at: 2 + Double(i)) }
        XCTAssertEqual(swipes(at: 9), 7)
        see(mac([session("works", .running, 10), session("asks", .needsYou, 10)] + done[2...]), at: 10)
        XCTAssertEqual(swipes(at: 10), 5)
        inbox.putAway(done[2])
        XCTAssertEqual(swipes(at: 10), 4)
        see(mac([session("read", .done, 1, isRead: true), session("again", .done, 11)] + done[5...]), at: 11)
        XCTAssertEqual(swipes(at: 11), 2)
        XCTAssertEqual(ids, ["again"], "the next result")
        for minute in [12, 12.1] { see(mac([session("again", .done, 11), session("old", .done, 1)]), at: minute) }
        XCTAssertEqual(swipes(at: 12.1), 1)
        see(mac([]), at: 14 * 60 + 1)
        XCTAssertEqual(swipes(at: 14 * 60 + 1), 0)
        bringBack(at: 14 * 60 + 1)
        XCTAssertEqual(ids, ["again"])
    }

    func testAnEarlierRunDoesNotComeBack() {
        func run(_ id: String, _ minutes: Double) -> RuntimeSession {
            RuntimeSession(id: id, source: .multica, agent: "Planner", key: "ABC-1", title: "Plan", state: .done, since: start + minutes * 60, folder: nil)
        }
        see(mac([run("1", 1)]), at: 1)
        inbox.hide(run("1", 1), now: start + 120)
        see(mac([run("1", 1), run("2", 5)]), at: 5)
        XCTAssertEqual(ids, ["2"])
        XCTAssertEqual(swipes(at: 5), 0)
    }

    func testQuestionsThatWerePutOffComeBack() {
        let asks = ["a", "b", "opened", "new"].map { session($0, .needsYou) }, read = session("read", .needsYou, source: .claudeProjects, isRead: true)
        func isSeen(_ minutes: Double) -> [Bool] { asks.map { inbox.isSeen($0, projects: alerts, now: start + minutes * 60) } }
        see(mac(asks + [read]), at: 1)
        for s in asks.prefix(2) { inbox.putOff(s, projects: alerts, now: start + 60) }
        inbox.putOff(asks[2], wasOpened: true, projects: alerts, now: start + 120)
        inbox.putOff(read, projects: alerts, now: start + 180)
        see(mac(asks + [read]), at: 4)
        XCTAssertEqual(swipes(asks + [read], at: 4), 1)
        XCTAssertEqual(swipes(at: 4), 0, "their computer can't be reached")
        XCTAssertEqual(isSeen(4), [true, true, true, false])
        XCTAssertEqual(swipes(asks, at: 61), 0, "they're back")
        bringBack(asks + [read], at: 5)
        see(mac(asks + [read]), at: 6)
        XCTAssertEqual(isSeen(6), [false, false, true, false])
        XCTAssertEqual(swipes(asks + [read], at: 6), 0)
        inbox.putOff(asks[0], projects: alerts, now: start + 70 * 60)
        XCTAssertEqual(isSeen(129), [true, false, false, false])
        XCTAssertEqual(isSeen(130), [false, false, false, false], "it waits for an hour again")
    }

    func testWhatWasSwipedAwayIsKeptOverARestart() throws {
        var cloud = RuntimeHost(id: ClaudeCloud.hostId, name: "Claude cloud", isCloud: true, isOnline: true)
        cloud.sessions = [session("secret", .done, 1, source: .claudeProjects)]
        let asks = session("b", .needsYou)
        see(mac([session("a", .done, 1), asks]) + [cloud], at: 1)
        hide("a", at: 2)
        inbox.hide(cloud.sessions[0], now: start + 3 * 60)
        inbox.putOff(asks, projects: alerts, now: start + 4 * 60)
        XCTAssertEqual(swipes([asks], at: 5), 3)
        let data = try JSONEncoder().encode(inbox.kept)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret"), "nothing of Claude Projects is written down")
        try restart()
        see(mac([session("a", .done, 1), asks]), at: 5)
        XCTAssertEqual(ids, [])
        XCTAssertEqual(swipes([asks], at: 5), 2)
        bringBack([asks], at: 5)
        XCTAssertEqual(ids, ["a"])
        XCTAssertFalse(inbox.isSeen(asks, projects: alerts, now: start + 5 * 60))
        inbox.forget(.local)
        XCTAssertEqual(inbox, Inbox())
    }

    /// Its line has Orca's id and the tool's, and only the first is known after a restart.
    func testASessionWithTwoIdsComesBackAfterARestart() throws {
        var orca = session("chat", .done, 1, source: .orca)
        orca.local = AgentSession(id: "claude-code:7", tool: .claudeCode, pid: 7, cwd: "", project: "", status: .idle)
        see(mac([orca]), at: 1)
        inbox.hide(orca, now: start + 120)
        try restart()
        see(mac([orca]), at: 5)
        bringBack(at: 6)
        XCTAssertEqual(inbox.results.first?.session.local?.pid, 7, "it can be opened right away")
        see(mac([orca]), at: 7)
        XCTAssertEqual(ids, ["chat"])
        // Orca has quit, so the session goes on under its own id.
        inbox.hide(orca, now: start + 8 * 60)
        try restart()
        see(mac([session("claude-code:7", .running, 9)]), at: 9)
        XCTAssertEqual(swipes(at: 9), 0)
    }

    func testASessionThatGoesOnWithoutOrcaIsNotThereTwice() throws {
        var orca = session("chat", .done, 1, source: .orca)
        orca.local = AgentSession(id: "claude-code:7", tool: .claudeCode, pid: 7, cwd: "", project: "", status: .idle)
        see(mac([orca]), at: 1)
        inbox.hide(orca, now: start + 120)
        try restart()
        // The tool has a time of its own, and is read before Orca.
        see(mac([session("claude-code:7", .done, 1.01)]), at: 2.5)
        XCTAssertEqual(ids, [])
        XCTAssertEqual(swipes(at: 2.5), 1)
        see(mac([orca]), at: 3)
        see(mac([session("claude-code:7", .done, 1.01)]), at: 4)
        bringBack(at: 5)
        XCTAssertEqual(ids, ["chat"])
        see(mac([session("claude-code:7", .running, 6)]), at: 6)
        XCTAssertEqual(ids, [])
        see(mac([session("claude-code:7", .done, 9)]), at: 9)
        XCTAssertEqual(ids, ["claude-code:7"])
    }

    func testASessionThatIsReadWithoutOrcaIsKnown() throws {
        let local = AgentSession(id: "claude-code:7", tool: .claudeCode, pid: 7, cwd: "", project: "", status: .idle)
        var orca = session("chat", .done, 1, source: .orca)
        orca.local = local
        see(mac([orca]), at: 1)
        inbox.hide(orca, now: start + 120)
        try restart()
        see(mac([], idle: [IdleAgent(id: local.id, name: "atlas", source: .local, lastActive: start + 63, local: local)]), at: 60)
        bringBack(at: 61)
        XCTAssertEqual(inbox.results.first?.session.local?.pid, 7)
        see(mac([session("claude-code:7", .running, 62)]), at: 62)
        XCTAssertEqual(ids, [])
    }

    /// It finished before Claude Projects told of its thread, such as while the login had expired.
    func testAHiddenResultDoesNotKeepTheIdOfItsThread() throws {
        let local = AgentSession(id: "claude-code:7", tool: .claudeCode, pid: 7, cwd: "", project: "", status: .idle)
        var mine = session("claude-code:7", .done, 1), thread = session("secret", .done, 1, source: .claudeProjects)
        (mine.local, thread.local) = (local, local)
        see(mac([mine]), at: 1)
        inbox.hide(mine, now: start + 120)
        see(mac([thread]), at: 3)
        XCTAssertEqual(swipes(at: 3), 1)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(inbox.kept), as: UTF8.self).contains("secret"))
        thread.state = .running
        see(mac([thread]), at: 4)
        XCTAssertEqual(swipes(at: 4), 0, "it's still known by the tool's id")
    }

    func testWhatWasBroughtBackIsNoNews() {
        // The other computer's clock is ahead.
        let done = session("done", .done, 20), asks = session("asks", .needsYou, 2)
        see(mac([done, asks]), at: 1)
        XCTAssertFalse(wasBroughtBack("done", 20))
        inbox.hide(done, now: start + 120)
        inbox.putOff(asks, projects: alerts, now: start + 120)
        bringBack([done, asks], at: 10)
        see(mac([done, asks]), at: 11)
        XCTAssertTrue(wasBroughtBack("done", 20))
        XCTAssertTrue(wasBroughtBack("asks", 2))
        XCTAssertTrue(inbox.wasBroughtBack(["asks"], since: nil))
        XCTAssertFalse(wasBroughtBack("asks", 9), "asked before the button was pressed, but Sidelong only hears of it now")
        XCTAssertFalse(wasBroughtBack("other", 1))
        see(mac([done, session("asks", .running, 12)]), at: 12)
        XCTAssertFalse(inbox.wasBroughtBack(["asks"], since: nil), "it went on, so what it asks next is new")
        XCTAssertTrue(wasBroughtBack("done", 20))
    }

    // MARK: Kept

    func testWhatIsKeptOverARestart() throws {
        var cloud = RuntimeHost(id: ClaudeCloud.hostId, name: "Claude cloud", isCloud: true, isOnline: true)
        cloud.sessions = [session("secret", .done, 1, source: .claudeProjects), session("asks", .needsYou, 1, source: .claudeProjects)]
        see(mac([session("a", .done, 1), session("b", .done, 2, isFailed: true), session("c", .needsYou)]) + [cloud], at: 3)
        inbox.putAway(session("a", .done, 1))
        inbox.putOff(session("c", .needsYou), projects: alerts, now: start + 3 * 60)
        inbox.putOff(session("asks", .needsYou, 1, source: .claudeProjects), projects: alerts, now: start + 3 * 60)
        let data = try JSONEncoder().encode(inbox.kept), text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("secret") || text.contains("asks") || text.contains("Claude Projects"), "nothing of Claude Projects is written down")
        inbox = try JSONDecoder().decode(Inbox.self, from: data)
        XCTAssertEqual(ids, ["b"])
        XCTAssertEqual(inbox.results.first?.session.title, "b")
        XCTAssertEqual(inbox.results.first?.session.lastWords, "Done with b.")
        XCTAssertEqual(inbox.results.first?.session.isFailed, true)
        XCTAssertTrue(inbox.isSeen(session("c", .needsYou), projects: alerts, now: start + 30 * 60))
        see(mac([session("a", .done, 1), session("b", .done, 2, isFailed: true), session("c", .needsYou)]), at: 4)
        XCTAssertEqual(ids, ["b"], "a stays put away")
    }

    func testAResultThatWasReadFromTheDiskCanBeOpened() throws {
        see(mac([session("a", .done, 1)]), at: 1)
        inbox = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(inbox.kept))
        XCTAssertNil(inbox.results.first?.session.local)
        let local = AgentSession(id: "a", tool: .claudeCode, pid: 7, cwd: "", project: "", status: .idle)
        see(mac([], idle: [IdleAgent(id: "a", name: "atlas", source: .local, lastActive: start + 60, local: local)]), at: 45)
        XCTAssertEqual(ids, ["a"])
        XCTAssertEqual(inbox.results.first?.session.local?.pid, 7)
    }

    /// An editor's server runs all its sessions: one that's no longer listed wasn't closed by the user.
    func testASessionOfASharedProcessIsntClosedWithIt() {
        func done(_ id: String, isShared: Bool) -> RuntimeSession {
            var s = session(id, .done, 1)
            s.local = AgentSession(id: id, tool: .codex, pid: 7, isShared: isShared, cwd: "", project: "", status: .idle)
            return s
        }
        see(mac([session("a", .running), session("b", .running)]), at: 0)
        see(mac([done("a", isShared: true), done("b", isShared: false)]), at: 1)
        XCTAssertEqual(ids.sorted(), ["a", "b"])
        see(mac([]), at: 40)
        see(mac([]), at: 40.1)
        XCTAssertEqual(ids, ["a"])
    }

    func testQuestionsOfLongAgoAreForgotten() {
        let old = session("old", .needsYou), new = session("new", .needsYou, 7 * 24 * 60)
        inbox.putOff(old, projects: alerts, now: start + 60)
        inbox.putOff(new, projects: alerts, now: start + 7 * 24 * 3600 + 60)
        let now = start + 7 * 24 * 3600 + 120, pruned = inbox.pruned(now: now)
        XCTAssertTrue(pruned.isSeen(new, projects: alerts, now: now))
        var empty = Inbox()
        empty.putOff(new, projects: alerts, now: start + 7 * 24 * 3600 + 60)
        XCTAssertEqual(pruned, empty)
    }
}
