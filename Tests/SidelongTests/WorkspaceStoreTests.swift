import CryptoKit
import Network
import XCTest
@testable import Sidelong

/// The other end of `AgentConnection`: does what agent/internal/link does.
@MainActor
private final class FakeAgent {
    let key = AgentConnection.Key(), nonce = Data(repeating: 9, count: 16)
    private(set) var received: [(type: String, body: [String: Any])] = []
    private(set) var isClosed = false
    private(set) var hash = Data()
    private var connection: NWConnection?
    private var listener: NWListener?
    /// For the connections it gets.
    var isPairing = true
    private var stream: MessageStream?

    /// Connects and says hello, in one packet with the end of the handshake. `pairing`: like an agent the Mac doesn't know.
    func connect(to port: UInt16, pairing: Bool = false) async throws {
        // The listener may only just have been started.
        for attempt in 1... {
            do { return try await shakeHands(port, pairing) } catch {
                guard attempt < 20 else { throw error }
                connection?.cancel()
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Lets the Mac connect instead.
    func listen(on port: UInt16) throws {
        let l = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
        l.newConnectionHandler = { [weak self] c in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { try? await self.shakeHands(c, self.isPairing) }
            }
        }
        l.start(queue: .main)
        listener = l
    }

    private func shakeHands(_ port: UInt16, _ pairing: Bool) async throws {
        try await shakeHands(NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp), pairing)
    }

    private func shakeHands(_ c: NWConnection, _ pairing: Bool) async throws {
        connection = c
        // Refused, because nobody listens there yet: it would wait for the network to change.
        c.stateUpdateHandler = { [weak c] in if case .waiting = $0 { c?.cancel() } }
        (received, isClosed, stream) = ([], false, nil)
        c.start(queue: .main)
        var handshake = Noise.Handshake(isInitiator: true, key: key)
        write(MessageStream.frame(try handshake.write()))
        try handshake.read(try await frame())
        let last = MessageStream.frame(try handshake.write())
        hash = handshake.hash
        stream = MessageStream(handshake)
        var hello: [String: Any] = ["type": "hello", "name": "PC", "os": "linux", "user": "sam", "home": "/home/sam", "version": "1"]
        if pairing { hello["commit"] = Noise.Pairing.commitment(nonce, handshake: hash).base64EncodedString() }
        write(last + (try stream!.frames(for: JSONSerialization.data(withJSONObject: hello))))
        Task {
            while let f = try? await frame(), let message = try? stream?.message(from: f) {
                let body = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any] ?? [:]
                if let type = body["type"] as? String, type != "ping" { received.append((type, body)) }
            }
            isClosed = true
        }
    }

    func send(_ type: String, _ body: [String: Any] = [:]) throws {
        let data = try JSONSerialization.data(withJSONObject: body.merging(["type": type]) { a, _ in a })
        if let frames = try stream?.frames(for: data) { write(frames) }
    }

    func close() {
        listener?.cancel()
        connection?.cancel()
    }

    private func write(_ data: Data) { connection?.send(content: data, completion: .idempotent) }

    private func frame() async throws -> Data {
        let head = try await read(2)
        return try await read(Int(head[0]) << 8 | Int(head[1]))
    }

    private func read(_ count: Int) async throws -> Data {
        guard let connection else { throw Noise.Failure.badMessage }
        return try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
                if let data, data.count == count { done.resume(returning: data) } else { done.resume(throwing: Noise.Failure.badMessage) }
            }
        }
    }
}

