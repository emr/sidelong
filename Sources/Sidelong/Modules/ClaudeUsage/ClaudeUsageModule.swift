import SwiftUI
import Combine

/// Claude Code token usage (from local transcripts in ~/.claude/projects) and plan limits
/// (from the endpoint Claude Code's `/usage` uses).
@MainActor
final class ClaudeUsageModule: MonitorModule {
    let id = "claude"
    let title = "Claude Usage"
    let symbol = "sparkle"
    let store: UsageStore

    /// Usage is re-read while an agent works, and projects with one are highlighted.
    init(agents: AgentStore) { store = UsageStore(agents: agents) }

    var changes: AnyPublisher<Void, Never> {
        store.objectWillChange.merge(with: store.agents.objectWillChange).eraseToAnyPublisher()
    }

    var menuBarText: String? {
        if let s = store.sessionLimitPercent, let w = store.weeklyLimitPercent {
            return "\(Int(s.rounded()))% · \(Int(w.rounded()))%"
        }
        return Fmt.compact(store.today.tokens)
    }

    func makeDashboard() -> AnyView {
        AnyView(ClaudeUsageView().environmentObject(store).environmentObject(store.agents))
    }
    func makeHeaderAccessory() -> AnyView? {
        AnyView(ClaudeHeaderStatus().environmentObject(store).environmentObject(store.agents))
    }
    func makeMenuItems() -> AnyView? {
        AnyView(ClaudeMenuItems().environmentObject(store))
    }

    func start() { store.start() }
    func stop() { store.stop() }

    func refresh(_ reason: RefreshReason) {
        store.agents.scan()
        // The plan-limit call is rate limited: only an explicit refresh skips the throttle.
        switch reason {
        case .user: store.refresh(planMinAge: 0)
        case .windowActivated: store.refresh(planMinAge: 60)
        }
    }
}

/// Header status: a loading spinner, refresh, and the rarely needed facts in a menu.
struct ClaudeHeaderStatus: View {
    @EnvironmentObject var store: UsageStore
    @EnvironmentObject var agents: AgentStore

    var body: some View {
        HStack(spacing: 10) {
            if store.isLoading { ProgressView().controlSize(.small) }
            Button { store.refresh(planMinAge: 0); agents.scan() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Refresh. Updates by itself while an agent is working, and when this window comes to the front.")
            MoreMenu {
                if let p = store.plan { Text("Plan: \(p == "API key" ? p : p.capitalized)") }
                Text("All time: \(Fmt.compact(store.allTime.tokens)) tokens · \(store.allTime.requests.formatted()) requests")
                if let u = store.lastUpdated { Text("Usage as of \(u.formatted(date: .omitted, time: .shortened))") }
                if let u = store.planUpdated { Text("Limits as of \(u.formatted(date: .omitted, time: .shortened))") }
                Button("Open logs folder") { NSWorkspace.shared.open(store.root) }
            }
        }
    }
}

/// Menu-bar dropdown items: plan limits and today's tokens.
struct ClaudeMenuItems: View {
    @EnvironmentObject var store: UsageStore

    var body: some View {
        ForEach(store.planLimits) { l in
            Text("\(l.label): \(Int(l.percent.rounded()))%")
        }
        if let end = store.currentBlock?.end, end > Date() {
            Text("Session: \(LimitBar.duration(end.timeIntervalSinceNow)) left (ends \(end.formatted(date: .omitted, time: .shortened)))")
        }
        Text("Today: \(Fmt.compact(store.today.tokens)) tokens")
    }
}
