import SwiftUI

/// A card of the pile, as tall as the pile lets it be. What it shows when it's open comes out from under the next card.
struct PileCard: View {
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
        // In a setup, taller than the screen, the user may have scrolled to what's next to do.
        .contentShape(Rectangle()).onTapGesture { if isFront ? card.rank != .setup : state == .partly { tap() } }.opensOnFirstClick()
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

extension View {
    func inPile(closedHeight: CGFloat = .infinity, isDimmed: Bool = true) -> some View {
        modifier(InPile(closedHeight: closedHeight, isDimmed: isDimmed))
    }
}

private extension View {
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
