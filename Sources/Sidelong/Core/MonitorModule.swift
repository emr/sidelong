import SwiftUI
import Combine

/// Why a module is asked to refresh. Each module decides how much work a reason is worth
/// (the AI Usage module, for example, throttles its network calls unless the user asked).
enum RefreshReason {
    /// The dashboard window appeared or came to the front.
    case windowActivated
    /// The user pressed Refresh.
    case user
}

/// One self-contained feature of the monitor (AI Usage, Displays, and whatever comes next).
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
    /// SF Symbol name, for its switch in the settings.
    var symbol: String { get }
    /// Short status for the menu-bar title, e.g. "12% · 40%". Nil shows nothing.
    var menuBarText: String? { get }
    /// What that means, for the icon's tooltip and VoiceOver: "Claude 5h 12%, Claude week 40%".
    var menuBarHint: String? { get }

    /// Fires before anything the shell reads (`cards`, `menuBarText`) changes, so the dashboard and the menu bar stay
    /// current. Provided automatically when the module is itself an ObservableObject.
    var changes: AnyPublisher<Void, Never> { get }

    /// What the module has to show, as cards for the dashboard's pile.
    var cards: [BoardCard] { get }
    /// How many times the user swiped something away with a card's or a row's `clear`, or put off an alert, that could still come
    /// back.
    var hiddenCount: Int { get }
    /// Brings all of that back. Returns nil if there was nothing.
    func showHidden() -> Undo?
    /// Who worked when in the last days. The shell makes the cards of what's over from it, and the history on the others.
    var work: WorkLog { get }
    /// The first readings aren't in yet. The pile waits for them, so end it in any case, also when a reading fails.
    var isLoading: Bool { get }
    /// What stays at the bottom of the screen, where it's easiest to reach, while the cards scroll.
    func makeDock() -> AnyView?
    /// Its pages in the settings window.
    var settings: [SettingsPage] { get }
    /// What a new user should see or choose, as a step of the introduction.
    var introduction: IntroStep? { get }
    /// Screens on which the user sees another computer now, so no window should open there.
    var coveredScreens: Set<CGDirectDisplayID> { get }
    /// What the user should know right now, for notifications: usually what the cards in front are about.
    var alerts: [ModuleAlert] { get }
    /// Where alerts can come from at the moment.
    var alertSources: [ModuleAlert.Source] { get }
    /// The user clicked an alert's notification. Return false when there's nothing to open: then Sidelong itself comes up.
    func openAlert(_ ids: Set<String>) async -> Bool
    /// The user will see to an alert later. Then it's no longer one.
    func putOffAlert(_ ids: Set<String>)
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
    var menuBarHint: String? { menuBarText }
    var cards: [BoardCard] { [] }
    var hiddenCount: Int { 0 }
    func showHidden() -> Undo? { nil }
    var work: WorkLog { WorkLog() }
    var isLoading: Bool { false }
    func makeDock() -> AnyView? { nil }
    var settings: [SettingsPage] { [] }
    var introduction: IntroStep? { nil }
    var coveredScreens: Set<CGDirectDisplayID> { [] }
    var alerts: [ModuleAlert] { [] }
    var alertSources: [ModuleAlert.Source] { [] }
    func openAlert(_ ids: Set<String>) async -> Bool { false }
    func putOffAlert(_ ids: Set<String>) {}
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