/// Pairing and everything after it, over a real connection on this computer.
@MainActor
final class WorkspaceStoreTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let port = UInt16.random(in: 20_000...40_000)      // below those that connections get

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func wait(_ what: String, _ isTrue: () -> Bool) async throws {
        for _ in 0..<1000 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isTrue(), what)
    }

    private func paired() async throws -> (WorkspaceStore, FakeAgent, ComputerID) {
        let store = WorkspaceStore(folder: folder, port: port, browses: false), agent = FakeAgent()
        store.start()
        store.beginSetup(looks: false)
        try await agent.connect(to: port, pairing: true)
        try await agree(store, agent)
        store.endSetup()
        try await agent.connect(to: port)
        let id = try XCTUnwrap(store.config.computers.first?.id)
        try await wait("connected") { store.isConnected(id) }
        return (store, agent, id)
    }

    private func agree(_ store: WorkspaceStore, _ agent: FakeAgent) async throws {
        try await wait("the Mac answers") { agent.received.contains { $0.type == "pair" } }
        let theirs = try XCTUnwrap((agent.received[0].body["nonce"] as? String).flatMap { Data(base64Encoded: $0) })
        try agent.send("reveal", ["nonce": agent.nonce.base64EncodedString()])
        try await wait("the request shows") { store.requests.count == 1 }
        XCTAssertEqual(store.requests[0].code, Noise.Pairing.code(agent: agent.nonce, mac: theirs, handshake: agent.hash))
        XCTAssertFalse(store.requests[0].isConfirmed)
        try agent.send("confirm")
        try await wait("the other side said yes") { store.requests[0].isConfirmed }
        agent.isPairing = false
        store.answer(store.requests[0], true)
        try await wait("paired") { agent.received.contains { $0.type == "welcome" } && agent.isClosed }
    }

    func testAnAgentThatNeedsAnUpdate() {
        for (version, own, isOlder) in [("1.0.0", "1.1.0", true), ("1.9.0", "1.10.0", true), ("1.1.0", "1.1.0", false), ("1.2.0", "1.1.0", false),
                                        ("dev", "1.1.0", false), ("", "1.1.0", false), ("1.0.0", "", false)] {
            XCTAssertEqual(WorkspaceStore.isOlder(version, than: own), isOlder, version)
        }
    }

    func testConnectsToAnAgentThatCantReachTheMac() async throws {
        let store = WorkspaceStore(folder: folder, port: port, browses: false), agent = FakeAgent()
        let id = ComputerID(Noise.id(of: agent.key.publicKey.rawRepresentation))
        func waiting(joins: String?) throws -> WaitingAgent {
            var a = try XCTUnwrap(WaitingAgent(id: id.raw, address: "127.0.0.1", joins: joins))
            a.port = port + 1
            return a
        }
        try agent.listen(on: port + 1)
        store.start()
        defer { store.stop() }
        store.beginSetup(looks: false)
        // One that belongs to another Mac.
        store.updateWaiting([try waiting(joins: nil)])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(agent.received.isEmpty)

        store.updateWaiting([try waiting(joins: "1")])
        try await wait("the Mac answers") { !agent.received.isEmpty }
        store.updateWaiting([])
        try await agree(store, agent)
        XCTAssertEqual(store.config.computers.map(\.id), [id])
        store.endSetup()
        store.updateWaiting([try waiting(joins: nil)])
        try await wait("connected") { store.isConnected(id) }
        store.remove(id)
        try await wait("removed") { agent.isClosed }
        XCTAssertEqual(agent.received.last?.type, "closed")
        XCTAssertNil(WaitingAgent(id: id.raw, address: "example.com", joins: nil))
    }

    func testPairsAndRemembers() async throws {
        let (store, agent, id) = try await paired()
        XCTAssertEqual(store.name(of: id), "PC")
        try agent.send("devices", ["settling": false, "list": [["id": "usb:1", "kind": "mouse", "name": "Mouse", "bus": "usb", "vendor": 1, "product": 2]]])
        try await wait("devices") { store.agents[id]?.devices.map(\.name) == ["Mouse"] }
        store.send("switch", ["monitor": "m", "code": 17], to: id)
        try await wait("told to switch") { agent.received.contains { $0.type == "switch" && $0.body["code"] as? Int == 17 } }
        agent.close()
        try await wait("gone") { !store.isConnected(id) }
        store.stop()

        let again = WorkspaceStore(folder: folder, port: port, browses: false)
        again.start()
        defer { again.stop() }
        XCTAssertEqual(again.config, store.config)
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("workspace.key").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    /// Both sides can connect at once. The computer then closes one of the two, which mustn't end the other.
    func testASecondConnectionOnlyCountsOnceItsUsed() async throws {
        let (store, agent, id) = try await paired()
        defer { store.stop() }
        var isReady = false
        let second = AgentConnection(NWConnection(host: "127.0.0.1", port: .init(rawValue: port)!, using: .tcp), key: agent.key, isAgent: true)
        second.onReady = { _, _ in isReady = true }
        second.start()
        try await wait("shakes hands") { isReady }
        second.close()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(store.isConnected(id))
        XCTAssertFalse(agent.isClosed)
        try await agent.connect(to: port)
        try await wait("a used one counts") { agent.received.contains { $0.type == "welcome" } }
        XCTAssertTrue(store.isConnected(id))
    }

    /// The setup can be closed and opened again at once.
    func testListensAgainAtOnce() async throws {
        let store = WorkspaceStore(folder: folder, port: port, browses: false), agent = FakeAgent()
        store.start()
        defer { store.stop() }
        for _ in 0..<5 {
            store.beginSetup(looks: false)
            try await Task.sleep(for: .milliseconds(20))
            store.endSetup()
        }
        store.beginSetup(looks: false)
        try await agent.connect(to: port, pairing: true)
        XCTAssertNil(store.problem)
    }

    func testNobodyJoinsUnasked() async throws {
        let (store, agent, id) = try await paired()
        defer { store.stop() }
        let stranger = FakeAgent()
        try await stranger.connect(to: port, pairing: true)
        try await wait("turned away") { stranger.isClosed }
        XCTAssertEqual(stranger.received.map(\.type), ["closed"])
        XCTAssertTrue(store.requests.isEmpty)

        // A random number that isn't the one it committed to.
        store.beginSetup(looks: false)
        let cheater = FakeAgent()
        try await cheater.connect(to: port, pairing: true)
        try cheater.send("reveal", ["nonce": Data(repeating: 1, count: 16).base64EncodedString()])
        try await wait("turned away") { cheater.isClosed }
        XCTAssertTrue(store.requests.isEmpty)
        XCTAssertEqual(store.config.computers.map(\.id), [id])

        store.remove(id)
        try await wait("removed") { agent.isClosed }
        XCTAssertEqual(agent.received.last?.type, "closed")
        XCTAssertFalse(store.isActive)
        // Also while the setup is on screen.
        try await agent.connect(to: port)
        try await wait("told") { agent.isClosed }
        XCTAssertEqual(agent.received.map(\.type), ["closed"])
    }

    func testAComputerRemovedWhileItsOffHearsItLater() async throws {
        let (store, agent, id) = try await paired()
        defer { store.stop() }
        agent.close()
        try await wait("gone") { !store.isConnected(id) }
        store.remove(id)
        XCTAssertEqual(Array(store.config.leaving.keys), [id])
        try await agent.connect(to: port)
        try await wait("told") { agent.isClosed }
        XCTAssertEqual(agent.received.map(\.type), ["closed"])
        try await wait("forgotten") { store.config.leaving.isEmpty }
    }

    func testADamagedFileIsKept() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("workspace.json")
        try Data("{".utf8).write(to: file)
        let store = WorkspaceStore(folder: folder, port: port, browses: false)
        store.start()
        defer { store.stop() }
        XCTAssertTrue(store.isUnreadable)
        XCTAssertNotNil(store.problem)
        store.config.notShared = ["a"]
        XCTAssertEqual(try Data(contentsOf: file), Data("{".utf8))
        store.startOver()
        XCTAssertNil(store.problem)
        XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("old")), Data("{".utf8))
        store.beginSetup(looks: false)
        XCTAssertTrue(store.isSettingUp)
    }
}

