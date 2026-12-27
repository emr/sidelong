import XCTest
@testable import Sidelong

/// When a running Sidelong makes way for a copy that was installed over it.
@MainActor
final class NewCopyTests: XCTestCase {
    private let old = NewCopy.Copy(file: 1, changed: Date(timeIntervalSince1970: 1))
    private let new = NewCopy.Copy(file: 2, changed: Date(timeIntervalSince1970: 2))
    private let newer = NewCopy.Copy(file: 3, changed: Date(timeIntervalSince1970: 3))

    private func answers(_ copies: [NewCopy.Copy?]) -> [Bool] {
        var watch = NewCopy.Watch(own: old)
        return copies.map { watch.sees($0) }
    }

    func testStaysWhileNothingChanges() { XCTAssertEqual(answers([old, old, old]), [false, false, false]) }

    func testRestartsOnceANewCopyStays() {
        XCTAssertEqual(answers([old, new, new, new]), [false, false, true, true])
        XCTAssertEqual(answers([new, newer, newer]), [false, false, true])
    }

    func testStaysWhenTheOldCopyIsPutBack() { XCTAssertEqual(answers([new, old, old]), [false, false, false]) }

    func testStaysWhenThereIsNone() { XCTAssertEqual(answers([nil, nil, new, nil, new, new]), [false, false, false, false, false, true]) }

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
