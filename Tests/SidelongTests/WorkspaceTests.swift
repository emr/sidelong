import XCTest
#if canImport(CryptoKit)
import CryptoKit
#endif
@testable import Sidelong

/// When the workspace moves and what moves with it, with made-up devices.
final class WorkspaceRulesTests: XCTestCase {
    private let pc = ComputerID("pc")
    private var now = utc("2026-01-02T10:00:00Z")
    private var rules = WorkspaceRules()

    private let keychron = InputDevice(id: "k", kind: .keyboard, name: "Keychron K2", bus: "bluetooth", vendor: 1, product: 2)
    private func master(_ host: Int) -> InputDevice {
        InputDevice(id: "m", kind: .mouse, name: "MX Master 3S", bus: "bluetooth", vendor: 0x46D, product: 0xB034, unit: "u1", hosts: 3, host: host)
    }

    private func later(_ seconds: TimeInterval) { now += seconds }
    private func devices(_ list: [InputDevice], on c: ComputerID, settling: Bool = false) -> WorkspaceRules.Move? {
        rules.devices(list, on: c, settling: settling, now: now)
    }

    /// Everything is on the Mac, and the mouse has been on both.
    override func setUp() {
        rules.online = [.mac, pc]
        XCTAssertNil(devices([master(1)], on: pc, settling: true))
        XCTAssertNil(devices([], on: pc))
        XCTAssertNil(devices([keychron, master(0)], on: .mac, settling: true))
        XCTAssertNil(rules.monitorShows(.mac, now: now))
        XCTAssertEqual(rules.current, .mac)
        later(60)
    }

    func testDevicesThatAreAway() {
        XCTAssertEqual(rules.away, [])
        XCTAssertNil(devices([master(0)], on: .mac))        // the keyboard fell asleep
        XCTAssertEqual(rules.away, Set(rules.known.filter { $0.device.name == "Keychron K2" }.map(\.id)))
    }

    func testTwoDevicesWithAlikeNames() {
        let keyboard = InputDevice(id: "mk", kind: .keyboard, name: "Magic Keyboard", bus: "bluetooth", vendor: 0x4C, product: 1)
        let mouse = InputDevice(id: "mm", kind: .mouse, name: "Magic Mouse", bus: "bluetooth", vendor: 0x4C, product: 2)
        rules = WorkspaceRules()
        for (left, away) in [(mouse, keyboard), (keyboard, mouse)] {
            XCTAssertNil(devices([keyboard, mouse], on: .mac, settling: true))
            XCTAssertNil(devices([left], on: .mac))
            XCTAssertEqual(rules.known.map(\.device), [keyboard, mouse])
            XCTAssertEqual(rules.known.filter { rules.away.contains($0.id) }.map(\.device), [away])
        }
    }

    func testAKeyboardWithATwinComesBack() {
        func keychron(_ id: String) -> InputDevice {
            InputDevice(id: id, kind: .keyboard, name: "Keychron K2", bus: "bluetooth", vendor: 1, product: 2)
        }
        let one = keychron("k1"), two = keychron("k2"), there = keychron("a"), its = keychron("z")
        rules = WorkspaceRules()
        rules.online = [.mac, pc]
        XCTAssertNil(devices([one, two], on: .mac, settling: true))
        XCTAssertNil(rules.monitorShows(.mac, now: now))
        for _ in 0..<2 {
            later(60)
            XCTAssertNil(devices([two], on: .mac))
            XCTAssertEqual(devices([there], on: pc)?.to, pc)
            later(60)
            XCTAssertNil(devices([], on: pc))
            XCTAssertEqual(devices([one, two], on: .mac)?.to, .mac)
            XCTAssertEqual(rules.known.count, 2)
        }
        // The PC has one of its own.
        XCTAssertNil(devices([its], on: pc, settling: true))
        later(60)
        XCTAssertNil(devices([two], on: .mac))
        XCTAssertEqual(devices([there, its], on: pc)?.to, pc)
    }

    func testAKeyboardThatGetsItsCable() {
        let wired = InputDevice(id: "usb", kind: .keyboard, name: "Keychron K2", bus: "usb", vendor: 1, product: 2)
        rules.known[rules.known.firstIndex { $0.device == keychron }!].keysCount = true
        XCTAssertNil(devices([keychron, master(0), wired], on: .mac))
        later(3)
        XCTAssertNil(devices([master(0), wired], on: .mac))
        XCTAssertEqual(rules.known.filter { $0.device.kind == .keyboard }.map(\.keysCount), [true])
        XCTAssertEqual(rules.away, [])
    }

