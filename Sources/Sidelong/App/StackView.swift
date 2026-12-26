import SwiftUI

/// The dashboard as a pile of cards, which scrolls. What needs the user lies in front, at the bottom of the screen where
/// it's easiest to reach, and opened. Behind it is what's finished, then who works, then limits and usage. From there on up
/// is what's over: today's other agents, then a card for each day before. A tap opens a card where it lies, another one
/// closes it. Once the user has dealt with the front card, the next one is in front.
struct StackView: View {
    /// What covers its upper and lower end, behind which the cards scroll.
    let top: CGFloat, bottom: CGFloat
    let height: CGFloat
    let isReady: Bool
    /// Setups, which go above it all.
    let banners: [(id: String, view: AnyView)]
    @EnvironmentObject var modules: ModuleRegistry
    @State private var opened: Set<String> = []
    /// The front card is open unless the user closed it.
    @State private var closedFront: String?
    @State private var place = PilePlace()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            // While the first readings come in, there would be more past than there is.
            let cards = isReady ? modules.enabled.flatMap(\.cards) : [], lanes = isReady ? DayPlan.lanes(of: modules.enabled.map(\.day), now: ctx.date) : []
            pile(BoardCard.pile(cards + BoardCard.past(lanes, shown: Set(cards.compactMap(\.lane)), now: ctx.date)),
                 lanes: Dictionary(lanes.map { ($0.id, $0) }) { first, _ in first }, now: ctx.date)
        }
    }

    private func pile(_ cards: [BoardCard], lanes: [String: DayLane], now: Date) -> some View {
        let front = cards.last, needsYou = cards.filter { $0.rank == .needsYou }.count
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(banners, id: \.id) { $0.view.padding(.bottom, 8) }
                    if isReady {
                        Pile(height: height - top - bottom) {
                            ForEach(cards) { card in
                                let isOpen = opened.contains(card.id) || card.id == front?.id && closedFront != card.id
                                PileCard(card: card, lane: card.lane.flatMap { lanes[$0] }, isOpen: isOpen, now: now) {
                                    toggle(card.id, isOpen: isOpen, isFront: card.id == front?.id, scroll)
                                }
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { place.frames[card.id] = $0 }
                            }
                        }
                        .animation(.snappy, value: cards.map(\.id))
                    } else {
                        Pile(height: height - top - bottom) {
                            ForEach(0..<7, id: \.self) { _ in Color.clear.frame(height: 64).boardCard(.facts).inPile() }
                        }
                        .accessibilityElement().accessibilityLabel("Loading")
                    }
                    Color.clear.frame(height: bottom).id(Self.end)
                }
                .padding(.horizontal, Theme.dockMargin).padding(.top, top)
                .onGeometryChange(for: PilePlace.Spot.self) {
                    .init(below: max($0.frame(in: .scrollView).maxY - height, 0), length: $0.size.height)
                } action: { if place.move(to: $0), banners.isEmpty { stayAtEnd(scroll) } }
            }
            .simultaneousGesture(TapGesture().onEnded { place.touches += 1 })
            // Touchscreen: scrolling is by swipe, so the scroll bar only takes width.
            .scrollIndicators(.never)
            // The pile's front is at the bottom. But the user has just asked for a setup.
            .defaultScrollAnchor(banners.isEmpty ? .bottom : .top).id(banners.isEmpty)
            .overlay(alignment: .bottomTrailing) {
                if banners.isEmpty {
                    BackToNow(place: place, needsYou: needsYou) { isAlone in
                        withAnimation(.snappy) { scroll.scrollTo(Self.end, anchor: .bottom) } completion: {
                            if isAlone { withAnimation(.snappy) { opened = [] } }
                        }
                    }
                    .padding(.trailing, Theme.margin).padding(.bottom, bottom)
                }
            }
        }
        // Another one opens again, and so does a new question.
        .onChange(of: front.map { "\($0.id) \($0.rank)" }) { closedFront = nil }
    }

    private static let end = "end of the pile"

    private func toggle(_ id: String, isOpen: Bool, isFront: Bool, _ scroll: ScrollViewProxy) {
        place.touches += 1
        withAnimation(.snappy) {
            if isOpen { opened.remove(id) } else if !isFront { opened.insert(id) }
            if isFront { closedFront = isOpen ? id : nil }
        } completion: {
            // The pile stands on its end, so an opened card grows upwards. Its name has to stay on the screen.
            guard !isOpen, let card = place.frames[id], card.minY < top, abs(height - card.height) > 1 else { return }
            place.shown = Date()
            withAnimation(.snappy) { scroll.scrollTo(id, anchor: UnitPoint(x: 0.5, y: top / (height - card.height))) }
        }
    }

    /// A pile that lay at its end stays there while its cards grow and shrink. SwiftUI sees to that, but can miss by a few
    /// points when several things change at once.
    private func stayAtEnd(_ scroll: ScrollViewProxy) {
        let start = Date()
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard place.isNearlyAtEnd, place.shown < start else { return }
            withAnimation(.snappy) { scroll.scrollTo(Self.end, anchor: .bottom) }
        }
    }
}

/// Where the user is in the pile. A class, so that scrolling doesn't make all the cards anew.
@MainActor
private final class PilePlace: ObservableObject {
    private static let step: CGFloat = 120

    struct Spot: Equatable {
        /// How far the end is below the screen.
        var below: CGFloat = 0
        var length: CGFloat = 0
    }

    @Published private(set) var isAway = false
    /// Goes up whenever the user scrolls or taps.
    @Published var touches = 0
    var frames: [String: CGRect] = [:]
    /// When the pile last moved to show an opened card.
    var shown = Date.distantPast
    private var spot = Spot()

