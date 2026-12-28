import XCTest
@testable import Sidelong

final class DeskLightTests: XCTestCase {
    func testGoesThroughWhatTheUserSet() {
        let p = DeskLight.Point(desk: 50, value: 30)
        XCTAssertEqual([0, 25, 50, 75, 100].map { DeskLight.value(p, at: $0) }, [0, 15, 30, 65, 100])
        XCTAssertEqual(DeskLight.value(.init(desk: 0, value: 20), at: 0), 20)
        XCTAssertEqual(DeskLight.value(.init(desk: 0, value: 20), at: 50), 60)
        XCTAssertEqual(DeskLight.value(.init(desk: 100, value: 80), at: 100), 80)
        XCTAssertEqual(DeskLight.value(.init(desk: 100, value: 80), at: 50), 40)
        XCTAssertEqual(DeskLight.value(p, at: 300), 100)
    }

    func testHowBrightTheDeskIsForAScreen() {
        for p in [DeskLight.Point(desk: 50, value: 30), .init(desk: 0, value: 20), .init(desk: 60, value: 60)] {
            for desk in stride(from: 0, through: 100, by: 10) {
                XCTAssertEqual(DeskLight.desk(p, for: DeskLight.value(p, at: desk)), desk)
            }
        }
        XCTAssertNil(DeskLight.desk(.init(desk: 0, value: 20), for: 10))
        XCTAssertNil(DeskLight.desk(.init(desk: 100, value: 80), for: 90))
    }

    func testSteps() {
        XCTAssertEqual(DeskLight.step(47, up: true), 50)
        XCTAssertEqual(DeskLight.step(50, up: true), 55)
        XCTAssertEqual(DeskLight.step(100, up: true), 100)
        XCTAssertEqual(DeskLight.step(47, up: false), 45)
        XCTAssertEqual(DeskLight.step(45, up: false), 40)
        XCTAssertEqual(DeskLight.step(0, up: false), 0)
    }

    func testLinks() {
        XCTAssertEqual(DeskLight.parse("+10", from: 50), 60)
        XCTAssertEqual(DeskLight.parse("-10", from: 5), 0)
        XCTAssertEqual(DeskLight.parse("60", from: 5), 60)
        XCTAssertEqual(DeskLight.parse("600", from: 5), 100)
        XCTAssertNil(DeskLight.parse("up", from: 5))
        XCTAssertEqual(DeskLight.parse("+9223372036854775807", from: 5), 100)
        XCTAssertEqual(DeskLight.parse("-9223372036854775808", from: 5), 0)
    }

    /// Reads the Mac's screen twice a second.
    private func steps(_ f: inout MacFollower, _ readings: [Int], from start: TimeInterval = 0) -> [[Int]] {
        readings.enumerated().compactMap { i, v in f.read(v, Date(timeIntervalSince1970: start + Double(i) / 2)).map { [$0.from, $0.to] } }
    }

    func testFollowsTheMac() {
        var f = MacFollower(at: 40)
        XCTAssertEqual(steps(&f, [41]), [], "too small a step while it's moving")
        XCTAssertEqual(steps(&f, [41], from: 1), [[40, 41]], "it came to rest")
        XCTAssertEqual(steps(&f, [41, 47], from: 2), [[41, 47]])
        f.set(80)
        XCTAssertEqual(steps(&f, [80, 80], from: 3), [])
        var new = MacFollower(at: nil)
        XCTAssertEqual(steps(&new, [70, 70, 70]), [], "nothing jumps when it starts")
        XCTAssertEqual(new.at, 70)
    }

    func testTurningTheMacsScreenOff() {
        var f = MacFollower(at: 60)
        XCTAssertEqual(steps(&f, [60, 54, 48, 42, 24, 6, 0, 0, 0]).last, [6, 60], "the others are as bright as before again")
        XCTAssertEqual(steps(&f, [6, 12, 30, 54, 60, 60, 60, 60, 60], from: 100), [], "and nothing happens to them when it comes back")
        XCTAssertEqual(steps(&f, [0, 0, 6, 12, 30, 30, 30, 30, 30], from: 200), [[60, 30]], "or they go to where it ends")
        XCTAssertEqual(steps(&f, [40, 40, 0], from: 300), [[30, 40]], "a way up first")
        XCTAssertEqual(f.at, 40)
        // A monitor that took its time for the last step.
        var slow = MacFollower(at: 60)
        XCTAssertEqual(steps(&slow, [30]), [[60, 30]])
        slow.arrived(Date(timeIntervalSince1970: 4))
        XCTAssertEqual(steps(&slow, [0], from: 5), [[30, 60]])
        // An evening with little light, and later the screen goes off.
        var dim = MacFollower(at: 60)
        XCTAssertEqual(steps(&dim, [30, 6]), [[60, 30], [30, 6]])
        XCTAssertEqual(steps(&dim, [6, 0], from: 60), [])
        XCTAssertEqual(dim.at, 6)
        // All of them were turned down with Sidelong.
        var all = MacFollower(at: 60)
        all.set(0)
        XCTAssertEqual(steps(&all, [0, 6]), [[0, 6]])
        // Another screen of the Mac's, which someone is just setting.
        var other = MacFollower(at: 60)
        XCTAssertEqual([30, 40, 40, 40, 40].enumerated().map { other.isAtRest($1, Date(timeIntervalSince1970: Double($0) / 2)) }, [false, false, false, false, true])
        // The others alone got brighter meanwhile.
        var off = MacFollower(at: 60)
        XCTAssertEqual(steps(&off, [0]), [])
        off.set(70, mac: false)
        XCTAssertEqual(steps(&off, [0, 50, 50, 50, 50, 50], from: 1), [[70, 50]])
    }