    func testAKeyboardThatSwitchesBringsEverything() {
        XCTAssertNil(devices([master(0)], on: .mac))
        later(2)
        XCTAssertEqual(devices([keychron], on: pc), .init(to: pc, send: [.init(computer: .mac, device: "m", host: 1)]))
        later(1)
        // The mouse follows; that's not another switch.
        XCTAssertNil(devices([], on: .mac))
        XCTAssertNil(devices([keychron, master(1)], on: pc))
        XCTAssertEqual(rules.current, pc)
    }

    func testAMouseThatSwitchesBringsTheMonitorAndNamesTheKeyboardThatStays() {
        XCTAssertNil(devices([keychron], on: .mac))
        // The keyboard has been on the PC before.
        rules.known[rules.known.firstIndex { $0.device.id == "k" }!].channels[pc] = .some(nil)
        XCTAssertEqual(devices([master(1)], on: pc), .init(to: pc))
        XCTAssertTrue(rules.leftBehind(now: now).isEmpty)
        later(6)
        XCTAssertEqual(rules.leftBehind(now: now).map(\.device.name), ["Keychron K2"])
    }

    func testTheMonitorsOwnButtonBringsTheMouse() {
        XCTAssertEqual(rules.monitorShows(pc, now: now)?.send, [.init(computer: .mac, device: "m", host: 1)])
        later(1)
        XCTAssertNil(rules.monitorShows(.mac, now: now))      // an old answer, just after the switch
        later(10)
        XCTAssertEqual(rules.monitorShows(.mac, now: now)?.to, .mac)
    }

    func testTheButtonMovesEverythingAndTheLastOneWins() {
        XCTAssertEqual(rules.move(to: pc, now: now)?.send.count, 1)
        XCTAssertNil(rules.move(to: pc, now: now))
        later(1)
        XCTAssertNil(devices([keychron], on: .mac))
        XCTAssertNil(devices([master(1)], on: pc))
        later(1)
        // The user switches the mouse back at once.
        XCTAssertNil(devices([], on: pc))
        XCTAssertEqual(devices([keychron, master(0)], on: .mac)?.to, .mac)
    }

    /// Bluetooth takes seconds to bring the mouse, and the user can be faster.
    func testAMouseThatArrivesAfterTheUserSwitchedBackIsSentOn() {
        XCTAssertNil(devices([master(0)], on: .mac))
        XCTAssertEqual(devices([keychron], on: pc)?.send.count, 1)
        later(1)
        XCTAssertNil(devices([], on: .mac))
        XCTAssertNil(devices([], on: pc))
        later(2)
        XCTAssertEqual(devices([keychron], on: .mac), .init(to: .mac))
        later(2)
        XCTAssertEqual(devices([master(1)], on: pc), .init(to: .mac, send: [.init(computer: pc, device: "m", host: 0)]))
        later(1)
        XCTAssertNil(devices([], on: pc))
        XCTAssertNil(devices([keychron, master(0)], on: .mac))
        XCTAssertEqual(rules.current, .mac)
    }

    /// An agent that just started lists a mouse before the mouse has told its number and channel.
    func testAMouseThatArrivesLateAndTellsItsChannelLater() {
        XCTAssertEqual(rules.move(to: pc, now: now)?.send.count, 1)
        later(1)
        XCTAssertNil(devices([keychron], on: .mac))
        XCTAssertEqual(rules.move(to: .mac, now: now)?.send, [])
        later(1)
        var plain = master(1)
        (plain.unit, plain.hosts, plain.host) = (nil, nil, nil)
        XCTAssertNil(devices([plain], on: pc))
        XCTAssertEqual(devices([master(1)], on: pc), .init(to: .mac, send: [.init(computer: pc, device: "m", host: 0)]))
        XCTAssertNil(devices([master(1)], on: pc))
    }

    func testAMouseThatCouldntBeSentAndIsSwitchedByHand() {
        XCTAssertEqual(rules.move(to: pc, now: now)?.send.count, 1)
        rules.stayed("m", on: .mac)
        later(1)
        XCTAssertEqual(rules.move(to: .mac, now: now)?.send, [])
        later(8)
        XCTAssertNil(devices([keychron], on: .mac))
        XCTAssertEqual(devices([master(1)], on: pc)?.to, pc)
    }

