import SwiftUI
import XCTest
@testable import Sidelong

final class SidePanelTests: XCTestCase {
    private let main = NSRect(x: 0, y: 0, width: 3440, height: 1440)

    func testOuterEdge() {
        func isEdge(_ x: CGFloat, _ y: CGFloat, _ screens: [NSRect]) -> Bool {
            SidePanel.isOuterEdge(NSPoint(x: x, y: y), screens)
        }
        XCTAssertTrue(isEdge(3439.5, 700, [main]))
        XCTAssertFalse(isEdge(3400, 700, [main]))
        XCTAssertFalse(isEdge(3439.5, 1430, [main]), "the menu bar and the hot corner")
        XCTAssertFalse(isEdge(3439.5, 10, [main]))

        // A lower screen on the right: only the part of the edge above it is free.
        let side = NSRect(x: 3440, y: -500, width: 540, height: 1000)
        XCTAssertFalse(isEdge(3439.5, 300, [main, side]))
        XCTAssertTrue(isEdge(3439.5, 700, [main, side]))
        XCTAssertTrue(isEdge(3979.5, 300, [main, side]))
    }

    func testTheDocksEdgeIsLeftAlone() {
        let frame = NSRect(x: 0, y: 0, width: 3440, height: 1440)
        XCTAssertTrue(SidePanel.dockIsOnRight(frame: frame, visible: NSRect(x: 0, y: 0, width: 3360, height: 1415), orientation: "right", hides: false))
        XCTAssertTrue(SidePanel.dockIsOnRight(frame: frame, visible: NSRect(x: 0, y: 0, width: 3440, height: 1415), orientation: "right", hides: true))
        XCTAssertFalse(SidePanel.dockIsOnRight(frame: frame, visible: NSRect(x: 0, y: 80, width: 3440, height: 1335), orientation: "bottom", hides: false))
        XCTAssertFalse(SidePanel.dockIsOnRight(frame: frame, visible: NSRect(x: 0, y: 0, width: 3440, height: 1415), orientation: nil, hides: false), "another screen")
    }

    /// Without the display it was full screen on, it doesn't take another one, and keeps its place for when that's back.
    func testWhereTheWindowOpens() {
        typealias W = MainWindowController
        XCTAssertEqual(W.placement(isFirstOnEdge: true, wasFullScreen: false, display: nil, connected: ["edge"]), .fullScreen)
        XCTAssertEqual(W.placement(isFirstOnEdge: false, wasFullScreen: true, display: "edge", connected: ["laptop"]), .away)
        XCTAssertEqual(W.placement(isFirstOnEdge: false, wasFullScreen: true, display: "edge", connected: ["laptop", "edge"]), .fullScreen)
        XCTAssertEqual(W.placement(isFirstOnEdge: false, wasFullScreen: true, display: nil, connected: ["laptop"]), .fullScreen, "as an older version")
        XCTAssertEqual(W.placement(isFirstOnEdge: false, wasFullScreen: false, display: "edge", connected: []), .windowed)
    }

    func testFrameStaysOnTheScreen() {
        let area = NSRect(x: 0, y: 60, width: 3440, height: 1350)
        XCTAssertEqual(SidePanel.frame(in: area, scale: 1), NSRect(x: 3032, y: 68, width: 400, height: 1334))
        XCTAssertEqual(SidePanel.frame(in: area, scale: 1.5).width, 600)
        XCTAssertEqual(SidePanel.frame(in: NSRect(x: 0, y: 0, width: 700, height: 900), scale: 2).width, 684)
    }

    // MARK: Menu-bar icon

    func testWhatAClickOnTheIconDoes() {
        XCTAssertTrue(StatusItem.clickOpensPanel(isPanelOn: true, isWindowOpen: false))
        XCTAssertFalse(StatusItem.clickOpensPanel(isPanelOn: true, isWindowOpen: true))
        XCTAssertFalse(StatusItem.clickOpensPanel(isPanelOn: false, isWindowOpen: false))

        XCTAssertFalse(StatusItem.wantsMenu(.leftMouseUp, [], keys: []))
        XCTAssertTrue(StatusItem.wantsMenu(.rightMouseUp, [], keys: []))
        XCTAssertTrue(StatusItem.wantsMenu(.leftMouseUp, .control, keys: []))
        XCTAssertTrue(StatusItem.wantsMenu(.leftMouseUp, [], keys: .control), "the event came without its keys")
        XCTAssertFalse(StatusItem.wantsMenu(nil, [], keys: [.control, .option]), "VoiceOver")
    }

    func testClickOnTheIconIsNotOutside() {
        let icon = NSRect(x: 1200, y: 1050, width: 40, height: 30)
        XCTAssertTrue(SidePanel.contains(NSPoint(x: 1220, y: 1060), [icon]))
        XCTAssertTrue(SidePanel.contains(NSPoint(x: 1220, y: 1080), [icon]))
        XCTAssertFalse(SidePanel.contains(NSPoint(x: 1100, y: 1060), [icon]))
        // A copy that isn't shown says it's somewhere below the menu bar.
        let screen = NSRect(x: 0, y: 0, width: 1920, height: 1080), stray = NSRect(x: 1629, y: 963, width: 32, height: 30)
        XCTAssertEqual(SidePanel.inMenuBar([icon, stray], screens: [screen]), [icon])
    }

    @MainActor func testMenuHasNoExtraSeparators() throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("needs NSHostingMenu") }
        let menu = NSHostingMenu(rootView: Group {
            Section { Button("A") {}; Button("B") {} }
            Section { Button("Quit") {} }
        })
        menu.update()
        StatusItem.hideExtraSeparators(in: menu)
        XCTAssertEqual(menu.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "-" : $0.title }, ["A", "B", "-", "Quit"])
    }
}
