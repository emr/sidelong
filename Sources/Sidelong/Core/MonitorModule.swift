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

/// A part of the dashboard with its own title. Sections with the same `id`, from one module or several, share one place
/// on screen with a tab for each.
struct DashboardSection: Identifiable {
    let id: String
    let title: String
    /// What its tab says when it shares its place.
    var tab: String? = nil
    let content: AnyView
    /// Trailing side of the header: spinner, menu.
    var accessory: AnyView? = nil
    /// Its first reading isn't in yet. The shell then shows `skeleton` as tall as the content was last time. End it in any
    /// case, also when a reading fails.
    var isLoading = false
    /// Its first reading can also bring up a banner, so what's below waits for it even while it's collapsed.
    var bringsBanner = false
    /// Stands in for the content, and fills the height it gets.
    var skeleton = AnyView(SkeletonRows())
}

/// Something that needs the user now. The shell shows it as a notification, once, until the module no longer lists it.
struct ModuleAlert: Equatable {
    /// Everything it's known by. It stays the same alert as long as one of them does.
    let ids: Set<String>
    let title: String
    var subtitle: String? = nil
    let body: String
    /// Since when it needs the user. A later time means that it needs the user again.
    var since: Date? = nil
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
    /// Trailing side of the section header: spinner, menu. Refreshing is in the settings, for all modules at once.
    func makeHeaderAccessory() -> AnyView?
    /// The module's sections, when `makeDashboard()` under the module's title isn't enough.
    var sections: [DashboardSection] { get }
    /// A few words for the bar at the top of the window, e.g. "2 need you".
    func makeStatus() -> AnyView?
    /// What needs the user right now. It goes above every section, so keep it nil unless something does.
    func makeBanner() -> AnyView?
    /// What needs the user right now, for notifications: usually what `makeBanner()` shows.
    var alerts: [ModuleAlert] { get }
    /// The user clicked an alert's notification. Return false when there's nothing to open: then Sidelong itself comes up.
    func openAlert(_ ids: Set<String>) async -> Bool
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
    func makeStatus() -> AnyView? { nil }
    func makeBanner() -> AnyView? { nil }
    var alerts: [ModuleAlert] { [] }
    func openAlert(_ ids: Set<String>) async -> Bool { false }
    var sections: [DashboardSection] {
        [DashboardSection(id: id, title: title, content: makeDashboard(), accessory: makeHeaderAccessory())]
    }
    func start() {}
    func stop() {}
    func refresh(_ reason: RefreshReason) {}
    func handleURL(_ path: [String]) -> Bool { false }
}

extension MonitorModule where Self: ObservableObject, ObjectWillChangePublisher == ObservableObjectPublisher {
    var changes: AnyPublisher<Void, Never> { objectWillChange.eraseToAnyPublisher() }
}
