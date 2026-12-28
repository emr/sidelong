import XCTest
@testable import Sidelong

/// What the platforms' cards show, of made-up agents.
final class PlatformStatusTests: XCTestCase {
    private let now = utc("2026-01-02T12:00:00Z")
    private let mac = RuntimeHost(id: "mac", name: "Mac", os: .mac, isCurrent: true, isOnline: true)

    private func ago(_ minutes: Double) -> Date { now - minutes * 60 }

    private func session(_ id: String, _ source: RuntimeSession.Source, _ agent: String, _ state: RuntimeSession.State, _ minutes: Double = 5,
                         steps: RuntimeSession.Steps? = nil, isFailed: Bool = false, tool: AITool? = nil) -> RuntimeSession {
        RuntimeSession(id: id, source: source, agent: agent, title: id, state: state, since: ago(minutes), folder: nil,
                       local: tool.map { AgentSession(id: id, tool: $0, cwd: "/tmp/\(agent)", project: agent, status: .busy) }, isFailed: isFailed, steps: steps)
    }

    private func platforms(_ sessions: [RuntimeSession], idle: [IdleAgent] = [], seen: Set<String> = []) -> [PlatformStatus] {
        var host = mac
        (host.sessions, host.idle) = (sessions, idle)
        return PlatformStatus.all(on: [host], now: now) { seen.contains($0.id) }
    }

    func testEachPlatformHasItsOwn() {
        let all = platforms([session("1", .local, "atlas", .running, tool: .codex), session("2", .orca, "helper", .running), session("3", .local, "atlas", .running, tool: .claudeCode),
                             session("4", .multica, "Reviewer", .running, tool: .claudeCode), session("5", .claudeProjects, "Garden", .running)])
        XCTAssertEqual(all.map(\.platform.name), ["Claude Projects", "Multica", "Orca", "Claude Code", "Codex"])
        XCTAssertEqual(all.map { $0.items.map(\.id) }, [["5"], ["4"], ["2"], ["3"], ["1"]])
        XCTAssertEqual(Set(AgentPlatform.all.map(\.id)).count, AgentPlatform.all.count)
    }

    /// The ChatGPT app runs Codex, and has its threads in projects.
    func testChatGPT() {
        func thread(_ id: String, _ agent: String, _ state: RuntimeSession.State) -> RuntimeSession {
            let codex = AgentSession(id: id, tool: .codex, cwd: "/tmp/x", project: "x", group: agent, entrypoint: CodexTranscripts.chatGPT, status: .busy)
            return RuntimeSession(id: id, source: .local, agent: agent, title: id, state: state, since: ago(1), folder: nil, local: codex)
        }
        let all = platforms([thread("1", "Garden", .running), session("2", .local, "x", .running, tool: .codex), thread("3", "Garden", .needsYou), thread("4", "Atlas", .done)])
        XCTAssertEqual(all.map(\.platform.name), ["ChatGPT", "Codex"])
        XCTAssertEqual(all[0].groups.map(\.name), ["Atlas", "Garden"])
        XCTAssertEqual(all[0].groups.map { $0.items.map(\.id) }, [["4"], ["3", "1"]])
    }

    func testAToolThatOnlyAnotherComputerKnows() {
        let all = platforms([session("1", .local, "atlas", .running, tool: AITool(id: "new", name: "New Tool")), session("2", .local, "atlas", .running, tool: .codex)])
        XCTAssertEqual(all.map(\.platform.name), ["Codex", "New Tool"])
    }

    func testWhatOrcaStartedIsOrcas() {
        var s = session("1", .local, "atlas", .running, tool: .codex)
        s.launcher = .orca
        XCTAssertEqual(platforms([s]).map(\.platform), [.orca])
        let idle = IdleAgent(id: "2", name: "atlas", source: .local, launcher: .orca, lastActive: ago(60), local: s.local)
        XCTAssertEqual(platforms([], idle: [idle]).map(\.platform), [.orca])
    }

    func testTheMostUrgentKeepTheirOrder() {
        let states: [(String, RuntimeSession.State)] = [("a", .running), ("b", .done), ("c", .running), ("d", .needsYou), ("e", .running)]
        let groups = platforms(states.map { session($0.0, .orca, $0.0, $0.1) })[0].groups
        XCTAssertEqual(groups.mostUrgent(3).map(\.name), ["a", "c", "d"])
        XCTAssertEqual(groups.mostUrgent(9), groups)
    }

    func testThreadsAreGroupedByProject() {
        let garden = platforms([session("done", .claudeProjects, "Garden", .done), session("a", .claudeProjects, "Garden", .running, steps: .init(done: 1, total: 4)),
                                session("k", .claudeProjects, "Kitchen", .running), session("asks", .claudeProjects, "Garden", .needsYou),
                                session("b", .claudeProjects, "Garden", .running, 2, steps: .init(done: 5, total: 6)), session("c", .claudeProjects, "Garden", .running, 1, steps: .init(done: 0, total: 2))],
                               idle: [IdleAgent(id: "old", name: "Attic", source: .claudeProjects, lastActive: ago(300)),
                                      IdleAgent(id: "idle", name: "Garden", source: .claudeProjects, lastActive: ago(200)),
                                      IdleAgent(id: "newer", name: "Cellar", source: .claudeProjects, lastActive: ago(100)),
                                      IdleAgent(id: "too old", name: "Shed", source: .claudeProjects, lastActive: ago(25 * 60))])[0]
        XCTAssertEqual(garden.groups.map(\.name), ["Garden", "Kitchen", "Cellar", "Attic"], "at work by name, then the latest")
        XCTAssertEqual(garden.groups[0].items.map(\.id), ["asks", "c", "b", "a", "done", "idle"])
        XCTAssertEqual(garden.groups[0].steps, .init(done: 6, total: 12))
        XCTAssertNil(garden.groups[1].steps)
        XCTAssertEqual(garden.groups.map { $0.only?.id }, [nil, "k", "newer", "old"])
        XCTAssertEqual([garden.count(.running), garden.count(.needsYou), garden.count(.finished), garden.count(.idle)], [4, 1, 1, 3])
    }