/// Another Mac's Sidelong, which joins the workspace of this one.
@MainActor
final class WorkspaceMemberTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let port = UInt16.random(in: 20_000...40_000)

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func wait(_ what: String, _ isTrue: () -> Bool) async throws {
        for _ in 0..<1500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isTrue(), what)
    }

    private func mainMac() -> WorkspaceStore {
        let store = WorkspaceStore(folder: folder.appendingPathComponent("main"), port: port, browses: false)
        store.start()
        store.beginSetup(looks: false)
        return store
    }

    private func otherMac() -> WorkspaceMember {
        let member = WorkspaceMember(folder: folder.appendingPathComponent("other"), port: port + 2, browses: false)
        member.load()
        member.update(isOn: true, isLooking: true)
        return member
    }

    private func found(_ store: WorkspaceStore, at port: UInt16? = nil) throws -> WorkspaceMember.FoundMac {
        .init(id: try XCTUnwrap(store.member.ownID), name: "Main", endpoint: .hostPort(host: "127.0.0.1", port: .init(rawValue: port ?? self.port)!))
    }

    private func agree(_ store: WorkspaceStore, _ member: WorkspaceMember) async throws {
        try await wait("the request shows") { store.requests.count == 1 }
        try await wait("the code shows") { if case .code = member.joining?.step { true } else { false } }
        XCTAssertEqual(member.joining?.step, .code(store.requests[0].code))
        XCTAssertFalse(store.requests[0].isConfirmed)
        member.answer(true)
        try await wait("the other side said yes") { store.requests[0].isConfirmed }
        store.answer(store.requests[0], true)
        try await wait("joined") { member.main != nil }
        XCTAssertNil(member.joining)
    }

    func testJoinsAndSwitchesAlong() async throws {
        let store = mainMac(), member = otherMac()
        defer { store.stop() }
        var events: [String] = [], asked: [ComputerID] = []
        member.onEvent = { e in
            switch e {
            case .connected: events.append("connected")
            case .disconnected: events.append("disconnected")
            case .rules: events.append("rules")
            case .select(let monitor, let input): events.append("\(monitor) \(input.write) \(input.lg ?? -1)")
            case .send(let device, let host): events.append("\(device) \(host)")
            }
        }
        store.onChange = { if case .asked(let to) = $0 { asked.append(to) } }
        let mac = try found(store)
        member.found([mac])
        member.join(mac)
        try await agree(store, member)
        let id = try XCTUnwrap(member.ownID)
        XCTAssertEqual(store.config.computers.map(\.id), [id])
        XCTAssertEqual(store.config.computers.first?.os, "mac")
        try await wait("connected again") { store.isConnected(id) && member.isConnected }

        member.send("devices", encoding: AgentMessage.Devices([.init(id: "m", kind: .mouse, name: "Mouse", bus: "bluetooth", vendor: 1, product: 2, unit: "u", hosts: 3, host: 1)],
                                                              settling: false))
        member.send("monitors", encoding: AgentMessage.Monitors(list: [.init(key: "k", maker: "DEL", product: 1, serial: 7, name: "U2723QE", input: nil)]))
        try await wait("told") { store.agents[id]?.devices.first?.host == 1 && store.agents[id]?.monitors.first?.identity.serial == 7 }
        store.send("rules", ["inputs": ["k": ["write": 15, "read": 6, "lg": 0]], "keys": ["a"]], to: id)
        store.send("switch", ["monitor": "k", "code": 15], to: id)
        store.send("switch", ["monitor": "k", "code": 15, "lg": 208], to: id)
        store.send("send", ["device": "m", "host": 2], to: id)
        try await wait("asked") { events.count == 5 }
        XCTAssertEqual(events, ["connected", "rules", "k 15 -1", "k 15 208", "m 2"])
        XCTAssertEqual(member.main?.rules, .init(inputs: ["k": .init(write: 15, read: 6)], keys: ["a"]))

        let view = AgentMessage.Workspace(computers: [.init(id: .mac, name: "Studio", os: "mac", isOn: true), .init(id: id, name: "Air", os: "mac", isOn: true)],
                                          current: id, you: id, isSettingUp: false)
        store.send("workspace", encoding: view, to: id)
        try await wait("shows the workspace") { member.workspace == view }
        XCTAssertEqual(member.main?.name, "Studio")
        XCTAssertTrue(member.isThisMac(id))
        member.move(to: .mac)
        member.move(to: ComputerID("nobody"))
        try await wait("moves") { asked == [.mac] }

        // It remembers, and finds the main Mac again.
        member.update(isOn: false, isLooking: false)
        try await wait("gone") { !store.isConnected(id) }
        XCTAssertEqual(member.computers.map(\.isOn), [false, true])
        let again = otherMac()
        XCTAssertEqual(again.main, member.main)
        again.found([mac])
        try await wait("back") { again.isConnected }
        again.leave()
        try await wait("left") { !store.isActive }
        XCTAssertNil(again.main)
        XCTAssertNil(otherMac().main)
        XCTAssertEqual(asked, [.mac])
    }

    func testAMainMacThatLetsNothingIn() async throws {
        let store = mainMac(), member = otherMac()
        defer { store.stop() }
        let mac = try found(store, at: port + 1)     // nobody answers there
        member.found([mac])
        member.join(mac)
        func waiting(joins: String?) throws -> WaitingAgent {
            var a = try XCTUnwrap(WaitingAgent(id: member.ownID?.raw, address: "127.0.0.1", joins: joins))
            a.port = port + 2
            return a
        }
        store.updateWaiting([try waiting(joins: "1")])
        try await agree(store, member)
        store.endSetup()
        store.updateWaiting([try waiting(joins: nil)])
        try await wait("connected") { member.isConnected }
        let id = try XCTUnwrap(member.ownID)
        store.remove(id)
        try await wait("removed") { member.main == nil }
        XCTAssertNotNil(member.problem)
        member.update(isOn: false, isLooking: false)
    }

    func testOnlyJoinsWhenBothSay() async throws {
        let store = mainMac(), member = otherMac()
        defer { store.stop() }
        let mac = try found(store)
        member.found([mac])
        // The other one says no, then this one does.
        member.join(mac)
        try await wait("the request shows") { store.requests.count == 1 }
        store.answer(store.requests[0], false)
        try await wait("refused") { if case .failed = member.joining?.step { true } else { false } }
        member.join(mac)
        try await wait("the code shows") { if case .code = member.joining?.step { true } else { false } }
        try await wait("the request shows") { store.requests.count == 1 }
        member.answer(false)
        XCTAssertNil(member.joining)
        try await wait("withdrawn") { store.requests.isEmpty }
        // Nobody is setting up a workspace there any more.
        store.config.computers = [.init(id: ComputerID("pc"), name: "pc", os: "linux", user: "", home: "", key: Data())]
        store.endSetup()
        member.join(mac)
        try await wait("turned away") { if case .failed = member.joining?.step { true } else { false } }
        XCTAssertNil(member.main)
        XCTAssertTrue(store.requests.isEmpty)
        member.update(isOn: false, isLooking: false)
    }

    func testJoinsAgainAfterItForgot() async throws {
        let store = mainMac(), mac = try found(store)
        defer { store.stop() }
        let member = otherMac()
        member.found([mac])
        member.join(mac)
        try await agree(store, member)
        member.update(isOn: false, isLooking: false)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("other/joined.json"))
        let again = otherMac()
        XCTAssertNil(again.main)
        again.found([mac])
        again.join(mac)
        // The main Mac forgets the old one first, so there's a code to compare again.
        try await agree(store, again)
        XCTAssertEqual(store.config.computers.count, 1)
        again.update(isOn: false, isLooking: false)
    }

    func testOldReadingsDontCount() {
        var r = MonitorReadings()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func at(_ s: TimeInterval) -> Date { start.addingTimeInterval(s) }
        r.read("k", 15, since: start)
        XCTAssertEqual(r.shows, ["k": 15])
        // Through a MacBook's HDMI port, answers get lost.
        for s in 1...3 { r.read("k", nil, since: at(Double(s))) }
        XCTAssertEqual(r.shows, ["k": 15])
        r.read("k", nil, since: at(4))
        XCTAssertEqual(r.shows, [:])
        r.read("k", 15, since: at(5))
        // A read that began before the switch, or before this Mac slept.
        r.asked("k", now: at(20))
        r.read("k", 17, since: at(19))
        XCTAssertEqual(r.shows, ["k": 15])
        XCTAssertFalse(r.isDue("k", isConnected: true, isSettingUp: false, now: at(21)))
        XCTAssertTrue(r.isDue("k", isConnected: true, isSettingUp: false, now: at(22)))
        for s in [22.0, 23] { r.read("k", nil, since: at(s)) }
        XCTAssertEqual(r.shows, [:])
        r.read("k", 17, since: at(24))
        r.forget(now: at(30))
        r.read("k", 17, since: at(29))
        XCTAssertEqual(r.shows, [:])
        // Unplugged and back.
        r.read("k", 17, since: at(31))
        r.changed(["other"], now: at(32))
        r.changed(["k"], now: at(33))
        XCTAssertEqual(r.shows, [:])
        XCTAssertTrue(r.isDue("k", isConnected: true, isSettingUp: false, now: at(33)))
        // Typing asks for the monitor, but not with every key.
        XCTAssertTrue(r.isElsewhere("k", here: 17, now: at(40)))
        r.asked("k", now: at(40))
        XCTAssertFalse(r.isElsewhere("k", here: 17, now: at(41)))
        r.read("k", 17, since: at(43))
        XCTAssertFalse(r.isElsewhere("k", here: 17, now: at(60)))
    }

    func testTellsItsSessions() throws {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let session = AgentSession(id: "codex:1", tool: .codex, pid: 7, sessionId: "1", cwd: "/Users/sam/tide-tables", project: "tide-tables", group: "Tides",
                                   title: "Fix the tides", entrypoint: "chatgpt", status: .busy, since: at, failure: "Out of credits", lastEvent: .toolResult, lastReply: "Done",
                                   commands: [.init(pid: 8, command: "make", started: at)])
        let data = try JSONEncoder().encode(AgentMessage.SessionList(list: [.init(session)], tools: ["Codex"]))
        let list = try JSONDecoder().decode(AgentMessage.Sessions.self, from: data)
        let there = try XCTUnwrap(list.list?.first?.value?.session(on: ComputerID("air")))
        XCTAssertEqual(there, AgentSession(id: "air/codex:1", tool: .codex, sessionId: "1", cwd: session.cwd, project: session.project, group: "Tides", title: session.title,
                                           entrypoint: "chatgpt", isElsewhere: true, status: .busy, since: at, failure: "Out of credits", lastEvent: .toolResult, lastReply: "Done", commands: session.commands))
        XCTAssertEqual(list.tools, ["Codex"])
    }
}
