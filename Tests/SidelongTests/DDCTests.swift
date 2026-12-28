import XCTest
@testable import Sidelong

final class DDCTests: XCTestCase {
    // MARK: Messages

    /// The same bytes as the agent's (agent/internal/monitor/monitor_test.go).
    func testMessages() {
        XCTAssertEqual(DDCMessage.request(.input), [0x51, 0x82, 0x01, 0x60, 0xDC])
        XCTAssertEqual(DDCMessage.change(.input, to: 0x0F), [0x51, 0x84, 0x03, 0x60, 0x00, 0x0F, 0xD7])
        XCTAssertEqual(DDCMessage.change(.lgInput, to: 0xD0), [0x50, 0x84, 0x03, 0xF4, 0x00, 0xD0, 0x9D])
    }

    func testAnswer() {
        func reply(result: UInt8 = 0, code: UInt8 = 0x60) -> [UInt8] {
            let r: [UInt8] = [0x6E, 0x88, 0x02, result, code, 0x00, 0x00, 0x12, 0x01, 0x0F]
            return r + [r.reduce(0x50, ^)]
        }
        XCTAssertEqual(DDCMessage.answer(in: reply(), about: .input), .value(0x010F, maximum: 0x12))
        XCTAssertEqual(DDCMessage.answer(in: reply(result: 1), about: .input), .unsupported)
        XCTAssertNil(DDCMessage.answer(in: reply(code: 0x10), about: .input), "an answer to another question")
        var lg = reply()
        lg[1] = 0x51
        XCTAssertEqual(DDCMessage.answer(in: lg, about: .input), .value(0x010F, maximum: 0x12), "an LG monitor that tells the sender instead of the length")
        var garbled = reply()
        garbled[9] = 0x11
        XCTAssertNil(DDCMessage.answer(in: garbled, about: .input))
        XCTAssertNil(DDCMessage.answer(in: [0x6E, 0x80, 0xBE, 0, 0, 0, 0, 0, 0, 0, 0], about: .input), "nothing to say yet")
        XCTAssertNil(DDCMessage.answer(in: [UInt8](repeating: 0, count: 11), about: .input))
        XCTAssertNil(DDCMessage.answer(in: [], about: .input))
    }

    /// Only ways the graphics driver knows: another one can freeze the Mac.
    func testIntelReplyType() {
        XCTAssertEqual(IntelDDC.replyType(supported: 0b0111), 2)
        XCTAssertEqual(IntelDDC.replyType(supported: 0b0011), 1)
        XCTAssertNil(IntelDDC.replyType(supported: 0b0001))
        XCTAssertNil(IntelDDC.replyType(supported: 0))
    }

    // MARK: Finding the monitor

    private func screen(_ id: CGDirectDisplayID, _ name: String, _ key: String) -> DDC.Screen {
        .init(id: id, name: name, key: key, identity: dell(1), location: "")
    }
    private func dell(_ serial: UInt32) -> MonitorIdentity { .init(maker: "DEL", product: 0x4321, serial: serial, name: "DELL U2723QE") }

    func testFindsTheScreen() {
        let screens = [screen(1, "DELL U2723QE (1)", "AAAA0000-0000-0000-0000-000000000001"),
                       screen(2, "DELL U2723QE (2)", "AAAA0000-0000-0000-0000-000000000002"), screen(3, "DELL U27", "DELL U27")]
        XCTAssertEqual(DDC.find("DELL U2723QE (2)", in: screens)?.id, 2)
        XCTAssertEqual(DDC.find("aaaa0000-0000-0000-0000-000000000002", in: screens)?.id, 2)
        XCTAssertEqual(DDC.find("DELL U2723QE", in: screens)?.id, 1)
        XCTAssertEqual(DDC.find("DELL U27", in: screens)?.id, 3)
        XCTAssertNil(DDC.find("LG HDR 4K", in: screens))
        // As the setup file may have it.
        XCTAssertNil(DDC.find("U2723QE", in: screens))
        XCTAssertEqual(DDC.findLoosely("U2723QE", in: screens)?.id, 1)
        XCTAssertEqual(DDC.findLoosely("DELL U2723QE (AAAA0000-0000-0000-0000-000000000002)", in: screens)?.id, 2)
        XCTAssertNil(DDC.findLoosely("LG", in: screens))
        XCTAssertNil(DDC.findLoosely("", in: screens))
    }

