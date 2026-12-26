import SwiftUI

/// Plan limits along the line, one row each: name and percent used on the left, what's left of the window on the right. Its
/// bar is the whole window, and slides left as time passes, so the line always marks how much of it has gone. What's used
/// fills it from the left: past the line, it's spent faster than time passes. Only when that would run out before the
/// reset does that part turn coral, and the row says when. Tap a row for the reset time, pace and tokens.
struct UsageLimitsView: View {
    let tools: [ToolLimits]
    /// What this Mac used of a limit, e.g. "1.2M tokens · 340 requests".
    var usage: (UsageLimit) -> String? = { _ in nil }
    @State private var open: Set<String> = []

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            VStack(alignment: .leading, spacing: 0) {
                ForEach(tools) { t in
                    ForEach(t.limits) { row($0, now: ctx.date) }
                    if let e = t.error { ProblemLine(text: "\(t.tool.shortName): \(e)").hidesNowLine() }
                }
            }
        }
    }

    @ViewBuilder private func row(_ l: UsageLimit, now: Date) -> some View {
        let key = "\(l.tool.id):\(l.id)"
        let pace = LimitPace(l, now: now)
        Button { open.formSymmetricDifference([key]) } label: {
            VStack(spacing: 6) {
                NowRow {
                    HStack(spacing: 6) {
                        Text(Self.name(l)).foregroundStyle(Theme.secondary).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        Text(l.usedPercent.map { "\(Int($0.rounded()))%" } ?? Self.amount(l) ?? "–").fontWeight(.semibold)
                            .layoutPriority(1)
                    }
                    .beforeNowLine()
                } present: {
                    if let warning = pace.warning {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                            // When it runs out later, its bar shows what's left.
                            Text(pace.runsOut == nil && l.resetsAt != nil ? "\(warning) · \(Self.timeLeft(l, now: now))" : warning)
                                .fontWeight(.semibold).minimumScaleFactor(0.7)
                        }
                    } else {
                        Text(Self.timeLeft(l, now: now)).foregroundStyle(Theme.secondary)
                    }
                }
                .font(.system(size: 14)).monospacedDigit().lineLimit(1)
                if l.usedPercent != nil { LimitBarView(bar: LimitBar(l, pace)) }
            }
            .padding(.vertical, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(pace.elapsed.map { "\(Int($0 * 100)) percent of the time gone" } ?? "")
        if open.contains(key) { LimitDetails(limit: l, pace: pace, usage: usage(l)).openedCard() }
    }

    static func timeLeft(_ l: UsageLimit, now: Date) -> String {
        guard let end = l.resetsAt else { return "" }
        return now < end ? "\(Fmt.duration(end.timeIntervalSince(now))) left" : "ended"
    }

    /// "Claude 5h", "Codex week".
    static func name(_ l: UsageLimit) -> String {
        "\(l.tool.shortName) \(["Day", "Week", "Month"].contains(l.label) ? l.label.lowercased() : l.label)"
    }

    /// "212 of 300 requests", "$12.40 left", "1.2M tokens".
    static func amount(_ l: UsageLimit) -> String? {
        func text(_ v: Double) -> String {
            l.unit == "USD" ? v.formatted(.currency(code: "USD")) : Fmt.compact(Int(v))
        }
        let unit = l.unit.map { $0 == "USD" ? "" : " \($0)" } ?? ""
        switch (l.used, l.limit) {
        case let (used?, limit?) where l.resetsAt == nil: return "\(text(max(limit - used, 0)))\(unit) left"
        case let (used?, limit?): return "\(text(used)) of \(text(limit))\(unit)"
        case let (used?, nil): return "\(text(used))\(unit)"
        case let (nil, limit?): return "\(text(limit))\(unit) left"
        case (nil, nil): return nil
        }
    }
}

/// The pace, times and tokens of a limit.
struct LimitDetails: View {
    let limit: UsageLimit
    let pace: LimitPace
    let usage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let p = pace.projected { Text("On pace for ~\(Int(p.rounded()))%") }
            if let out = pace.runsOut { Text("Runs out \(pace.time(out))") }
            // A window opens with its first message, so an unused one has no reset time yet.
            Text(limit.resetsAt.map { "Resets \(pace.time($0))" }
                 ?? (limit.usedPercent == 0 ? "Starts with your next message" : "No reset time known"))
            if limit.usedPercent != nil, let a = UsageLimitsView.amount(limit) { Text(a) }
            if let usage { Text(usage) }
            if limit.isEstimated { Text("Estimated from this Mac's logs") }
        }
        .font(.boardSmall.monospacedDigit()).foregroundStyle(Theme.secondary)
    }
}

/// Where a limit's bar lies, in lengths of the bar from the line: negative is before now.
struct LimitBar: Equatable {
    /// Where the window began. It ends one length later.
    let start: Double
    /// What was used reaches to here.
    let usedTo: Double
    /// Whether what's past the line would run out before the reset.
    let warns: Bool
}

extension LimitBar {
    init(_ l: UsageLimit, _ pace: LimitPace) {
        let used = min(max((l.usedPercent ?? 0) / 100, 0), 1)
        // Without a known window there's no telling whether it's too much: then what's used ends at the line. One that hasn't
        // begun yet is all ahead.
        let start = -(pace.elapsed ?? used)
        self.init(start: start, usedTo: start + used, warns: pace.warning != nil)
    }
}

private struct LimitBarView: View {
    let bar: LimitBar

    var body: some View {
        Canvas { context, size in
            // As long as one side, so it always fits.
            let length = size.width / 2
            func rect(_ from: Double, _ to: Double, height: CGFloat = 12) -> CGRect {
                CGRect(x: length * (1 + from), y: (size.height - height) / 2, width: length * max(to - from, 0), height: height)
            }
            // Leaves the line free, which is drawn behind it.
            var context = context
            context.clip(to: Path { p in
                p.addRect(CGRect(x: 0, y: 0, width: length - NowLine.width / 2, height: size.height))
                p.addRect(CGRect(x: length + NowLine.width / 2, y: 0, width: length, height: size.height))
            })
            let isLate = bar.warns && bar.usedTo > 0
            let track = Path(roundedRect: rect(bar.start, bar.start + 1), cornerRadius: 6)
            context.fill(track, with: .color(Theme.dataTrack))
            var inside = context
            inside.clip(to: track)
            let used = rect(bar.start, isLate ? 0 : bar.usedTo)
            // Nearly used up without a known window: nothing lies past the line, so all of it warns.
            inside.fill(Path(roundedRect: used, cornerRadius: isLate ? 0 : 6), with: .color(bar.warns && !isLate ? Theme.warning : Theme.data))
            if isLate {
                context.fill(Path(roundedRect: rect(0, bar.usedTo, height: 20),
                                  cornerRadii: RectangleCornerRadii(bottomTrailing: 7, topTrailing: 7)), with: .color(Theme.warning))
            }
        }
        .frame(height: 20)
        .accessibilityHidden(true)
    }
}
