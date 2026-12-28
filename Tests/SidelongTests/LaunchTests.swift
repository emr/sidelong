import Combine
import SwiftUI
import XCTest
@testable import Sidelong

/// When the dashboard shows its cards, and which.
@MainActor
final class LaunchTests: XCTestCase {
    private final class FakeModule: ObservableObject, MonitorModule {
        let id: String, title = "Fake", symbol = "circle"
        @Published var isLoading: Bool
        var cards: [BoardCard], work = WorkLog(), hiddenCount = 0
        init(_ id: String, isLoading: Bool) {
            self.id = id
            self.isLoading = isLoading
            cards = [BoardCard(id: id, rank: .facts) { _, _ in AnyView(EmptyView()) }]
        }
        func showHidden() -> Undo? {
            guard hiddenCount > 0 else { return nil }
            let before = hiddenCount
            hiddenCount = 0
            return { self.hiddenCount = before }
        }
    }

    private struct NoSessions: AgentSessionSource {
        let tool = AITool.claudeCode
        func scan(_ processes: ProcessTable) -> [AgentSession] { [] }
    }

    func testTheCardsWaitForEveryModuleThatIsOn() {
        let read = FakeModule("test.read", isLoading: false), reads = FakeModule("test.reads", isLoading: true)
        let modules = ModuleRegistry([read, reads])
        XCTAssertFalse(modules.isReady)
        modules.setEnabled(false, "test.reads")
        XCTAssertTrue(modules.isReady)
        modules.setEnabled(true, "test.reads")
        XCTAssertFalse(modules.isReady)
        reads.isLoading = false
        XCTAssertTrue(modules.isReady)
    }

    /// No sessions is a reading too: the cards must not wait for the first one.
    func testAnEmptyScanCounts() async throws {
        let agents = AgentStore(sources: [NoSessions()])
        XCTAssertFalse(agents.hasScanned)
        agents.scan()
        for _ in 0..<100 where !agents.hasScanned { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(agents.hasScanned)
    }

    func testWhatLiesOnThePile() {
        let agents = FakeModule("test.agents", isLoading: false), limits = FakeModule("test.limits", isLoading: false)
        let modules = ModuleRegistry([agents, limits]), today = WorkDay.starts(now: Date())[0], now = today + 8 * 3600
        func lane(_ id: String) -> WorkLane { WorkLane(id: id, name: id, blocks: [WorkBlock(start: now - 7200, end: now - 3600)]) }
        func pile() -> [String] { modules.pile(now: now).cards.map(\.id) }
        agents.cards = [BoardCard(id: "works", rank: .working, lanes: ["a"]) { _, _ in AnyView(EmptyView()) }]
        agents.work = WorkLog(lanes: [lane("a"), lane("b")])
        limits.cards = [BoardCard(id: "limits", rank: .facts, swipe: .hide()) { _, _ in AnyView(EmptyView()) }]
        let past = "past|\(Int(today.timeIntervalSince1970))"
        XCTAssertEqual(pile(), [past, "limits", "works"])
        XCTAssertEqual(modules.pile(now: now).lanes.map(\.id), ["a", "b"])
        XCTAssertEqual(modules.pile(now: now).hidden, 0)
        let undo = modules.cleared.hide("limits", news: [], now: now)
        XCTAssertEqual(pile(), [past, "works"], "the user swiped it away")
        XCTAssertEqual(modules.pile(now: now).hidden, 1)
        undo?()
        agents.work = WorkLog(lanes: [lane("a")])
        XCTAssertEqual(pile(), ["limits", "works"], "its own card tells what it did before")
        modules.setEnabled(false, "test.limits")
        XCTAssertEqual(pile(), ["works"])
        modules.setEnabled(true, "test.limits")
    }

    func testEverythingSwipedAwayComesBack() {
        let agents = FakeModule("test.agents", isLoading: false), limits = FakeModule("test.limits", isLoading: false)
        let modules = ModuleRegistry([agents, limits]), now = Date()
        func pile() -> [String] { modules.pile(now: now).cards.map(\.id) }
        limits.cards = [BoardCard(id: "limits", rank: .facts, swipe: .hide()) { _, _ in AnyView(EmptyView()) }]
        modules.showHidden()
        XCTAssertNil(modules.cleared.undo, "there was nothing")
        _ = modules.cleared.hide("limits", news: [], now: now)
        _ = modules.cleared.hide("gone", news: [], now: now)
        agents.hiddenCount = 2
        XCTAssertEqual(modules.pile(now: now).hidden, 3, "a card that there isn't any more doesn't count")
        XCTAssertEqual(pile(), ["test.agents"])
        modules.showHidden()
        XCTAssertEqual(modules.pile(now: now).hidden, 0)
        XCTAssertEqual(pile(), ["limits", "test.agents"])
        modules.cleared.takeBack()
        XCTAssertEqual(modules.pile(now: now).hidden, 3)
        XCTAssertEqual(pile(), ["test.agents"])
        modules.showHidden()
    }
}
