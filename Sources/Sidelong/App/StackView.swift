import SwiftUI

/// The dashboard's cards as a pile, which scrolls. What needs the user lies in front, at the bottom of the screen where
/// it's easiest to reach, and opened. Behind it is what's finished, then who works, then limits and usage. From there on up
/// is what's over: today's other agents, then a card for each day before. Scrolling draws one card after the other out of
/// the pile, and each opens on its way down (`PilePlan`). Scrolled back, they're a pile again. A tap on a card scrolls to
/// where it's open. Once the user has dealt with the front card, the next one is in front. A swipe to the right clears a card
/// (`Swipes`).
struct StackView: View {
    /// What covers its upper and lower end, behind which the cards scroll.
    let top: CGFloat, bottom: CGFloat
    let height: CGFloat
    let isReady: Bool
    /// Setups, which go above the pile. They get as much of its height as they need.
    let banners: [(id: String, view: AnyView)]
    @EnvironmentObject var modules: ModuleRegistry
    @EnvironmentObject var swipes: Swipes
    @State private var place = PilePlace()
    @State private var bannerHeight: CGFloat = 0

    var body: some View {
        let banner = banners.isEmpty ? 0 : min(bannerHeight, max(height - bottom, 0))
        VStack(spacing: 0) {
            if !banners.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) { ForEach(banners, id: \.id) { $0.view } }
                        .padding(.horizontal, Theme.dockMargin).padding(.top, top).padding(.bottom, 8)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bannerHeight = $0 }
                }
                .scrollIndicators(.never).frame(height: banner)
            }
            pile(height: height - banner, top: banners.isEmpty ? top : 0)
        }
        .onAppear {
            swipes.touched = { [place] in place.touches += 1 }
            swipes.didClear = { [modules] in modules.cleared.canUndo($0) }
            swipes.start()
        }
        .onDisappear { swipes.stop() }
        .onChange(of: [banners.isEmpty ? top : banner, height - bottom, height - banner], initial: true) { _, new in
            (swipes.area, swipes.pileHeight) = (new[0]...max(new[1], new[0]), new[2])
        }
    }

    private func pile(height: CGFloat, top: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            // While the first readings come in, there would be more past than there is.
            let cards = isReady ? modules.enabled.flatMap(\.cards).filter { modules.cleared.isShown($0, now: ctx.date) } : [], lanes = isReady ? WorkLog.lanes(of: modules.enabled.map(\.work), now: ctx.date) : []
            pile(BoardCard.pile(cards + BoardCard.past(lanes, shown: cards.reduce(into: []) { $0.formUnion($1.lanes) }, now: ctx.date)),
                 height: height, top: top, now: ctx.date)
                .environment(\.lanes, Dictionary(lanes.map { ($0.id, $0) }) { first, _ in first })
        }
    }

    private func pile(_ cards: [BoardCard], height: CGFloat, top: CGFloat, now: Date) -> some View {
        let front = cards.last, needsYou = cards.reduce(0) { $0 + ($1.rank == .needsYou ? $1.count : 0) }
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ScrolledPile(height: height, top: top, bottom: bottom) {
                        if isReady {
                            ForEach(cards) { card in
                                let isFront = card.id == front?.id
                                PileCard(card: card, isFront: isFront, now: now) {
                                    place.touches += 1
                                    withAnimation(.snappy) { scroll.scrollTo(Self.stop(card.id), anchor: .top) }
                                }
                                .swipeable(swipeName(card), clear: swipe(card, now: now))
                                // By then the dock covers its buttons.
                                .onGeometryChange(for: Bool?.self) {
                                    guard isFront else { return nil }
                                    let card = $0.frame(in: .scrollView), end = height - bottom
                                    // One that's taller than the screen still fills most of it while the user reads its upper part.
                                    return card.maxY - end > min(card.height / 2, 100) && end - max(card.minY, top) < (end - top) / 2
                                } action: { if let isHidden = $0 { place.isFrontHidden = isHidden } }
                            }
                            ForEach(cards) { Color.clear.frame(height: 1).id(Self.stop($0.id)).layoutValue(key: Pile.IsStop.self, value: true) }
                        } else {
                            ForEach(0..<7, id: \.self) { i in
                                Color.clear.frame(height: 64).boardCard(.rare, tail: Pile.tail).inPile()
                                    .accessibilityElement().accessibilityLabel("Loading").accessibilityHidden(i > 0)
                            }
                        }
                    }
                    .animation(.snappy, value: cards.map(\.id))
                    Color.clear.frame(height: 0).id(Self.end)
                }
                .padding(.horizontal, Theme.dockMargin)
                .contentShape(Rectangle())
                .swipes(swipes)
                .background { SwipeAnchor(role: .pile, swipes: swipes) }
                .onGeometryChange(for: PilePlace.Spot.self) {
                    .init(below: max($0.frame(in: .scrollView).maxY - height, 0), length: $0.size.height, height: height)
                } action: { if place.move(to: $0) { stayAtEnd(scroll) } }
            }
            .simultaneousGesture(TapGesture().onEnded { place.touches += 1 })
            // Touchscreen: scrolling is by swipe, so the scroll bar only takes width.
            .scrollIndicators(.never)
            // The pile's front is at the bottom.
            .defaultScrollAnchor(.bottom)
            .overlay { if isReady, cards.isEmpty { NothingCard("Nothing to show").padding(.horizontal, Theme.dockMargin) } }
            .overlay(alignment: .bottomTrailing) {
                BackToNow(place: place, needsYou: needsYou) { goToEnd(scroll) }
                    .padding(.trailing, Theme.margin).padding(.bottom, bottom)
            }
        }
    }

    private func swipeName(_ card: BoardCard) -> String { if case .clear(let name, _) = card.swipe { name } else { "Hide" } }

    private func swipe(_ card: BoardCard, now: Date) -> (@MainActor () -> Undo?)? {
        switch card.swipe {
        case .clear(_, let action): return action
        case .hide(let news): return { modules.cleared.hide(card.id, news: news, now: now) }
        case nil: return nil
        }
    }

    private static let end = "end of the pile"

    /// Where a card is open.
    private static func stop(_ id: String) -> String { "stop|\(id)" }

    private func goToEnd(_ scroll: ScrollViewProxy) {
        place.goToEnd()
        withAnimation(.snappy) { scroll.scrollTo(Self.end, anchor: .bottom) }
        stayAtEnd(scroll)
    }

    /// A pile that lay at its end stays there when its cards change, or the dock or the window gets taller. SwiftUI sees to
    /// that, but not when several of them change at once.
    private func stayAtEnd(_ scroll: ScrollViewProxy) {
        Task {
            for _ in 0..<3 {
                try? await Task.sleep(for: .milliseconds(400))
                guard place.isMissingEnd else { return }
                withAnimation(.snappy) { scroll.scrollTo(Self.end, anchor: .bottom) }
            }
        }
    }
}

