import SwiftUI

extension BoardCard {
    /// What's over, for the back of the pile: today's agents that have no card of their own (`shown` are the lanes that do),
    /// and a card for each day before.
    static func past(_ lanes: [WorkLane], shown: Set<String>, now: Date, in calendar: Calendar = .current) -> [BoardCard] {
        let today = WorkDay.starts(now: now, in: calendar)[0]
        let agents = lanes.compactMap { lane -> BoardCard? in
            guard !shown.contains(lane.id), (lane.blocks.map { $0.end ?? now }.max() ?? .distantPast) >= today else { return nil }
            let pieces = lane.pieces(now: now, in: calendar)
            guard let last = pieces.first.map({ $0.end ?? now }), last >= today else { return nil }
            return BoardCard(id: "past|\(lane.id)", rank: .past, since: last) { isOpen, now in
                AnyView(PastAgent(lane: lane, pieces: pieces, isOpen: isOpen, now: now))
            }
        }
        let days = WorkDay.past(lanes, now: now, in: calendar), most = days.flatMap(\.halfHours).max() ?? 1
        return agents + days.map { day in
            BoardCard(id: "past|\(Int(day.start.timeIntervalSince1970))", rank: .past, since: day.start) { isOpen, now in AnyView(PastDay(day: day, most: most, isOpen: isOpen, now: now)) }
        }
    }
}

/// An agent that worked today: the last thing it did, and what came of it. Opened, everything it did. Like all that's over,
/// it's gray until it's opened.
private struct PastAgent: View {
    let lane: WorkLane
    let pieces: [WorkPiece]
    let isOpen: Bool
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: isOpen ? 16 : 5) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(lane.name).font(.system(size: 18, weight: .medium)).foregroundStyle(isOpen ? Theme.ink : Theme.secondary)
                lane.icon.opacity(0.7)
                Spacer(minLength: 4)
                Text(isOpen && pieces.count > 1 ? Fmt.duration(pieces.reduce(0) { $0 + $1.worked }) : PieceRow.ago(pieces[0], now: now) ?? "")
                    .font(.system(size: 15)).monospacedDigit().foregroundStyle(Theme.secondary).fixedSize()
            }
            .lineLimit(1)
            if isOpen {
                PieceList(pieces: pieces, now: now, showsAgo: pieces.count > 1)
            } else {
                Group {
                    Text(pieces[0].title ?? "\(Fmt.duration(pieces[0].worked)) of work").lineLimit(1)
                    if let said = pieces[0].said { Text(said).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                }
                .font(.system(size: 14)).foregroundStyle(Theme.secondary)
            }
        }
        .padding(.horizontal, 18).padding(.top, 13).padding(.bottom, isOpen ? 18 : 12)
    }
}

/// A day before today: how many agents worked through it. Opened, who they were, and with another tap what they did.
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
                VStack(spacing: 6) {
                    ForEach(day.lanes) { lane in
                        let time = lane.worked(now: now)
                        Button { withAnimation(.snappy) { opened.formSymmetricDifference([lane.id]) } } label: {
                            ShareRow(name: lane.name, icon: lane.icon, text: Fmt.duration(time), value: time, most: day.lanes.first?.worked(now: now) ?? time, height: 44, bar: Theme.control)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).opensOnFirstClick()
                        if opened.contains(lane.id) {
                            PieceList(pieces: lane.pieces(now: now), now: now, showsAgo: false).padding(.horizontal, 10).padding(.vertical, 8)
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
