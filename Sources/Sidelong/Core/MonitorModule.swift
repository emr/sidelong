import SwiftUI
import Combine

/// Why a module is asked to refresh. Each module decides how much work a reason is worth
/// (the Claude module, for example, throttles its network call unless the user asked).
enum RefreshReason {
    /// The dashboard window appeared or came to the front.
    case windowActivated
    /// The user pressed Refresh.
    case user
}

/// One self-contained feature of the monitor (Claude usage, and whatever comes next).
///
/// A module owns its data, background work and views. For each enabled module the app shell shows
/// a collapsible section in the dashboard window, a section in the menu-bar dropdown, and its
/// `menuBarText` in the menu-bar title. Only the identity, `changes` and `makeDashboard()` are required.
///
/// To add one: create `Modules/<Name>/`, conform a class to this protocol, and list it in `ModuleCatalog`.
/// Prefix the module's UserDefaults / @AppStorage keys with "<id>." so modules never collide.
@MainActor
protocol MonitorModule: AnyObject {
    /// Stable identifier: persisted (enabled/collapsed state) and used as the settings-key prefix.
    var id: String { get }
    var title: String { get }
    /// SF Symbol name for the section header.
    var symbol: String { get }
    /// The one fact worth showing after the title while the section is collapsed, e.g. this month's cost.
    var subtitle: String? { get }
    /// Short status for the menu-bar title, e.g. "12% · 40%". Nil shows nothing.
    var menuBarText: String? { get }

    /// Fires before anything the shell reads (`subtitle`, `menuBarText`) changes, so the menu bar and
    /// section header stay current. Provided automatically when the module is itself an ObservableObject.
    var changes: AnyPublisher<Void, Never> { get }

    /// The module's content in the dashboard window (below its section header).
    func makeDashboard() -> AnyView
    /// Trailing side of the section header: status, spinner, refresh button.
    func makeHeaderAccessory() -> AnyView?
    /// The module's items in the menu-bar dropdown (Text, Button, Toggle…).
    func makeMenuItems() -> AnyView?

    /// Start background work (timers, file watchers). Called at launch when enabled and when the user
    /// enables the module. Keep `init` cheap: disabled modules are still created.
    func start()
    /// Stop background work. Called when the user disables the module.
    func stop()
    func refresh(_ reason: RefreshReason)
    /// A `sidelong://<id>/<path…>` link for this module, e.g. from a script or another app
    /// (`open -g sidelong://displays/switch/pc`). `path` is the parts after the id. Return false if
    /// it isn't one of yours. Only enabled modules get links.
    func handleURL(_ path: [String]) -> Bool
}

extension MonitorModule {
    var subtitle: String? { nil }
    var menuBarText: String? { nil }
    func makeHeaderAccessory() -> AnyView? { nil }
    func makeMenuItems() -> AnyView? { nil }
    func start() {}
    func stop() {}
    func refresh(_ reason: RefreshReason) {}
    func handleURL(_ path: [String]) -> Bool { false }
}

extension MonitorModule where Self: ObservableObject, ObjectWillChangePublisher == ObservableObjectPublisher {
    var changes: AnyPublisher<Void, Never> { objectWillChange.eraseToAnyPublisher() }
}