    func testAMouseThatDoesntGetThroughDoesntTurnTheWorkspaceBack() {
        _ = rules.move(to: pc, now: now)
        XCTAssertNil(devices([keychron], on: .mac))
        later(2)
        XCTAssertNil(devices([keychron, master(0)], on: .mac))
        XCTAssertEqual(rules.current, pc)
    }

    func testWakingUpIsNotSwitching() {
        XCTAssertNil(devices([master(0)], on: .mac))
        later(600)
        _ = rules.monitorShows(pc, now: now)
        later(60)
        XCTAssertNil(devices([master(0), keychron], on: .mac))
        XCTAssertEqual(rules.current, pc)
    }

    func testAComputerThatStartsDoesntTakeTheWorkspace() {
        XCTAssertNil(devices([keychron], on: pc, settling: true))
        XCTAssertEqual(rules.current, .mac)
    }

    /// Switching the mouse to the sleeping Mac is what woke it up.
    func testAMouseThatWakesTheMacBringsEverything() {
        XCTAssertNil(devices([keychron], on: .mac))
        XCTAssertEqual(devices([master(1)], on: pc)?.to, pc)
        later(3600)
        rules.wokeUp()
        XCTAssertNil(devices([], on: pc))
        XCTAssertEqual(devices([keychron, master(0)], on: .mac, settling: true)?.to, .mac)
    }

    /// The agent took the monitor while the Mac slept.
    func testTheFirstAnswerAfterSleepMovesNothing() {
        later(3600)
        rules.wokeUp()
        XCTAssertNil(rules.monitorShows(pc, now: now))
        XCTAssertEqual(rules.current, pc)
        XCTAssertEqual(rules.monitorShows(.mac, now: now)?.to, .mac)
    }

    /// The mouse went to the PC while the Mac slept, and then woke the Mac up.
    func testAMouseThatVisitedThePCBringsTheWorkspaceBack() {
        later(3600)
        rules.wokeUp()
        XCTAssertNil(rules.monitorShows(pc, now: now))
        XCTAssertEqual(rules.devices([], on: pc, settling: true, visited: [master(1)], now: now)?.to, .mac)
        later(60)
        // Seen by the agent first.
        XCTAssertEqual(rules.move(to: pc, now: now)?.to, pc)
        XCTAssertNil(devices([keychron], on: .mac))
        later(60)
        rules.known[rules.known.firstIndex { $0.device.id == "m" }!].place = .mac
        XCTAssertNil(rules.devices([], on: pc, settling: true, visited: [master(1)], now: now))
        XCTAssertEqual(devices([keychron, master(0)], on: .mac, settling: true)?.to, .mac)
    }

    /// Switching the mouse to a sleeping laptop is what woke it up.
    func testAMouseThatWakesAThirdComputerBringsEverything() {
        let laptop = ComputerID("laptop")
        XCTAssertNil(devices([keychron], on: .mac))
        XCTAssertEqual(devices([master(1)], on: pc)?.to, pc)
        later(3600)
        rules.online.insert(laptop)
        XCTAssertNil(devices([], on: pc))
        XCTAssertEqual(devices([master(2)], on: laptop, settling: true)?.to, laptop)
    }

    /// The PC's agent is back within seconds and still lists the mouse that just went to the Mac.
    func testAnOldListDoesntTakeTheMouseBack() {
        XCTAssertNil(devices([keychron, master(0)], on: .mac))
        XCTAssertNil(devices([master(1)], on: pc, settling: true))
        XCTAssertEqual(rules.current, .mac)
        XCTAssertNil(devices([], on: pc))
        XCTAssertEqual(rules.known.first { $0.device.id == "m" }?.place, .mac)
    }

    /// The PC just woke up, and the Mac still lists the mouse for a moment after it was switched there.
    func testAMouseThatLeavesLateBringsEverything() {
        XCTAssertNil(devices([keychron, master(0)], on: .mac))
        XCTAssertNil(devices([master(1)], on: pc, settling: true))
        later(3)
        XCTAssertEqual(devices([keychron], on: .mac)?.to, pc)
        later(60)
        XCTAssertNil(devices([], on: pc))
        XCTAssertEqual(devices([keychron, master(0)], on: .mac)?.to, .mac)
    }