    // MARK: Where the screens go

    private func info(_ key: String) -> ScreenInfo {
        .init(id: 1, key: key, name: key, size: .zero, refreshRate: 60, isMain: false, isBuiltIn: false, rotation: 0)
    }

    private func with(_ test: (inout LevelProfiles, UserDefaults) -> Void) throws {
        let name = "test.\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var profiles = LevelProfiles(defaults)
        test(&profiles, defaults)
    }

    func testTheNightKeepsTheDesksBrightness() throws {
        try with { profiles, _ in
            let dell = info("Dell"), lg = info("LG")
            profiles.anchor([.init(screen: dell, now: 70, isApple: false), .init(screen: lg, now: 70, isApple: false)], at: 60, night: false)
            profiles.set(.init(desk: 60, value: 65), on: dell, night: true)
            XCTAssertEqual(profiles.desk(night: true), 60)
            let all = profiles.go(from: 60, to: 55, [.init(screen: dell, now: 65, isApple: false), .init(screen: lg, now: 70, isApple: false)], night: true, byMac: false)
            XCTAssertEqual(all.map(\.value), [60, 64], "darker is darker")
            XCTAssertEqual(profiles.brightness(of: dell, night: false), 70)
            XCTAssertEqual(profiles.brightness(of: lg, night: true), 64, "the day's, as bright as the desk is at night")
        }
    }

    func testScreensThatHaveNoDeskYet() throws {
        try with { profiles, _ in
            // The night has values from Sidelong 1.0, which had no desk.
            let dell = info("Dell")
            profiles.set(.init(desk: 80, value: 90), on: dell, night: false)
            profiles.set(.brightness, 30, on: dell, night: true)
            XCTAssertNil(profiles.desk(night: true))
            XCTAssertEqual(profiles.go(from: 30, to: 35, [.init(screen: dell, now: 30, isApple: false)], night: true, byMac: false).map(\.value), [35], "nothing jumps")
            XCTAssertEqual(profiles.brightness(of: dell, night: false), 90)
        }
    }

    func testStepsOfTheLightSensorAreNoSettings() throws {
        try with { profiles, _ in
            let dell = info("Dell")
            profiles.anchor([.init(screen: dell, now: 70, isApple: false)], at: 60, night: false)
            // In the evening it gets darker.
            profiles.setDesk(60, night: true)
            XCTAssertEqual(profiles.go(from: 60, to: 40, [.init(screen: dell, now: 70, isApple: false)], night: true, byMac: true).map(\.value), [47])
            // The next day the user finds it too bright.
            profiles.setDesk(60, night: false)
            profiles.set(.init(desk: 60, value: 40), on: dell, night: false)
            profiles.setDesk(60, night: true)
            XCTAssertNil(profiles.brightness(of: dell, night: true), "it stays as it is in the evening")
            profiles.setDesk(30, night: true)
            XCTAssertEqual(profiles.brightness(of: dell, night: true), 20)
        }
    }

    func testAnotherOfApplesScreens() throws {
        try with { profiles, _ in
            let studio = info("Studio")
            profiles.anchor([.init(screen: studio, now: 85, isApple: true)], at: 80, night: false)
            XCTAssertEqual(profiles.go(from: 80, to: 40, [.init(screen: studio, now: 85, isApple: true)], night: false, byMac: true).map(\.value), [43])
            // macOS has dimmed it itself.
            XCTAssertEqual(profiles.go(from: 40, to: 20, [.init(screen: studio, now: 24, isApple: true)], night: false, byMac: true).count, 0)
            XCTAssertEqual(profiles.point(of: studio, night: false), .init(desk: 20, value: 24))
            // But the user wants all of them brighter.
            XCTAssertEqual(profiles.go(from: 20, to: 60, [.init(screen: studio, now: 50, isApple: true)], night: false, byMac: false).map(\.value), [75])
        }
    }

    func testRemembersWhichScreenTheDeskIsAsBrightAs() throws {
        try with { profiles, defaults in
            XCTAssertNil(profiles.mac(night: false))
            profiles.setMac("A", night: false)
            profiles.save(defaults)
            XCTAssertEqual(LevelProfiles(defaults), profiles)
            XCTAssertEqual(profiles.mac(night: true), "A", "nothing was set at night yet")
            profiles.set(.init(desk: 60, value: 40), on: info("Dell"), night: true)
            XCTAssertEqual(profiles.mac(night: true), "A", "it was as bright as that one says")
            profiles.setMac(nil, night: false)
            profiles.save(defaults)
            XCTAssertNotEqual(LevelProfiles(defaults).mac(night: false), "A")
            profiles.forgetMac()
            profiles.save(defaults)
            XCTAssertNil(LevelProfiles(defaults).mac(night: false))
        }
    }

    func testBrightnessKeys() {
        func data(_ key: Int, _ state: Int) -> Int { key << 16 | state << 8 }
        XCTAssertEqual(LevelKeys.isUp(subtype: 8, data: data(2, 0xA)), true)
        XCTAssertEqual(LevelKeys.isUp(subtype: 8, data: data(3, 0xA) | 1), false, "held")
        XCTAssertNil(LevelKeys.isUp(subtype: 8, data: data(2, 0xB)), "let go")
        XCTAssertNil(LevelKeys.isUp(subtype: 8, data: data(0, 0xA)), "volume")
        XCTAssertNil(LevelKeys.isUp(subtype: 7, data: data(2, 0xA)))
    }
}
