import SwiftUI
import Combine

/// The dashboard's cards as a pile, which scrolls. What needs the user lies in front, at the bottom of the screen where
/// it's easiest to reach, and opened. Behind it is what's finished, then who works, then limits and usage. From there on up
/// is what's over: today's other agents, then a card for each day before. Scrolling draws one card after the other out of
/// the pile, and each opens on its way down (`PilePlan`). Scrolled back, they're a pile again. A card also opens while the
/// pointer is on it (`PileHover`). A tap on a card scrolls to where it's open. Once the user has dealt with the front card, the
/// next one is in front.
struct StackView: View {
    /// What covers its upper and lower end, behind which the cards scroll.
    let top: CGFloat, bottom: CGFloat
    let height: CGFloat
    let isReady: Bool
    /// Setups, which go above the pile. They get as much of its height as they need.
    let banners: [(id: String, view: AnyView)]
    /// How far the pointer is from the upper end, whenever it moves, or nil when it's not here.
    let pointer: PassthroughSubject<CGFloat?, Never>
    @EnvironmentObject var modules: ModuleRegistry
    @State private var place = PilePlace()
    @State private var hover = PileHover()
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
        .onReceive(pointer) { y in hover.move(to: y.flatMap { $0 > max(banner, top) && $0 < height - bottom ? $0 - banner : nil }) }
    }

    private func pile(height: CGFloat, top: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            // While the first readings come in, there would be more past than there is.
            let cards = isReady ? modules.enabled.flatMap(\.cards) : [], lanes = isReady ? WorkLog.lanes(of: modules.enabled.map(\.work), now: ctx.date) : []
            pile(BoardCard.pile(cards + BoardCard.past(lanes, shown: Set(cards.compactMap(\.lane)), now: ctx.date)),
                 lanes: Dictionary(lanes.map { ($0.id, $0) }) { first, _ in first }, height: height, top: top, now: ctx.date)
        }
    }

    private func pile(_ cards: [BoardCard], lanes: [String: WorkLane], height: CGFloat, top: CGFloat, now: Date) -> some View {
        let front = cards.last, needsYou = cards.filter { $0.rank == .needsYou }.count
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ScrolledPile(height: height, top: top, bottom: bottom, cards: cards.map(\.id), hover: hover) {
                        if isReady {
                            ForEach(cards) { card in
                                let isFront = card.id == front?.id
                                PileCard(card: card, lane: card.lane.flatMap { lanes[$0] }, isFront: isFront, now: now, hover: hover) {
                                    place.touches += 1
                                    hover.rest()
                                    withAnimation(.snappy) { scroll.scrollTo(Self.stop(card.id), anchor: .top) }
                                }
                                // By then the dock covers its buttons.
                                .onGeometryChange(for: Bool?.self) {
                                    isFront ? $0.frame(in: .scrollView).maxY - (height - bottom) > min($0.size.height / 2, 100) : nil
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
                .onGeometryChange(for: PilePlace.Spot.self) {
                    .init(below: max($0.frame(in: .scrollView).maxY - height, 0), length: $0.size.height)
                } action: {
                    hover.scroll(to: $0.below, length: $0.length)
                    if place.move(to: $0) { stayAtEnd(scroll) }
                }
            }
            .onChange(of: cards.map(\.id), initial: true) { hover.cards = $1 }
            .simultaneousGesture(TapGesture().onEnded { place.touches += 1 })
            // Touchscreen: scrolling is by swipe, so the scroll bar only takes width.
            .scrollIndicators(.never)
            // The pile's front is at the bottom.
            .defaultScrollAnchor(.bottom)
            .overlay { if isReady, cards.isEmpty { NothingCard("Nothing to show").padding(.horizontal, Theme.dockMargin) } }
            .overlay(alignment: .bottomTrailing) {
                BackToNow(place: place, hover: hover, needsYou: needsYou) {
                    hover.rest()
                    withAnimation(.snappy) { scroll.scrollTo(Self.end, anchor: .bottom) }
                }
                    .padding(.trailing, Theme.margin).padding(.bottom, bottom)
            }
        }
    }

    private static let end = "end of the pile"

    /// Where a card is open.
    private static func stop(_ id: String) -> String { "stop|\(id)" }

    /// A pile that lay at its end stays there when its cards change. SwiftUI sees to that, but can miss by a few points when
    /// several things change at once.
    private func stayAtEnd(_ scroll: ScrollViewProxy) {
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard place.isNearlyAtEnd else { return }
            withAnimation(.snappy) { scroll.scrollTo(Self.end, anchor: .bottom) }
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
        var length: CGFloat = 0
    }

    /// The front card is off the screen, or most of it.
    @Published var isFrontHidden = false
    @Published private(set) var isAtEnd = true
    /// A card that just left the front may still have said that it's hidden.
    var isAway: Bool { isFrontHidden && !isAtEnd }
    /// Goes up whenever the user scrolls or taps.
    @Published var touches = 0
    private var spot = Spot()

    var isNearlyAtEnd: Bool { (1..<40).contains(spot.below) }

    /// Whether the pile's length changed while it lay at its end.
    func move(to new: Spot) -> Bool {
        let old = spot
        spot = new
        // The end also moves when the cards change.
        if Int(new.below / Self.step) != Int(old.below / Self.step), new.length == old.length { touches += 1 }
        let isAtEnd = new.below < 1
        if self.isAtEnd != isAtEnd { self.isAtEnd = isAtEnd }
        return new.length != old.length && old.below < 1
    }
}

/// The way back from the past, at the lower right. It's yellow when something down there needs the user. After a few
/// minutes the pile goes back by itself, and a card under a pointer that was left there closes, because the dashboard is there
/// to show what's going on now.
private struct BackToNow: View {
    @ObservedObject var place: PilePlace
    @ObservedObject var hover: PileHover
    let needsYou: Int
    let action: () -> Void
    @Environment(\.isOnGlass) private var isOnGlass

    private struct Look: Equatable { let touches: Int, card: PileHover.Card? }

    var body: some View {
        let look = place.isAtEnd && hover.card == nil ? nil : Look(touches: place.touches, card: hover.card)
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
        .task(id: look) {
            guard look != nil else { return }
            var left: TimeInterval = 180
            while left > 0 {
                try? await Task.sleep(for: .seconds(left))
                if Task.isCancelled { return }
                left = 180 - Date().timeIntervalSince(hover.moved)
            }
            action()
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
            // It lies over cards, which mustn't show through it.
            arrow.frame(width: 54, height: 54).glass(in: Circle(), isButton: true).background { if isOnGlass { Circle().fill(Theme.Card.plain.solid) } }.contentShape(Circle())
        }
    }
}

/// The pile, how far it's scrolled, and the card under the pointer. A view of its own, so that neither makes all the cards anew.
private struct ScrolledPile<Content: View>: View {
    let height: CGFloat, top: CGFloat, bottom: CGFloat
    let cards: [String]
    @ObservedObject var hover: PileHover
    @ViewBuilder let content: Content
    @State private var below: CGFloat = 0

    var body: some View {
        let hovered = hover.card.flatMap { card in
            cards.firstIndex(of: card.id).map { PilePlan.Hovered(card: $0, pointer: card.pointer - top, height: card.height) }
        }
        Pile(height: height, top: top, bottom: bottom, below: below, hovered: hovered) { content }
            .onGeometryChange(for: CGFloat.self) { [height] in $0.frame(in: .scrollView).maxY - height } action: { below = $0 }
    }
}

/// A card of the pile, as tall as the pile lets it be. What it shows when it's open comes out from under the next card.
private struct PileCard: View {
    let card: BoardCard
    let lane: WorkLane?
    let isFront: Bool
    let now: Date
    let hover: PileHover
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
            VStack(alignment: .leading, spacing: 0) {
                card.content(true, now)
                if card.rank != .needsYou, let lane { earlier(lane) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                openHeight = $0
                hover.heights[card.id] = $0
            }
            .shown(isOpen)
        }
        .onGeometryChange(for: Opening.self) { [closedHeight, openHeight] in
            $0.size.height > openHeight - 4 ? .open : $0.size.height > closedHeight + 4 ? .partly : .closed
        } action: { new in
            // It shrinks for a moment, and shouldn't be empty meanwhile.
            withAnimation(new == .closed ? .snappy : nil) { state = new }
        }
        // The next card still covers a part of it. The front one may be half off the screen.
        .contentShape(Rectangle()).onTapGesture { if isFront || state == .partly || hover.isOpen(card.id) { tap() } }.opensOnFirstClick()
        .mask { RoundedRectangle(cornerRadius: Theme.Radius.dock, style: .continuous).padding(.bottom, -tail) }
        .boardCard(card.rank, tail: tail)
        .inPile(closedHeight: isFront ? 0 : closedHeight, isDimmed: card.rank != .needsYou && card.rank != .past)
        .onGeometryChange(for: ClosedRange<CGFloat>.self) {
            let place = $0.frame(in: .scrollView)
            return place.minY...max(place.minY, place.maxY)
        } action: { hover.places[card.id] = $0 }
        .transition(.opacity)
    }

    /// What the agent did before. The card itself already tells of a single piece, and what the agent said last.
    @ViewBuilder private func earlier(_ lane: WorkLane) -> some View {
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

/// Further up on the screen, a card is further back in the pile: a little smaller and darker. It comes nearer as the pile
/// scrolls, and as it opens.
private struct InPile: ViewModifier {
    let closedHeight: CGFloat
    let isDimmed: Bool
    @Environment(\.isOnGlass) private var isOnGlass

    func body(content: Content) -> some View {
        let closedHeight = closedHeight, isDimmed = isDimmed
        if isOnGlass {
            // Not darker: with a filter, a see-through card would no longer hide the ones behind it.
            content.visualEffect { card, place in card.scaleEffect(1 - 0.07 * Self.depth(place, closedHeight), anchor: .top) }
        } else {
            content.visualEffect { card, place in
                let depth = Self.depth(place, closedHeight)
                return card.scaleEffect(1 - 0.07 * depth, anchor: .top).brightness(isDimmed ? -0.08 * depth : 0)
            }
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
    let hovered: PilePlan.Hovered?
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
        for (card, place) in zip(cards, plan.places(below: below, hovered: hovered)) {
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
    /// How far inside a card the pointer is at least.
    private static let edge: CGFloat = 8
    /// What's seen of the card behind the one under the pointer, and how much that one opens at least.
    private static let name: CGFloat = 40, least: CGFloat = 140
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

    /// A card under the pointer, and where on the screen that is, from the upper end of the space. The height is the card's when
    /// it opened: what makes it longer after that goes to its lower end, so that what the user reads or clicked stays there.
    struct Hovered: Equatable { let card: Int, pointer: CGFloat, height: CGFloat }

    /// As `places(below:)`, but the card under the pointer opens too, as far as there's room: the front card stays where it is, and
    /// of the one behind, its name can be seen, so that the pointer can go on to them. It opens upward, and if that isn't
    /// enough, the cards in front of it move down, behind the front one. Only where there's hardly any room does the front one
    /// move too. The pointer is always on the card, so it doesn't matter which one was open before.
    func places(below: CGFloat, hovered: Hovered?) -> [ClosedRange<CGFloat>] {
        var places = self.places(below: below)
        guard let hovered, let front = places.last, places.indices.dropLast().contains(hovered.card) else { return places }
        let i = hovered.card, old = places[i], oldHeight = old.upperBound - old.lowerBound
        let up = length - min(max(below, 0), length), pointer = up + hovered.pointer
        // The cards between it and the front one go behind that one. What doesn't fit there still needs its place.
        let inFront = places.indices.dropFirst(i + 1).dropLast(), hidden = inFront.map { closed[$0] + gap }.max() ?? 0
        let behindFront = max(front.upperBound - Pile.tail, front.lowerBound - gap)
        var start = old.lowerBound, height = oldHeight
        if oldHeight > open[i] - 1 {
            // It's open anyway, and its upper end may be above the screen.
            if pointer > old.upperBound { start = pointer + Self.edge - height } else if pointer < start { start = pointer - Self.edge }
        } else {
            let top = up + (i > 0 ? Self.name + gap : 0)
            let end = min(front.lowerBound - gap, up + space, inFront.isEmpty ? .infinity : behindFront - hidden)
            height = min(hovered.height, max(end - top, oldHeight + Self.least))
            start = (pointer > old.upperBound ? pointer + Self.edge : old.upperBound) - height
            start = max(start, min(top, pointer - Self.edge), up)
            if pointer < start { start = max(pointer - Self.edge, up) }
            height = min(open[i], max(height, end - start))
        }
        places[i] = start...start + height
        for j in 0..<i { places[j] = places[j].lowerBound + start - old.lowerBound...places[j].upperBound + start - old.lowerBound }

        var y = start + height + gap
        let down = max(y - front.lowerBound, inFront.isEmpty ? 0 : y - gap + hidden - behindFront, 0), end = behindFront + down
        places[places.count - 1] = front.lowerBound + down...front.upperBound + down
        // Room comes from a card that was open and pushed this one up. As far as it's needed, those in front stay open.
        let heights = inFront.map { places[$0].upperBound - places[$0].lowerBound }
        var room = max(places[i + 1].lowerBound - y, 0)
        y += max(room - zip(inFront, heights).reduce(0) { $0 + open[$1.0] - $1.1 }, 0)
        for (j, height) in zip(inFront, heights) {
            let more = min(room, open[j] - height), height = min(height + more, max(end - y, closed[j])), start = min(y, end - height)
            places[j] = start...start + height
            y += height + gap
            room -= more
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
