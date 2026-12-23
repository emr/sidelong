import SwiftUI
import Charts

/// Every tool's plan limits, with what this Mac used of each.
struct AILimitsView: View {
    @EnvironmentObject var store: UsageStore

    var body: some View {
        UsageLimitsView(tools: store.limits) { l in
            store.usage(for: l).map { "\(Fmt.compact($0.tokens)) tokens · \($0.requests.formatted()) requests" }
        }
    }
}

/// Tokens: large totals, then a chart by day, then projects, models or tools.
struct AIUsageView: View {
    @EnvironmentObject var store: UsageStore
    @EnvironmentObject var agents: AgentStore
    private enum Rows { case projects, models, tools }
    @State private var list = Rows.projects
    @State private var showAllRows = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BigNumbers(items: [item("Today", store.today), item("7 days", store.week),
                               item("Month", store.month)])
            chart
            HStack {
                // One tool needs no list of tools.
                TabPicker(options: [(.projects, "Projects"), (.models, "Models")] + (store.byTool.count > 1 ? [(.tools, "Tools")] : []),
                          selection: $list)
                Spacer(minLength: 4)
                TabPicker(options: [(7, "7d"), (30, "30d"), (90, "90d")], selection: $store.breakdownRange)
            }
            breakdown
        }
    }

    private func item(_ title: String, _ t: Totals) -> BigNumbers.Item {
        .init(title: title, value: Fmt.compact(t.tokens),
              details: "\(t.requests.formatted()) requests\n\(Fmt.compact(t.output)) output")
    }

    private func color(_ model: String) -> Color { Theme.series(model, in: store.modelOrder) }

    private var chart: some View {
        Chart(store.daily) { b in
            BarMark(x: .value("Day", b.day, unit: .day), y: .value("Tokens", b.tokens), width: .ratio(0.78))
                .foregroundStyle(by: .value("Model", b.model))
        }
        .chartForegroundStyleScale(domain: store.modelOrder, range: store.modelOrder.map(color))
        .chartXAxis { dayAxis() }
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { v in
            AxisGridLine().foregroundStyle(Theme.rule)
            AxisValueLabel {
                if let n = v.as(Int.self), n > 0 {
                    Text(Fmt.compact(n).replacingOccurrences(of: ".0", with: "")).foregroundStyle(Theme.secondary)
                }
            }
        } }
        // The Models list names the colors itself.
        .chartLegend(list == .models ? .hidden : .visible).chartLegend(position: .bottom, spacing: 6)
        .frame(height: 146)
    }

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
                    case .models: modelRow(r, most: most)
                    case .tools: BarRow(parts: parts(r), total: most, value: Fmt.compact(r.totals.tokens)) { Text(r.name).lineLimit(1) }
                    }
                }
            }
            if rows.isEmpty { Text("No usage in this range").foregroundStyle(Theme.secondary) }
            if all.count > few {
                Button { showAllRows.toggle() } label: {
                    HStack(spacing: 6) {
                        Text(showAllRows ? "Less" : "\(all.count - rows.count) more")
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(showAllRows ? -90 : 90))
                        Spacer()
                    }
                    .foregroundStyle(Theme.secondary).frame(minHeight: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func modelRow(_ r: Breakdown, most: Double) -> some View {
        BarRow(parts: [BarPart(id: r.name, value: Double(r.totals.tokens), color: color(r.name))], total: most,
               value: Fmt.compact(r.totals.tokens)) {
            HStack(spacing: 6) {
                Circle().fill(color(r.name)).frame(width: 7, height: 7)
                Text(r.name).lineLimit(1)
            }
        }
    }

    /// A row's models, in their colors.
    private func parts(_ r: Breakdown) -> [BarPart] {
        r.children.map { BarPart(id: $0.name, value: Double($0.totals.tokens), color: color($0.name)) }
    }

    /// Tapping a project counts only that one everywhere above. A dot marks those an agent is working in.
    private func projectRow(_ r: Breakdown, most: Double) -> some View {
        let selected = store.selectedProject == r.name
        let active = agents.activeByProject[r.name] ?? []
        return Button { store.selectedProject = selected ? nil : r.name } label: {
            BarRow(parts: parts(r), total: most, value: Fmt.compact(r.totals.tokens)) {
                HStack(spacing: 6) {
                    Text(r.name).lineLimit(1).truncationMode(.middle).fontWeight(selected ? .semibold : .regular)
                    if !active.isEmpty {
                        Circle().fill(active.contains { $0.status == .waiting } ? Theme.attention : Theme.running)
                            .frame(width: 6, height: 6)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Theme.surfaceRaised : .clear).padding(.horizontal, -6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
