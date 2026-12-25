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

    /// Usage is re-read while an agent works, and projects with one are highlighted.
    init(agents: AgentStore) { store = UsageStore(agents: agents) }

    var changes: AnyPublisher<Void, Never> {
        store.objectWillChange.eraseToAnyPublisher()
    }

    var menuBarText: String? {
        let limits = store.menuBarLimits.compactMap(\.usedPercent)
        return limits.isEmpty ? Fmt.compact(store.today.tokens) : limits.map { "\(Int($0.rounded()))%" }.joined(separator: " · ")
    }

    func makeDashboard() -> AnyView {
        AnyView(AIUsageView().environmentObject(store).environmentObject(store.agents))
    }
    var sections: [DashboardSection] {
        let limits = DashboardSection(id: "limits", title: "Limits", content: AnyView(AILimitsView().environmentObject(store)),
                                      accessory: AnyView(TimeMarkerKey()), isLoading: !store.hasReadLimits,
                                      skeleton: AnyView(SkeletonRows(rowHeight: 28)))
        let usage = DashboardSection(id: "usage", title: "Usage", tab: "Tokens", content: makeDashboard(),
                                     accessory: AnyView(AIUsageHeader().environmentObject(store)),
                                     isLoading: store.lastUpdated == nil, skeleton: AnyView(SkeletonChart()))
        return store.limits.isEmpty && store.hasReadLimits ? [usage] : [limits, usage]   // API keys have no plan limits
    }
    func makeMenuItems() -> AnyView? {
        AnyView(AIUsageMenuItems().environmentObject(store))
    }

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

/// Header status: a loading spinner, and the rarely needed facts in a menu.
struct AIUsageHeader: View {
    @EnvironmentObject var store: UsageStore

    var body: some View {
        HStack(spacing: 10) {
            if store.isLoading { ProgressView().controlSize(.small) }
            MoreMenu {
                ForEach(store.limits.filter { $0.plan != nil }) { t in Text("\(t.tool.name) plan: \(t.plan ?? "")") }
                Text("All time: \(Fmt.compact(store.allTime.tokens)) tokens · \(store.allTime.requests.formatted()) requests")
                if let u = store.lastUpdated { Text("Usage as of \(u.formatted(date: .omitted, time: .shortened))") }
                if let u = store.limitsUpdated { Text("Limits as of \(u.formatted(date: .omitted, time: .shortened))") }
                Menu("Tools") {
                    ForEach(store.tools) { tool in
                        Toggle(tool.name, isOn: Binding { !store.isHidden(tool) } set: { store.setHidden(!$0, tool) })
                    }
                }
            }
        }
    }
}

/// Menu-bar dropdown items: plan limits and today's tokens.
struct AIUsageMenuItems: View {
    @EnvironmentObject var store: UsageStore

    var body: some View {
        ForEach(store.limits) { t in
            let known = t.limits.compactMap { l in l.usedPercent.map { "\(l.label) \(Int($0.rounded()))%" } }
            if !known.isEmpty { Text("\(t.tool.name): \(known.joined(separator: " · "))") }
        }
        Text("Today: \(Fmt.compact(store.today.tokens)) tokens")
    }
}
