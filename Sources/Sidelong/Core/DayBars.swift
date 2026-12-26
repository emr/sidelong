import SwiftUI

struct BarPart: Equatable { let value: Double; let color: Color }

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
}

/// A bar per day.
struct DayBars: View {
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
        .accessibilityHidden(true)      // the numbers next to it say it
    }
}