    /// The same with a keyboard that has no number of its own to be recognised by.
    func testAKeyboardThatLeavesLateBringsEverything() {
        XCTAssertNil(devices([keychron], on: pc, settling: true))
        later(3)
        XCTAssertEqual(devices([master(0)], on: .mac), .init(to: pc, send: [.init(computer: .mac, device: "m", host: 1)]))
        XCTAssertEqual(rules.known.count, 2)
    }

    /// The Mac woke up and can't switch the monitor by itself. The PC's agent comes back a little later.
    func testAnAgentThatMissedAMove() {
        _ = rules.move(to: pc, now: now)
        later(3600)
        let asleep = now
        rules.wokeUp()
        XCTAssertFalse(rules.missedMove(pc, on: "a", awaySince: asleep, now: now))
        _ = rules.move(to: .mac, now: now)
        later(15)
        XCTAssertTrue(rules.missedMove(pc, on: "a", awaySince: asleep, now: now))
        XCTAssertFalse(rules.missedMove(.mac, on: "a", awaySince: asleep, now: now))
        var arrived = rules
        arrived.saw(.mac, on: "a")
        XCTAssertFalse(arrived.missedMove(pc, on: "a", awaySince: asleep, now: now))
        XCTAssertTrue(arrived.missedMove(pc, on: "b", awaySince: asleep, now: now), "another monitor can still have missed it")
        // The PC was off all night, and in the morning the user chooses it with the monitor's button.
        later(36_000)
        XCTAssertFalse(rules.missedMove(pc, on: "a", awaySince: asleep, now: now))
        XCTAssertEqual(rules.monitorShows(pc, now: now)?.to, pc)
    }

    /// The PC's own keyboard, the same model as the Mac's, woke up while the Mac slept.
    func testATwinThatStaysIsNotAVisit() {
        XCTAssertNil(devices([keychron], on: pc, settling: true))
        later(60)
        XCTAssertNil(rules.devices([], on: pc, settling: true, visited: [keychron], now: now))
    }

    /// The PC restarts into its other system, which has an agent of its own.
    func testAPCsOtherSystemDoesntTakeTheWorkspace() {
        let other = ComputerID("other"), wired = InputDevice(id: "w", kind: .keyboard, name: "Wired", bus: "usb", vendor: 5, product: 6)
        XCTAssertNil(devices([wired], on: pc, settling: true))
        rules.offline(pc, now: now)
        later(60)
        rules.online.insert(other)
        XCTAssertNil(devices([wired], on: other, settling: true))
        XCTAssertEqual(rules.current, .mac)
    }

    /// Someone suspends the PC and presses the button of the USB switch.
    func testAWiredKeyboardLeavesAPCThatSleeps() {
        let wired = InputDevice(id: "w", kind: .keyboard, name: "Wired", bus: "usb", vendor: 5, product: 6)
        XCTAssertEqual(devices([wired], on: pc)?.to, pc)
        later(60)
        XCTAssertEqual(devices([wired], on: .mac)?.to, .mac)
        later(15)
        rules.offline(pc, now: now)
        XCTAssertEqual(rules.known.filter { $0.device.name == "Wired" }.map(\.place), [.mac])
        later(60)
        rules.online.insert(pc)
        XCTAssertNil(devices([], on: pc, settling: true))
        XCTAssertNil(devices([], on: .mac))
        XCTAssertEqual(devices([wired], on: pc)?.to, pc)
    }

    /// Channels count from 0.
    func testAMouseFollowsToItsFirstChannel() {
        XCTAssertEqual(rules.move(to: pc, now: now)?.send.map(\.host), [1])
        later(60)
        XCTAssertNil(devices([keychron], on: .mac))
        XCTAssertNil(devices([master(1)], on: pc))
        XCTAssertEqual(rules.move(to: .mac, now: now)?.send.map(\.host), [0])
    }

    func testAMouseIsNotSentToAComputerThatIsOff() {
        rules.offline(pc, now: now)
        XCTAssertEqual(rules.move(to: pc, now: now), .init(to: pc))
    }

