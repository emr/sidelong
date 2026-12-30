import SwiftUI

/// Limits and tokens as cards.
extension AIUsageModule {
    var cards: [BoardCard] {
        var cards: [BoardCard] = []
        if !store.limits.isEmpty {
            // It's behind the agents, unless a limit stops them soon.
            let warned = store.limits.flatMap(\.limits).filter(store.limitAlerts.isWarned)
            let errors = store.limits.compactMap { t in t.error.map { "\(t.tool.id): \($0)" } }
            cards.append(BoardCard(id: "\(id).limits", rank: warned.isEmpty ? .facts : .warning, swipe: .hide(news: Set(warned.map(\.window) + errors))) { isOpen, now in
                AnyView(LimitsCard(store: self.store, isOpen: isOpen, now: now))
            })
        }
        if !store.totals.daily.isEmpty {
            cards.append(BoardCard(id: "\(id).tokens", rank: .facts, swipe: .hide()) { isOpen, _ in AnyView(TokensCard(store: self.store, isOpen: isOpen)) })
        }
        return cards
    }

    var work: WorkLog { WorkLog(logged: store.worked) }
}

/// Every plan limit as a bar that fills up. The mark on it is how much of the time has gone: past it, a limit is used faster
/// than time passes, and coral if it would run out before the reset.
private struct LimitsCard: View {
    @ObservedObject var store: UsageStore
    let isOpen: Bool
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 11) {
                ForEach(store.limits.flatMap(\.limits), id: \.key) { l in
                    let pace = LimitPace(l, now: now)
                    GridRow {
                        // The longest names leave no room for the bar.
                        Text(l.name).fontWeight(.semibold).truncationMode(.middle).frame(width: l.name.count > 17 ? 128 : nil, alignment: .leading).fixedSize()
                        if let used = l.usedPercent {
                            LimitMeter(used: min(max(used / 100, 0), 1), elapsed: pace.elapsed, warns: pace.warning != nil, isOld: l.isOld(now: now)).frame(height: 14)
                        } else {
                            Text(l.amount ?? "").foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack(spacing: 4) {
                            // The bar says when it's used up. When it's fresh again is what matters then.
                            if let warning = pace.warning {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning).accessibilityLabel(warning)
                                if let left = pace.timeLeft { Text(left).fontWeight(.semibold).accessibilityHidden(true) }
                            }
                            if let reset = l.reset(now: now) {
                                Image(systemName: "arrow.clockwise").imageScale(.small).foregroundStyle(Theme.secondary).accessibilityLabel("Fresh again in")
                                Text(reset).foregroundStyle(Theme.secondary)
                            }
                        }
                        .fixedSize().gridColumnAlignment(.trailing)
                    }
                    if isOpen {
                        HStack(alignment: .top) {
                            if let used = l.usedPercent { Text("\(Int(used.rounded()))%").font(.system(size: 20, weight: .bold)).frame(width: 60, alignment: .leading) }
                            LimitDetails(limit: l, pace: pace, usage: store.usage(for: l), isUsedElsewhere: store.isUsedElsewhere(l.tool),
                                         readAgo: l.readAgo(now: now))
                        }
                        .padding(.bottom, 8)
                    }
                }
            }
            .font(.system(size: 14)).monospacedDigit().lineLimit(1)
            ForEach(store.limits.filter { $0.error != nil }) { t in ProblemLine(text: "\(t.tool.shortName): \(t.error ?? "")") }
        }
        .padding(18)
    }
}

private struct LimitMeter: View {
    let used: Double
    let elapsed: Double?
    let warns: Bool
    /// The bar is paler then, because it may well be different by now.
    let isOld: Bool

    var body: some View {
        Canvas { context, size in
            let bar = CGRect(x: 0, y: 2, width: size.width, height: size.height - 4), shape = Path(roundedRect: bar, cornerRadius: bar.height / 2)
            context.fill(shape, with: .color(Theme.dataTrack))
            var inside = context
            inside.clip(to: shape)
            // What's past the mark warns, or all of it when the window isn't known.
            let calm = warns ? min(elapsed ?? 0, used) : used
            inside.fill(Path(CGRect(x: 0, y: 0, width: size.width * used, height: size.height)), with: .color(warns ? Theme.warning : Theme.data))
            inside.fill(Path(CGRect(x: 0, y: 0, width: size.width * calm, height: size.height)), with: .color(isOld ? Theme.dataPast : Theme.data))
            if let elapsed, elapsed > 0 {
                context.fill(Path(CGRect(x: (size.width - 2) * elapsed, y: 0, width: 2, height: size.height)), with: .color(Theme.ink))
            }
        }
        .accessibilityElement().accessibilityLabel("\(Int((used * 100).rounded())) percent used")
    }
}