/// Instead of the pile, when there is none. A card, because text right on the side panel's glass is hard to read.
struct NothingCard: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).foregroundStyle(Theme.secondary).padding(.vertical, 22).boardCard(.rare)
    }
}

/// Where the user is in the pile. A class, so that scrolling doesn't make all the cards anew.
@MainActor
private final class PilePlace: ObservableObject {
    private static let step: CGFloat = 120

    struct Spot: Equatable {
        /// How far the end is below the screen.
        var below: CGFloat = 0
        /// Of the pile, and of the space it scrolls in.
        var length: CGFloat = 0, height: CGFloat = 0
    }

    /// The front card is off the screen, or most of it.
    @Published var isFrontHidden = false
    /// The pile lies at its end, or is on its way there. Only the user scrolls it away from it.
    @Published private(set) var staysAtEnd = true
    /// A card that just left the front may still have said that it's hidden.
    var isAway: Bool { isFrontHidden && !staysAtEnd }
    /// Goes up whenever the user scrolls or taps.
    @Published var touches = 0
    private var spot = Spot()
    /// When it was sent back to its end. It may still roll the other way for a moment.
    private var returned = Date.distantPast

    var isMissingEnd: Bool { staysAtEnd && spot.below >= 1 }

    func goToEnd() {
        returned = Date()
        if !staysAtEnd { staysAtEnd = true }
    }

    /// Whether something changed that may have moved a pile away from its end.
    func move(to new: Spot) -> Bool {
        let old = spot, isScroll = new.length == old.length && new.height == old.height
        spot = new
        // The end also moves when the cards change.
        if Int(new.below / Self.step) != Int(old.below / Self.step), isScroll { touches += 1 }
        let stays = new.below < 1 || staysAtEnd && !(isScroll && new.below > old.below && -returned.timeIntervalSinceNow > 0.6)
        if staysAtEnd != stays { staysAtEnd = stays }
        return !isScroll && stays && new.below >= 1
    }
}

/// The way back from the past, at the lower right. It's yellow when something down there needs the user. After a few
/// minutes the pile goes back by itself, because the dashboard is there to show what's going on now.
private struct BackToNow: View {
    @ObservedObject var place: PilePlace
    let needsYou: Int
    let action: () -> Void

