import SwiftUI
import Combine

/// Token usage and plan limits of the AI coding tools on this Mac: usage from their own logs (`UsageLogs`), limits from
/// each one's service (`LimitsClients`).
@MainActor
final class AIUsageModule: MonitorModule {
    let id = "usage"
    let title = "AI Usage"
    let symbol = "sparkles"
    let store: UsageStore

    /// Usage is re-read while an agent works.
    init(agents: AgentStore) { store = UsageStore(agents: agents) }

    var changes: AnyPublisher<Void, Never> {
        store.objectWillChange.eraseToAnyPublisher()
    }

    var menuBarText: String? {
        let limits = store.menuBarLimits.compactMap(\.usedPercent)
        return limits.isEmpty ? Fmt.compact(store.today) : limits.map { "\(Int($0.rounded()))%" }.joined(separator: " · ")
    }

    var isLoading: Bool { !store.hasReadLimits || !store.hasReadLogs }
    func makeSettings() -> AnyView? { AnyView(AIUsageSettings(store: store)) }
    func makeMenuItems() -> AnyView? { AnyView(AIUsageMenuItems(store: store)) }

    func start() { store.start() }
    func stop() { store.stop() }

    func refresh(_ reason: RefreshReason) {
        store.agents.scan()
        // The services limit how often they answer: only an explicit refresh skips the throttle.
        switch reason {
        case .user: store.refresh(limitsMinAge: 0)
        case .windowActivated: store.refresh(limitsMinAge: 60)
        }
    }
}

/// Which tools count.
private struct AIUsageSettings: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        ForEach(store.tools) { tool in
            let plan = store.limits.first { $0.tool == tool }?.plan
            Toggle([tool.name, plan].compactMap { $0 }.joined(separator: " · "), isOn: Binding { !store.isHidden(tool) } set: { store.setHidden(!$0, tool) })
        }
    }
}

/// Menu-bar dropdown items: plan limits and today's tokens.
private struct AIUsageMenuItems: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        ForEach(store.limits) { t in
            let known = t.limits.compactMap { l in l.usedPercent.map { "\(l.label) \(Int($0.rounded()))%" } }
            if !known.isEmpty { Text("\(t.tool.name): \(known.joined(separator: " · "))") }
        }
        Text("Today: \(Fmt.compact(store.today)) tokens")
    }
}
