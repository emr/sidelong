import XCTest
@testable import Sidelong

/// The picture of the desk in the setup, with made-up devices.
final class DeskTests: XCTestCase {
    private let pc = ComputerID("pc"), laptop = ComputerID("laptop")
    private var config = WorkspaceConfig()

    private func device(_ name: String, _ kind: InputDevice.Kind = .keyboard, bus: String = "bluetooth", vendor: Int = 1, hosts: Int? = nil,
                        on place: ComputerID = .mac, channels: [ComputerID: Int?] = [:], keysCount: Bool = false) -> WorkspaceConfig.Device {
        .init(device: .init(id: name, kind: kind, name: name, bus: bus, vendor: vendor, product: 2, hosts: hosts), place: place,
              channels: channels, keysCount: keysCount)
    }

    private func desk(current: ComputerID? = .mac, shows: Int? = nil, on: [ComputerID] = [.mac, ComputerID("pc")]) -> Desk {
        Desk(config, current: current, shows: shows.map { [config.monitors[0].id: $0] } ?? [:], isOn: on.contains)
    }

    override func setUp() {
        config.computers = [.init(id: pc, name: "desk-pc", os: "windows", user: "", home: "", key: Data())]
        config.monitors = [.init(identity: .init(maker: "DEL", product: 1, serial: 7, name: "U2723QE"), keys: [pc: "a"],
                                 inputs: [.mac: .init(write: 17), pc: .init(write: 15)])]
        config.devices = [device("MX Master 3S", .mouse, hosts: 3, on: pc, channels: [.mac: 0, pc: 1]), device("Keychron K2")]
    }

    func testWhatStartsASwitchAndWhatComesAlong() {
        // One that's plugged in stays, unless typing on it counts. So does one that went through a USB switch.
        config.devices += [device("Desk Keyboard", bus: "usb", keysCount: true), device("Cheap Mouse", .mouse, bus: "usb"),
                           device("Shared Mouse", .mouse, bus: "usb", channels: [.mac: nil, pc: nil])]
        let d = desk(shows: 17)
        XCTAssertEqual(d.starts.map(\.name), ["MX Master 3S", "Keychron K2", "Shared Mouse", "Typing on Desk Keyboard", "U2723QE", "A button here"])
        XCTAssertEqual(d.comeAlong.map(\.name), ["U2723QE", "MX Master 3S"])
        XCTAssertEqual(d.byHand.map(\.name), ["Keychron K2", "Shared Mouse"])
        // A monitor that doesn't tell what it shows can't start one.
        for shows in [0, nil] { XCTAssertFalse(desk(shows: shows).starts.contains { $0.kind == .monitor }) }
        XCTAssertEqual(desk(shows: 0).comeAlong, d.comeAlong)
        XCTAssertTrue((d.starts + d.comeAlong + d.byHand).allSatisfy(\.isLearned))
    }

    func testReceivers() {
        func receiver(_ name: String, _ kind: InputDevice.Kind, channels: [ComputerID: Int?] = [:]) -> WorkspaceConfig.Device {
            var d = device(name, kind, bus: "usb", on: pc, channels: channels)
            d.device.isReceiver = true
            return d
        }
        // A keyboard may be on one, which can count. A mouse has nothing to choose, until a USB switch takes it along.
        config.devices = [receiver("Keyboard Dongle", .keyboard), receiver("Mouse Dongle", .mouse),
                          receiver("Switched Dongle", .mouse, channels: [.mac: nil, pc: nil])]
        XCTAssertEqual(desk().devices.map(\.name), ["Keyboard Dongle", "Switched Dongle"])
        XCTAssertEqual(desk().starts.map(\.name), ["Switched Dongle", "A button here"])
        // Logitech's tell what's on them.
        config.devices = [receiver("USB Receiver", .keyboard), device("MX Keys", bus: "receiver", hosts: 3)]
        config.devices[0].device.tells = true
        XCTAssertEqual(desk().devices.map(\.name), ["MX Keys"])
    }

