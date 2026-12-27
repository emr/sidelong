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
                lane.details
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

/// What an agent did, the latest first. A tap on what's left shows it all.
struct PieceList: View {
    let pieces: [WorkPiece]
    let now: Date
    var showsAgo = true
    @State private var showsAll = false

    var body: some View {
        // One more takes no more room than the button.
        let shown = showsAll || pieces.count < 6 ? pieces : Array(pieces.prefix(4))
        VStack(alignment: .leading, spacing: 10) {
            ForEach(shown) { PieceRow(piece: $0, ago: showsAgo ? PieceRow.ago($0, now: now) : nil) }
            if shown.count < pieces.count {
                Button { withAnimation(.snappy) { showsAll = true } } label: {
                    Label("\(pieces.count - shown.count)", systemImage: "chevron.down").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).opensOnFirstClick().accessibilityLabel("\(pieces.count - shown.count) more")
            }
        }
    }
}

/// A piece of work, on a bar that's longer the longer it took: what it was, what the agent said at the end, and how long it
/// worked and waited.
private struct PieceRow: View {
    let piece: WorkPiece
    let ago: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(piece.end == nil ? Theme.running : Theme.ran).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(piece.title ?? "Other work").font(.system(size: 15, weight: .semibold)).lineLimit(2)
                if let said = piece.said { Text(said).foregroundStyle(Theme.secondary).lineLimit(3) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.duration(piece.worked)).font(.system(size: 15, weight: .semibold))
                if let ago { Text(ago).foregroundStyle(Theme.secondary) }
                WaitedLabel(time: piece.waited)
            }
            .monospacedDigit().lineLimit(1).fixedSize()
        }
        .font(.system(size: 14))
        .frame(minHeight: min(36 + piece.worked / 180, 96), alignment: .top).fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    /// When it ended; nil while it goes on.
    static func ago(_ piece: WorkPiece, now: Date) -> String? {
        guard let end = piece.end else { return nil }
        let days = WorkDay.ago(end, WorkDay.starts(now: now))
        return days == 0 ? now.timeIntervalSince(end) < 60 ? "now" : "\(Fmt.ago(end, now: now)) ago" : WorkDay.name(days)
    }
}

/// How long the user was waited for. Not in yellow, because that's over.
private struct WaitedLabel: View {
    let time: TimeInterval

    var body: some View {
        if time >= 60 {
            HStack(spacing: 3) { Image(systemName: "hand.raised.fill").imageScale(.small); Text(Fmt.duration(time)).monospacedDigit() }
                .foregroundStyle(Theme.secondary).fixedSize()
                .accessibilityElement(children: .ignore).accessibilityLabel("Waited \(Fmt.duration(time)) for you")
        }
    }
}
