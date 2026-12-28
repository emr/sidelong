import SwiftUI

extension BoardCard {
    /// What's over, for the back of the pile: a card for each day, and today's without the agents that have a card of their own
    /// (`shown` are their lanes).
    static func past(_ lanes: [WorkLane], shown: Set<String>, now: Date, in calendar: Calendar = .current) -> [BoardCard] {
        let days = WorkDay.all(lanes, besides: shown, now: now, in: calendar), most = days.flatMap(\.halfHours).max() ?? 1
        return days.map { day in
            BoardCard(id: "past|\(Int(day.start.timeIntervalSince1970))", rank: .past, since: day.start) { isOpen, now in AnyView(PastDay(day: day, most: most, isOpen: isOpen, now: now)) }
        }
    }
}

/// A day: how many agents worked through it. Opened, who they were, and with another tap what they did and what came of it. Like
/// all that's over, it's gray until it's opened.
private struct PastDay: View {
    let day: WorkDay
    /// How many agents the highest bar of all days stands for.
    let most: Double
    let isOpen: Bool
    let now: Date
    @State private var opened: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(day.name).font(.system(size: 18, weight: .medium)).foregroundStyle(isOpen ? Theme.ink : Theme.secondary)
                Spacer(minLength: 4)
                WaitedLabel(time: day.waited)
                Text(Fmt.duration(day.worked)).foregroundStyle(Theme.secondary)
            }
            .font(.system(size: 15)).monospacedDigit().lineLimit(1)
            bars.frame(height: 34)
            if isOpen {
                let most = day.lanes.map { $0.worked(now: now) }.max() ?? 0
                VStack(spacing: 6) {
                    ForEach(day.lanes) { lane in
                        let time = lane.worked(now: now)
                        Button { withAnimation(.snappy) { opened.formSymmetricDifference([lane.id]) } } label: {
                            ShareRow(name: lane.name, icon: lane.icon, text: Fmt.duration(time), value: time, most: most, height: 44, bar: Theme.control)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).opensOnFirstClick()
                        if opened.contains(lane.id) {
                            PieceList(pieces: lane.pieces(now: now), now: now, showsAgo: day.id == 0).padding(.horizontal, 10).padding(.vertical, 8)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.top, 13).padding(.bottom, isOpen ? 18 : 12)
    }

    /// The day from left to right.
    private var bars: some View {
        Canvas { context, size in
            let bars = day.halfHours, step = size.width / CGFloat(bars.count)
            context.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(Theme.control))
            for (i, value) in bars.enumerated() where value > 0.02 {
                let height = max(size.height * value / max(most, 1), 3)
                context.fill(Path(roundedRect: CGRect(x: CGFloat(i) * step, y: size.height - height, width: step - 2, height: height), cornerRadius: 2), with: .color(Theme.ran))
            }
        }
        .accessibilityHidden(true)
    }
}