    private let chip = "IOService:/AppleARMPE/arm-io/AppleT0000IO"
    private func node(screen n: Int) -> AppleDDC.Node { .screen(path: "\(chip)/dispext\(n)@1000/AppleCLCD2") }
    private func node(port n: Int, _ m: MonitorIdentity?) -> AppleDDC.Node { .port(path: "\(chip)/dcpext\(n)@2000/RTBuddy/DCPAVServiceProxy", m) }
    private func location(_ n: Int) -> String { "\(chip)/dispext\(n)@1000/AppleCLCD2" }

    func testFindsThePortByWhatTheMonitorSays() {
        // The registry has the ports in another order than the screens.
        let nodes = [node(screen: 0), node(screen: 1), node(port: 1, dell(7)), node(port: 0, dell(8))]
        XCTAssertEqual(AppleDDC.port(to: dell(8), at: location(0), in: nodes), 3)
        XCTAssertEqual(AppleDDC.port(to: dell(7), at: location(1), in: nodes), 2)
        XCTAssertEqual(AppleDDC.port(to: dell(7), at: "somewhere else", in: nodes), 2)
        XCTAssertNil(AppleDDC.port(to: dell(9), at: location(0), in: nodes), "rather none than another monitor")
    }

    func testFindsThePortByItsPlace() {
        // Two of one model without serial numbers.
        let alike = [node(screen: 0), node(screen: 1), node(port: 1, dell(0)), node(port: 0, dell(0))]
        XCTAssertEqual(AppleDDC.port(to: dell(0), at: location(0), in: alike), 3)
        XCTAssertEqual(AppleDDC.port(to: dell(0), at: location(1), in: alike), 2)
        XCTAssertNil(AppleDDC.port(to: dell(0), at: "somewhere else", in: alike))
        // Only one of the two could be read.
        let half = [node(screen: 0), node(screen: 1), node(port: 0, nil), node(port: 1, dell(0))]
        XCTAssertEqual(AppleDDC.port(to: dell(0), at: location(0), in: half, hasTwin: true), 2)
        XCTAssertEqual(AppleDDC.port(to: dell(0), at: location(1), in: half, except: [2], hasTwin: true), 3)
        XCTAssertNil(AppleDDC.port(to: dell(0), at: location(0), in: half.filter { $0 != half[2] }, hasTwin: true))
        // The other one shows another computer, so it's no screen here.
        XCTAssertEqual(AppleDDC.port(to: dell(0), at: location(0), in: half), 2)
        XCTAssertEqual(AppleDDC.port(to: dell(0), at: location(0), in: [node(screen: 0), node(port: 1, dell(0))]), 1, "the only one")
        XCTAssertNil(AppleDDC.port(to: dell(1), at: location(0), in: [node(screen: 0), node(port: 1, nil)]), "that port has another number")
        // One that can't be read, on a Mac whose HDMI port isn't numbered.
        let hdmi: AppleDDC.Node = .screen(path: "\(chip)/disp0@1000/AppleCLCD2")
        let mini = [node(port: 0, dell(1)), hdmi, .port(path: "\(chip)/dcp@2000/DCPAVServiceProxy", nil), node(screen: 0)]
        XCTAssertEqual(AppleDDC.port(to: dell(2), at: "\(chip)/disp0@1000/AppleCLCD2", in: mini), 2)
        XCTAssertNil(AppleDDC.port(to: dell(2), at: "\(chip)/disp0@1000/AppleCLCD2", in: mini, except: [2]))
    }

    func testReadsAnEDID() {
        var edid = [UInt8](repeating: 0, count: 128)
        edid.replaceSubrange(0..<16, with: [0, 255, 255, 255, 255, 255, 255, 0, 0x10, 0xAC, 0x21, 0x43, 0x04, 0x03, 0x02, 0x01])
        edid.replaceSubrange(72..<90, with: [0, 0, 0, 0xFC, 0] + Array("DELL U2723QE\n".utf8))
        edid[127] = 0 &- edid.reduce(0, &+)
        XCTAssertEqual(MonitorIdentity(edid: edid), .init(maker: "DEL", product: 0x4321, serial: 0x0102_0304, name: "DELL U2723QE"))
        edid[20] = 1
        XCTAssertNil(MonitorIdentity(edid: edid))
        XCTAssertNil(MonitorIdentity(edid: []))
    }

