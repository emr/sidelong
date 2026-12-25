import SwiftUI

/// The dashboard's one rule: a line down the middle is now. Left of it is what has been, right of it what is and
/// what's left. The shell draws the line behind everything (`DashboardView`), so whatever lies across it either has a
/// background of its own (`openedCard()`, `hidesNowLine()`) or draws the line again on top (`NowLineMark`).
enum NowLine {
    static let width: CGFloat = 2.5
    /// Space between the line and the text next to it.
    static let gap: CGFloat = 14
}

struct NowLineMark: View {
    var body: some View { Rectangle().fill(Theme.ink).frame(width: NowLine.width).accessibilityHidden(true) }
}

/// A row with something on each side of the line. Bars on the left end at the line; text there needs `beforeNowLine()`.
struct NowRow<Past: View, Present: View>: View {
    @ViewBuilder let past: Past
    @ViewBuilder let present: Present

    var body: some View {
        HStack(spacing: 0) {
            past.padding(.trailing, NowLine.width / 2).frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .trailing)
            present.padding(.leading, NowLine.gap).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension NowRow where Past == Color {
    /// Only something on the right.
    init(@ViewBuilder present: () -> Present) { self.init(past: { Color.clear }, present: present) }
}

extension View {
    func beforeNowLine() -> some View { padding(.trailing, NowLine.gap) }

    /// For text that lies across the line: a small card over it.
    func hidesNowLine() -> some View {
        padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface)).padding(.vertical, 3)
    }

    /// What a row opens to, on a card over the line.
    func openedCard() -> some View {
        padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.surface))
            .padding(.bottom, 8)
    }
}

/// The time on top of the line.
struct NowClock: View {
    var body: some View {
        TimelineView(.everyMinute) { ctx in
            Text(ctx.date.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 15, weight: .bold)).monospacedDigit().lineLimit(1)
                .foregroundStyle(Theme.background)
                .padding(.horizontal, 14).frame(height: 32)
                .background(Capsule().fill(Theme.ink)).fixedSize()
        }
    }
}

/// What was used, day by day up to now, with the numbers next to it. A tap on it calls `action`.
struct DaysRow: View {
    struct Number { let title: String, value: String }
    let days: [DayBar]
    let today: Number
    let others: [Number]
    /// Takes the chart's place when there's nothing to draw.
    let empty: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            NowRow {
                if days.allSatisfy({ $0.total == 0 }) {
                    Text(empty).foregroundStyle(Theme.secondary).beforeNowLine()
                } else {
                    DayBars(days: days)
                }
            } present: {
                VStack(alignment: .leading, spacing: 9) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(today.title).font(.board).foregroundStyle(Theme.secondary)
                        Text(today.value).font(.system(size: 32, weight: .bold)).minimumScaleFactor(0.6)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(others, id: \.title) { n in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(n.title).font(.boardSmall).foregroundStyle(Theme.secondary)
                                Text(n.value).font(.system(size: 16, weight: .semibold)).minimumScaleFactor(0.7)
                            }
                        }
                    }
                }
                .lineLimit(1).frame(minHeight: 132, alignment: .bottomLeading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One day of a chart. The parts are stacked, the first at the bottom.
struct DayBar: Equatable {
    var parts: [BarPart] = []
    var total: Double { parts.reduce(0) { $0 + $1.value } }

    /// The last days, today last, also those without any use.
    static func last(_ count: Int, until now: Date = Date(), in calendar: Calendar = .current,
                     _ values: [(day: Date, part: BarPart)]) -> [DayBar] {
        var days = Array(repeating: DayBar(), count: count)
        let today = calendar.startOfDay(for: now)
        for v in values {
            guard let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: v.day), to: today).day,
                  (0..<count).contains(ago) else { continue }
            days[count - 1 - ago].parts.append(v.part)
        }
        return days
    }

    /// "Most on Dec 12: 41.2M", since the bars have no scale.
    static func most(_ days: [DayBar], until now: Date = Date(), in calendar: Calendar = .current, _ text: (Double) -> String) -> String? {
        guard let i = days.indices.max(by: { days[$0].total < days[$1].total }), days[i].total > 0,
              let day = calendar.date(byAdding: .day, value: i - days.count + 1, to: calendar.startOfDay(for: now)) else { return nil }
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.timeZone = calendar.timeZone
        return "Most on \(day.formatted(style)): \(text(days[i].total))"
    }
}

/// A bar per day, the last one next to the line.
private struct DayBars: View {
    let days: [DayBar]

    var body: some View {
        Canvas { context, size in
            let most = days.map(\.total).max() ?? 0
            guard most > 0 else { return }
            let step = size.width / CGFloat(days.count), gap = min(step * 0.25, 2)
            for (i, day) in days.enumerated() {
                let height = size.height * day.total / most
                guard height > 0 else { continue }
                let bar = CGRect(x: CGFloat(i) * step, y: size.height - max(height, 1), width: step - gap, height: max(height, 1))
                var c = context
                c.clip(to: Path(roundedRect: bar.union(bar.offsetBy(dx: 0, dy: 4)), cornerRadius: min(2, step / 4)))
                var top = size.height
                for p in day.parts {
                    let part = size.height * p.value / most
                    c.fill(Path(CGRect(x: bar.minX, y: top - part, width: bar.width, height: part)), with: .color(p.color))
                    top -= part
                }
            }
        }
        .accessibilityHidden(true)      // the numbers say it
    }
}

/// A bar that grows from the line into the past, with its name and value on the right.
struct PastBarRow<Name: View>: View {
    let value: Double
    /// What a bar as wide as its side stands for.
    let most: Double
    let color: Color
    let text: String
    var isSelected = false
    @ViewBuilder let name: Name

    var body: some View {
        NowRow {
            GeometryReader { g in
                UnevenRoundedRectangle(topLeadingRadius: 4.5, bottomLeadingRadius: 4.5).fill(color)
                    .frame(width: max(g.size.width * value / max(most, .leastNonzeroMagnitude), 1), height: 9)
                    .frame(width: g.size.width, height: g.size.height, alignment: .trailing)
            }
        } present: {
            HStack(spacing: 6) {
                name
                Spacer(minLength: 4)
                Text(text).monospacedDigit().foregroundStyle(isSelected ? Theme.ink : Theme.secondary).fixedSize()
            }
            .font(.system(size: 14, weight: isSelected ? .semibold : .regular)).lineLimit(1).frame(minHeight: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isSelected ? Theme.surfaceRaised : .clear).padding(.horizontal, -7))
        }
        .contentShape(Rectangle())
    }
}
