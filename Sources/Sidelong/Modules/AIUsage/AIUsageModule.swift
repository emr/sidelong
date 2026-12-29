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

    /// Usage is re-read while an agent works, here or on another computer.
    init(agents: AgentStore, workspace: WorkspaceStore) { store = UsageStore(agents: agents, workspace: workspace) }

    var changes: AnyPublisher<Void, Never> {
        store.objectWillChange.eraseToAnyPublisher()
    }

    var menuBarText: String? {
        let limits = store.menuBarLimits.compactMap(\.usedPercent)
        if !limits.isEmpty { return limits.map { "\(Int($0.rounded()))%" }.joined(separator: " · ") }
        return store.totals.today > 0 ? Fmt.compact(store.totals.today) : nil
    }

    var menuBarHint: String? {
        let limits = store.menuBarLimits.compactMap { l in l.usedPercent.map { "\(l.name) \(Int($0.rounded()))%" } }
        if !limits.isEmpty { return limits.joined(separator: ", ") }
        return store.totals.today > 0 ? "\(Fmt.compact(store.totals.today)) tokens today" : nil
    }

    var isLoading: Bool { !store.hasReadLimits || !store.hasReadLogs }
    func makeSettings() -> AnyView? { AnyView(AIUsageSettings(store: store)) }

    /// No tool tells about its limits outside its own window.
    var alerts: [ModuleAlert] {
        let now = Date()
        return store.limits.flatMap(\.limits).compactMap { l in
            guard let warning = store.limitAlerts.warnings[l.key] else { return nil }
            let left = l.resetsAt.map { "Resets in \(Fmt.duration($0.timeIntervalSince(now)))" }
            return ModuleAlert(ids: ["limit:\(l.key)"], kind: .problem, source: Self.limitAlerts, title: l.name,
                               body: [LimitPace(l, now: now).warning ?? "Almost used up", left].compactMap { $0 }.joined(separator: " · "),
                               since: warning.since)
        }
    }
    var alertSources: [ModuleAlert.Source] { store.limits.isEmpty ? [] : [Self.limitAlerts] }
    private static let limitAlerts = ModuleAlert.Source(id: "limits", name: "Limits", isToldElsewhere: false)

    func makeMenuItems() -> AnyView? {
        store.totals.today > 0 || store.limits.contains { $0.limits.contains { $0.usedPercent != nil } } ? AnyView(AIUsageMenuItems(store: store)) : nil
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
        if store.totals.today > 0 { Text("Today: \(Fmt.compact(store.totals.today)) tokens") }
    }
}