    var isNearlyAtEnd: Bool { (1..<40).contains(spot.below) }

    /// Whether the pile's length changed while it lay at its end.
    func move(to new: Spot) -> Bool {
        let old = spot
        spot = new
        // The end also moves when a card grows by itself.
        if Int(new.below / Self.step) != Int(old.below / Self.step), new.length == old.length { touches += 1 }
        let isAway = new.below >= 2 * Self.step
        if self.isAway != isAway { self.isAway = isAway }
        return new.length != old.length && old.below < 1
    }
}

/// The way back from the past, at the lower right. It's yellow when something down there needs the user. After a few
/// minutes the pile goes back by itself and closes its cards, because the dashboard is there to show what's going on now.
private struct BackToNow: View {
    @ObservedObject var place: PilePlace
    let needsYou: Int
    /// Told whether it goes back by itself.
    let action: (Bool) -> Void

    var body: some View {
        Group {
            if place.isAway {
                Button { action(false) } label: { label }
                    .buttonStyle(.plain).opensOnFirstClick()
                    .accessibilityLabel(needsYou > 0 ? "Back to now, \(needsYou) need you" : "Back to now")
                    .transition(.opacity)
            }
        }
        .animation(.snappy, value: place.isAway)
        .task(id: place.isAway ? place.touches : -1) {
            guard place.isAway else { return }
            try? await Task.sleep(for: .seconds(180))
            if !Task.isCancelled { action(true) }
        }
    }

    @ViewBuilder private var label: some View {
        let arrow = Image(systemName: "arrow.down").font(.system(size: 18, weight: .semibold))
        if needsYou > 0 {
            HStack(spacing: 8) {
                HStack(spacing: 4) { Image(systemName: "hand.raised.fill"); Text("\(needsYou)").monospacedDigit() }.font(.system(size: 17, weight: .bold))
                arrow
            }
            .foregroundStyle(Theme.attentionInk).padding(.horizontal, 20).frame(height: 54)
            .background(Capsule().fill(Theme.attention).shadow(color: .black.opacity(0.25), radius: 10, y: 3)).contentShape(Capsule())
        } else {
            arrow.frame(width: 54, height: 54).glass(in: Circle(), isButton: true).contentShape(Circle())
        }
    }
}

private struct PileCard: View {
    let card: BoardCard
    let lane: DayLane?
    let isOpen: Bool
    let now: Date
    let tap: () -> Void

    var body: some View {
        Group {
            // Buttons in a button don't work, so an opened card isn't one.
            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    card.content(true, now)
                    if card.rank != .needsYou, let lane { earlier(lane) }
                }
                .boardCard(card.rank).onTapGesture(perform: tap)
            } else {
                Button(action: tap) { card.content(false, now).boardCard(card.rank) }
                    .buttonStyle(.plain).opensOnFirstClick().accessibilityHint("Open")
            }
        }
        .inPile(isOpen: isOpen, needsYou: card.rank == .needsYou)
        .transition(.opacity)
    }

    /// What the agent did before. The card itself already tells of a single piece, and what the agent said last.
    @ViewBuilder private func earlier(_ lane: DayLane) -> some View {
        let pieces = lane.pieces(now: now).enumerated().map { i, piece in
            var piece = piece
            if i == 0 { piece.said = nil }
            return piece
        }
        if pieces.count > 1 || pieces.contains(where: { $0.waited >= 60 }) {
            VStack(alignment: .leading, spacing: 16) {
                Rectangle().fill(Theme.control).frame(height: 1)
                PieceList(pieces: pieces, now: now)
            }
            .padding([.horizontal, .bottom], 18)
        }
    }
}

private extension View {
    /// Further up on the screen, a card is further back in the pile: a little smaller and darker. It comes nearer as the
    /// pile scrolls. An opened card is taken out of it.
    func inPile(isOpen: Bool = false, needsYou: Bool = false) -> some View {
        visualEffect { card, place in
            let height = max(place.bounds(of: .scrollView)?.height ?? 0, 1) * 0.85
            let depth = isOpen ? 0 : min(max(1 - place.frame(in: .scrollView).maxY / height, 0), 1)
            return card.scaleEffect(1 - 0.07 * depth, anchor: .top).brightness(needsYou ? 0 : -0.08 * depth)
        }
    }
}

/// Lays cards on top of each other, the last one in front and whole. Of the others, the content stays visible: they're
/// longer than it by what the next one covers. Free height goes between them first, and then above.
struct Pile: Layout {
    let height: CGFloat
    /// A little more than a card's corner.
    static let overlap: CGFloat = 34
    private static let gaps: ClosedRange<CGFloat> = 10...26

    /// The cards' frames, from their heights.
    static func frames(_ heights: [CGFloat], width: CGFloat, height: CGFloat) -> [CGRect] {
        let last = heights.count - 1
        guard last >= 0 else { return [] }
        let free = height - heights.reduce(0, +), gap = last > 0 ? min(max(free / CGFloat(last), gaps.lowerBound), gaps.upperBound) : 0
        var y = max(free - gap * CGFloat(last), 0)
        return heights.enumerated().map { i, h in
            defer { y += h + gap }
            return CGRect(x: 0, y: y, width: width, height: h + (i == last ? 0 : gap + overlap))
        }
    }

    private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        Self.frames(subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }, width: width, height: height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: max(frames(subviews, width: width).last?.maxY ?? 0, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (card, frame) in zip(subviews, frames(subviews, width: bounds.width)) {
            card.place(at: CGPoint(x: bounds.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
