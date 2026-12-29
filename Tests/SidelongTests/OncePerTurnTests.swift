import XCTest
@testable import Sidelong

@MainActor
final class OncePerTurnTests: XCTestCase {
    func testWorkAskedForManyTimesIsDoneOnce() async throws {
        var runs = 0
        let soon = OncePerTurn { runs += 1 }
        for _ in 0..<5 { soon() }
        XCTAssertEqual(runs, 0, "on the next turn, when it sees what changed")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(runs, 1)
        soon()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(runs, 2)
    }
}
