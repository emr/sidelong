import SwiftUI

/// Limits and tokens in the Stack and Day views.
extension AIUsageModule {
    var cards: [BoardCard] {
        var cards: [BoardCard] = []
        if !store.limits.isEmpty {
            // It's behind the agents, unless a limit stops them soon.
            let isUrgent = store.limits.flatMap(\.limits).contains { LimitPace($0, now: Date()).isUrgent(now: Date()) }
            cards.append(BoardCard(id: "\(id).limits", rank: isUrgent ? .warning : .facts) { isOpen, now in
                AnyView(LimitsCard(store: self.store, isOpen: isOpen, now: now))
            })
        }
        if store.lastUpdated != nil {
            cards.append(BoardCard(id: "\(id).tokens", rank: .facts, isInDay: true) { isOpen, _ in AnyView(TokensCard(store: self.store, isOpen: isOpen)) })
        }
        return cards
    }

    var day: DayPlan {
        let now = Date()
        return DayPlan(logged: store.worked, events: store.limits.flatMap { UsageEvents.events($0, now: now) })
    }
}

extension LimitPace {
    /// It's used up, or will be within the hour.
    func isUrgent(now: Date) -> Bool { runsOut.map { $0.timeIntervalSince(now) < 3600 } ?? (warning != nil) }
}

/// When limits run out and start over.
enum UsageEvents {
    static func events(_ t: ToolLimits, now: Date) -> [DayEvent] {
        var events: [DayEvent] = []
        // A tool's limits often start over together, which is one event.
        for l in t.limits.sorted(by: { ($0.resetsAt ?? .distantFuture) < ($1.resetsAt ?? .distantFuture) }) {
            guard let date = l.resetsAt, date > now else { continue }
            let used = l.label + (l.usedPercent.map { ": \(Int($0.rounded()))% used" } ?? "")
            if let i = events.firstIndex(where: { !$0.isWarning && abs($0.date.timeIntervalSince(date)) < 300 }) {
                let first = events[i]
                events[i] = DayEvent(id: first.id, title: first.title, detail: [first.detail, used].compactMap { $0 }.joined(separator: " · "), date: first.date)
            } else {
                events.append(DayEvent(id: "\(l.tool.id)|\(l.id)", title: "\(l.tool.shortName) starts over", detail: used, date: date))
            }
            if let out = LimitPace(l, now: now).runsOut {
                events.append(DayEvent(id: "\(l.tool.id)|\(l.id)|out", title: "\(l.tool.shortName) runs out", detail: used, date: out, isWarning: true))
            }
        }
        return events
    }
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
                        Text(UsageLimitsView.name(l)).fontWeight(.semibold).fixedSize()
                        if let used = l.usedPercent {
                            LimitMeter(used: min(max(used / 100, 0), 1), elapsed: pace.elapsed, warns: pace.warning != nil).frame(height: 14)
                        } else {
                            Text(UsageLimitsView.amount(l) ?? "").foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack(spacing: 4) {
                            if let warning = pace.warning {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                                Text(warning).fontWeight(.semibold)
                            } else {
                                Text(UsageLimitsView.timeLeft(l, now: now)).foregroundStyle(Theme.secondary)
                            }
                        }
                        .fixedSize().gridColumnAlignment(.trailing)
                    }
                    if isOpen {
                        HStack(alignment: .top) {
                            if let used = l.usedPercent { Text("\(Int(used.rounded()))%").font(.system(size: 20, weight: .bold)).frame(width: 60, alignment: .leading) }
                            LimitDetails(limit: l, pace: pace, usage: store.usageText(l))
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

private extension UsageLimit {
    var key: String { "\(tool.id):\(id)" }
}

private struct LimitMeter: View {
    let used: Double
    let elapsed: Double?
    let warns: Bool

    var body: some View {
        Canvas { context, size in
            let bar = CGRect(x: 0, y: 2, width: size.width, height: size.height - 4), shape = Path(roundedRect: bar, cornerRadius: bar.height / 2)
            context.fill(shape, with: .color(Theme.dataTrack))
            var inside = context
            inside.clip(to: shape)
            // What's past the mark warns, or all of it when the window isn't known.
            let calm = warns ? min(elapsed ?? 0, used) : used
            inside.fill(Path(CGRect(x: 0, y: 0, width: size.width * used, height: size.height)), with: .color(warns ? Theme.warning : Theme.data))
            inside.fill(Path(CGRect(x: 0, y: 0, width: size.width * calm, height: size.height)), with: .color(Theme.data))
            if let elapsed, elapsed > 0 {
                context.fill(Path(CGRect(x: (size.width - 2) * elapsed, y: 0, width: 2, height: size.height)), with: .color(Theme.ink))
            }
        }
        .accessibilityElement().accessibilityLabel("\(Int((used * 100).rounded())) percent used")
    }
}

/// Tokens by day. Opened, the projects they went to.
private struct TokensCard: View {
    @ObservedObject var store: UsageStore
    let isOpen: Bool

    var body: some View {
        let all = store.everything
        return TotalsCard(today: .init(title: "Tokens today", value: Fmt.compact(all.today)), days: store.bars(all.days),
                   others: [.init(title: "7 days", value: Fmt.compact(all.week)), .init(title: "Month", value: Fmt.compact(all.month))],
                   isOpen: isOpen) {
            let rows = store.byProject.sorted { $0.totals.tokens > $1.totals.tokens }.prefix(8)
            ForEach(rows) { r in
                ShareRow(name: r.name, text: Fmt.compact(r.totals.tokens), value: Double(r.totals.tokens), most: Double(rows.first?.totals.tokens ?? 1))
            }
        }
    }
}
