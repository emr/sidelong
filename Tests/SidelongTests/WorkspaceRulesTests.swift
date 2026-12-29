import XCTest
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

    /// The PC's agent never told that the mouse went to the Mac. Once it's updated, the next switch counts.
    func testAMouseThatNeverLeftThePCsListIsOnTheMac() {
        rules = WorkspaceRules(known: rules.known)
        rules.online = [.mac, pc]
        XCTAssertNil(devices([keychron], on: .mac, settling: true))
        XCTAssertNil(devices([master(1)], on: pc, settling: true))
        XCTAssertNil(devices([keychron, master(0)], on: .mac, settling: true))
        XCTAssertNil(rules.monitorShows(.mac, now: now))
        XCTAssertEqual(rules.known.first { $0.device.id == "m" }?.place, pc)
        later(600)
        rules.offline(pc, now: now)
        rules.online.insert(pc)
        XCTAssertNil(devices([], on: pc, settling: true))
        XCTAssertEqual(rules.known.first { $0.device.id == "m" }?.place, .mac)
        later(60)
        XCTAssertEqual(devices([master(1)], on: pc)?.to, pc)
    }

    /// It's back on the Mac before the Mac noticed that it was gone.
    func testAMouseThatIsSwitchedBackAtOnceBringsTheWorkspaceBack() {
        XCTAssertEqual(devices([master(1)], on: pc)?.to, pc)
        later(1.5)
        XCTAssertNil(devices([], on: pc))
        later(0.5)
        XCTAssertNil(devices([keychron], on: .mac))
        later(4)
        XCTAssertEqual(devices([keychron, master(0)], on: .mac)?.to, .mac)
    }

    /// The same after the PC's older agent listed the mouse for good, until it was updated.
    func testAMouseThatIsSwitchedBackAtOnceAfterAnOldList() {
        rules = WorkspaceRules(known: rules.known)
        rules.online = [.mac, pc]
        XCTAssertNil(devices([keychron], on: .mac, settling: true))
        XCTAssertNil(devices([master(1)], on: pc, settling: true))
        XCTAssertNil(devices([keychron, master(0)], on: .mac, settling: true))
        XCTAssertNil(rules.monitorShows(.mac, now: now))
        later(60)
        XCTAssertNil(devices([keychron], on: .mac))
        later(60)
        XCTAssertNil(devices([keychron, master(0)], on: .mac))
        XCTAssertNil(devices([], on: pc, settling: true))
        later(60)
        testAMouseThatIsSwitchedBackAtOnceBringsTheWorkspaceBack()
    }

    /// The PC's agent starts, and doesn't know the number of its mouse yet. The other one of the same model sleeps on the Mac.
    func testAMouseThatSleepsStaysWhereItIsWhenItsTwinShowsUp() {
        func twin(_ unit: String?) -> InputDevice {
            InputDevice(id: "m", kind: .mouse, name: "MX Master 3S", bus: "bluetooth", vendor: 0x46D, product: 0xB034, unit: unit, hosts: 3, host: 1)
        }
        rules.known.append(.init(device: twin("u2"), place: pc))
        XCTAssertEqual(rules.move(to: pc, now: now)?.to, pc)
        XCTAssertNil(devices([keychron], on: .mac))
        later(60)
        XCTAssertNil(devices([twin(nil)], on: pc, settling: true))
        XCTAssertNil(devices([twin("u2")], on: pc, settling: true))
        later(60)
        XCTAssertNil(devices([keychron, master(0)], on: .mac), "it woke up")
    }

    /// The PC's older agent goes on listing the mouse, which sleeps on the Mac.
    func testAnOldListDoesntTakeAMouseThatSleeps() {
        XCTAssertNil(devices([master(1)], on: pc, settling: true))
        later(600)
        XCTAssertNil(devices([keychron], on: .mac))
        XCTAssertEqual(rules.known.first { $0.device.id == "m" }?.place, .mac)
        XCTAssertNil(devices([], on: pc, settling: true))
        XCTAssertEqual(devices([master(1)], on: pc)?.to, pc)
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

    /// The monitor shows the Mac on, so the command to show the PC got lost.
    func testAMonitorThatDidNotGetTheSwitch() {
        XCTAssertFalse(rules.isOnItsWay("a", now: now), "nothing moved yet")
        _ = rules.move(to: pc, now: now)
        later(15)
        rules.saw(.mac, on: "a")
        XCTAssertTrue(rules.isOnItsWay("a", now: now))
        rules.saw(pc, on: "a")
        XCTAssertFalse(rules.isOnItsWay("a", now: now))
        XCTAssertTrue(rules.isOnItsWay("b", now: now))
        // Later the user may have chosen the Mac with the monitor's own buttons.
        later(60)
        XCTAssertFalse(rules.isOnItsWay("b", now: now))
        // One that brought the workspace is there already.
        XCTAssertEqual(rules.monitorShows(.mac, on: "a", now: now)?.to, .mac)
        XCTAssertFalse(rules.isOnItsWay("a", now: now))
        XCTAssertTrue(rules.isOnItsWay("b", now: now))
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

    /// The user worked on the PC, which went to sleep, and chose the Mac before the PC's agent was back.
    func testWhatAComputerMissedIsFetched() {
        XCTAssertEqual(devices([master(1)], on: pc)?.to, pc)
        XCTAssertNil(devices([keychron], on: .mac))
        later(60)
        rules.offline(pc, now: now)
        XCTAssertEqual(rules.move(to: .mac, now: now), .init(to: .mac))
        later(15)
        rules.online.insert(pc)
        XCTAssertEqual(devices([master(1)], on: pc, settling: true), .init(to: .mac, send: [.init(computer: pc, device: "m", host: 0)]))
        XCTAssertNil(devices([master(1)], on: pc), "once")
    }

    /// The user chose the PC while it slept, and then woke it.
    func testWhatAComputerMissedIsSent() {
        rules.offline(pc, now: now)
        XCTAssertEqual(rules.move(to: pc, now: now), .init(to: pc))
        later(20)
        rules.online.insert(pc)
        XCTAssertEqual(devices([], on: pc, settling: true), .init(to: pc, send: [.init(computer: .mac, device: "m", host: 1)]))
    }

    func testWhatAComputerMissedLongAgoStays() {
        rules.offline(pc, now: now)
        _ = rules.move(to: pc, now: now)
        later(200)
        rules.online.insert(pc)
        XCTAssertNil(devices([], on: pc, settling: true), "the user may have chosen otherwise meanwhile")
        rules.offline(pc, now: now)
        _ = rules.move(to: .mac, now: now)
        _ = rules.move(to: pc, now: now)
        _ = rules.move(to: .mac, now: now)
        rules.online.insert(pc)
        XCTAssertNil(devices([], on: pc, settling: true), "the workspace is where its devices are")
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

/// The same for a wireless receiver on a USB switch, which takes the keyboard or mouse on it along.
final class SwitchedReceiverTests: XCTestCase {
    private let pc = ComputerID("pc")
    private var now = utc("2026-01-02T10:00:00Z")
    private var rules = WorkspaceRules()
    private var bolt: InputDevice { d("USB Receiver", 0x46D, 0xC548, id: "r").sorted! }

    private func d(_ name: String, bus: String = "usb", _ vendor: Int = 1, _ product: Int = 2, id: String? = nil, unit: String? = nil) -> InputDevice {
        .init(id: id ?? name, kind: .init(named: name) ?? .keyboard, name: name, bus: bus, vendor: vendor, product: product, unit: unit)
    }

    private func devices(_ list: [InputDevice], on c: ComputerID, settling: Bool = false) -> ComputerID? {
        rules.devices(list, on: c, settling: settling, now: now)?.to
    }

    private func start(_ mac: [InputDevice], _ other: [InputDevice]) {
        rules = WorkspaceRules()
        rules.online = [.mac, pc]
        XCTAssertNil(devices(mac, on: .mac, settling: true))
        XCTAssertNil(devices(other, on: pc, settling: true))
        XCTAssertNil(rules.monitorShows(.mac, now: now))
        now += 60
    }

    func testAReceiverOnASwitchMovesTheWorkspace() {
        start([bolt], [])
        XCTAssertNil(devices([], on: .mac))
        now += 1
        XCTAssertFalse(rules.known[0].isSwitchedReceiver)
        XCTAssertEqual(devices([bolt], on: pc), pc)
        XCTAssertEqual(rules.known.map(\.place), [pc])
        // Now it's known to move, and may take its time.
        XCTAssertTrue(rules.known[0].isSwitchedReceiver)
        now += 60
        XCTAssertNil(devices([], on: pc))
        now += 60
        XCTAssertEqual(devices([bolt], on: .mac), .mac)
        now += 60
        // The other computer may tell late that it's gone.
        XCTAssertEqual(devices([bolt], on: pc), pc)
        now += 1
        XCTAssertNil(devices([], on: .mac))
        XCTAssertEqual(rules.known.map(\.place), [pc])
        // The user pressed a button instead of the one of the switch.
        now += 60
        XCTAssertNotNil(rules.move(to: .mac, now: now))
        XCTAssertEqual(rules.leftBehind(now: now + 60).map(\.place), [pc])
        rules.known[0].device.tells = true
        XCTAssertEqual(rules.leftBehind(now: now + 60).count, 0, "what's on it is listed itself")
    }

    /// The PC sleeps and can't tell that the receiver has left.
    func testAReceiverLeavesAPCThatSleeps() {
        start([bolt], [])
        XCTAssertNil(devices([], on: .mac))
        XCTAssertEqual(devices([bolt], on: pc), pc)
        now += 60
        XCTAssertEqual(devices([bolt], on: .mac), .mac)
        now += 15
        rules.offline(pc, now: now)
        now += 60
        rules.online.insert(pc)
        XCTAssertNil(devices([], on: pc, settling: true))
        for _ in 0..<2 {
            now += 60
            XCTAssertNil(devices([], on: .mac))
            now += 8
            XCTAssertEqual(devices([bolt], on: pc), pc)
            now += 60
            XCTAssertNil(devices([], on: pc))
            now += 8
            XCTAssertEqual(devices([bolt], on: .mac), .mac)
        }
        XCTAssertEqual(rules.known.map(\.place), [.mac])
    }

    /// The PC already sleeps the first time, so the receiver is known twice for a while.
    func testAReceiverLeavesAPCThatSleepsTheFirstTime() {
        start([], [bolt])
        XCTAssertEqual(rules.move(to: pc, now: now)?.to, pc)
        rules.known[0].keysCount = true
        XCTAssertNil(devices([bolt], on: .mac))
        now += 15
        rules.offline(pc, now: now)
        now += 60
        rules.online.insert(pc)
        XCTAssertNil(devices([], on: pc, settling: true))
        XCTAssertEqual(rules.move(to: .mac, now: now)?.to, .mac)
        for gap in [1.0, 8] {
            now += 60
            XCTAssertNil(devices([], on: .mac))
            now += gap
            XCTAssertEqual(devices([bolt], on: pc), pc)
            now += 60
            XCTAssertNil(devices([], on: pc))
            now += gap
            XCTAssertEqual(devices([bolt], on: .mac), .mac)
        }
        XCTAssertEqual(rules.known.map(\.place), [.mac])
        XCTAssertTrue(rules.known[0].isSwitchedReceiver && rules.known[0].keysCount)
    }

    /// The switch wakes the PC up, and its user goes back at once.
    func testAReceiverComesBackAtOnce() {
        start([bolt], [])
        XCTAssertNil(devices([], on: .mac))
        XCTAssertEqual(devices([bolt], on: pc), pc)
        now += 60
        XCTAssertNil(devices([], on: pc))
        XCTAssertEqual(devices([bolt], on: .mac), .mac)
        now += 60
        XCTAssertNil(devices([], on: .mac))
        now += 1
        XCTAssertEqual(devices([bolt], on: pc, settling: true), pc)
        now += 2
        XCTAssertNil(devices([], on: pc))
        XCTAssertEqual(devices([bolt], on: .mac), .mac)
    }

    /// Someone plugs in another one like the one on the switch, and both stay. One that drops out for a moment moves nothing.
    func testAReceiverLikeTheOneOnTheSwitch() {
        start([bolt], [])
        XCTAssertNil(devices([], on: .mac))
        XCTAssertEqual(devices([bolt], on: pc), pc)
        now += 60
        XCTAssertNil(devices([], on: pc))
        XCTAssertEqual(devices([bolt], on: .mac), .mac)
        now += 60
        XCTAssertEqual(devices([bolt], on: pc), pc)
        for c in [.mac, pc, .mac, pc] {
            now += 60
            XCTAssertNil(devices([], on: c))
            now += 1
            XCTAssertNil(devices([bolt], on: c))
        }
    }

    /// One for the keyboard and one for the mouse.
    func testTwoReceiversOnASwitch() {
        let other = d("USB Receiver", 0x46D, 0xC548, id: "r#2").sorted!
        start([bolt, other], [])
        XCTAssertNil(devices([], on: .mac))
        now += 1
        XCTAssertEqual(devices([bolt, other], on: pc), pc)
        XCTAssertEqual(rules.known.map(\.isSwitchedReceiver), [true, true])
        // One by one.
        now += 60
        XCTAssertNil(devices([other], on: pc))
        XCTAssertNil(devices([], on: pc))
        XCTAssertEqual(devices([bolt], on: .mac), .mac)
        XCTAssertNil(devices([bolt, other], on: .mac))
        XCTAssertEqual(rules.known.map(\.place), [.mac, .mac])
    }

    /// Some makers give each receiver the same serial number.
    func testReceiversWithTheSameNumberThatStay() {
        var one = bolt
        one.unit = one.receiverUnit(serial: "000000000000")
        start([one], [one])
        XCTAssertEqual(rules.known.map(\.place), [.mac, pc])
        XCTAssertNil(devices([one, d("Keychron K2")], on: .mac, settling: true))
        for c in [pc, .mac] {
            now += 60
            XCTAssertNil(devices([], on: c))
            now += 1
            XCTAssertNil(devices([one], on: c))
        }
        XCTAssertFalse(rules.known.contains(where: \.isSwitchedReceiver))
    }

    func testAReceiverThatTheOldComputerStillLists() {
        for serial in ["", "ab12"] { listedTwice(serial) }
    }

    private func listedTwice(_ serial: String) {
        var bolt = bolt
        bolt.unit = bolt.receiverUnit(serial: serial)
        start([bolt], [])
        rules.known[0].keysCount = true
        XCTAssertNil(devices([bolt], on: pc))
        now += 1
        XCTAssertEqual(devices([], on: .mac), pc)
        XCTAssertEqual(rules.known.map(\.place), [pc])
        XCTAssertTrue(rules.known[0].isSwitchedReceiver && rules.known[0].keysCount)
    }

    func testReceiversThatStayPluggedIn() {
        // One on each computer: a laptop leaves its dock and comes back.
        start([bolt], [bolt])
        XCTAssertNil(devices([], on: .mac))
        now += 1
        XCTAssertNil(devices([bolt], on: .mac))
        // The other one drops out for a moment right after.
        XCTAssertNil(devices([], on: pc))
        now += 1
        XCTAssertNil(devices([bolt], on: pc))
        XCTAssertEqual(rules.known.map(\.place), [.mac, pc])
        // Someone plugs one in elsewhere.
        start([bolt], [])
        rules.known[0].keysCount = true
        XCTAssertNil(devices([], on: .mac))
        now += 30
        XCTAssertNil(devices([bolt], on: pc))
        XCTAssertEqual(rules.known.map(\.place), [pc])
        XCTAssertTrue(rules.known[0].keysCount && !rules.known[0].isSwitchedReceiver)
        // A computer that starts lists what it has.
        start([bolt], [])
        XCTAssertNil(devices([], on: .mac))
        XCTAssertNil(devices([bolt], on: pc, settling: true))
        XCTAssertFalse(rules.known.contains(where: \.isSwitchedReceiver))
        // Another model.
        start([bolt], [])
        XCTAssertNil(devices([], on: .mac))
        XCTAssertNil(devices([d("USB Receiver", 0x46D, 0xC547).sorted!], on: pc))
        XCTAssertFalse(rules.known.contains(where: \.isSwitchedReceiver))
    }

    /// Typing on a keyboard with a receiver can switch, too.
    func testTypingThroughAReceiver() {
        start([], [bolt])
        XCTAssertNil(rules.key(on: pc, device: "r", now: now))
        rules.known[0].keysCount = true
        XCTAssertEqual(rules.key(on: pc, device: "r", now: now)?.to, pc)
    }
}
