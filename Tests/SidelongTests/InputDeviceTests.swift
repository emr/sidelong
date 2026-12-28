import XCTest
@testable import Sidelong

/// Which of the things that call themselves a keyboard or mouse count, with made-up devices.
final class InputDeviceTests: XCTestCase {
    private let pc = ComputerID("pc")

    private func d(_ name: String, bus: String = "usb", _ vendor: Int = 1, _ product: Int = 2, id: String? = nil, unit: String? = nil) -> InputDevice {
        .init(id: id ?? name, kind: .init(named: name) ?? .keyboard, name: name, bus: bus, vendor: vendor, product: product, unit: unit)
    }

    func testReceiversAreMarked() {
        func isReceiver(_ d: InputDevice) -> Bool? { d.sorted?.isReceiver }
        for receiver in [d("USB Receiver", 0x46D, 0xC548), d("Keychron Link", 0x3434, 0xD030), d("Microsoft 2.4GHz Transceiver v9.0", 0x45E, 0x745),
                         d("ELECOM Bridge G1000", 0x56E, 0x1A9), d("2.4G Dongle"), d("", 0x46D, 0xC52B), d("Razer Viper", 0x1532, 0x7B)] {
            XCTAssertEqual(isReceiver(receiver), true, receiver.name)
        }
        for device in [d("Ploopy Nano"), d("G502 LIGHTSPEED Wireless Gaming Mouse", 0x46D, 0xC08D), d("Keychron K2", 0x3434, 0x220),
                       d("G915 TKL LIGHTSPEED", bus: "bluetooth", 0x46D, 0xB35F), d("Linkbuds Keys")] {
            XCTAssertEqual(device.sorted, device)
        }
        for other in ["YubiKey OTP+FIDO+CCID", "Barcode Scanner", "Touch Screen", "Touchscreen"] { XCTAssertNil(d(other).sorted, other) }
    }

    /// The agent sorts them the same way.
    func testTheAgentKnowsTheSameReceivers() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../agent/internal/input/device.go")
        let theirs = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "var receivers = strings.Fields(`")[1].components(separatedBy: "`)")[0]
        XCTAssertEqual(InputDevice.receivers, Set(theirs.split(whereSeparator: \.isWhitespace).map(String.init)))
    }

    func testMiceThatSoundLikeAKeyboard() {
        XCTAssertEqual(InputDevice.Kind(named: "Keychron M6 8K"), .mouse)
        XCTAssertEqual(InputDevice.Kind(named: "Keychron K2"), .keyboard)
        XCTAssertEqual(InputDevice.Kind(named: "BT5.0 KB"), .keyboard)
        XCTAssertNil(InputDevice.Kind(named: "HHKB-Studio1"))
        XCTAssertFalse(d("Surface Keyboard").isSame(as: d("Surface Mouse")))
        XCTAssertFalse(d("BT5.0 KB").isSame(as: d("BT5.0 Mouse")))
        XCTAssertFalse(d("Dell Wireless Keyboard").isSame(as: d("Dell Mouse MS5320W")))
    }

    func testAKeyboardWithANameForEachComputer() {
        func same(_ a: String, _ b: String, product: Int = 2) -> Bool { d(a, bus: "bluetooth").isSame(as: d(b, bus: "bluetooth", 1, product)) }
        XCTAssertTrue(same("HHKB-Studio1", "HHKB-Studio3"))
        XCTAssertTrue(same("Kick75 IO-1", "Kick75 IO-2"))
        XCTAssertTrue(same("Akko 3098BT-1", "AKKO 3098 BT3.0"))
        XCTAssertTrue(same("XS speed 1", "XS speed 2"))
        XCTAssertFalse(same("HHKB-Studio1", "HHKB-Studio3", product: 3))
        // Different ones with the same chip.
        XCTAssertFalse(same("Keychron K2", "Keychron K8"))
        XCTAssertFalse(d("Kick75 IO-1").isSame(as: d("Kick75 IO-2")), "on a cable there are no slots")
        // As Linux calls them.
        XCTAssertTrue(same("HHKB-Studio1 Keyboard", "HHKB-Studio3"))
        XCTAssertTrue(same("HHKB-Hybrid_1 Keyboard", "HHKB-Hybrid_2"))
        XCTAssertTrue(same("Air75-1 Keyboard", "Air75-2 Keyboard"))
        XCTAssertFalse(same("Air75-1 Keyboard", "Air96-1"))
    }

    func testReceiversAreComparedByTheirNumbers() {
        func receiver(_ product: Int, _ serial: String = "") -> InputDevice {
            var r = d("USB Receiver", 0x46D, product)
            r.unit = r.receiverUnit(serial: serial)
            return r.sorted!
        }
        let bolt = receiver(0xC548), one = receiver(0xC547, "Ab12"), other = receiver(0xC547, "CD34")
        XCTAssertTrue(bolt.isSame(as: receiver(0xC548)))
        XCTAssertFalse(bolt.isSame(as: one))
        XCTAssertFalse(one.isSame(as: other))
        XCTAssertTrue(one.isSame(as: receiver(0xC547, "AB12")))
        XCTAssertTrue(one.isSame(as: receiver(0xC547)), "not every system tells the serial number")
        XCTAssertEqual(one.unit, "046d:c547:" + InputDevice.hash("ab12"))
        XCTAssertEqual(InputDevice.hash("ab12").count, 8)
        var mouse = bolt
        mouse.isReceiver = nil
        XCTAssertFalse(bolt.isSame(as: mouse))
        for (rule, isIt) in [(one.receiverUnit, true), ("046d:c547", true), (other.receiverUnit, false), ("046d:c548", false)] {
            XCTAssertEqual(one.isReceiver(rule), isIt, rule)
        }
        XCTAssertTrue(receiver(0xC547).isReceiver(one.receiverUnit))
        XCTAssertFalse(receiver(0xC548).isReceiver(one.receiverUnit))
    }

    // MARK: On a USB switch

    private var now = utc("2026-01-02T10:00:00Z")
    private var rules = WorkspaceRules()
    private var bolt: InputDevice { d("USB Receiver", 0x46D, 0xC548, id: "r").sorted! }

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

    /// A Mac with an older version reads the same message, and would show receivers as keyboards.
    func testWhatAComputerTells() throws {
        let sent = AgentMessage.Devices([d("Keychron K2"), bolt], settling: false)
        XCTAssertEqual(sent.list?.map(\.name), ["Keychron K2"])
        let got = try JSONDecoder().decode(AgentMessage.Devices.self, from: JSONEncoder().encode(sent))
        XCTAssertEqual(got.all, [d("Keychron K2"), bolt])
        // An older agent takes some for keyboards itself.
        let old = #"{"settling": false, "list": [{"id": "a", "kind": "keyboard", "name": "Keychron Link", "bus": "usb", "vendor": 13364, "product": 53296}]}"#
        XCTAssertEqual(try JSONDecoder().decode(AgentMessage.Devices.self, from: Data(old.utf8)).all.map(\.isReceiver), [true])
    }
}