    /// Two keyboards of the same model, one on each computer.
    func testTwoOfTheSameModelStayApart() {
        XCTAssertNil(devices([keychron], on: pc, settling: true))
        XCTAssertEqual(rules.known.filter { $0.device.name == "Keychron K2" }.map(\.place), [.mac, pc])
        later(60)
        XCTAssertNil(devices([], on: pc))
        later(60)
        XCTAssertNil(devices([keychron], on: pc), "the PC's own keyboard woke up")
    }

    /// The Mac still lists the keyboard for a few seconds after it's switched to the PC.
    func testAKeyboardThatArrivesBeforeItLeft() {
        XCTAssertEqual(devices([keychron], on: pc)?.to, pc)
        later(4)
        XCTAssertNil(devices([], on: .mac))
        XCTAssertEqual(rules.known.count, 2)
        later(60)
        XCTAssertNil(devices([], on: pc))
        XCTAssertEqual(devices([keychron], on: .mac)?.to, .mac)
    }

    func testKeyPressesOnlyCountWhenChosen() {
        _ = rules.monitorShows(pc, now: now)
        later(60)
        XCTAssertNil(rules.key(on: .mac, device: "k", now: now))
        rules.known[rules.known.firstIndex { $0.device.id == "k" }!].keysCount = true
        XCTAssertEqual(rules.key(on: .mac, device: "k", now: now)?.to, .mac)
        XCTAssertNil(rules.key(on: .mac, device: "k", now: now))
    }

    func testWhatIsLeftToLearn() {
        let third = ComputerID("third")
        XCTAssertTrue(rules.toLearn([.mac, pc]).isEmpty)
        XCTAssertEqual(rules.toLearn([.mac, pc, third]).map(\.missing), [third])
    }
}

