import SwiftUI
import Combine

/// Every module the app knows, in display order: the cards of the first lie nearer the front. Add new modules here.
@MainActor
enum ModuleCatalog {
    static func make() -> [any MonitorModule] {
        // This account's AI coding sessions, read once for the modules that need them. New tools go in `AgentSources`.
        let agents = AgentStore(sources: AgentSources.all())
        // The other computers of this desk, once the user adds them.
        let workspace = WorkspaceStore()
        return [
            RuntimesModule(agents: agents, workspace: workspace),
            AIUsageModule(agents: agents, workspace: workspace),
            APICostModule(),
            DisplaysModule(workspace: workspace, agents: agents),
        ]
    }
}

/// Owns the modules, tracks which are enabled, starts/stops them, and relays their changes so the menu-bar title and the
/// dashboard stay current.
@MainActor
final class ModuleRegistry: ObservableObject {
    let all: [any MonitorModule]
    /// What the user swiped away, in the window or on the side panel.
    let cleared = ClearedCards()
    @Published private(set) var disabled: Set<String> { didSet { UserDefaults.standard.set(disabled.sorted(), forKey: Self.disabledKey) } }
    private var subscriptions: [AnyCancellable] = []
    private static let disabledKey = "app.disabledModules"

    var enabled: [any MonitorModule] { all.filter { !disabled.contains($0.id) } }

    @Published private(set) var isLaunching = true
    private static let launchLimit: Duration = .seconds(10)

    /// Whether the pile can show. It waits for the first readings, because a late one would move what's there. After a while
    /// it no longer does, unless there's nothing else to show.
    var isReady: Bool { !enabled.contains(where: \.isLoading) || !isLaunching && enabled.contains { !$0.cards.isEmpty } }

    init(_ modules: [any MonitorModule]) {
        all = modules
        // Modules keep being off after getting another id.
        let renamed = ["claude": "usage", "anthropicAPI": "apiCost"]
        disabled = Set((UserDefaults.standard.stringArray(forKey: Self.disabledKey) ?? []).map { renamed[$0] ?? $0 })
        for m in modules {
            m.changes.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        }
        cleared.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        for m in enabled { m.start() }
        Task { [weak self] in
            try? await Task.sleep(for: Self.launchLimit)
            self?.isLaunching = false
        }
        URLRouter.attach(self)
    }

    func isEnabled(_ id: String) -> Bool { !disabled.contains(id) }

    func setEnabled(_ on: Bool, _ id: String) {
        guard let m = all.first(where: { $0.id == id }), on != isEnabled(id) else { return }
        if on {
            disabled.remove(id)
            m.start()
        } else {
            disabled.insert(id)
            m.stop()
        }
    }

    func refreshAll(_ reason: RefreshReason) {
        for m in enabled { m.refresh(reason) }
    }

    /// What lies on the dashboard's pile, from the back to the front: the modules' cards without those the user swiped away,
    /// and what's over. With it the lanes of everyone who worked, and how much was swiped away that can come back.
    func pile(now: Date) -> (cards: [BoardCard], lanes: [WorkLane], hidden: Int) {
        let all = enabled.flatMap(\.cards), cards = all.filter { cleared.isShown($0, now: now) }
        let lanes = WorkLog.lanes(of: enabled.map(\.work), now: now)
        return (BoardCard.pile(cards + BoardCard.past(lanes, shown: cards.reduce(into: []) { $0.formUnion($1.lanes) }, now: now)), lanes,
                all.count - cards.count + enabled.reduce(0) { $0 + $1.hiddenCount })
    }

    /// Brings back everything the user swiped away. Undo takes it away again.
    func showHidden() {
        let undos = ([cleared.showAll()] + enabled.map { $0.showHidden() }).compactMap { $0 }
        if !undos.isEmpty { cleared.canUndo { for undo in undos { undo() } } }
    }

    /// What the settings window has besides its own pages.
    var settings: [SettingsPage] { enabled.flatMap(\.settings) }

    /// `sidelong://<module id>/<path…>`: hands the path to that module if it's enabled.
    @discardableResult
    func open(_ url: URL) -> Bool {
        guard url.scheme == URLRouter.scheme, let id = url.host(),
              let m = enabled.first(where: { $0.id == id }) else { return false }
        return m.handleURL(url.pathComponents.filter { $0 != "/" })
    }
}
