import XCTest
@testable import Sidelong

/// A Bolt receiver with a keyboard (1), a mouse (2) and an older mouse without Easy-Switch (3).
private final class FakeReceiver: HIDPPChannel {
    struct Device {
        var name: String, kind: UInt8, unit: UInt8
        /// Whether each slot is paired.
        var hosts: [Bool] = []
        var host = 0
        var isHere = true
        /// How many orders to leave it doesn't hear.
        var ignores = 0
        /// How many questions it has no time for.
        var busy = 0
        var sentTo: Int?
    }
    var devices: [UInt8: Device] = [
        1: .init(name: "MX Keys S", kind: 0, unit: 0x11, hosts: [true, true, false]),
        2: .init(name: "Wireless Mouse MX Master 3S", kind: 3, unit: 0x22, hosts: [true, true, true]),
        3: .init(name: "Wireless Mouse M185", kind: 3, unit: 0x33),
    ]
    /// An old mouse (4) that only speaks the first version of the protocol.
    var hasOldMouse = false { didSet { devices[4] = hasOldMouse ? .init(name: "", kind: 3, unit: 0x44) : nil } }
    var flags: [UInt8] = [0x10, 0, 0]
    /// How many questions to the receiver itself get lost.
    var missed = 0
    var busyUntil = Date.distantPast
    /// How often it was asked to say who's here.
    var announced = 0
    private var reports: [[UInt8]] = []

    func read(_ seconds: TimeInterval) throws -> [UInt8]? {
        if reports.isEmpty { Thread.sleep(forTimeInterval: min(seconds, 0.01)); return nil }
        return reports.removeFirst()
    }

    func say(_ report: [UInt8]) { reports.append(report + Array(repeating: 0, count: (report[0] == 0x10 ? 7 : 20) - report.count)) }

    /// Says whether a device is here, if it was asked to.
    func tell(_ number: UInt8) {
        guard flags[1] & 1 == 1, let d = devices[number] else { return }
        let kind: UInt8 = d.kind == 0 ? 1 : 2, isAway: UInt8 = d.isHere ? 0 : 0x40
        say([0x10, number, 0x41, 0x10, kind | isAway, d.unit, 0xB0])
    }

    func turn(_ number: UInt8, isHere: Bool) {
        devices[number]!.isHere = isHere
        tell(number)
    }

    func write(_ r: [UInt8]) throws {
        if r[0] == 0x10, r[1] == 0xFF {
            XCTAssertEqual(r.count, 7)
            if missed > 0 { missed -= 1; return }
            if Date() < busyUntil { return say([0x10, 0xFF, 0x8F, r[2], r[3], 0x07]) }
            switch (r[2], r[3]) {
            case (0x81, 0x00): say([0x10, 0xFF, 0x81, 0x00] + flags)
            case (0x80, 0x00): flags = Array(r[4...]); say([0x10, 0xFF, 0x80, 0x00])
            case (0x80, 0x02): announced += 1; tell(1); say([0x10, 0xFF, 0x80, 0x02]); tell(2); tell(3); tell(4)     // some come before the answer
            default: break
            }
            return
        }
        XCTAssertEqual(r.count, r[0] == 0x10 ? 7 : 20)
        guard let d = devices[r[1]], d.isHere else { return say([0x10, r[1], 0x8F, r[2], r[3], 0x09]) }
        if d.busy > 0 {
            devices[r[1]]!.busy -= 1
            return say([0x10, r[1], 0x8F, r[2], r[3], 0x07])
        }
        // It doesn't hear the long ones.
        if d.name.isEmpty { return r[0] == 0x10 ? say([0x10, r[1], 0x8F, r[2], r[3], 0x01]) : () }
        func answer(_ body: [UInt8]) { say(Array(r[..<4]) + body) }
        let info: UInt8 = 2, name: UInt8 = 3, change: UInt8 = 10, hosts: UInt8 = 11
        switch (r[2], r[3] >> 4) {
        case (0, 1): answer([4, 5, r[6]])
        case (0, _):
            let has: [[UInt8]: UInt8] = [[0x00, 0x03]: info, [0x00, 0x05]: name, [0x18, 0x14]: d.hosts.isEmpty ? 0 : change, [0x18, 0x15]: hosts]
            answer([has[[r[4], r[5]]] ?? 0])
        case (info, _): answer([3, d.unit, 0, 0, 1, 0, 2, 0xB0, d.unit])
        case (name, 0): answer([UInt8(d.name.utf8.count)])
        case (name, 1): answer(Array(d.name.utf8.dropFirst(Int(r[4])).prefix(16)))
        case (name, _): answer([d.kind])
        case (change, 0): answer([UInt8(d.hosts.count), UInt8(d.host)])
        case (hosts, _): answer([r[4], d.hosts[Int(r[4])] ? 1 : 0])
        case (change, _) where d.ignores > 0: devices[r[1]]!.ignores -= 1
        case (change, _):
            devices[r[1]]!.sentTo = Int(r[4])
            turn(r[1], isHere: false)
        default: XCTFail("It asked for something else: \(r)")
        }
    }
}

final class HIDPPTests: XCTestCase {
    private func settle(_ receiver: HIDPP.Receiver) throws { for _ in 0..<10 { try receiver.wait(0.01) } }

    private func started(_ fake: FakeReceiver, pause: TimeInterval = 0.2) throws -> HIDPP.Receiver {
        let receiver = HIDPP.Receiver(fake, pause: pause)
        try receiver.start()
        try settle(receiver)
        return receiver
    }

