import XCTest
@testable import Sidelong

final class UpdateFlowTests: XCTestCase {
    func testTheDailyCheckOnlyRemembersWhatIsOut() {
        var flow = UpdateFlow()
        XCTAssertFalse(flow.found("1.1.0"))
        flow.ended(daily: true)
        XCTAssertEqual(flow.available, "1.1.0")
        XCTAssertEqual(flow.phase, .idle)
    }

    func testAClickInstallsTheNewestVersion() {
        var flow = UpdateFlow()
        _ = flow.found("1.1.0")
        XCTAssertTrue(flow.begin(.install))
        XCTAssertFalse(flow.begin(.install), "a second click does nothing")
        XCTAssertTrue(flow.found("1.2.0"))
        XCTAssertEqual(flow.available, "1.2.0")
        flow.downloadStarted()
        flow.downloaded(10)
        XCTAssertEqual(flow.phase, .downloading(nil))
        flow.downloadExpects(200)
        flow.downloaded(90)
        XCTAssertEqual(flow.phase, .downloading(0.5))
        flow.downloaded(200)
        XCTAssertEqual(flow.phase, .downloading(1), "more than announced")
        flow.installing()
        XCTAssertTrue(flow.isBusy)
    }

    func testLookingDoesNotInstall() {
        var flow = UpdateFlow()
        XCTAssertTrue(flow.begin(.look))
        XCTAssertFalse(flow.found("1.1.0"))
        XCTAssertEqual(flow.phase, .idle)
        XCTAssertTrue(flow.begin(.look))
        flow.foundNothing()
        flow.ended(daily: false)
        XCTAssertEqual(flow.phase, .upToDate)
        XCTAssertNil(flow.available)
    }

    func testAFailureStaysOnScreenAndCanBeRetried() {
        var flow = UpdateFlow()
        _ = flow.found("1.1.0")
        _ = flow.begin(.install)
        _ = flow.found("1.1.0")
        flow.failed("No connection")
        flow.ended(daily: false)
        XCTAssertEqual(flow.phase, .failed("No connection"))
        XCTAssertEqual(flow.available, "1.1.0")
        XCTAssertTrue(flow.begin(.install))
    }

    /// Such as after Cancel in macOS's password prompt.
    func testAnUpdateThatStopsWithoutAnErrorCanBeStartedAgain() {
        var flow = UpdateFlow()
        _ = flow.begin(.install)
        _ = flow.found("1.1.0")
        flow.installing()
        flow.ended(daily: false)
        XCTAssertEqual(flow.phase, .idle)
    }

    func testAClickDuringTheDailyCheckIsNotLost() {
        var flow = UpdateFlow()
        XCTAssertTrue(flow.begin(.look))
        flow.ended(daily: true)
        XCTAssertEqual(flow.goal, .look, "the daily check says nothing when it finds nothing")
        XCTAssertEqual(flow.phase, .checking)
        flow.foundNothing()
        flow.ended(daily: false)
        XCTAssertNil(flow.goal)

        XCTAssertTrue(flow.begin(.install))
        XCTAssertTrue(flow.found("1.1.0"), "the daily check finds it")
    }
}
