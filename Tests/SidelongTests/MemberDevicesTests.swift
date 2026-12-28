import XCTest
@testable import Sidelong

/// What this Mac tells of its monitors, in another Mac's workspace.
final class MemberDevicesTests: XCTestCase {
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
}
