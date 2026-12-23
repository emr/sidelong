import SwiftUI

/// Plan limits, one line each: name, bar, percent used, time left. The bar is what's used, the white marker how much of
/// the window has passed. A bar ahead of its marker is spending faster than time passes; only when that would run out
/// before the reset does it turn coral and say when. Tap a line for the reset time, pace and tokens.
struct UsageLimitsView: View {
    let tools: [ToolLimits]
    /// What this Mac used of a limit, e.g. "1.2M tokens · 340 requests".
    var usage: (UsageLimit) -> String? = { _ in nil }
    @State private var open: Set<String> = []

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            VStack(alignment: .leading, spacing: 8) {
                ForEach(tools) { t in
                    VStack(alignment: .leading, spacing: 0) {
                        if tools.count > 1 { Text(t.tool.name).fontWeight(.semibold).padding(.bottom, 2) }
                        ForEach(t.limits) { row($0, now: ctx.date) }
                        if let e = t.error { ProblemLine(text: e).padding(.vertical, 4) }
                    }
                }
            }
            .font(.board).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ l: UsageLimit, now: Date) -> some View {
        let key = "\(l.tool.id):\(l.id)"
        let isOpen = open.contains(key)
        let pace = LimitPace(l, now: now)
        return Button { open.formSymmetricDifference([key]) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(l.label).foregroundStyle(Theme.secondary).lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: 46, alignment: .leading)
                    if l.usedPercent == nil && pace.elapsed == nil {
                        Spacer(minLength: 0)
                        Text(Self.amount(l) ?? "–").fontWeight(.semibold)
                    } else {
                        bar(l, pace)
                        Text(l.usedPercent.map { "\(Int($0.rounded()))%" } ?? "").font(.system(size: 14, weight: .semibold))
                            .frame(width: 40, alignment: .trailing)
                        Text(l.resetsAt.map { now < $0 ? Fmt.duration($0.timeIntervalSince(now)) : "ended" } ?? "–")
                            .foregroundStyle(Theme.secondary).frame(width: 54, alignment: .trailing)
                    }
                }
                .monospacedDigit().frame(minHeight: 28)
                if let warning = pace.warning {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                        Text(warning).fontWeight(.semibold)
                    }
                    .padding(.leading, 54).padding(.bottom, 3)
                }
                if isOpen {
                    VStack(alignment: .leading, spacing: 2) {
                        if let p = pace.projected { Text("On pace for ~\(Int(p.rounded()))%") }
                        // A window opens with its first message, so an unused one has no reset time yet.
                        Text(l.resetsAt.map { "Resets \(pace.time($0))" }
                             ?? (l.usedPercent == 0 ? "Starts with your next message" : "No reset time known"))
                        if l.usedPercent != nil, let a = Self.amount(l) { Text(a) }
                        if let u = usage(l) { Text(u) }
                        if l.isEstimated { Text("Estimated from this Mac's logs") }
                    }
                    .font(.boardSmall.monospacedDigit()).foregroundStyle(Theme.secondary)
                    .padding(.leading, 54).padding(.bottom, 5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func bar(_ l: UsageLimit, _ pace: LimitPace) -> some View {
        let used = min(max((l.usedPercent ?? 0) / 100, 0), 1)
        let warns = pace.warning != nil
        return GeometryReader { g in
            RoundedRectangle(cornerRadius: 2.5).fill(warns ? Theme.warningTrack : Theme.dataTrack)
            if used > 0 {
                RoundedRectangle(cornerRadius: 2.5).fill(warns ? Theme.warning : Theme.data)
                    .frame(width: max(g.size.width * used, 3))
            }
            if let elapsed = pace.elapsed {
                TimeMarker().frame(height: g.size.height + 7)
                    .background(RoundedRectangle(cornerRadius: 2).fill(Theme.background).padding(-1.25))
                    .position(x: g.size.width * elapsed, y: g.size.height / 2)
            }
        }
        .frame(height: 10)
        .accessibilityElement()
        .accessibilityLabel("\(l.tool.name) \(l.label): \(Int(used * 100)) percent used"
                            + (pace.elapsed.map { ", \(Int($0 * 100)) percent of the time gone" } ?? ""))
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

/// The white line on a limit's bar: how much of its window has passed.
struct TimeMarker: View {
    var body: some View { RoundedRectangle(cornerRadius: 1.25).fill(Theme.ink).frame(width: 2.5) }
}

/// Says what the marker means, in the section's header.
struct TimeMarkerKey: View {
    var body: some View {
        HStack(spacing: 6) {
            TimeMarker().frame(height: 13)
            Text("Time gone").font(.boardSmall).foregroundStyle(Theme.secondary)
        }
    }
}