    // MARK: Messages that get lost

    /// A monitor behind an adapter that swallows the first messages after each answer it passes on.
    private final class FakeCable: @unchecked Sendable {
        let swallows: Int
        var sent: [[UInt8]] = [], value = 70
        /// Answers it still leaves out.
        var leavesOut = 0
        private var toSwallow: Int, question: UInt8?
        init(swallows: Int) { (self.swallows, toSwallow) = (swallows, swallows) }

        func write(_ message: [UInt8]) -> Bool {
            sent.append(message)
            if toSwallow > 0 { toSwallow -= 1; return true }
            if message[2] == 0x01 { question = message[3] } else { value = Int(message[4]) << 8 | Int(message[5]) }
            return true
        }

        func read() -> [UInt8]? {
            defer { (question, toSwallow) = (nil, swallows) }
            leavesOut -= 1
            guard let question, leavesOut < 0 else { return [0x6E, 0x80, 0xBE, 0, 0, 0, 0, 0, 0, 0, 0] }
            let r: [UInt8] = [0x6E, 0x88, 0x02, 0, question, 0, 0, 100, 0, UInt8(value)]
            return r + [r.reduce(0x50, ^)]
        }
    }

    func testACableThatLosesMessages() {
        let cable = FakeCable(swallows: 1), port = AppleDDC.Port(edid: nil, write: cable.write, read: cable.read)
        XCTAssertEqual(port.ask(.brightness) { false }, .value(70, maximum: 100))
        XCTAssertEqual(cable.sent.count, 3, "once, then twice in a row")
        cable.sent = []
        XCTAssertEqual(port.ask(.brightness) { false }, .value(70, maximum: 100))
        XCTAssertEqual(cable.sent.count, 2, "now it's known")
        cable.sent = []
        port.change(.brightness, to: 40)
        XCTAssertEqual(cable.sent.count, 3)
        XCTAssertEqual(port.ask(.brightness) { false }, .value(40, maximum: 100))
        cable.leavesOut = 4
        XCTAssertEqual(port.ask(.brightness) { false }, .value(40, maximum: 100), "the fifth answer comes")
        cable.leavesOut = 5
        XCTAssertNil(port.ask(.brightness) { false })
        XCTAssertFalse(port.isDead)
    }

    func testACableThatLosesNothing() {
        let cable = FakeCable(swallows: 0), port = AppleDDC.Port(edid: nil, write: cable.write, read: cable.read)
        port.change(.brightness, to: 60)
        XCTAssertEqual(cable.sent.count, 3, "nobody knows yet")
        XCTAssertEqual(port.ask(.brightness) { false }, .value(60, maximum: 100))
        cable.sent = []
        port.change(.brightness, to: 40)
        XCTAssertEqual(cable.sent.count, 2)
        XCTAssertEqual(port.ask(.brightness) { false }, .value(40, maximum: 100))
        XCTAssertEqual(cable.sent.count, 3)
    }

    func testAPortWithoutAMonitor() {
        let port = AppleDDC.Port(edid: nil, write: { _ in false }, read: { nil })
        XCTAssertNil(port.ask(.brightness) { false })
        XCTAssertTrue(port.isDead)
        port.change(.brightness, to: 40)
        XCTAssertTrue(port.isDead)
    }

    func testSendsAChangeUntilTheMonitorHasIt() {
        var check = LevelCheck(wanted: 45, most: 6)
        XCTAssertEqual([65, nil, 65, nil, 45].map { check.next($0) }, [.again, .again, .again, .again, .arrived])
        check = LevelCheck(wanted: 45, most: 6)
        XCTAssertEqual([Int?](repeating: 65, count: 6).map { check.next($0) }, [.again, .again, .again, .again, .again, .givesUp], "its brightness is locked")
        check = LevelCheck(wanted: 45, most: 2)
        XCTAssertEqual([nil, nil].map { check.next($0) }, [.again, .givesUp], "one that's asleep")
        // One with only every fifth step. It could also have missed a small change.
        check = LevelCheck(wanted: 47, most: 6)
        XCTAssertEqual([45, 45, 45].map { check.next($0) }, [.again, .again, .arrived])
        check = LevelCheck(wanted: 60, most: 6)
        XCTAssertEqual([66, nil, 63].map { check.next($0) }, [.again, .again, .givesUp], "the user is at the monitor's own buttons")
    }

