import Combine
import SwiftUI
import XCTest
@testable import Sidelong

/// What the dashboard shows while the first readings come in.
@MainActor
final class LaunchTests: XCTestCase {
    private final class FakeModule: ObservableObject, MonitorModule {
        let id: String, title = "Fake", symbol = "circle"
        @Published var loading: [String: Bool]
        var bringsBanner = false, isDocked = false
        /// Tabs with whether they load; "" is a section without a tab.
        init(_ id: String, _ loading: [String: Bool]) { self.id = id; self.loading = loading }
        func makeDashboard() -> AnyView { AnyView(EmptyView()) }
        var sections: [DashboardSection] {
            loading.sorted { $0.key < $1.key }.map { tab, isLoading in
                DashboardSection(id: id, title: title, tab: tab.isEmpty ? nil : tab, content: makeDashboard(), isLoading: isLoading,
                                 bringsBanner: bringsBanner, isDocked: isDocked)
            }
        }
    }

    private struct NoSessions: AgentSessionSource {
        let tool = AITool.claudeCode
        func scan(_ processes: ProcessTable) -> [AgentSession] { [] }
    }

    func testWhatsBelowALoadingPlaceWaits() {
        let top = FakeModule("test.top", ["": false]), middle = FakeModule("test.middle", ["": true])
        let bottom = FakeModule("test.bottom", ["": false])
        let modules = ModuleRegistry([top, middle, bottom])
        XCTAssertEqual(modules.waiting(modules.places), ["test.bottom"])
        middle.loading = ["": false]
        XCTAssertEqual(modules.waiting(modules.places), [])
        top.loading = ["": true]
        XCTAssertEqual(modules.waiting(modules.places), ["test.middle", "test.bottom"])
    }

    func testTheDockWaitsForNothing() {
        let top = FakeModule("test.top", ["": true]), dock = FakeModule("test.dock", ["": false])
        dock.isDocked = true
        let modules = ModuleRegistry([top, dock])
        XCTAssertEqual(modules.waiting(modules.places), [])
        XCTAssertEqual(modules.places.filter(\.isDocked).map(\.id), ["test.dock"])
    }

    func testOnlyTheTabOnScreenCounts() {
        let tabs = FakeModule("test.tabs", ["A": false, "B": true]), bottom = FakeModule("test.bottom", ["": false])
        let modules = ModuleRegistry([tabs, bottom])
        defer { UserDefaults.standard.removeObject(forKey: "app.tab.test.tabs") }
        XCTAssertEqual(modules.waiting(modules.places), [])
        UserDefaults.standard.set("B", forKey: "app.tab.test.tabs")
        XCTAssertEqual(modules.waiting(modules.places), ["test.bottom"])
    }

    func testACollapsedPlaceHoldsNothingUpUnlessItBringsABanner() {
        let top = FakeModule("test.top", ["": true]), bottom = FakeModule("test.bottom", ["": false])
        let modules = ModuleRegistry([top, bottom])
        modules.toggleCollapsed("test.top")
        defer { modules.toggleCollapsed("test.top") }
        XCTAssertEqual(modules.waiting(modules.places), [])
        top.bringsBanner = true
        XCTAssertEqual(modules.waiting(modules.places), ["test.bottom"])
    }

    func testHeightsAreKept() {
        defer { UserDefaults.standard.removeObject(forKey: "app.sectionHeights") }
        XCTAssertNil(SectionHeights["test"])
        SectionHeights["test"] = 120.4
        SectionHeights["other"] = 30
        SectionHeights["test"] = 0
        XCTAssertEqual(SectionHeights["test"], 120)
        XCTAssertEqual(SectionHeights["other"], 30)
    }

    /// No sessions is a reading too: the skeleton must not wait for the first one.
    func testAnEmptyScanCounts() async throws {
        let agents = AgentStore(sources: [NoSessions()])
        XCTAssertFalse(agents.hasScanned)
        agents.scan()
        for _ in 0..<100 where !agents.hasScanned { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(agents.hasScanned)
    }
}
