import XCTest
@testable import Sidelong

/// Which of the things that call themselves a keyboard or mouse count, with made-up devices.
final class InputDeviceTests: XCTestCase {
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
}
