import XCTest
@testable import Sidelong

/// When a running Sidelong makes way for a copy that was installed over it.
@MainActor
final class NewCopyTests: XCTestCase {
    private let old = NewCopy.Copy(file: 1, changed: Date(timeIntervalSince1970: 1))
    private let new = NewCopy.Copy(file: 2, changed: Date(timeIntervalSince1970: 2))
    private let newer = NewCopy.Copy(file: 3, changed: Date(timeIntervalSince1970: 3))

    /// What it says at each minute, for what lies there then.
    private func answers(_ copies: [NewCopy.Copy?]) -> [Bool] {
        var watch = NewCopy.Watch(own: old)
        return copies.enumerated().map { watch.sees($1, at: Date(timeIntervalSince1970: Double($0) * 60)) }
    }

    func testStaysWhileNothingChanges() { XCTAssertFalse(answers([old, old, old, old, old]).contains(true)) }

    func testRestartsOnceANewCopyStays() {
        XCTAssertEqual(answers([old, new, new, new, new, new]), [false, false, false, false, true, true])
        XCTAssertEqual(answers([new, new, newer, newer, newer, newer]), [false, false, false, false, false, true])
    }

    func testStaysWhenTheOldCopyIsPutBack() { XCTAssertFalse(answers([new, new, old, old, old, old]).contains(true)) }

    func testStaysWhenThereIsNone() {
        XCTAssertEqual(answers([nil, new, new, nil, new, new, new, new]), [false, false, false, false, false, false, false, true])
    }

    func testGivesUpOnACopyThatDoesNotOpen() {
        var watch = NewCopy.Watch(own: old)
        func sees(_ copy: NewCopy.Copy, _ minute: Double) -> Bool { watch.sees(copy, at: Date(timeIntervalSince1970: minute * 60)) }
        _ = sees(new, 0)
        for minute in 3..<6 {
            XCTAssertTrue(sees(new, Double(minute)))
            watch.failed()
        }
        XCTAssertFalse(sees(new, 6))
        XCTAssertFalse(sees(newer, 7))
        XCTAssertTrue(sees(newer, 10))
    }

    func testTellsAMovedCopyFromAnother() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let place = folder.appendingPathComponent("app").path, aside = folder.appendingPathComponent("aside").path
        try Data("a".utf8).write(to: URL(fileURLWithPath: place))
        let first = try XCTUnwrap(NewCopy.copy(at: place))
        try FileManager.default.moveItem(atPath: place, toPath: aside)
        XCTAssertNil(NewCopy.copy(at: place))
        try Data("b".utf8).write(to: URL(fileURLWithPath: place))
        XCTAssertNotEqual(NewCopy.copy(at: place), first)
        try FileManager.default.removeItem(atPath: place)
        try FileManager.default.moveItem(atPath: aside, toPath: place)
        XCTAssertEqual(NewCopy.copy(at: place), first)
    }
}