/// The pace, times and tokens of a limit.
private struct LimitDetails: View {
    let limit: UsageLimit
    let pace: LimitPace
    /// What this Mac used of it.
    let usage: LimitUsage?
    let isUsedElsewhere: Bool
    let readAgo: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let p = pace.projected { Text("On pace for ~\(Int(p.rounded()))%") }
            if let out = pace.runsOut { Text("Runs out \(pace.time(out))") }
            // A window opens with its first message, so an unused one has no reset time yet.
            Text(limit.resetsAt.map { "Resets \(pace.time($0))" }
                 ?? (limit.usedPercent == 0 ? "Starts with your next message" : "No reset time known"))
            if limit.usedPercent != nil, let a = limit.amount { Text(a) }
            if let usage {
                Text("\(isUsedElsewhere ? "On this Mac " : "")\(Fmt.compact(usage.tokens)) tokens · \(usage.requests.formatted()) requests").minimumScaleFactor(0.8)
            }
            if limit.isEstimated { Text("Estimated from this Mac's logs") }
            if let readAgo { Text("Read \(readAgo) ago") }
        }
        .font(.boardSmall.monospacedDigit()).foregroundStyle(Theme.secondary)
    }
}

extension UsageLimit {
    /// How long until it's fresh again; nil when that isn't known.
    func reset(now: Date) -> String? { resetsAt.map { now < $0 ? Fmt.duration($0.timeIntervalSince(now)) : "now" } }

    /// "Claude 5h", "Codex week".
    var name: String { "\(tool.shortName) \(["Day", "Week", "Month"].contains(label) ? label.lowercased() : label)" }

    /// "212 of 300", and without a reset "88 left".
    var amount: String? {
        guard let used, let limit else { return nil }
        return resetsAt == nil ? "\(Fmt.compact(Int(max(limit - used, 0)))) left" : "\(Fmt.compact(Int(used))) of \(Fmt.compact(Int(limit)))"
    }
}

/// Tokens by day. Opened, the projects, models or tools they went to.
private struct TokensCard: View {
    @ObservedObject var store: UsageStore
    let isOpen: Bool
    private enum Rows { case projects, models, tools }
    @State private var chosen = Rows.projects
    @State private var showsAll = false

    /// One tool needs no list.
    private var hasTools: Bool { store.totals.byTool.count > 1 }
    private var list: Rows { chosen == .tools && !hasTools ? .projects : chosen }

    var body: some View {
        TotalsCard(main: .init(title: "Tokens today", value: Fmt.compact(store.totals.today)), days: days,
                   others: [.init(title: "7 days", value: Fmt.compact(store.totals.week)), .init(title: "30 days", value: Fmt.compact(store.totals.month))],
                   isOpen: isOpen) {
            if !store.totals.byProject.isEmpty {
                TabPicker(options: [(.projects, "Projects"), (.models, "Models")] + (hasTools ? [(.tools, "Tools")] : []),
                          selection: Binding { list } set: { chosen = $0; showsAll = false }, height: 36)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 6)
            }
            let rows = switch list { case .projects: store.totals.byProject; case .models: store.totals.byModel; case .tools: store.totals.byTool }
            ForEach(showsAll ? rows : Array(rows.prefix(8))) { r in
                ShareRow(name: r.name, color: list == .models ? color(r.name) : nil, text: Fmt.compact(r.tokens), value: Double(r.tokens), most: Double(rows[0].tokens))
            }
            if rows.count > 8, !showsAll { MoreButton(count: rows.count - 8) { showsAll = true } }
            ForEach(store.problems, id: \.self) { ProblemLine(text: $0) }
        }
    }

    /// One color, but for the list of models, which says what the colors mean.
    private var days: [DayBar] {
        let today = Calendar.current.startOfDay(for: Date()), isByModel = isOpen && list == .models
        return DayBar.last(UsageTotals.days, store.totals.daily.map { d in
            (d.day, BarPart(value: Double(d.tokens), color: isByModel ? color(d.model) : d.day == today ? Theme.data : Theme.dataPast))
        })
    }

    private func color(_ model: String) -> Color { Theme.series(model, in: store.totals.byModel.map(\.name)) }
}
