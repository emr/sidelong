import SwiftUI

/// The dashboard as a pile of cards. What needs the user lies in front, at the bottom of the screen where it's easiest to
/// reach, and opened. Behind it is what's finished, then who works, then limits and usage. A tap opens another card in its
/// place, and a second one closes it. Once the user has dealt with the front card, the next one is in front.
struct StackView: View {
    /// What it fills, unless there are more cards than fit.
    let height: CGFloat
    let isReady: Bool
    @EnvironmentObject var modules: ModuleRegistry
    @State private var opened: String?

    var body: some View {
        if isReady {
            TimelineView(.periodic(from: .now, by: 30)) { ctx in pile(BoardCard.pile(modules.enabled.flatMap(\.cards)), now: ctx.date) }
        } else {
            Pile(height: height) {
                ForEach(0..<7, id: \.self) { i in Color.clear.frame(height: 64).boardCard(.facts, depth: 1 - Double(i) / 6) }
            }
            .accessibilityElement().accessibilityLabel("Loading")
        }
    }

    private func pile(_ cards: [BoardCard], now: Date) -> some View {
        let front = cards.last, open = cards.contains { $0.id == opened } ? opened : front?.id
        return Pile(height: height) {
            ForEach(Array(cards.enumerated()), id: \.element.id) { i, card in
                PileCard(card: card, isOpen: card.id == open, depth: Double(cards.count - 1 - i) / Double(max(cards.count - 1, 1)), now: now) {
                    withAnimation(.snappy) { opened = card.id == open ? nil : card.id }
                }
            }
        }
        .animation(.snappy, value: cards.map(\.id))
        // A new question goes before whatever is being looked at.
        .onChange(of: front?.rank == .needsYou ? front?.id : nil) { _, new in if new != nil { opened = nil } }
    }
}

private struct PileCard: View {
    let card: BoardCard
    let isOpen: Bool
    let depth: Double
    let now: Date
    let tap: () -> Void

    var body: some View {
        Group {
            // Buttons in a button don't work, so an opened card isn't one.
            if isOpen {
                card.content(true, now).boardCard(card.rank, depth: depth).onTapGesture(perform: tap)
            } else {
                Button(action: tap) { card.content(false, now).boardCard(card.rank, depth: depth) }
                    .buttonStyle(.plain).opensOnFirstClick().accessibilityHint("Open")
            }
        }
        .transition(.opacity)
    }
}

/// Lays cards on top of each other, the last one in front and whole. Of the others, the content stays visible: they're
/// longer than it by what the next one covers. Free height goes between them first, and then above.
struct Pile: Layout {
    let height: CGFloat
    /// A little more than a card's corner.
    static let overlap: CGFloat = 34
    private static let mostGap: CGFloat = 26, mostInset: CGFloat = 18

    /// The cards' frames, from their heights at the width they'll get.
    static func frames(_ heights: [CGFloat], width: CGFloat, height: CGFloat) -> [CGRect] {
        let last = heights.count - 1
        guard last >= 0 else { return [] }
        let free = max(height - heights.reduce(0, +), 0), gap = last > 0 ? min(free / CGFloat(last), mostGap) : 0
        var y = max(free - gap * CGFloat(last), 0)
        return heights.enumerated().map { i, h in
            let side = inset(i, of: heights.count), isFront = i == last
            defer { y += h + gap }
            return CGRect(x: side, y: y, width: width - 2 * side, height: h + (isFront ? 0 : gap + overlap))
        }
    }

    private static func inset(_ i: Int, of count: Int) -> CGFloat {
        mostInset * CGFloat(count - 1 - i) / CGFloat(max(count - 1, 6))
    }

    private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        Self.frames(subviews.indices.map { i in
            subviews[i].sizeThatFits(ProposedViewSize(width: width - 2 * Self.inset(i, of: subviews.count), height: nil)).height
        }, width: width, height: height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: max(frames(subviews, width: width).last?.maxY ?? 0, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (card, frame) in zip(subviews, frames(subviews, width: bounds.width)) {
            card.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
