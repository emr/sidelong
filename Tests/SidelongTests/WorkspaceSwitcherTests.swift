import XCTest
@testable import Sidelong

final class WorkspaceSwitcherTests: XCTestCase {
    func testWhichComputerALinkMeans() {
        func computer(_ id: String, _ name: String, _ os: String) -> WorkspaceConfig.Computer {
            .init(id: ComputerID(id), name: name, os: os, user: "anna", home: "", key: Data())
        }
        func target(_ name: String, _ all: [WorkspaceConfig.Computer], on: Set<String>) -> String? {
            WorkspaceSwitcher.computer(named: name, among: all) { on.contains($0.raw) }?.raw
        }
        let book = computer("b", "Book", "mac"), tower = computer("t", "Tower", "linux"), games = computer("g", "Games", "windows")
        let all = [book, tower, games]
        XCTAssertEqual(target("mac", all, on: []), "mac", "this one")
        XCTAssertEqual(target("BOOK", all, on: []), "b")
        XCTAssertEqual(target("pc", all, on: ["b", "g"]), "g", "the one that's on, and never another Mac")
        XCTAssertEqual(target("pc", all, on: ["b"]), "t")
        XCTAssertEqual(target("pc", [book, computer("x", "PC", "mac")], on: ["b"]), "x", "unless it's called that")
        XCTAssertNil(target("pc", [book], on: ["b"]))
        XCTAssertNil(target("shed", all, on: ["t"]))
    }
}