    // MARK: Brightness and contrast

    /// Keeps what it's told, up to what it can.
    private final class FakeMonitor: DDCLink, @unchecked Sendable {
        var value: Int, sent: [Int] = []
        let tells: Int, limit: Int
        var isSilent = false
        init(_ value: Int, tells: Int, limit: Int) { (self.value, self.tells, self.limit) = (value, tells, limit) }

        func ask(_ control: DDCControl, isCancelled: () -> Bool) -> DDCMessage.Answer? {
            isSilent ? nil : control == .brightness ? .value(value, maximum: tells) : .unsupported
        }
        func change(_ control: DDCControl, to value: Int) {
            sent.append(value)
            self.value = min(value, limit)
        }
    }

    func testLevelsOfAUsualMonitor() {
        let m = FakeMonitor(70, tells: 100, limit: 100), key = UUID().uuidString
        XCTAssertEqual(DDC.readLevel(over: m, key, .brightness), .percent(70))
        XCTAssertEqual(DDC.readLevel(over: m, key, .contrast), .unsupported)
        DDC.writeLevel(over: m, key, .brightness, 100)
        XCTAssertEqual(m.sent, [100])
        m.isSilent = true
        XCTAssertNil(DDC.readLevel(over: m, key, .brightness))
        DDC.writeLevel(over: m, UUID().uuidString, .brightness, 40)
        XCTAssertEqual(m.sent, [100, 40], "one that never answers counts to 100")
    }

    func testLevelsOfOneWithItsOwnMaximum() {
        let m = FakeMonitor(25, tells: 50, limit: 50)
        DDC.writeLevel(over: m, UUID().uuidString, .brightness, 80)
        XCTAssertEqual(m.sent, [40], "it's asked first")
        let bright = FakeMonitor(204, tells: 255, limit: 255), key = UUID().uuidString
        XCTAssertEqual(DDC.readLevel(over: bright, key, .brightness), .percent(80))
        DDC.writeLevel(over: bright, key, .brightness, 20)
        XCTAssertEqual(bright.value, 51)
        XCTAssertEqual(DDC.readLevel(over: bright, key, .brightness), .percent(20), "still counts to 255")
    }

    /// Some say 255 and mean 100. Whether this one does shows when it's asked for more.
    func testLevelsOfOneThatMayExaggerate() {
        let honest = FakeMonitor(90, tells: 255, limit: 255), key = UUID().uuidString
        XCTAssertEqual(DDC.readLevel(over: honest, key, .brightness), .percent(90))
        DDC.writeLevel(over: honest, key, .brightness, 100)
        XCTAssertEqual(honest.sent, [255])
        DDC.writeLevel(over: honest, key, .brightness, 60)
        XCTAssertEqual(honest.value, 153)
        let other = FakeMonitor(90, tells: 255, limit: 100), its = UUID().uuidString
        DDC.writeLevel(over: other, its, .brightness, 100)
        DDC.writeLevel(over: other, its, .brightness, 60)
        XCTAssertEqual(other.sent, [255, 100, 60])
    }

    /// At 35 %, one that counts to 255 looks as if it could count to 100.
    func testAMaximumFromBefore() {
        var new = LevelScale(), known = LevelScale(maximum: 255)
        new.saw(89, of: 255)
        known.saw(89, of: 255)
        XCTAssertEqual([new, known].map { $0.percent(89) }, [89, 35])
        let bright = FakeMonitor(204, tells: 255, limit: 255), key = UUID().uuidString
        _ = DDC.readLevel(over: bright, key, .brightness)
        _ = DDC.readLevel(over: FakeMonitor(50, tells: 100, limit: 100), UUID().uuidString, .brightness)
        XCTAssertEqual(UserDefaults.standard.dictionary(forKey: "displays.levels.maximums") as? [String: Int], ["\(key)|brightness": 255])
    }