final class WorkspaceModelTests: XCTestCase {
    func testAFileFromAnOlderVersion() throws {
        let config = try JSONDecoder().decode(WorkspaceConfig.self, from: Data(#"{"notShared":["a"]}"#.utf8))
        XCTAssertEqual(config, WorkspaceConfig(notShared: ["a"]))
    }

    func testTheSameMonitorOnTwoComputers() {
        let hdmi = MonitorIdentity(maker: "DEL", product: 1, serial: 77, name: "DELL U2723QE")
        func other(_ maker: String, _ product: Int, _ serial: UInt32, _ name: String = "DELL U2723QE") -> MonitorIdentity.Match {
            hdmi.match(.init(maker: maker, product: product, serial: serial, name: name))
        }
        XCTAssertEqual(other("DEL", 2, 77), .same)            // another product number on DisplayPort
        XCTAssertEqual(other("DEL", 1, 78), .different)       // two of the same model
        XCTAssertEqual(other("DEL", 1, 0), .maybe)
        XCTAssertEqual(other("DEL", 9, 0, "Other"), .different)
        XCTAssertEqual(other("GSM", 1, 77), .different)
        XCTAssertEqual(MonitorIdentity.maker(0x10AC), "DEL")
    }

    func testTheSameDeviceOnTwoSystems() {
        func d(_ name: String, _ product: Int = 1, unit: String? = nil) -> InputDevice {
            .init(id: name, kind: .mouse, name: name, bus: "usb", vendor: 0x46D, product: product, unit: unit)
        }
        XCTAssertTrue(d("Logitech MX Master 3S", 2).isSame(as: d("MX Master 3S")))
        XCTAssertTrue(d("").isSame(as: d("MX Master 3S")))
        XCTAssertTrue(d("Broadcom Bluetooth Wireless  Keyboard").isSame(as: d("Keychron K2")))
        XCTAssertFalse(d("Broadcom Bluetooth Wireless  Keyboard", 2).isSame(as: d("Keychron K2")))
        XCTAssertFalse(d("Keychron K2").isSame(as: d("Keychron K8")))
        XCTAssertFalse(d("MX Master 3S", unit: "a").isSame(as: d("MX Master 3S", unit: "b")))
        XCTAssertTrue(d("", unit: "a").isSame(as: d("Other", 9, unit: "a")))
    }

    func testTheFileKeepsEverything() throws {
        let home = try FakeHome(), pc = ComputerID("pc")
        var config = WorkspaceConfig()
        config.computers = [.init(id: pc, name: "desk-pc", os: "linux", user: "me", home: "/home/me", key: Data([1, 2]))]
        config.monitors = [.init(identity: .init(maker: "DEL", product: 1, serial: 7, name: "U2723QE"), keys: [pc: "x"],
                                 inputs: [.mac: .init(write: 17), pc: .init(write: 15, read: 3)])]
        config.devices = [.init(device: .init(id: "m", kind: .mouse, name: "M", bus: "usb", vendor: 1, product: 2, unit: "u", hosts: 3, host: 0),
                                place: pc, channels: [.mac: 0, pc: nil], keysCount: true)]
        let file = home.folder("workspace.json")
        try config.save(file)
        XCTAssertEqual(try WorkspaceConfig.load(file), config)
        XCTAssertNil(try WorkspaceConfig.load(home.folder("none.json")))
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("\"pc\" : {"), "computers are the keys")
        XCTAssertTrue(config.monitors[0].isReady)
        XCTAssertEqual(config.monitors[0].computers(showing: 3), [pc])
        XCTAssertEqual(config.monitors[0].computers(showing: 17), [.mac])
        XCTAssertEqual(config.monitors[0].computers(showing: 18), [])
    }

    /// Some monitors fill the other byte with something that means nothing.
    func testOnlyOneByteOfAnInputCounts() throws {
        let saved = try JSONDecoder().decode(WorkspaceConfig.Input.self, from: Data(#"{"write":3855,"read":3855,"works":true}"#.utf8))
        XCTAssertEqual(saved, .init(write: 15, works: true))
    }

    func testAnAgentsSessions() throws {
        let json = #"{"tools":["Codex"],"list":[{"id":"codex:a","tool":"codex","cwd":"C:\\Work\\atlas-web","status":"busy","since":1767348000000,"pendingTool":"Bash: npm test","lastEvent":"tool"},{"id":1}]}"#
        let found = try JSONDecoder().decode(AgentMessage.Sessions.self, from: Data(json.utf8))
        let sessions = found.list!.compactMap { $0.value?.session(on: ComputerID("pc")) }
        XCTAssertEqual(sessions.map(\.id), ["pc/codex:a"])
        XCTAssertEqual(sessions[0].tool, .codex)
        XCTAssertEqual(sessions[0].project, "atlas-web")
        XCTAssertEqual(sessions[0].headline, "Bash: npm test")
        XCTAssertEqual(sessions[0].since, utc("2026-01-02T10:00:00Z"))
    }
}

final class NoiseLinkTests: XCTestCase {
    private func connect() throws -> (Noise.Handshake, Noise.Handshake) {
        var a = Noise.Handshake(isInitiator: true, key: .init()), b = Noise.Handshake(isInitiator: false, key: .init())
        try b.read(a.write())
        try a.read(b.write())
        try b.read(a.write())
        XCTAssertTrue(a.isDone && b.isDone)
        XCTAssertEqual(a.hash, b.hash)
        return (a, b)
    }

    private func frames(_ data: Data) -> [Data] {
        var out: [Data] = [], left = data
        while !left.isEmpty {
            let n = Int(left[left.startIndex]) << 8 | Int(left[left.startIndex + 1])
            out.append(Data(left.dropFirst(2).prefix(n)))
            left = left.dropFirst(2 + n)
        }
        return out
    }

    func testMessagesOfAnySize() throws {
        let (a, b) = try connect()
        var mac = MessageStream(a), agent = MessageStream(b)
        for size in [1, 65_518, 65_519, 200_000] {
            let message = Data(repeating: 7, count: size)
            var got: Data?
            for f in frames(try mac.frames(for: message)) { got = try agent.message(from: f) }
            XCTAssertEqual(got, message)
        }
        let first = frames(try agent.frames(for: Data("a".utf8)))[0]
        XCTAssertEqual(try mac.message(from: first), Data("a".utf8))
        XCTAssertThrowsError(try mac.message(from: first), "the same message twice")
    }

    func testSomeoneInBetweenShowsAnotherCode() throws {
        let (a, b) = try connect(), (c, _) = try connect()
        let mine = Data(repeating: 1, count: 16), theirs = Data(repeating: 2, count: 16)
        func code(_ h: Noise.Handshake) -> String { Noise.Pairing.code(agent: theirs, mac: mine, handshake: h.hash) }
        XCTAssertEqual(code(a), code(b))
        XCTAssertNotEqual(code(a), code(c))
        XCTAssertNotEqual(Noise.Pairing.commitment(mine, handshake: a.hash), Noise.Pairing.commitment(mine, handshake: c.hash))
    }
}
