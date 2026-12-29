import XCTest
@testable import Sidelong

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
        func d(_ name: String, _ product: Int = 1, unit: String? = nil, bus: String = "usb", vendor: Int = 0x46D) -> InputDevice {
            .init(id: name, kind: .mouse, name: name, bus: bus, vendor: vendor, product: product, unit: unit)
        }
        XCTAssertTrue(d("Logitech MX Master 3S", 2, bus: "bluetooth").isSame(as: d("MX Master 3S")), "on a cable and over Bluetooth")
        XCTAssertFalse(d("Logitech MX Master 3S", 2).isSame(as: d("MX Master 3S")), "both on a cable")
        XCTAssertFalse(d("Keychron K1", bus: "bluetooth").isSame(as: d("Keychron K10", bus: "bluetooth")))
        XCTAssertTrue(d("Keychron K2", bus: "bluetooth").isSame(as: d("Keychron K2 Pro", bus: "bluetooth")))
        XCTAssertFalse(d("USB Optical Mouse", vendor: 1).isSame(as: d("USB Optical Mouse", vendor: 2)), "two cheap ones")
        XCTAssertTrue(d("Keychron K2", 5, bus: "bluetooth").isSame(as: d("Keychron K2")))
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
        XCTAssertEqual(config.monitors[0].computers(showing: 3), [pc])
        XCTAssertEqual(config.monitors[0].computers(showing: 17), [.mac])
        XCTAssertEqual(config.monitors[0].computers(showing: 18), [])
    }

    /// Some monitors fill the other byte with something that means nothing.
    func testOnlyOneByteOfAnInputCounts() throws {
        let saved = try JSONDecoder().decode(WorkspaceConfig.Input.self, from: Data(#"{"write":3855,"read":3855,"works":true}"#.utf8))
        XCTAssertEqual(saved, .init(write: 15, works: true))
    }
}