    func testATeamKeepsItsIdleAgents() {
        let team = platforms([session("1", .multica, "Reviewer", .running), session("2", .multica, "Reviewer", .queued)],
                             idle: [IdleAgent(id: "p", name: "Planner", source: .multica, lastActive: nil), IdleAgent(id: "o", name: "bot", source: .orca, lastActive: nil)])
        XCTAssertEqual(team.map(\.id), ["multica"])
        XCTAssertEqual(team[0].groups.map { $0.items.map(\.mark) }, [[.running, .queued], [.idle]])
    }

    func testSessionsOfAToolAreNotGrouped() {
        let code = platforms([session("1", .local, "atlas", .running, tool: .claudeCode), session("2", .local, "atlas", .done, tool: .claudeCode)])[0]
        XCTAssertEqual(code.groups.map(\.id), ["1", "2"])
    }

    func testWhatACardIsAbout() {
        func kind(_ sessions: [RuntimeSession], seen: Set<String> = []) -> PlatformStatus.Kind { platforms(sessions, seen: seen)[0].kind }
        let asks = session("a", .orca, "helper", .needsYou), done = session("d", .orca, "helper", .done), works = session("w", .orca, "helper", .running)
        let failed = session("f", .multica, "Tester", .done, isFailed: true)
        XCTAssertEqual(kind([asks, done, works]), .working)
        XCTAssertEqual(kind([asks, done]), .finished)
        XCTAssertEqual(kind([asks, done], seen: ["d"]), .waiting)
        XCTAssertEqual(kind([asks, done], seen: ["a", "d"]), .waiting)
        XCTAssertEqual(kind([done], seen: ["d"]), .idle)
        XCTAssertEqual(kind([failed]), .finished)
        XCTAssertEqual(kind([failed], seen: ["f"]), .idle)
        XCTAssertEqual(platforms([failed])[0].items[0].mark, .failed)
        XCTAssertEqual(platforms([asks], seen: ["a"])[0].items[0].mark, .seen)
        XCTAssertEqual(kind([session("q", .multica, "Planner", .queued)]), .idle)
    }

    func testAThreadReadLongAgoIsGone() {
        let ready = session("r", .claudeProjects, "Garden", .done, 3 * 24 * 60)
        XCTAssertEqual(platforms([ready]).first?.kind, .finished)
        XCTAssertTrue(platforms([ready], seen: ["r"]).isEmpty)
    }

    func testNoSecondCardForWhatOnlyAsks() {
        let asks = session("a", .orca, "helper", .needsYou), works = session("w", .orca, "inbox", .running)
        XCTAssertTrue(platforms([asks])[0].isOnlyQuestions)
        XCTAssertFalse(platforms([asks], seen: ["a"])[0].isOnlyQuestions)
        XCTAssertFalse(platforms([asks, works])[0].isOnlyQuestions)
        let failed = session("f", .claudeProjects, "Garden", .needsYou, isFailed: true)
        XCTAssertTrue(platforms([failed])[0].isOnlyQuestions)
        XCTAssertFalse(platforms([failed], seen: ["f"])[0].isOnlyQuestions, "its other card is gone by then")
    }

    func testAProjectAsksOnce() {
        var cloud = RuntimeHost(id: "cloud", name: "Claude cloud", isCloud: true, isOnline: true), here = mac
        cloud.sessions = [session("g1", .claudeProjects, "Garden", .needsYou, 5), session("k", .claudeProjects, "Kitchen", .needsYou, 7), session("g2", .claudeProjects, "Garden", .needsYou, 9),
                          session("seen", .claudeProjects, "Garden", .needsYou, 20), session("works", .claudeProjects, "Garden", .running)]
        here.sessions = [session("a", .local, "atlas", .needsYou, tool: .claudeCode), session("b", .local, "atlas", .needsYou, 6, tool: .claudeCode)]
        let questions = AgentQuestion.all(on: [here, cloud]) { $0.id == "seen" }
        XCTAssertEqual(questions.map { $0.sessions.map(\.id) }, [["b"], ["a"], ["g2", "g1"], ["k"]])
        XCTAssertEqual(Set(questions.map(\.id)).count, 4)
    }

    // MARK: Multica

    private func run(_ id: String, _ status: String, _ completed: Date?) -> MulticaClient.Run {
        let text = completed.map { "\"\(ISO8601DateFormatter().string(from: $0))\"" } ?? "null"
        return try! JSONDecoder().decode(MulticaClient.Run.self, from: Data(#"{"id":"\#(id)","agentId":"a","status":"\#(status)","completedAt":\#(text)}"#.utf8))
    }

    func testTheLastRunThatEnded() {
        let old = run("old", "completed", ago(20)), new = run("new", "failed", ago(4)), off = run("off", "cancelled", ago(2)), going = run("going", "running", nil)
        XCTAssertEqual(MulticaClient.lastEnded([old, new], now: now)?.id, "new")
        XCTAssertEqual(MulticaClient.lastEnded([new, old], now: now)?.id, "new")
        XCTAssertNil(MulticaClient.lastEnded([old, new, off], now: now))
        XCTAssertNil(MulticaClient.lastEnded([old, going], now: now))
        XCTAssertNil(MulticaClient.lastEnded([run("x", "completed", ago(31))], now: now))
        XCTAssertNil(MulticaClient.lastEnded([], now: now))
    }
}
