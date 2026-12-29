import XCTest
@testable import Sidelong

/// The rows made from what several sources tell of the same made-up agents: which line a session belongs to, and which row a
/// computer.
final class RuntimeRowsTests: XCTestCase {
    private let now = utc("2026-01-02T12:00:00Z")
    private var readings = RuntimeReadings()
    private var rows: RuntimeRows { RuntimeRows(readings, now: now) }

    private let garden = "/home/anna/garden"

    private func ago(_ minutes: Double) -> Date { now - minutes * 60 }

    /// `starters` are the executables it descends from.
    private func session(_ id: String, _ status: AgentSession.Status, _ minutes: Double, in folder: String, by starters: [String] = [], reply: String? = nil) -> AgentSession {
        AgentSession(id: id, tool: .claudeCode, cwd: folder, project: "garden", ancestors: starters, status: status, since: ago(minutes), lastReply: reply)
    }

    private func chat(_ id: String, _ state: String, _ minutes: Double, _ name: String = "helper", in folder: String? = nil) -> OrcaClient.Agent {
        .init(id: id, name: name, title: nil, activity: nil, said: nil, folder: folder, state: state, since: ago(minutes), isBot: true)
    }

    private func run(_ id: String, _ status: String, ended: Double? = nil, in folder: String) -> MulticaClient.KnownRun {
        let end = ended.map { #","completedAt":"\#(ago($0).ISO8601Format())""# } ?? ""
        let run = #"{"id":"\#(id)","agentId":"a","status":"\#(status)","runtimeId":"r","workDir":"\#(folder)","startedAt":"\#(ago(20).ISO8601Format())"\#(end)}"#
        return .init(run: try! JSONDecoder().decode(MulticaClient.Run.self, from: Data(run.utf8)), subject: .init(key: "ABC-1", title: "Water the plants"), activity: nil)
    }

    /// Anna's account on a Linux computer of the workspace.
    private func addComputer(_ sessions: [AgentSession], isConnected: Bool = true) {
        readings.computers = [(.init(id: ComputerID("pc"), name: "PC", os: "linux", user: "anna", home: "/home/anna", key: Data()),
                               .init(isConnected: isConnected, sessions: sessions, tools: ["claude-code"]))]
    }

    /// Multica runs there too, and has one agent.
    private func snapshot(active: [MulticaClient.KnownRun] = [], ended: [MulticaClient.KnownRun] = [], earlier: [MulticaClient.KnownRun] = []) throws -> MulticaClient.Snapshot {
        readings.homes["daemon"] = "/home/anna"
        return MulticaClient.Snapshot(
            runtimes: [try JSONDecoder().decode(MulticaClient.Runtime.self, from: Data(#"{"id":"r","name":"Claude","status":"online","daemonId":"daemon"}"#.utf8))],
            agents: [try JSONDecoder().decode(MulticaClient.Agent.self, from: Data(#"{"id":"a","name":"Gardener","runtimeId":"r"}"#.utf8))],
            active: active, ended: ended, earlier: earlier)
    }

    // MARK: Which line a session belongs to

    func testASessionThatOrcaStartedAddsToItsLine() throws {
        readings.orcaAgents = [chat("chat", "working", 10, in: garden)]
        readings.localSessions = [session("s", .waiting, 1, in: garden + "/beds", by: ["/bin/zsh", "/Applications/Orca.app/Contents/MacOS/Orca"])]
        let host = try XCTUnwrap(rows.hosts.first)
        XCTAssertEqual(rows.hosts.count, 1)
        XCTAssertTrue(host.isCurrent)
        XCTAssertEqual(host.sessions.map(\.id), ["chat"])
        XCTAssertEqual(host.sessions[0].source, .orca)
        XCTAssertEqual(host.sessions[0].local?.id, "s")
        XCTAssertEqual(host.sessions[0].state, .needsYou, "the more urgent of the two")
        XCTAssertEqual(host.sessions[0].since, ago(1))
        XCTAssertEqual(host.sessions[0].activity, "Waiting for you")

        readings.orcaAgents = [chat("chat", "blocked", 10, in: garden)]
        readings.localSessions = [session("s", .busy, 1, in: garden, by: ["/Applications/Orca.app/Contents/MacOS/Orca"])]
        XCTAssertEqual(rows.hosts[0].sessions.map(\.state), [.needsYou], "also when Orca tells it")
        XCTAssertEqual(rows.hosts[0].sessions[0].since, ago(10))
    }

    func testOfTwoChatsInAFolderTheOneInTheSameStateCountsThenTheNearest() {
        func joined() -> [String: String] {
            Dictionary(uniqueKeysWithValues: rows.hosts[0].sessions.compactMap { s in s.local.map { (s.id, $0.id) } })
        }
        readings.orcaAgents = [chat("done", "done", 2, "a", in: garden), chat("works", "working", 9, "b", in: garden)]
        readings.localSessions = [session("s", .busy, 2, in: garden)]
        XCTAssertEqual(joined(), ["works": "s"])
        readings.orcaAgents = [chat("early", "working", 30, "a", in: garden), chat("late", "working", 5, "b", in: garden)]
        readings.localSessions = [session("s", .busy, 6, in: garden)]
        XCTAssertEqual(joined(), ["late": "s"])
        readings.localSessions.append(session("t", .busy, 5, in: garden))
        XCTAssertEqual(joined(), ["early": "t", "late": "s"], "a line has one session")
        XCTAssertEqual(rows.hosts[0].sessions.count, 2)
    }

    func testTheFolderDecidesWhenNobodyKnowsWhoStartedASession() {
        readings.orcaAgents = [chat("chat", "working", 10, in: garden)]
        readings.localSessions = [session("s", .busy, 3, in: garden)]
        XCTAssertEqual(rows.hosts[0].sessions.map(\.id), ["chat"])
        readings.localSessions = [session("s", .busy, 3, in: garden + "2")]
        XCTAssertEqual(rows.hosts[0].sessions.map(\.id), ["s", "chat"], "another folder with the same beginning")
        XCTAssertNil(rows.hosts[0].sessions[0].launcher)
        let terminal = ["/bin/zsh", "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"]
        readings.localSessions = [session("s", .busy, 3, in: garden, by: terminal)]
        XCTAssertEqual(rows.hosts[0].sessions.map(\.id), ["s", "chat"], "a terminal did")
        readings.localSessions = [session("s", .busy, 3, in: garden, by: ["/opt/homebrew/bin/multica"])]
        XCTAssertEqual(rows.hosts[0].sessions.map(\.launcher), [.multica, nil], "Multica did, and its line isn't known")
        // The one of which it's known who started it chooses first.
        readings.localSessions = [session("s", .busy, 10, in: garden), session("t", .busy, 3, in: garden, by: ["C:\\Programs\\Orca.exe"])]
        XCTAssertEqual(rows.hosts[0].sessions.first { $0.id == "chat" }?.local?.id, "t")
    }

    func testAFinishedMulticaRunWhoseProcessStillRuns() throws {
        let multica = ["/opt/multica/bin/multica"]
        readings.snapshot = try snapshot(ended: [run("run", "completed", ended: 5, in: garden)])
        addComputer([session("s", .idle, 5, in: garden, by: multica, reply: "Watered them all.")])
        XCTAssertEqual(rows.hosts.count, 1)
        XCTAssertEqual(rows.hosts[0].sessions.map(\.id), ["run"])
        XCTAssertEqual(rows.hosts[0].sessions.map(\.state), [.done])
        XCTAssertEqual(rows.hosts[0].sessions[0].activity, "Watered them all.")
        XCTAssertEqual(rows.hosts[0].idle, [], "its agent has a line")

        addComputer([session("s", .busy, 1, in: garden, by: multica)])
        XCTAssertEqual(rows.hosts[0].sessions.map(\.id), ["s", "run"], "what works there now is the next one")
        XCTAssertNil(rows.hosts[0].sessions[1].local)

        // Once the run is over for a while, Multica only tells of the agent.
        readings.snapshot = try snapshot()
        addComputer([session("s", .idle, 5, in: garden, by: multica)])
        XCTAssertEqual(rows.hosts[0].sessions, [])
        XCTAssertEqual(rows.hosts[0].idle.map(\.name), ["Gardener"])
    }

    func testTheOtherChatsOfABotAreOnlyInTheInbox() {
        readings.orcaAgents = [chat("now", "working", 1), chat("before", "done", 90), chat("last", "done", 100, "other"), chat("older", "done", 200, "other")]
        XCTAssertEqual(rows.hosts[0].sessions.map(\.id), ["now"])
        XCTAssertEqual(rows.hosts[0].idle.map(\.id), ["last"], "a bot at work isn't idle, and one that is has one line")
        let known = rows.forInbox()
        XCTAssertEqual(known.map(\.id), ["local"])
        XCTAssertEqual(known[0].sessions.map(\.id), ["now"])
        XCTAssertEqual(Set(known[0].idle.map(\.id)), ["last", "before", "older"])
    }

    // MARK: Which row a computer is

    func testAnOrcaServerAndAComputerOfOneAccountAreOneRow() {
        readings.orcaServers = [.init(id: "server", name: "Garden PC", host: "garden", port: 80)]
        readings.homes = ["server": "/home/anna"]
        readings.orcaServerStates = ["server": .agents([chat("chat", "working", 10, in: garden)])]
        addComputer([session("s", .busy, 5, in: "/home/anna/shop")])
        XCTAssertEqual(rows.hosts.map(\.id), ["server"])
        XCTAssertEqual(rows.hosts[0].name, "PC", "as in the dock")
        XCTAssertEqual(rows.hosts[0].computer, ComputerID("pc"))
        XCTAssertEqual(rows.hosts[0].sessions.map(\.id), ["s", "chat"])
        // One that's off adds nothing, and the other still tells.
        addComputer([session("s", .busy, 5, in: "/home/anna/shop")], isConnected: false)
        XCTAssertEqual(rows.hosts[0].sessions.map(\.id), ["chat"])
        XCTAssertNil(rows.hosts[0].computer)
        XCTAssertTrue(rows.hosts[0].isOnline)
        // Another account of the same computer is another row.
        readings.homes = ["server": "/home/ben"]
        XCTAssertEqual(rows.hosts.map(\.name), ["Linux (ben)", "PC"])
        XCTAssertEqual(rows.hosts.map(\.isOnline), [true, false])
    }

    func testWhatAComputerIsCalled() {
        func short(_ name: String, _ os: HostOS?) -> String { RuntimeHost(id: "h", name: name, os: os, isOnline: true).shortName }
        for (name, os, expected) in [("Windows (Work account)", .windows, "Work"), ("Windows - Work", .windows, "Work"), ("Linux (anna)", .linux, "anna"),
                                     ("Anna's MacBook Pro", .mac, "Anna's MacBook Pro"), ("Mac mini", .mac, "Mac mini"), ("Mac", .mac, "Mac"),
                                     ("Linux box", .linux, "Linux box"), ("PC", .windows, "PC"), ("Linux (anna)", nil, "Linux (anna)")] as [(String, HostOS?, String)] {
            XCTAssertEqual(short(name, os), expected, name)
        }
        for (name, os) in [("Windows (Work account)", .windows), ("Anna's MacBook", .mac), ("iMac", .mac), ("my-mac-mini", .mac), ("Arch Linux", .linux), ("ArchLinux", .linux),
                           ("Build machine", nil), ("Pharmacy", nil), ("PC", nil)] as [(String, HostOS?)] {
            XCTAssertEqual(HostOS(mentionedIn: name), os, name)
        }
    }

    func testComputersWithTheSameNameKeepTheirPlaces() throws {
        let ids = ["d1", "d2", "d3", "d4"]
        readings.homes = Dictionary(uniqueKeysWithValues: ids.map { ($0, "/home/anna") })
        readings.snapshot = MulticaClient.Snapshot(
            runtimes: try ids.map { try JSONDecoder().decode(MulticaClient.Runtime.self, from: Data(#"{"id":"r-\#($0)","name":"Claude","status":"online","daemonId":"\#($0)"}"#.utf8)) },
            agents: [], active: [], ended: [], earlier: [])
        addComputer([session("s", .busy, 5, in: garden)])
        for _ in 0..<50 {
            XCTAssertEqual(rows.hosts.map(\.id), ids)
            XCTAssertEqual(rows.hosts.map(\.sessions.count), [1, 0, 0, 0])
        }
    }

    func testWhatRunsIsOnAComputerThatIsOn() throws {
        func daemon(_ id: String, _ status: String, seen: Double = 60) throws -> MulticaClient.Runtime {
            readings.homes[id] = "/home/anna"
            return try JSONDecoder().decode(MulticaClient.Runtime.self, from: Data(
                #"{"id":"r-\#(id)","name":"Claude","status":"\#(status)","daemonId":"\#(id)","lastSeenAt":"\#(ago(seen).ISO8601Format())"}"#.utf8))
        }
        func check(_ runtimes: [MulticaClient.Runtime], _ sessions: [Int], line: UInt = #line) {
            readings.snapshot = MulticaClient.Snapshot(runtimes: runtimes, agents: [], active: [], ended: [], earlier: [])
            XCTAssertEqual(rows.hosts.map(\.sessions.count), sessions, line: line)
            XCTAssertEqual(rows.hosts.map(\.isOnline), sessions.map { $0 > 0 }, line: line)
            XCTAssertEqual(rows.hosts.map(\.computer), sessions.map { $0 > 0 ? ComputerID("pc") : nil }, line: line)
        }
        addComputer([session("s", .busy, 5, in: garden)])
        check([try daemon("d1", "offline"), try daemon("d2", "online")], [0, 1])
        check([try daemon("d1", "offline", seen: 9000), try daemon("d2", "offline", seen: 2)], [0, 1])
        // Also if the workspace has the one that's off, and has it first.
        readings.computers.insert((.init(id: ComputerID("old"), name: "Old PC", os: "linux", user: "anna", home: "/home/anna", key: Data()),
                                   .init(isConnected: false, sessions: [], tools: ["claude-code"])), at: 0)
        check([try daemon("d1", "offline"), try daemon("d2", "online")], [0, 1])
        check([try daemon("d1", "online"), try daemon("d2", "offline")], [1, 0])
    }

    // MARK: The inbox

    func testTheInboxKnowsWhatWasRead() throws {
        XCTAssertEqual(rows.hosts, [])
        XCTAssertEqual(rows.forInbox().map(\.id), ["local"], "what runs here is always known")
        _ = readings.copilot.take(.success([]), now: now)
        readings.canReadProjects = true
        XCTAssertEqual(rows.forInbox().map(\.id), [ClaudeCloud.hostId, CopilotCloud.hostId, "local"], "there's nothing, which isn't the same as unknown")
        readings.snapshot = try snapshot(active: [run("new", "running", in: garden)], earlier: [run("old", "completed", ended: 5, in: garden)])
        let known = rows.forInbox()
        XCTAssertEqual(rows.hosts[0].sessions.map(\.id), ["new"])
        XCTAssertEqual(known[0].sessions.map(\.id), ["new", "old"])
        XCTAssertEqual(known[0].sessions[1].agent, "Gardener")
        XCTAssertEqual(rows.worked("old"), 15 * 60)
        XCTAssertNil(rows.worked("new"))
    }

    func testWhenEachWasRead() {
        readings.orcaAgents = [chat("here", "working", 1)]
        readings.orcaServerStates = ["a": .agents([chat("there", "working", 1)]), "b": .unreachable]
        readings.orcaReads = ["": ago(1), "a": ago(2), "b": ago(3)]
        _ = readings.copilot.take(.success([.init(id: "task", title: nil, repository: nil, state: .working, started: nil, updated: nil, url: nil)]), now: ago(4))
        readings.projectThreads = ["Garden", "Kitchen"].map { .init(id: $0, project: $0, title: nil, state: .working, since: nil, url: nil) }
        readings.projectWaits.update(readings.projectThreads, now: ago(6))
        readings.projectWaits.update(readings.projectThreads, missing: ["Garden"], now: ago(5))
        XCTAssertEqual(readings.times, ["here": ago(1), "there": ago(2), "copilot-cloud:task": ago(4), "Garden": ago(6), "Kitchen": ago(5)])
    }
}
