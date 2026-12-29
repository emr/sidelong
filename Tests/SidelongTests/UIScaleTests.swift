import XCTest
@testable import Sidelong

final class UIScaleTests: XCTestCase {
    /// The EDGE in portrait is 540 pt wide, and full screen can't grow.
    func testNoMoreThanFits() {
        XCTAssertEqual(UIScale.fitting(2.0, width: 540), 540 / 380, accuracy: 0.001)
        XCTAssertEqual(UIScale.fitting(1.3, width: 540), 1.3)
        XCTAssertEqual(UIScale.fitting(2.0, width: 800), 2.0)
        XCTAssertEqual(UIScale.fitting(0.7, width: 200), 0.7)
        XCTAssertEqual(UIScale.fitting(3, width: 0), 2.0, "before it's laid out")
    }
}