    var body: some View {
        // Not a Group: an empty one runs no task.
        ZStack {
            if place.isAway {
                Button(action: action) { label }
                    .buttonStyle(.plain).opensOnFirstClick()
                    .accessibilityLabel(needsYou > 0 ? "Back to now, \(needsYou) need you" : "Back to now")
                    .transition(.opacity)
            }
        }
        .animation(.snappy, value: place.isAway)
        .task(id: place.staysAtEnd ? -1 : place.touches) {
            guard !place.staysAtEnd else { return }
            try? await Task.sleep(for: .seconds(180))
            if !Task.isCancelled { action() }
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

/// The pile, and how far it's scrolled. A view of its own, so that scrolling doesn't make all the cards anew.
private struct ScrolledPile<Cards: View>: View {
    let height: CGFloat, top: CGFloat, bottom: CGFloat
    @ViewBuilder let cards: Cards
    @State private var below: CGFloat = 0

    var body: some View {
        Pile(height: height, top: top, bottom: bottom, below: below) { cards }
            .onGeometryChange(for: CGFloat.self) { [height] in $0.frame(in: .scrollView).maxY - height } action: { below = $0 }
    }
}

/// A card of the pile, as tall as the pile lets it be. What it shows when it's open comes out from under the next card.
private struct PileCard: View {
    let card: BoardCard
    let isFront: Bool
    let now: Date
    let tap: () -> Void
    @State private var closedHeight = CGFloat.infinity
    @State private var openHeight = CGFloat.infinity
    @State private var state = Opening.closed

    private enum Opening { case closed, partly, open }

    var body: some View {
        let isOpen = isFront || state != .closed, tail = isFront ? 0 : Pile.tail
        Fold(isOpen: isFront) {
            Button(action: tap) { card.content(false, now).padding(.bottom, tail).contentShape(Rectangle()) }
                .buttonStyle(.plain).opensOnFirstClick().accessibilityHint("Open").padding(.bottom, -tail)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { closedHeight = $0 }
                .shown(!isOpen)
            // Buttons in a button don't work, so an opened card isn't one.
            card.content(true, now)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { openHeight = $0 }
                .shown(isOpen)
        }
        .onGeometryChange(for: Opening.self) { [closedHeight, openHeight] in
            $0.size.height > openHeight - 4 ? .open : $0.size.height > closedHeight + 4 ? .partly : .closed
        } action: { state = $0 }
        // The next card still covers a part of it. The front one may be half off the screen.
        .contentShape(Rectangle()).onTapGesture { if isFront || state == .partly { tap() } }.opensOnFirstClick()
        .mask { RoundedRectangle(cornerRadius: Theme.Radius.dock, style: .continuous).padding(.bottom, -tail) }
        .boardCard(card.rank, tail: tail)
        .inPile(closedHeight: isFront ? 0 : closedHeight, isDimmed: card.rank != .needsYou && card.rank != .past)
        .transition(.opacity)
    }
}

/// Further up on the screen, a card is further back in the pile: a little smaller and darker. It comes nearer as the pile
/// scrolls, and as it opens.
private struct InPile: ViewModifier {
    let closedHeight: CGFloat
    let isDimmed: Bool

    func body(content: Content) -> some View {
        content.visualEffect { [closedHeight, isDimmed] card, place in
            let depth = Self.depth(place, closedHeight)
            return card.scaleEffect(1 - 0.07 * depth, anchor: .top).brightness(isDimmed ? -0.08 * depth : 0)
        }
    }

    nonisolated private static func depth(_ place: GeometryProxy, _ closedHeight: CGFloat) -> CGFloat {
        let height = max(place.bounds(of: .scrollView)?.height ?? 0, 1) * 0.85
        let open = min(max((place.size.height - closedHeight) / 80, 0), 1)
        return min(max(1 - place.frame(in: .scrollView).maxY / height, 0), 1) * (1 - open)
    }
}

private extension View {
    func inPile(closedHeight: CGFloat = .infinity, isDimmed: Bool = true) -> some View {
        modifier(InPile(closedHeight: closedHeight, isDimmed: isDimmed))
    }

    /// One of a card's two contents. Both are always there, because the pile has to know their heights.
    func shown(_ isShown: Bool) -> some View {
        opacity(isShown ? 1 : 0).allowsHitTesting(isShown).accessibilityHidden(!isShown)
            .transformEnvironment(\.swipedCard) { if !isShown { $0 = nil } }
    }
}

/// A card's two contents, closed and open, on top of each other. It's as tall as it's told to be, from the one to the other.
private struct Fold: Layout {
    /// It's always open.
    let isOpen: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let open = heights.max() ?? 0, closed = isOpen ? open : heights.first ?? 0
        return CGSize(width: width, height: min(max(proposal.height ?? closed, closed), open))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for content in subviews { content.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil)) }
    }
}

