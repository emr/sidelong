import SwiftUI
import Combine

/// Every module the app knows, in display order. Add new modules here.
@MainActor
enum ModuleCatalog {
    static func make() -> [any MonitorModule] {
        // This account's AI coding sessions, read once for the modules that need them. Add new tools here.
        let agents = AgentStore(sources: [ClaudeCodeSource()])
        return [
            DisplaysModule(),
            RuntimesModule(agents: agents),
            ClaudeUsageModule(agents: agents),
            AnthropicAPIModule(),
        ]
    }
}

/// Owns the modules, tracks which are enabled and collapsed, starts/stops them, and relays their
/// changes so the menu-bar title and section headers stay current.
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

    init(_ modules: [any MonitorModule]) {
        all = modules
        disabled = Self.load(Keys.disabled)
        collapsed = Self.load(Keys.collapsed)
        for m in modules {
            m.changes.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        }
        for m in enabled { m.start() }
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
