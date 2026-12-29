import SwiftUI
import XCTest
@testable import Sidelong

/// The windows of the settings and the introduction.
final class SetupTests: XCTestCase {
    func testWhoIsNew() {
        XCTAssertTrue(Introduction.isNew(introduced: nil, ranBefore: false))
        XCTAssertFalse(Introduction.isNew(introduced: nil, ranBefore: true), "they had a version without an introduction")
        XCTAssertTrue(Introduction.isNew(introduced: false, ranBefore: true), "Sidelong quit in the middle of it")
        XCTAssertFalse(Introduction.isNew(introduced: true, ranBefore: true))
    }

    func testWhichScreenItOpensOn() {
        typealias Screen = SetupWindows.Screen
        XCTAssertNil(SetupWindows.best([]))
        XCTAssertEqual(SetupWindows.best([Screen(), Screen(hasPointer: true)]), 1)
        XCTAssertEqual(SetupWindows.best([Screen(isEdge: true, hasPointer: true), Screen()]), 1, "a tap on the XENEON EDGE moves the pointer there")
        XCTAssertEqual(SetupWindows.best([Screen(isCovered: true, hasPointer: true), Screen(isEdge: true)]), 1, "the monitor shows the PC")
        XCTAssertEqual(SetupWindows.best([Screen(isCovered: true), Screen(isEdge: true), Screen()]), 2)
        XCTAssertEqual(SetupWindows.best([Screen(isCovered: true)]), 0)
    }

    func testItLeavesThePanelFree() {
        let size = NSSize(width: 760, height: 680), area = NSRect(x: 0, y: 0, width: 1440, height: 860)
        XCTAssertEqual(SetupWindows.frame(size, in: area, beside: nil), NSRect(x: 340, y: 90, width: 760, height: 680))
        XCTAssertEqual(SetupWindows.frame(size, in: area, beside: NSRect(x: 1032, y: 8, width: 400, height: 844)).maxX, 896)
        XCTAssertEqual(SetupWindows.frame(size, in: area, beside: NSRect(x: 632, y: 8, width: 800, height: 844)), NSRect(x: 0, y: 90, width: 632, height: 680), "it gets narrower")
        // Without room for both it's in the middle.
        XCTAssertEqual(SetupWindows.frame(size, in: area, beside: NSRect(x: 432, y: 8, width: 1000, height: 844)).midX, 720)
        XCTAssertEqual(SetupWindows.frame(size, in: area, beside: NSRect(x: 2000, y: 8, width: 400, height: 844)).midX, 720, "on another screen")
        XCTAssertEqual(SetupWindows.frame(size, in: NSRect(x: 0, y: 0, width: 540, height: 500), beside: nil), NSRect(x: 0, y: 0, width: 540, height: 500))
    }

    @MainActor func testAPageHearsWhenItIsOnScreen() {
        var log: [String] = []
        func page(_ id: String) -> SettingsPage {
            SettingsPage(id: id, title: id, symbol: "circle", opened: { log.append("+\(id)") }, closed: { log.append("-\(id)") }) { AnyView(EmptyView()) }
        }
        let place = SettingsPlace()
        place.open(page("a"))
        place.open(page("a"))
        place.open(page("b"))
        place.close()
        place.close()
        XCTAssertEqual(log, ["+a", "-a", "+b", "-b"])
        XCTAssertEqual(place.page, "b", "it opens there the next time")

        log = []
        func step(_ id: String) -> IntroStep {
            IntroStep(id: id, title: id, text: "", opened: { log.append("+\(id)") }, closed: { log.append("-\(id)") }) { AnyView(EmptyView()) }
        }
        let introduction = Introduction()
        introduction.open(step("a"))
        introduction.go(1)
        introduction.open(step("b"))
        introduction.close()
        XCTAssertEqual(log, ["+a", "-a", "+b", "-b"])
        XCTAssertEqual(introduction.step, 0)
        introduction.go(-1)
        XCTAssertEqual(introduction.step, 0)
    }

    /// Other computers can only join while the workspace's page is open.
    @MainActor func testTheWorkspacesPageEndsTheSetup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = WorkspaceStore(folder: folder, port: UInt16.random(in: 20_000...40_000), browses: false)
        let module = DisplaysModule(workspace: store, agents: AgentStore(sources: []))
        store.start()
        defer { store.stop() }
        let page = try XCTUnwrap(module.settings.first { $0.id == DisplaysModule.workspacePage })
        page.opened()
        XCTAssertFalse(store.isSettingUp, "nothing touches the network before the user asks for it")
        XCTAssertNotNil(module.introduction?.choice)
        store.beginSetup(looks: false)
        XCTAssertNil(module.introduction?.choice)
        XCTAssertTrue(module.cards.isEmpty, "there's nothing to do yet but to add a computer")
        // Both windows can show it. The last one that closes ends it.
        let step = try XCTUnwrap(module.introduction)
        step.opened()
        page.closed()
        XCTAssertTrue(store.isSettingUp)
        step.closed()
        XCTAssertFalse(store.isSettingUp)
    }

    @MainActor func testTheExampleOfADesk() {
        for computer in [ComputerID.mac, ComputerID("pc")] {
            let desk = DeskDemo.desk(at: computer)
            XCTAssertEqual(desk.monitors.map(\.shows), [computer])
            XCTAssertEqual(desk.devices.map(\.place), [computer, computer])
            XCTAssertTrue(desk.devices.allSatisfy(\.isLearned))
        }
        XCTAssertEqual(DeskDemo.desk(at: .mac).devices.map(\.id), DeskDemo.desk(at: ComputerID("pc")).devices.map(\.id), "they move")
    }
}
