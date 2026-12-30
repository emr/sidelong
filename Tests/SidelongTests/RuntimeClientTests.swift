import XCTest
@testable import Sidelong

/// What the command-line tools of Multica and Orca answer, made up.
final class RuntimeClientTests: XCTestCase {
    private func data(_ text: String) -> Data { Data(text.utf8) }

    func testAListKeepsWhatFits() throws {
        struct Plant: Decodable, Equatable { let name: String, height: Int? }
        func read(_ text: String) throws -> [Plant] { try JSONDecoder().decode(Lossy<Plant>.self, from: data(text)).entries }
        XCTAssertEqual(try read(#"[{"name":"Rose"},{"title":"?"},7,{"name":"Fern","height":"tall"},{"name":"Oak","height":9}]"#), [Plant(name: "Rose", height: nil), Plant(name: "Oak", height: 9)])
        XCTAssertEqual(try read("[]"), [])
        XCTAssertThrowsError(try read(#"[{"title":"?"}]"#), "nothing is as expected")
        XCTAssertThrowsError(try read(#"{"name":"Rose"}"#))
    }

    func testTheFirstToolThatIsThere() throws {
        let home = try FakeHome(), tool = try home.write("bin/tool", "#!/bin/sh\n"), text = try home.write("bin/text", "")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        XCTAssertEqual(CommandLineTool.find([home.folder("none").path, text.path, tool.path]), tool.path)
        XCTAssertNil(CommandLineTool.find([text.path]))
    }

    // MARK: Multica

    private func snapshot(_ id: String) throws -> MulticaClient.Snapshot {
        MulticaClient.Snapshot(runtimes: try MulticaClient.list(data(#"[{"id":"\#(id)","name":"Claude","status":"online"}]"#)))
    }

    func testMulticaAgents() throws {
        // The second one is made by a newer version.
        let agents: [MulticaClient.Agent] = try MulticaClient.list(data(#"""
            [{"id":"a","name":"Gardener","runtime_id":"r","status":"idle"},{"id":7,"name":"New"},{"id":"b","name":"Planner","archived_at":"2026-01-02T09:00:00Z"}]
            """#))
        XCTAssertEqual(agents.map(\.id), ["a", "b"])
        XCTAssertEqual(agents[0].runtimeId, "r")
        XCTAssertThrowsError(try MulticaClient.list(data("Please sign in")) as [MulticaClient.Agent])
    }

    func testOneWorkspaceThatFailsKeepsWhatItHad() throws {
        struct Offline: LocalizedError { var errorDescription: String? { "no answer" } }
        func ids(_ s: MulticaClient.Snapshot) -> [String] { s.runtimes.map(\.id) }
        let before = ["one": try snapshot("old one"), "two": try snapshot("old two")]
        var all = try MulticaClient.whole(["one", "two"], ["one": .success(try snapshot("new one")), "two": .success(try snapshot("new two"))], before: before)
        XCTAssertEqual(ids(all), ["new one", "new two"])
        XCTAssertNil(all.problem)
        all = try MulticaClient.whole(["one", "two"], ["one": .success(try snapshot("new one")), "two": .failure(Offline())], before: before)
        XCTAssertEqual(ids(all), ["new one", "old two"])
        XCTAssertEqual(all.problem, "no answer")
        all = try MulticaClient.whole(["one", "two"], ["one": .success(try snapshot("new one")), "two": .failure(Offline())], before: [:])
        XCTAssertEqual(ids(all), ["new one"])
        XCTAssertThrowsError(try MulticaClient.whole(["one", "two"], ["one": .failure(Offline()), "two": .failure(Offline())], before: before))
        XCTAssertEqual(ids(try MulticaClient.whole([], [:], before: before)), [], "no workspace at all")
    }

    /// Release builds lost them all once, which only the tests with optimization show (scripts/check.sh).
    func testEachWorkspaceAnswers() async throws {
        struct Offline: Error {}
        let made = ["one": try snapshot("one"), "two": try snapshot("two")]
        let answers = await MulticaClient.answers(of: ["one", "off", "two"]) { id in
            guard let s = made[id] else { throw Offline() }
            return s
        }
        XCTAssertEqual(answers.count, 3)
        XCTAssertEqual(try answers["one"]?.get().runtimes.map(\.id), ["one"])
        XCTAssertEqual(try answers["two"]?.get().runtimes.map(\.id), ["two"])
        XCTAssertThrowsError(try XCTUnwrap(answers["off"]).get()) { XCTAssertTrue($0 is Offline) }
    }

    // MARK: Orca

    func testOrcaServers() throws {
        let servers = try OrcaClient.servers(data(#"""
            {"result":{"environments":[
              {"id":"a","name":"PC","preferredEndpointId":"2","endpoints":[{"id":"1","endpoint":"ws://192.0.2.1:1"},{"id":"2","endpoint":"wss://pc.example.com"}]},
              {"id":"b","name":"Shed","endpoints":[{"id":"1","endpoint":"ws://shed.example.com:4000"}]},
              {"id":"c","name":"Nowhere","endpoints":[]},{"name":"New kind"}]}}
            """#))
        XCTAssertEqual(servers.map(\.id), ["a", "b"])
        XCTAssertEqual(servers.map(\.host), ["pc.example.com", "shed.example.com"])
        XCTAssertEqual(servers.map(\.port), [443, 4000])
        XCTAssertEqual(servers[0].title, "Orca on PC")
    }

    func testOrcaAgents() throws {
        let text = #"""
            {"result":{"worktrees":[
              {"path":"/tmp/garden","workspaceKind":"folder-workspace","bot":"Gardener","agents":[
                {"paneKey":"p1","orcaSessionId":"s1","state":"working","toolName":"Bash","stateStartedAt":1767348000000},{"state":"new"},
                {"paneKey":"p2","state":"done","lastAssistantMessage":"**Watered**","conversationName":"Gardener"}]},
              {"path":"/tmp/shop","workspaceKind":"git","displayName":"shop","agents":[{"paneKey":"p3","state":"blocked","prompt":"Fix the till"}]},
              {"path":"/tmp/empty"}]}}
            """#
        let agents = try OrcaClient.agents(data(text))
        XCTAssertEqual(agents.map(\.id), ["s1", "p2", "p3"])
        XCTAssertEqual(agents.map(\.name), ["Gardener", "Gardener", "shop"])
        XCTAssertEqual(agents.map(\.activity), ["Using Bash", "Watered", "Fix the till"])
        XCTAssertEqual(agents.map(\.isBot), [true, true, false])
        XCTAssertEqual(agents[0].since, utc("2026-01-02T10:00:00Z"))
        XCTAssertEqual(agents.map { $0.show != nil }, [true, false, true])
        XCTAssertEqual(try OrcaClient.agents(data(text), isHere: false).filter { $0.show != nil }.count, 0, "a server has no window here")
        XCTAssertEqual(try OrcaClient.agents(data(#"{"result":{"worktrees":[]}}"#)).count, 0)
        for wrong in ["", "Orca is not running", #"{"error":"x"}"#] {
            XCTAssertThrowsError(try OrcaClient.agents(data(wrong))) { XCTAssertTrue(["unexpected answer", "no answer"].contains($0.localizedDescription)) }
        }
    }
}