/// Lays cards on top of each other, the last one in front and whole, as `PilePlan` says. It's as long as it scrolls.
struct Pile: Layout {
    /// Of the screen, and what's covered of it.
    let height: CGFloat, top: CGFloat, bottom: CGFloat
    /// How far the pile's end is below the screen.
    let below: CGFloat
    /// How far a card goes on under the next one: over the gap and a little more than a corner.
    static let tail: CGFloat = 60

    /// Not a card, but the place to scroll to for the card with the same number.
    struct IsStop: LayoutValueKey { static let defaultValue = false }

    private func layOut(_ cards: [LayoutSubview], width: CGFloat) -> PilePlan {
        func heights(_ height: CGFloat) -> [CGFloat] { cards.map { $0.sizeThatFits(ProposedViewSize(width: width, height: height)).height } }
        return PilePlan(closed: heights(0), open: heights(.infinity), space: height - top - bottom)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: height + layOut(subviews.filter { !$0[IsStop.self] }, width: width).length)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cards = subviews.filter { !$0[IsStop.self] }, plan = layOut(cards, width: bounds.width)
        for (card, place) in zip(cards, plan.places(below: below)) {
            card.place(at: CGPoint(x: bounds.minX, y: bounds.minY + top + place.lowerBound),
                       proposal: ProposedViewSize(width: bounds.width, height: place.upperBound - place.lowerBound))
        }
        for (i, stop) in subviews.filter({ $0[IsStop.self] }).enumerated() where i < cards.count {
            stop.place(at: CGPoint(x: bounds.minX, y: bounds.minY + plan.length - plan.stop(i)), proposal: .unspecified)
        }
    }
}

/// Where the cards of a pile lie, the last one in front. It's a pile while its end is on the screen. From there on the cards
/// open one after the other as it scrolls, the next behind the front first, so at the other end all are open. The one that
/// opens is further up on the screen the further it's scrolled, and those above it hardly move. It's fully open before its
/// lower end leaves the screen.
struct PilePlan {
    private static let gaps: ClosedRange<CGFloat> = 10...26
    private let closed: [CGFloat], open: [CGFloat], space: CGFloat, gap: CGFloat
    /// How far it scrolls.
    let length: CGFloat
    /// How much more than the space all of the opened cards need.
    private let excess: CGFloat
    /// The parts of the way on which each card opens.
    private var ways: [ClosedRange<CGFloat>]

    /// The cards' heights, and the space on the screen. Free height goes between the closed cards first, and then above.
    init(closed: [CGFloat], open: [CGFloat], space: CGFloat) {
        // The front one is always open.
        let closed = closed.dropLast() + open.suffix(1), last = CGFloat(max(open.count - 1, 0))
        let height = closed.reduce(0, +), openHeight = open.reduce(0, +)
        let gap = last > 0 ? min(max((space - height) / last, Self.gaps.lowerBound), Self.gaps.upperBound) : 0
        let excess = max(openHeight + gap * last - space, 0)
        ways = Array(repeating: 0...1, count: open.count)
        var end: CGFloat = 0, inFront = open.last ?? 0, behind: CGFloat = 0
        for i in open.indices.dropLast().reversed() {
            behind += open[i]
            inFront += gap
            let start = end
            // In step with the way, but no later than when its lower end leaves the screen.
            let inStep = behind / max(openHeight - (open.last ?? 0), 1), leaves = excess > 0 ? inFront / excess : 1
            end = max(min(inStep, leaves, 1), start)
            ways[i] = start...end
            inFront += open[i]
        }
        (self.closed, self.open, self.space, self.gap, self.excess) = (Array(closed), open, space, gap, excess)
        length = openHeight - height + max(height + gap * last - space, 0)
    }

    /// From where to where each card goes, from the upper end of the space when the pile is scrolled all the way up.
    func places(below: CGFloat) -> [ClosedRange<CGFloat>] {
        let below = min(max(below, 0), length), way = length > 0 ? below / length : 0
        var places = ways, y = space + length - below + way * excess
        for i in ways.indices.reversed() {
            let part = ways[i].upperBound > ways[i].lowerBound ? (way - ways[i].lowerBound) / (ways[i].upperBound - ways[i].lowerBound) : way > 0 ? 1 : 0
            let height = closed[i] + (open[i] - closed[i]) * min(max(part, 0), 1)
            places[i] = y - height...y
            y -= height + gap
        }
        return places
    }

    /// How far the end is below the screen when a card has just opened. Of one that's taller than the space, the upper end shows.
    func stop(_ i: Int) -> CGFloat {
        guard i < open.count - 1 else { return 0 }
        let above = open[i...].reduce(0, +) + gap * CGFloat(open.count - 1 - i) - space
        return length * min(max(ways[i].upperBound, excess > 0 ? above / excess : 0), 1)
    }
}
