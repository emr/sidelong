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

    // MARK: Alerts

    private let started = utc("2026-01-02T10:00:00Z")

    private func alert(_ ids: Set<String>, at seconds: TimeInterval?) -> (module: String, alert: ModuleAlert) {
        ("runtimes", ModuleAlert(ids: ids, title: "Agent", body: "Approve", since: seconds.map(started.addingTimeInterval)))
    }

    func testAnnouncesOnce() {
        var log = AlertLog(started: started)
        let first = log.update([alert(["claude:1"], at: 5)])
        XCTAssertEqual(first.new.count, 1)
        // The same session, once Orca's line for it is read, and then under Orca's id only.
        XCTAssertTrue(log.update([alert(["orca-1", "claude:1"], at: 5)]).new.isEmpty)
        let renamed = log.update([alert(["orca-1"], at: 5)])
        XCTAssertTrue(renamed.new.isEmpty && renamed.gone.isEmpty)
        XCTAssertEqual(log.update([]).gone, first.new.map(\.id))
        // It needs the user again.
        XCTAssertEqual(log.update([alert(["orca-1"], at: 60)]).new.count, 1)
    }

    func testSecondQuestion() {
        var log = AlertLog(started: started)
        let first = log.update([alert(["claude:1"], at: 5)]).new
        // Another source dates the same question a little later.
        XCTAssertTrue(log.update([alert(["claude:1"], at: 8)]).new.isEmpty)
        let second = log.update([alert(["claude:1"], at: 11)])
        XCTAssertEqual(second.new.map(\.id), first.map(\.id), "takes the place of the first")
        XCTAssertTrue(second.gone.isEmpty)
        XCTAssertTrue(log.update([alert(["claude:1"], at: 11)]).new.isEmpty)
    }

    func testOldQuestionThenANewOne() {
        var log = AlertLog(started: started)
        XCTAssertTrue(log.update([alert(["claude:1"], at: -60)]).new.isEmpty)
        XCTAssertEqual(log.update([alert(["claude:1"], at: 20)]).new.count, 1)
    }

    func testWhatIsntNews() {
        var log = AlertLog(started: started)
        XCTAssertTrue(log.update([alert(["old"], at: -5)]).new.isEmpty)
        XCTAssertEqual(log.update([alert(["old"], at: -5), alert(["undated"], at: nil)]).new.count, 1)
        // A machine that drops out for a moment.
        XCTAssertEqual(log.update([alert(["remote"], at: 5)]).new.count, 1)
        _ = log.update([])
        XCTAssertTrue(log.update([alert(["remote"], at: 5)]).new.isEmpty)
    }
}