    func testAReceiverTellsWhatIsOnIt() throws {
        let fake = FakeReceiver()
        fake.hasOldMouse = true
        let receiver = try started(fake)
        XCTAssertEqual(fake.flags, [0x10, 1, 0])     // the others belong to other programs
        XCTAssertEqual(receiver.devices.count, 4)
        let keyboard = try XCTUnwrap(receiver.devices[1]), mouse = try XCTUnwrap(receiver.devices[2])
        XCTAssertTrue(keyboard.kind == .keyboard && keyboard.name == "MX Keys S" && keyboard.hosts == 3 && keyboard.host == 0)
        XCTAssertEqual(keyboard.emptyHosts, [2])
        XCTAssertEqual(keyboard.unit, "11000001-b01100000000")
        XCTAssertTrue(mouse.kind == .mouse && mouse.name == "MX Master 3S" && mouse.emptyHosts.isEmpty && mouse.product == 0xB022)
        // Without Easy-Switch.
        XCTAssertTrue(receiver.devices[3]?.name == "M185" && receiver.devices[3]?.hosts == nil && receiver.devices[3]?.unit != nil)
        XCTAssertTrue(receiver.devices[4]?.kind == .mouse && receiver.devices[4]?.product == 0xB044)
    }

    func testAReceiverIsAskedAgain() throws {
        let fake = FakeReceiver()
        fake.missed = 1
        let receiver = try started(fake)
        XCTAssertEqual(receiver.devices.count, 3)
        // Every minute, which doesn't disturb the devices.
        fake.missed = 1
        try receiver.start(again: false)
        XCTAssertEqual(fake.announced, 1)
        XCTAssertEqual(receiver.devices.count, 3)
        // It has no time for a moment.
        fake.busyUntil = Date() + 0.1
        for _ in 0..<20 { fake.say([0x20, 2, 0x02]) }       // the mouse moves meanwhile
        XCTAssertNoThrow(try receiver.start(again: false))
        // Another program turned it off, or it had no power.
        fake.flags = [0, 0, 0]
        try receiver.start(again: false)
        XCTAssertEqual(fake.announced, 2)
        fake.missed = 3
        XCTAssertThrowsError(try receiver.start(again: false))
    }

    func testADeviceThatIsBusyIsAskedAgain() throws {
        let fake = FakeReceiver()
        fake.devices[1]!.busy = 1
        // Long enough for a Mac with a lot to do, on which the rest took more than 0.2 s.
        let receiver = try started(fake, pause: 3)
        XCTAssertNil(receiver.devices[1])
        XCTAssertNotNil(receiver.devices[2])
        Thread.sleep(forTimeInterval: 3)
        try receiver.wait(0.01)
        XCTAssertEqual(receiver.devices[1]?.hosts, 3)
    }

    /// It's on this computer, but doesn't answer before someone uses it.
    func testADeviceThatWakesUpIsListedAtOnce() throws {
        let fake = FakeReceiver()
        fake.devices[1]!.busy = .max
        let receiver = HIDPP.Receiver(fake, pause: 0)
        try receiver.start()
        try settle(receiver)
        fake.devices[1]!.busy = 0
        try settle(receiver)
        XCTAssertNil(receiver.devices[1], "it's only asked every minute now")
        fake.tell(1)
        try settle(receiver)
        XCTAssertNotNil(receiver.devices[1])
    }

    func testADeviceComesAndGoesWithItsButton() throws {
        let fake = FakeReceiver(), receiver = try started(fake)
        fake.turn(2, isHere: false)
        try settle(receiver)
        XCTAssertTrue(receiver.devices[2] == nil && receiver.devices[1] != nil)
        fake.turn(2, isHere: true)
        try settle(receiver)
        XCTAssertEqual(receiver.devices[2]?.hosts, 3)
    }

    func testADeviceOnAReceiverIsSentUntilItHasLeft() throws {
        let fake = FakeReceiver(), receiver = try started(fake)
        fake.devices[2]!.ignores = 1
        try receiver.send(2, to: 1)
        XCTAssertTrue(fake.devices[2]!.sentTo == 1 && receiver.devices[2] == nil && receiver.devices[1] != nil)
        XCTAssertThrowsError(try receiver.send(2, to: 1)) { XCTAssertEqual($0 as? HIDPP.Failure, .gone) }
        XCTAssertThrowsError(try receiver.send(3, to: 1)) { XCTAssertEqual($0 as? HIDPP.Failure, .unsupported) }
    }

    /// It would be lost there until someone presses its button.
    func testADeviceIsNotSentToAnEmptySlot() throws {
        let fake = FakeReceiver(), receiver = try started(fake)
        XCTAssertThrowsError(try receiver.send(1, to: 2)) { XCTAssertEqual($0 as? HIDPP.Failure, .unsupported) }
        XCTAssertNil(fake.devices[1]!.sentTo)
        fake.devices[1]!.hosts[2] = true        // paired since
        try receiver.send(1, to: 2)
        XCTAssertEqual(fake.devices[1]!.sentTo, 2)
    }

    func testAReportDescriptorTellsWhoSpeaksIt() {
        let mouse: [UInt8] = [0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x02, 0x75, 0x08, 0x95, 0x06, 0x81, 0x06, 0xC0]
        let long: [UInt8] = [0x06, 0x00, 0xFF, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x11, 0x75, 0x08, 0x95, 0x13, 0x15, 0x00, 0x26, 0xFF, 0x00,
                             0x09, 0x02, 0x81, 0x00, 0x09, 0x02, 0x91, 0x00, 0xC0]
        XCTAssertTrue(HIDPP.isSpoken(by: mouse + long) && !HIDPP.isSpoken(by: mouse) && !HIDPP.isSpoken(by: []))
        XCTAssertTrue(!HIDPP.isSpoken(by: Array(long.prefix(7))))
    }
}
