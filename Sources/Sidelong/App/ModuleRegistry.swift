import SwiftUI
import Combine

/// Every module the app knows, in display order. Add new modules here.
@MainActor
enum ModuleCatalog {
    static func make() -> [any MonitorModule] {
        // This account's AI coding sessions, read once for the modules that need them. New tools go in `AgentSources`.
        let agents = AgentStore(sources: AgentSources.all())
        // The other computers of this desk, once the user adds them.
        let workspace = WorkspaceStore()
        return [
            RuntimesModule(agents: agents, workspace: workspace),
            AIUsageModule(agents: agents),
            APICostModule(),
            DisplaysModule(workspace: workspace, agents: agents),   // last: its buttons are easiest to reach at the bottom of the screen
        ]
    }
}

/// Owns the modules, tracks which are enabled and collapsed, starts/stops them, and relays their
/// changes so the menu-bar title and the dashboard stay current.
@MainActor
final class ModuleRegistry: ObservableObject {
    let all: [any MonitorModule]
    @Published private(set) var disabled: Set<String> { didSet { Self.save(disabled, Keys.disabled) } }
    @Published private(set) var collapsed: Set<String> { didSet { Self.save(collapsed, Keys.collapsed) } }
    private var subscriptions: [AnyCancellable] = []

    private enum Keys {
        static let disabled = "app.disabledModules", collapsed = "app.collapsedModules"
    }

    var enabled: [any MonitorModule] { all.filter { !disabled.contains($0.id) } }

    /// A place on the dashboard: one section, or several of which its menu picks one.
    struct Place: Identifiable {
        let id: String
        let title: String
        var tabs: [DashboardSection]
        var modules: [any MonitorModule]
        var tabKey: String { "app.tab.\(id)" }
        /// The section to show when `tab` was chosen last.
        func section(_ tab: String?) -> DashboardSection { tabs.first { $0.tab == tab } ?? tabs[0] }

        var isDocked: Bool { tabs.contains(where: \.isDocked) }

        /// Shows while it's collapsed: the first its modules have to say.
        @MainActor var subtitle: String? { modules.compactMap { $0.subtitle }.first }
    }

    var places: [Place] {
        var places: [Place] = []
        for m in enabled {
            for s in m.sections {
                if let i = places.firstIndex(where: { $0.id == s.id }) {
                    places[i].tabs.append(s)
                    places[i].modules.append(m)
                } else {
                    places.append(Place(id: s.id, title: s.title, tabs: [s], modules: [m]))
                }
            }
        }
        return places
    }

    /// The first readings come in one after the other. Until this ends, what's below a place that's still loading waits with
    /// it, so nothing that's already on screen moves.
    @Published private(set) var isLaunching = true
    private static let launchLimit: Duration = .seconds(10)

    /// The places whose content waits for one above them. The dock has its own place on screen, so it never does.
    func waiting(_ places: [Place]) -> Set<String> {
        guard isLaunching else { return [] }
        let places = places.filter { !$0.isDocked }
        let first = places.firstIndex { p in
            let s = p.section(UserDefaults.standard.string(forKey: p.tabKey))
            return s.isLoading && (s.mayBeUrgent || !isCollapsed(p.id))
        }
        return first.map { Set(places[($0 + 1)...].map(\.id)) } ?? []
    }

    /// Whether the Day and Stack views can show, which arrange everything at once: a late reading would move what's there.
    func isReady(_ places: [Place]) -> Bool { !isLaunching || !places.contains { $0.tabs.contains(where: \.isLoading) } }

    init(_ modules: [any MonitorModule]) {
        all = modules
        // Modules keep being off after getting another id.
        let renamed = ["claude": "usage", "anthropicAPI": "apiCost"]
        disabled = Set(Self.load(Keys.disabled).map { renamed[$0] ?? $0 })
        collapsed = Self.load(Keys.collapsed)
        for m in modules {
            m.changes.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        }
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

    func isCollapsed(_ id: String) -> Bool { collapsed.contains(id) }

    func toggleCollapsed(_ id: String) {
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
    }

    func refreshAll(_ reason: RefreshReason) {
        for m in enabled { m.refresh(reason) }
    }

    /// `sidelong://<module id>/<path…>`: hands the path to that module if it's enabled.
    @discardableResult
    func open(_ url: URL) -> Bool {
        guard url.scheme == URLRouter.scheme, let id = url.host(),
              let m = enabled.first(where: { $0.id == id }) else { return false }
        return m.handleURL(url.pathComponents.filter { $0 != "/" })
    }

    private static func load(_ key: String) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    private static func save(_ ids: Set<String>, _ key: String) {
        UserDefaults.standard.set(ids.sorted(), forKey: key)
    }
}
