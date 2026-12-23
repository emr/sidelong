import SwiftUI
import Charts
import AppKit

/// The Claude section of the dashboard: running agents, plan limits, usage tiles, daily chart, project/model breakdown.
struct ClaudeUsageView: View {
    @EnvironmentObject var store: UsageStore
    @EnvironmentObject var agents: AgentStore
    @State private var tab = 1
    @State private var showTotals = false
    @State private var showAllRows = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AgentsCard()
            limitsCard
            HStack(spacing: 8) {
                StatTile(title: "Today", totals: store.today, showDetails: $showTotals)
                StatTile(title: store.usingAPIKey ? "7 days" : "Week", totals: store.week, showDetails: $showTotals)
                StatTile(title: "Month", totals: store.month, showDetails: $showTotals)
            }
            HStack {
                Picker("", selection: $tab) { Text("Projects").tag(1); Text("Models").tag(0) }.frame(width: 150)
                Spacer()
                Picker("", selection: $store.breakdownRange) {
                    Text("7d").tag(7); Text("30d").tag(30); Text("90d").tag(90)
                }
                .frame(width: 130)
            }
            .pickerStyle(.segmented).labelsHidden()
            chart
            breakdown
            if let err = store.error { Text(err).font(.caption).foregroundStyle(.red) }
            if store.planLimits.isEmpty && !store.usingAPIKey { weeklyResetRow }
        }
    }

    private func color(_ model: String) -> Color { ModelColors.color(model, order: store.modelOrder) }

    // MARK: Limits

    /// Every limit on a line of its own, the 5-hour session first. Uses Claude's own session window when the plan
    /// limits are known, otherwise the window estimated from the logs.
    @ViewBuilder private var limitsCard: some View {
        let session = store.planLimits.first { $0.kind == "session" }
        let estimated = session == nil && !store.usingAPIKey ? store.currentBlock.flatMap { $0.end > Date() ? $0 : nil } : nil
        if !store.planLimits.isEmpty || estimated != nil || store.planError != nil {
            GroupBox {
                VStack(alignment: .leading, spacing: 2) {
                    if let session {
                        LimitBar(title: "5h", window: session.resetsAt.map { .init(end: $0, length: UsageStore.sessionLength) },
                                 usedPercent: session.percent, tint: limitColor(session), detail: usage(store.currentBlock?.totals))
                    } else if let b = estimated {
                        LimitBar(title: "5h", window: .init(start: b.start, end: b.end), detail: usage(b.totals))
                    }
                    ForEach(store.planLimits.filter { $0.kind != "session" }) { l in
                        LimitBar(title: shortLabel(l),
                                 window: l.kind.hasPrefix("weekly") ? l.resetsAt.map { .init(end: $0, length: UsageStore.weekLength) } : nil,
                                 usedPercent: l.percent, tint: limitColor(l), detail: usage(usedTokens(for: l)))
                    }
                    if let e = store.planError {
                        Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func usage(_ t: Totals?) -> String? {
        t.map { "\(Fmt.compact($0.tokens)) tokens · \($0.requests.formatted()) requests" }
    }

    /// "Weekly · all models" is "Week", "Weekly · Fable" is "Fable".
    private func shortLabel(_ l: PlanLimit) -> String {
        l.kind == "weekly_all" ? "Week" : l.label.components(separatedBy: " · ").last ?? l.label
    }

    /// Local token totals for the window a limit covers (from Claude Code logs).
    private func usedTokens(for l: PlanLimit) -> Totals? {
        switch l.kind {
        case "weekly_all": store.weekAll
        default: nil
        }
    }

    private func limitColor(_ l: PlanLimit) -> Color {
        switch l.severity {
        case "critical": .red
        case "warning": .orange
        default: l.percent >= 90 ? .red : l.percent >= 75 ? .orange : .accentColor
        }
    }

    // MARK: Chart

    private var chart: some View {
        Chart(store.daily) { b in
            BarMark(x: .value("Day", b.day, unit: .day), y: .value("Tokens", b.tokens))
                .foregroundStyle(by: .value("Model", b.model))
        }
        .chartForegroundStyleScale(domain: store.modelOrder, range: store.modelOrder.map(color))
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { v in
            AxisGridLine()
            AxisValueLabel { if let n = v.as(Int.self), n > 0 { Text(Fmt.compact(n).replacingOccurrences(of: ".0", with: "")) } }
        } }
        // The Models list names the colors itself.
        .chartLegend(tab == 0 ? .hidden : .visible).chartLegend(position: .bottom, spacing: 4)
        .frame(height: 115)
    }

    // MARK: Breakdown

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Most recent first, so the first few include every project an agent is working in.
            let all = tab == 0 ? store.byModel : store.byProject
            let few = 5
            let rows = showAllRows ? all : all.enumerated().filter { $0.offset < few || $0.element.name == store.selectedProject }.map(\.element)
            let maxTokens = max(rows.map(\.totals.tokens).max() ?? 1, 1)   // projects aren't sorted by size
            LazyVStack(spacing: 2) {
                ForEach(rows) { r in
                    if tab == 0 {
                        modelRow(r, max: maxTokens)
                    } else {
                        projectRow(r, max: maxTokens)
                    }
                }
                if rows.isEmpty { Text("No usage in this range").foregroundStyle(.secondary) }
            }
            if all.count > few {
                Button { showAllRows.toggle() } label: {
                    HStack(spacing: 6) {
                        Text(showAllRows ? "Less" : "\(all.count - rows.count) more")
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(showAllRows ? -90 : 90))
                        Spacer()
                    }
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 6)
                    .frame(minHeight: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func modelRow(_ r: Breakdown, max maxTokens: Int) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color(r.name)).frame(width: 8, height: 8)
            Text(r.name).lineLimit(1).frame(width: 130, alignment: .leading)
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 2).fill(color(r.name).opacity(0.8))
                    .frame(width: Swift.max(2, g.size.width * Double(r.totals.tokens) / Double(maxTokens)))
            }
            .frame(height: 8)
            Text(Fmt.compact(r.totals.tokens)).font(.callout.monospacedDigit())
                .frame(width: 60, alignment: .trailing)
        }
        .padding(.horizontal, 6).frame(minHeight: 26)
        .help("\(r.totals.requests.formatted()) requests")
    }

    private func projectRow(_ r: Breakdown, max maxTokens: Int) -> some View {
        let selected = store.selectedProject == r.name
        // Agents working in this project, most urgent first: they set the highlight color.
        let active = (agents.activeByProject[r.name] ?? []).sorted { $0.status.rank < $1.status.rank }
        let agentTint = active.first?.tint
        return Button {
            store.selectedProject = selected ? nil : r.name
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Text(r.name).lineLimit(1).truncationMode(.middle)
                        .fontWeight(selected || agentTint != nil ? .semibold : .regular)
                    if let first = active.first {
                        first.icon(now: Date()).font(.caption2).foregroundStyle(first.tint)
                        if active.count > 1 {
                            Text("\(active.count)").font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(first.tint)
                        }
                    }
                }
                .frame(width: 165, alignment: .leading)
                .help(active.map { "\($0.label(now: Date())): \($0.headline)" }.joined(separator: "\n"))
                GeometryReader { g in
                    let full = g.size.width * Double(r.totals.tokens) / Double(maxTokens)
                    HStack(spacing: 0) {
                        ForEach(r.children) { c in
                            Rectangle().fill(color(c.name))
                                .frame(width: full * Double(c.totals.tokens) / Double(Swift.max(r.totals.tokens, 1)))
                        }
                    }
                    .frame(width: Swift.max(2, full), alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                }
                .frame(height: 8)
                Text(Fmt.compact(r.totals.tokens)).font(.callout.monospacedDigit())
                    .frame(width: 54, alignment: .trailing)
                Text(r.lastUsed.map { Fmt.ago($0) } ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 30, alignment: .trailing)
                    .help(r.lastUsed.map { "Last used \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
            }
            .padding(.horizontal, 6).frame(minHeight: 28)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(selected ? Color.accentColor.opacity(0.18) : agentTint?.opacity(0.12) ?? .clear))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(agentTint?.opacity(0.6) ?? .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Fallback when plan limits can't be fetched: let the user set the weekly reset time.
    @ViewBuilder private var weeklyResetRow: some View {
        HStack(spacing: 6) {
            Text("Weekly limit resets").font(.caption)
            if store.weekResetDetected, let r = store.weekReset {
                Text(r.formatted(.dateTime.weekday(.wide).hour().minute())).font(.caption.weight(.medium))
                Text("(from logs)").font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("", selection: $store.weeklyResetWeekday) {
                    ForEach(1...7, id: \.self) { d in Text(Calendar.current.weekdaySymbols[d - 1]).tag(d) }
                }
                .labelsHidden().controlSize(.small).fixedSize()
                DatePicker("", selection: resetTime, displayedComponents: .hourAndMinute)
                    .labelsHidden().controlSize(.small)
            }
            Spacer()
        }
    }

    private var resetTime: Binding<Date> {
        Binding {
            Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(store.weeklyResetMinutes * 60))
        } set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            store.weeklyResetMinutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
    }
}

enum ModelColors {
    static let palette: [Color] = [.blue, .orange, .purple, .green, .pink, .teal, .yellow, .gray]
    static func color(_ model: String, order: [String]) -> Color {
        guard let i = order.firstIndex(of: model) else { return .gray }
        return palette[i % palette.count]
    }
}

/// "Today 68.3M" on one line. Tapping any tile shows requests and output tokens in all of them.
struct StatTile: View {
    let title: String
    let totals: Totals
    @Binding var showDetails: Bool

    var body: some View {
        Button { showDetails.toggle() } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(Fmt.compact(totals.tokens)).font(.body.monospacedDigit().weight(.semibold))
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                if showDetails {
                    Text("\(totals.requests.formatted()) requests\n\(Fmt.compact(totals.output)) output")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, showDetails ? 7 : 0)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
