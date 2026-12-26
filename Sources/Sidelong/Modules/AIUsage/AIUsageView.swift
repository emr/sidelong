import SwiftUI

/// Every tool's plan limits, with what this Mac used of each.
struct AILimitsView: View {
    @EnvironmentObject var store: UsageStore

    var body: some View {
        UsageLimitsView(tools: store.limits) { store.usageText($0) }
    }
}

extension UsageStore {
    func usageText(_ l: UsageLimit) -> String? {
        usage(for: l).map { "\(Fmt.compact($0.tokens)) tokens · \($0.requests.formatted()) requests" }
    }

    /// A bar for each day in the range.
    func bars(_ totals: [Date: Int]) -> [DayBar] {
        let today = Calendar.current.startOfDay(for: Date())
        return DayBar.last(breakdownRange, totals.map { day, tokens in
            (day, BarPart(id: "all", value: Double(tokens), color: day == today ? Theme.data : Theme.dataPast))
        })
    }
}

/// Tokens: a bar per day up to now with the totals next to it, then projects, models or tools. A tap on the chart opens the
/// choice between those, the range, and the totals' details.
struct AIUsageView: View {
    @EnvironmentObject var store: UsageStore
    @EnvironmentObject var agents: AgentStore
    private enum Rows { case projects, models, tools }
    @State private var list = Rows.projects
    @State private var isOpen = false
    @State private var showAllRows = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DaysRow(days: days, today: .init(title: "Tokens today", value: Fmt.compact(store.today.tokens)),
                    others: [.init(title: "7 days", value: Fmt.compact(store.week.tokens)),
                             .init(title: "Month", value: Fmt.compact(store.month.tokens))],
                    empty: "No usage") { isOpen.toggle() }
            if isOpen { options.openedCard() }
            breakdown
        }
    }

    /// One color, but for the list of models, which says what the colors mean.
    private var days: [DayBar] {
        if list == .models {
            return DayBar.last(store.breakdownRange, store.daily.map { ($0.day, BarPart(id: $0.model, value: Double($0.tokens), color: color($0.model))) })
        }
        return store.bars(Dictionary(store.daily.map { ($0.day, $0.tokens) }, uniquingKeysWith: +))
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                details("Today", store.today)
                details("7 days", store.week)
                details("Month", store.month)
            }
            if let most = DayBar.most(days, { Fmt.compact(Int($0)) }) { Text(most).font(.boardSmall).foregroundStyle(Theme.secondary) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) { lists; Spacer(minLength: 8); ranges }
                VStack(alignment: .leading, spacing: 8) { lists; ranges }
            }
        }
    }

    private func details(_ title: String, _ t: Totals) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).fontWeight(.semibold)
            Text("\(t.requests.formatted()) requests\n\(Fmt.compact(t.output)) output").monospacedDigit().foregroundStyle(Theme.secondary)
        }
        .font(.boardSmall).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lists: some View {
        // One tool needs no list of tools.
        TabPicker(options: [(.projects, "Projects"), (.models, "Models")] + (store.byTool.count > 1 ? [(.tools, "Tools")] : []),
                  selection: $list)
    }

    private var ranges: some View {
        TabPicker(options: [(7, "7d"), (30, "30d"), (90, "90d")], selection: $store.breakdownRange)
    }

    private func color(_ model: String) -> Color { Theme.series(model, in: store.modelOrder) }

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Most recent first, so the first few include every project an agent is working in.
            let all = switch list { case .projects: store.byProject; case .models: store.byModel; case .tools: store.byTool }
            let few = 5
            let rows = showAllRows ? all : all.enumerated().filter { $0.offset < few || $0.element.name == store.selectedProject }.map(\.element)
            let most = Double(rows.map(\.totals.tokens).max() ?? 1)   // projects aren't sorted by size
            LazyVStack(spacing: 0) {
                ForEach(rows) { r in
                    switch list {
                    case .projects: projectRow(r, most: most)
                    case .models: row(r, most: most, color: color(r.name)) {
                        Circle().fill(color(r.name)).frame(width: 7, height: 7)
                        Text(r.name)
                    }
                    case .tools: row(r, most: most) { Text(r.name) }
                    }
                }
            }
            if rows.isEmpty { NowRow { Text("No usage in this range").foregroundStyle(Theme.secondary).frame(minHeight: 36) } }
            if all.count > few {
                Button { showAllRows.toggle() } label: {
                    NowRow {
                        HStack(spacing: 6) {
                            Text(showAllRows ? "Less" : "\(all.count - rows.count) more")
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                                .rotationEffect(.degrees(showAllRows ? -90 : 90))
                        }
                        .foregroundStyle(Theme.secondary).frame(minHeight: 36)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func row(_ r: Breakdown, most: Double, color: Color = Theme.dataPast, isSelected: Bool = false,
                     @ViewBuilder name: () -> some View) -> some View {
        PastBarRow(value: Double(r.totals.tokens), most: most, color: color, text: Fmt.compact(r.totals.tokens), isSelected: isSelected,
                   name: name)
    }

    /// Tapping a project counts only that one everywhere above. A dot marks those an agent is working in.
    private func projectRow(_ r: Breakdown, most: Double) -> some View {
        let selected = store.selectedProject == r.name
        let active = agents.activeByProject[r.name] ?? []
        return Button { store.selectedProject = selected ? nil : r.name } label: {
            row(r, most: most, color: selected ? Theme.data : Theme.dataPast, isSelected: selected) {
                Text(r.name).truncationMode(.middle)
                if !active.isEmpty {
                    Circle().fill(active.contains { $0.status == .waiting } ? Theme.attentionMark : Theme.running)
                        .frame(width: 6, height: 6)
                }
            }
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
