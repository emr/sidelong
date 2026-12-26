import SwiftUI

/// The dashboard as a day in a calendar. The line across it is now. Above it is a column per agent with when it worked, the
/// hours at its side; below it is what needs the user, and what's coming up. A tap on a column opens the agent.
struct DayView: View {
    /// What it fills, unless there's more below the line than fits.
    let height: CGFloat
    let isReady: Bool
    @EnvironmentObject var modules: ModuleRegistry
    @AppStorage("app.dayRange") private var range = DayScale.Range.medium
    /// The agent whose column is opened.
    @State private var opened: String?
    @State private var openedCards: Set<String> = []
    /// Left of the columns are the hours, and left of what's coming up how long it takes.
    static let side: CGFloat = 48

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            if isReady { day(ctx.date) } else { Self.skeleton }
        }
        .frame(minHeight: height, alignment: .top)
    }

    private func day(_ now: Date) -> some View {
        let plans = modules.enabled.map(\.day), cards = modules.enabled.flatMap(\.cards)
        let all = DayPlan.lanes(of: plans, now: now), scale = DayScale(range, all.flatMap(\.blocks), now: now)
        let lanes = all.filter { l in l.state != nil || l.blocks.contains { ($0.end ?? now) > scale.start } }
        let waiting = BoardCard.pile(cards).filter { $0.rank == .needsYou }.reversed()
        return VStack(alignment: .leading, spacing: 0) {
            header(lanes, scale)
            DayChart(lanes: lanes, scale: scale, opened: $opened).frame(minHeight: 440, maxHeight: .infinity)
            if let lane = lanes.first(where: { $0.id == opened }) { LaneCard(lane: lane, scale: scale).padding(.top, 10) }
            VStack(spacing: 8) {
                ForEach(Array(waiting.enumerated()), id: \.element.id) { i, card in
                    // The first one hangs on its agent's column.
                    card.content(true, now).foregroundStyle(Theme.attentionInk).frame(maxWidth: .infinity, alignment: .leading)
                        .background(UnevenRoundedRectangle(topLeadingRadius: i == 0 && opened == nil ? 0 : 20, bottomLeadingRadius: 20, bottomTrailingRadius: 20,
                                                           topTrailingRadius: 20, style: .continuous).fill(Theme.attention))
                }
            }
            .padding(.leading, Self.side).padding(.top, opened == nil ? 0 : 10)
            VStack(spacing: 6) {
                ForEach(plans.flatMap(\.events).filter { $0.date > now }.sorted { $0.date < $1.date }) { EventRow(event: $0, now: now) }
            }
            .padding(.top, 14)
            ForEach(cards.filter(\.isInDay)) { card in
                let isOpen = openedCards.contains(card.id)
                card.content(isOpen, now).boardCard(card.rank).fixedSize(horizontal: false, vertical: true)
                    .onTapGesture { openedCards.formSymmetricDifference([card.id]) }
                    .padding(.top, 14)
            }
        }
    }

    private func header(_ lanes: [DayLane], _ scale: DayScale) -> some View {
        let work = lanes.flatMap(\.blocks).reduce(0) { $0 + $1.length(since: scale.start, now: scale.now) }
        return HStack {
            Text(work > 0 ? "\(Fmt.duration(work)) of agent work" : "No agents worked").foregroundStyle(Theme.secondary).lineLimit(1)
            Spacer(minLength: 8)
            TabPicker(options: DayScale.Range.allCases.map { ($0, $0.title) }, selection: $range)
        }
        .frame(height: 44)
    }

    /// Columns that stand still, like those that will come.
    private static var skeleton: some View {
        GeometryReader { g in
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(Array([0.5, 0.8, 0.35, 0.65, 0.45].enumerated()), id: \.offset) { _, share in
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.skeleton).frame(height: g.size.height * 0.55 * share)
                }
            }
            .frame(height: g.size.height * 0.6, alignment: .bottom).padding(.leading, side)
        }
        .accessibilityElement().accessibilityLabel("Loading")
    }
}

/// The columns and the line under them, with the agents' names below it.
private struct DayChart: View {
    let lanes: [DayLane]
    let scale: DayScale
    @Binding var opened: String?
    private static let names: CGFloat = 132, narrow: CGFloat = 44, widest: CGFloat = 132

    var body: some View {
        GeometryReader { g in
            let free = g.size.width - DayView.side, most = max(Int(free / Self.narrow), 1)
            let fits = lanes.count <= most
            // Of more than fit, half a column shows that they scroll.
            let width = fits ? min(free / CGFloat(max(lanes.count, 1)), Self.widest) : free / (CGFloat(most) - 0.5)
            let height = max(g.size.height - Self.names, 0)
            ZStack(alignment: .topLeading) {
                Group {
                    if fits { columns(width: width, height: height) } else {
                        ScrollView(.horizontal) { columns(width: width, height: height) }.scrollIndicators(.never)
                    }
                }
                .padding(.leading, DayView.side)
                hours(height: height)
                Rectangle().fill(Theme.ink).frame(height: NowLine.width).offset(y: height - NowLine.width / 2).accessibilityHidden(true)
            }
        }
    }

