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
/// A module owns its data, background work and views. For each enabled module the app shell shows its cards in the
/// dashboard's pile, a section in the menu-bar dropdown, and its `menuBarText` in the menu-bar title. Only the identity and
/// `changes` are required.
///
/// To add one: create `Modules/<Name>/`, conform a class to this protocol, and list it in `ModuleCatalog`.
/// Prefix the module's UserDefaults / @AppStorage keys with "<id>." so modules never collide.
@MainActor
protocol MonitorModule: AnyObject {
    /// Stable identifier: persisted (enabled state) and used as the settings-key prefix.
    var id: String { get }
    var title: String { get }
    /// SF Symbol name, for the settings.
    var symbol: String { get }
    /// Short status for the menu-bar title, e.g. "12% · 40%". Nil shows nothing.
    var menuBarText: String? { get }

    /// Fires before anything the shell reads (`cards`, `menuBarText`) changes, so the dashboard and the menu bar stay
    /// current. Provided automatically when the module is itself an ObservableObject.
    var changes: AnyPublisher<Void, Never> { get }

    /// What the module has to show, as cards for the dashboard's pile.
    var cards: [BoardCard] { get }
    /// Who worked when in the last days. The shell makes the cards of what's over from it, and the history on the others.
    var work: WorkLog { get }
    /// The first readings aren't in yet. The pile waits for them, so end it in any case, also when a reading fails.
    var isLoading: Bool { get }
    /// What stays at the bottom of the screen, where it's easiest to reach, while the cards scroll.
    func makeDock() -> AnyView?
    /// Something for the user to go through, such as a setup. It goes above the cards, so keep it nil otherwise.
    func makeBanner() -> AnyView?
    /// The module's own settings, under its switch behind the settings button.
    func makeSettings() -> AnyView?
    /// What needs the user right now, for notifications: usually the cards that are `needsYou`.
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
    var menuBarText: String? { nil }
    var cards: [BoardCard] { [] }
    var work: WorkLog { WorkLog() }
    var isLoading: Bool { false }
    func makeDock() -> AnyView? { nil }
    func makeBanner() -> AnyView? { nil }
    func makeSettings() -> AnyView? { nil }
    var alerts: [ModuleAlert] { [] }
    func openAlert(_ ids: Set<String>) async -> Bool { false }
    func makeMenuItems() -> AnyView? { nil }
    func start() {}
    func stop() {}
    func refresh(_ reason: RefreshReason) {}
    func handleURL(_ path: [String]) -> Bool { false }
}

extension MonitorModule where Self: ObservableObject, ObjectWillChangePublisher == ObservableObjectPublisher {
    var changes: AnyPublisher<Void, Never> { objectWillChange.eraseToAnyPublisher() }
}

extension Notification.Name {
    /// Another copy of Sidelong is about to open and reads the settings (App/NewCopy.swift). Save what isn't saved yet.
    static let willOpenNewCopy = Notification.Name("willOpenNewCopy")
}
