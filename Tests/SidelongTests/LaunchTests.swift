import Combine
import SwiftUI
import XCTest
@testable import Sidelong

/// When the dashboard shows its cards.
@MainActor
final class LaunchTests: XCTestCase {
    private final class FakeModule: ObservableObject, MonitorModule {
        let id: String, title = "Fake", symbol = "circle"
        @Published var isLoading: Bool
        init(_ id: String, isLoading: Bool) { self.id = id; self.isLoading = isLoading }
        var cards: [BoardCard] { [BoardCard(id: id, rank: .facts) { _, _ in AnyView(EmptyView()) }] }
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
}