    private func columns(width: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(lanes) { lane in
                Button { opened = opened == lane.id ? nil : lane.id } label: { column(lane, width: width, height: height) }
                    .buttonStyle(.plain).opensOnFirstClick()
                    .accessibilityLabel(lane.name).accessibilityAddTraits(opened == lane.id ? .isSelected : [])
            }
        }
    }

    private func hours(height: CGFloat) -> some View {
        Canvas { context, size in
            for t in scale.hours(gap: 46 / max(height, 1)) {
                let y = scale.place(t) * height
                context.draw(Text(Self.name(t)).font(.boardSmall).foregroundStyle(Theme.secondary), at: CGPoint(x: DayView.side - 8, y: y), anchor: .trailing)
            }
        }
        .frame(width: DayView.side).accessibilityHidden(true).allowsHitTesting(false)
    }

    /// "8 PM", and "8:30" in between.
    private static func name(_ t: Date) -> String {
        Calendar.current.component(.minute, from: t) == 0 ? t.formatted(.dateTime.hour()) : TurnTicks.text(t)
    }

    private func column(_ lane: DayLane, width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            Canvas { context, size in
                for t in scale.hours(gap: 46 / max(height, 1)) {
                    context.fill(Path(CGRect(x: 0, y: scale.place(t) * height, width: size.width, height: 1)), with: .color(Theme.rule))
                }
                draw(lane, in: context, size)
            }
            .frame(width: width, height: height)
            name(lane, width: width)
        }
        .background { if opened == lane.id { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.control) } }
        .contentShape(Rectangle())
    }

    private func draw(_ lane: DayLane, in context: GraphicsContext, _ size: CGSize) {
        func block(_ bar: DayScale.Bar, _ color: Color, _ ink: Color) {
            let rect = CGRect(x: 2, y: bar.from, width: size.width - 4, height: bar.to - bar.from), round = min(9, rect.height / 2)
            // What goes on stands on the line.
            let shape = bar.isOpen ? Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(topLeading: round, topTrailing: round))
                : Path(roundedRect: rect, cornerRadius: round, style: .continuous)
            context.fill(shape, with: .color(color))
            guard let title = bar.title else { return }
            let text = Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(ink)
            if size.width >= 90 {
                if rect.height >= 24 { context.draw(text, in: rect.insetBy(dx: 8, dy: 5)) }
            } else if rect.height >= min(context.resolve(text).measure(in: CGSize(width: 400, height: 16)).width + 16, 120) {
                // Along the block, like the names below.
                var turned = context
                turned.translateBy(x: rect.midX, y: rect.minY + 8)
                turned.rotate(by: .degrees(90))
                turned.draw(text, in: CGRect(x: 0, y: -8, width: rect.height - 14, height: 16))
            }
        }
        for bar in scale.bars(lane.blocks, height: size.height) {
            block(bar, bar.isOpen ? Theme.running : Theme.ran, bar.isOpen ? Theme.runningInk : Theme.ink)
        }
        if lane.state == .needsYou || lane.state == .later, let since = lane.since {
            for bar in scale.bars([DayBlock(start: since)], height: size.height) { block(bar, Theme.attention, Theme.attentionInk) }
        }
    }

    @ViewBuilder private func name(_ lane: DayLane, width: CGFloat) -> some View {
        let needsYou = lane.state == .needsYou, isGone = lane.state == nil || lane.state == .done
        let text = HStack(spacing: 5) {
            Text(lane.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            lane.icon
        }
        .foregroundStyle(needsYou ? Theme.attentionInk : isGone ? Theme.secondary : Theme.ink)
        Group {
            if width >= 90 {
                text.padding(.horizontal, 6).padding(.top, 10).frame(width: width, height: Self.names, alignment: .topLeading)
            } else {
                text.frame(width: Self.names - 18, alignment: .leading).rotationEffect(.degrees(90)).frame(width: width, height: Self.names)
            }
        }
        // It runs on into the agent's card below.
        .background { if needsYou { Theme.attention.padding(.horizontal, 2) } }
    }
}

/// What an opened column tells: how long the agent worked, on what, and what it's doing.
private struct LaneCard: View {
    let lane: DayLane
    let scale: DayScale

    private var total: TimeInterval { lane.blocks.reduce(0) { $0 + $1.length(since: scale.start, now: scale.now) } }

    /// The latest first. The tools' logs don't tell what the work was, so there may be some left.
    private var work: [(title: String, time: TimeInterval)] {
        var work: [(title: String, time: TimeInterval)] = []
        for b in lane.blocks.reversed() {
            guard let title = b.title else { continue }
            let time = b.length(since: scale.start, now: scale.now)
            if let i = work.firstIndex(where: { $0.title == title }) { work[i].time += time } else if time > 0 { work.append((title, time)) }
        }
        work = Array(work.prefix(6))
        let rest = total - work.reduce(0) { $0 + $1.time }
        return work.isEmpty || rest < 60 ? work : work + [("Other work", rest)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(lane.name).font(.system(size: 18, weight: .bold)).lineLimit(1)
                lane.icon
                Spacer(minLength: 8)
                Text(Fmt.duration(total)).foregroundStyle(Theme.secondary)
            }
            ForEach(work, id: \.title) { w in
                HStack { Text(w.title).lineLimit(1); Spacer(minLength: 8); Text(Fmt.duration(w.time)).foregroundStyle(Theme.secondary).fixedSize() }
            }
            lane.details
        }
        .monospacedDigit().openedCard()
    }
}

private struct EventRow: View {
    let event: DayEvent
    let now: Date

    var body: some View {
        HStack(spacing: 0) {
            Text(Fmt.duration(event.date.timeIntervalSince(now))).font(.boardSmall.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.7)
                .padding(.trailing, 6).frame(width: DayView.side, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(.system(size: 15, weight: .semibold))
                if let detail = event.detail { Text(detail).font(.boardSmall).opacity(0.85) }
            }
            .foregroundStyle(event.isWarning ? Theme.warningInk : Theme.ink)
            .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(event.isWarning ? Theme.warning : Theme.dataTrack))
        }
        .lineLimit(1).accessibilityElement(children: .combine)
    }
}
