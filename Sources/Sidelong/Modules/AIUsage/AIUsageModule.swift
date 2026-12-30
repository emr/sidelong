import SwiftUI
import Combine

/// Token usage and plan limits of the AI coding tools: usage from their own logs on this Mac (`UsageLogs`) and from the services that
/// count what's used elsewhere (`UsageAccounts`), limits from each one's service (`LimitsClients`).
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
    var settings: [SettingsPage] { [SettingsPage(id: id, title: title, symbol: symbol) { [store] in AnyView(AIUsageSettings(store: store)) }] }

    var introduction: IntroStep? {
        let text = !store.hasReadLogs ? "Looking for them…" : store.tools.isEmpty ? "None yet. Sidelong shows a tool once you've used it."
            : "Sidelong found these by itself. Click one to leave it out."
        return IntroStep(id: id, title: "Your AI tools", text: text) { [store] in AnyView(ToolChips(store: store)) }
    }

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
        if store.tools.isEmpty {
            Text("Sidelong shows a tool once you've used it.").foregroundStyle(Theme.secondary)
        } else {
            Section("Count These") {
                ForEach(store.tools) { tool in
                    Toggle(isOn: Binding { !store.isHidden(tool) } set: { store.setHidden(!$0, tool) }) {
                        HStack(spacing: 8) {
                            ToolLogo(tool: tool, size: 16).frame(width: 20).accessibilityHidden(true)
                            Text(tool.name)
                            if let plan = store.limits.first(where: { $0.tool == tool })?.plan { Text(plan).foregroundStyle(Theme.secondary) }
                        }
                    }
                }
            }
        }
    }
}

/// The same choice in the introduction.
private struct ToolChips: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        if !store.hasReadLogs {
            ProgressView().controlSize(.large)
        } else if store.tools.isEmpty {
            Image(systemName: "sparkles").font(.system(size: 72)).foregroundStyle(Theme.data).accessibilityHidden(true)
        } else {
            ViewThatFits(in: .vertical) {
                chips
                ScrollView { chips }
            }
        }
    }

    private var chips: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(230), spacing: 12), count: store.tools.count > 1 ? 2 : 1), spacing: 12) {
            ForEach(store.tools) { chip($0) }
        }
    }

    private func chip(_ tool: AITool) -> some View {
        let isOn = !store.isHidden(tool), shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button { store.setHidden(isOn, tool) } label: {
            HStack(spacing: 10) {
                ToolLogo(tool: tool, size: 22).accessibilityHidden(true)
                Text(tool.name).font(.system(size: 15, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.system(size: 18)).foregroundStyle(isOn ? Theme.data : Theme.secondary)
            }
            .opacity(isOn ? 1 : 0.6).padding(.horizontal, 14).frame(height: 52)
            .background(shape.fill(Theme.surface)).overlay(shape.strokeBorder(isOn ? Theme.data : Theme.rule, lineWidth: isOn ? 1.5 : 1)).contentShape(shape)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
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