    func testKeyboardsThatStay() {
        config.monitors = []
        config.devices = [device("Magic Keyboard", vendor: 0x4C), device("Keychron K2", keysCount: true)]
        XCTAssertEqual(desk().starts.map(\.name), ["Typing on Keychron K2", "A button here"])
        XCTAssertTrue(desk().comeAlong.isEmpty && desk().byHand.isEmpty)
        // Some use Apple's USB number.
        config.devices[1] = device("Keychron K2", vendor: 0x05AC)
        XCTAssertEqual(desk().byHand.map(\.name), ["Keychron K2"])
        config.devices[1].keysCount = true
        XCTAssertTrue(desk().byHand.isEmpty)
        // It was on both after all.
        config.devices[1].channels = [.mac: nil, pc: nil]
        XCTAssertEqual(desk().byHand.map(\.name), ["Keychron K2"])
    }

    func testAPCWithTwoSystems() {
        config.computers.append(.init(id: laptop, name: "atlas", os: "linux", user: "", home: "", key: Data()))
        config.monitors[0].keys[laptop] = "b"
        config.monitors[0].inputs[laptop] = .init(write: 15)
        config.devices = [device("Wired Keyboard", bus: "usb", on: pc, channels: [pc: nil, laptop: nil])]
        XCTAssertTrue(desk().byHand.isEmpty, "it never left the PC")
    }

    func testWhatIsAway() {
        let d = Desk(config, current: .mac, shows: [:], away: [config.devices[1].id], isOn: { _ in true })
        XCTAssertEqual(d.devices.map(\.isConnected), [true, false])
    }

    func testAMonitorThatOnlySomeShare() {
        config.computers.append(.init(id: laptop, name: "atlas", os: "linux", user: "", home: "", key: Data()))
        XCTAssertEqual(desk().monitors[0].cables.map(\.computer), [.mac, pc])
        XCTAssertTrue(desk().monitors[0].cables.allSatisfy(\.isKnown))
    }

    func testAMonitorThatStaysAsItIs() {
        config.monitors[0].staysPut = true
        let d = desk(shows: 17)
        XCTAssertFalse(d.starts.contains { $0.kind == .monitor })
        XCTAssertFalse(d.comeAlong.contains { $0.kind == .monitor })
        XCTAssertNil(desk().monitors[0].shows)
    }

    func testWhatIsLeftToLearn() {
        config.monitors[0].inputs[pc] = nil
        config.devices[0].channels[pc] = nil
        XCTAssertEqual(desk().comeAlong.map(\.isLearned), [false, false])
        XCTAssertEqual(desk().monitors[0].cables, [.init(computer: .mac, isKnown: true, port: "HDMI 1"), .init(computer: pc, isKnown: false, port: nil)])
        // The mouse can't be switched to a computer that's off anyway.
        XCTAssertTrue(desk(on: [.mac]).devices[0].isLearned)
    }

    func testWhatTheMonitorShows() {
        XCTAssertEqual(desk(shows: 15).monitors[0].shows, pc)
        XCTAssertNil(desk(shows: 18).monitors[0].shows, "an input that isn't in the workspace")
        // It doesn't tell.
        XCTAssertEqual(desk(current: pc, shows: 0).monitors[0].shows, pc)
        XCTAssertEqual(desk(current: pc).monitors[0].shows, pc)
        // Two systems of one PC.
        config.computers.append(.init(id: laptop, name: "atlas", os: "linux", user: "", home: "", key: Data()))
        config.monitors[0].keys[laptop] = "b"
        config.monitors[0].inputs[laptop] = .init(write: 15)
        XCTAssertEqual(desk(current: nil, shows: 15, on: [.mac, pc]).monitors[0].shows, pc)
        XCTAssertEqual(desk(current: nil, shows: 15, on: [.mac, laptop]).monitors[0].shows, laptop)
        XCTAssertEqual(desk(current: pc, shows: 15, on: [.mac, laptop]).monitors[0].shows, pc)
    }
}