    override func tearDown() { UserDefaults.standard.removeObject(forKey: "displays.levels.maximums") }

    // MARK: Saved levels

    private func info(_ key: String, _ name: String) -> ScreenInfo {
        .init(id: 1, key: key, name: name, size: .zero, refreshRate: 60, isMain: false, isBuiltIn: false, rotation: 0)
    }

    func testSavedLevels() throws {
        let suite = "DDCTests", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        // As Sidelong 1.0 kept them: by name.
        defaults.set(["DELL U2723QE|luminance": 70, "DELL U2723QE|contrast": 60], forKey: "displays.levels.day")
        defaults.set(["DELL U2723QE|luminance": 30], forKey: "displays.levels.night")
        var profiles = LevelProfiles(defaults)
        let left = info("A", "DELL U2723QE (1)"), right = info("B", "DELL U2723QE (2)"), other = info("C", "LG HDR 4K")
        for s in [left, right, other] { profiles.meet(s) }
        XCTAssertEqual(profiles.levels(of: left, night: false), [.brightness: 70, .contrast: 60])
        XCTAssertFalse(profiles.know(other))
        profiles.set(.brightness, 80, on: left, night: false)
        profiles.set(.brightness, 20, on: right, night: true)
        XCTAssertEqual(profiles.levels(of: left, night: false), [.brightness: 80, .contrast: 60], "what it had stays")
        XCTAssertEqual(profiles.levels(of: left, night: true), [.brightness: 30], "the other one's change isn't its own")
        XCTAssertEqual(profiles.levels(of: right, night: true), [.brightness: 20])
        profiles.save(defaults)
        XCTAssertEqual(LevelProfiles(defaults), profiles)
        let new = info("D", "DELL U2723QE")
        profiles.meet(new)
        XCTAssertEqual(profiles.levels(of: new, night: true), [.brightness: 20], "a new one starts like the last one set")
        // Two that are here from the start, and only one was ever changed.
        let one = info("E", "LG HDR 4K (1)"), two = info("F", "LG HDR 4K (2)")
        for s in [one, two] { profiles.meet(s) }
        profiles.set(.brightness, 50, on: one, night: false)
        profiles.meet(two)
        XCTAssertFalse(profiles.know(two))
    }

    func testEachScreenGoesAlongFromWhatTheUserSet() throws {
        let name = "test.\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["DELL U2723QE|luminance": 70], forKey: "displays.levels.day")
        var profiles = LevelProfiles(defaults)
        let dell = info("A", "DELL U2723QE"), lg = info("B", "LG HDR 4K")
        for s in [dell, lg] { profiles.meet(s) }
        XCTAssertEqual(profiles.brightness(of: dell, night: false), 70, "set before there was a desk")
        XCTAssertNil(profiles.point(of: dell, night: false))
        profiles.setDesk(50, night: false)
        profiles.set(.init(desk: 50, value: 70), on: dell, night: false)
        XCTAssertEqual(profiles.brightness(of: dell, night: false), 70)
        profiles.setDesk(25, night: false)
        XCTAssertEqual(profiles.brightness(of: dell, night: false), 35)
        XCTAssertNil(profiles.brightness(of: dell, night: true), "nothing was set at night, so it stays as it is")
        XCTAssertEqual(profiles.point(of: dell, night: true), .init(desk: 50, value: 70), "but it goes along")
        XCTAssertEqual(profiles.desk(night: true), 25)
        profiles.save(defaults)
        XCTAssertEqual(LevelProfiles(defaults), profiles)
        // The levels of an earlier version for the night.
        defaults.set(["A|luminance": 30], forKey: "displays.levels.night")
        let old = LevelProfiles(defaults)
        XCTAssertEqual(old.brightness(of: dell, night: true), 30)
        XCTAssertNil(old.point(of: dell, night: true), "not the day's")
        XCTAssertNil(old.desk(night: true))
        let twin = info("C", "DELL U2723QE")
        profiles.meet(twin)
        XCTAssertEqual(profiles.point(of: twin, night: false), .init(desk: 50, value: 70))
    }
}
