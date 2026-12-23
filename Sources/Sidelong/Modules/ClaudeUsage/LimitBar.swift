import SwiftUI

/// A plan limit on one line: name, bar, percent used, time left. The bar shows usage of the limit in color and the time
/// elapsed in its window in gray. Both start at the left edge; the shorter one is drawn on top so neither hides the
/// other. Usage ahead of the gray means you're spending faster than the window passes; only when that would run out
/// before the reset does a line say when. Tap for the reset time, pace and tokens.
struct LimitBar: View {
    struct Window {
        let start: Date, end: Date
        init(start: Date, end: Date) { self.start = start; self.end = end }
        init(end: Date, length: TimeInterval) { self.init(start: end.addingTimeInterval(-length), end: end) }
    }

    let title: String
    /// Nil when it isn't known or hasn't started (the 5-hour window starts with the next message).
    var window: Window?
    /// Limit used, 0–100; nil when unknown (then only time is shown).
    var usedPercent: Double? = nil
    var tint: Color = .accentColor
    /// More for the opened line, e.g. local token totals.
    var detail: String? = nil
    @State private var isOpen = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let total = window.map { max($0.end.timeIntervalSince($0.start), 1) } ?? 1
            let elapsed = window.map { min(max(now.timeIntervalSince($0.start), 0), total) } ?? 0
            let pace = pace(elapsed: elapsed, total: total)
            Button { isOpen.toggle() } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title).lineLimit(1).minimumScaleFactor(0.7).frame(width: 44, alignment: .leading)
                        bar(time: elapsed / total, used: usedPercent.map { min(max($0, 0), 100) / 100 })
                        if let used = usedPercent {
                            Text("\(Int(used.rounded()))%").foregroundStyle(tint).fontWeight(.semibold)
                                .frame(width: 40, alignment: .trailing)
                        }
                        Text(window.map { now < $0.end ? Self.duration($0.end.timeIntervalSince(now)) : "ended" } ?? "–")
                            .foregroundStyle(.secondary).frame(width: 54, alignment: .trailing)
                    }
                    .font(.callout.monospacedDigit())
                    if let pace, pace.runsOut || isOpen {
                        Text(pace.text).font(.callout).foregroundStyle(pace.runsOut ? .orange : .secondary)
                    }
                    if isOpen {
                        if let w = window { Text("Resets \(time(w.end))").font(.callout).foregroundStyle(.secondary) }
                        else { Text("Starts with your next message").font(.callout).foregroundStyle(.secondary) }
                        if let detail { Text(detail).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
                    }
                }
                .frame(minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func bar(time: Double, used: Double?) -> some View {
        GeometryReader { g in
            let w = g.size.width
            let timeFill = Capsule().fill(Color.gray.opacity(0.75)).frame(width: max(w * time, 0))
            let usedFill = Capsule().fill(tint).frame(width: max(w * (used ?? 0), used == nil ? 0 : 3))
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if let used, used < time {
                    timeFill; usedFill   // usage is shorter: draw it on top
                } else {
                    usedFill; timeFill
                }
            }
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel("\(title): \(Int((used ?? 0) * 100)) percent used, \(Int(time * 100)) percent of time passed")
    }

    /// Projection at the current rate. Skipped in the first few minutes, when it would be noise.
    private func pace(elapsed: TimeInterval, total: TimeInterval) -> (text: String, runsOut: Bool)? {
        guard let window, let used = usedPercent, used > 0, elapsed >= max(10 * 60, total * 0.03), elapsed < total else { return nil }
        let rate = used / elapsed   // percent per second
        let hitAt = window.start.addingTimeInterval(100 / rate)
        return hitAt < window.end ? ("Runs out ~\(time(hitAt))", true) : ("On pace for ~\(Int((rate * total).rounded()))%", false)
    }

    /// Clock time, with the weekday when the window spans days.
    private func time(_ d: Date) -> String {
        window.map { $0.end.timeIntervalSince($0.start) > 86400 } ?? true
            ? d.formatted(.dateTime.weekday(.abbreviated).hour().minute()) : d.formatted(date: .omitted, time: .shortened)
    }

    /// "5d 04h", "2h 05m", "14m", "<1m".
    static func duration(_ t: TimeInterval) -> String {
        let m = Int(t / 60)
        if m < 1 { return "<1m" }
        if m >= 1440 { return String(format: "%dd %02dh", m / 1440, (m % 1440) / 60) }
        return m >= 60 ? String(format: "%dh %02dm", m / 60, m % 60) : "\(m)m"
    }
}
