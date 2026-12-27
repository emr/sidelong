import SwiftUI

/// Something a module knows, as a card for the dashboard's pile. The card that matters most lies in front, at the bottom of
/// the screen.
struct BoardCard: Identifiable {
    /// From the back of the pile to the front.
    enum Rank: Int { case past, rare, facts, working, later, warning, finished, needsYou }

    let id: String
    let rank: Rank
    /// Within a rank the latest lies in front. Of the cards that need the user, it's the one that has waited longest.
    var since: Date? = nil
    /// The agent's lane in the module's `work`, whose history the card shows when it's opened.
    var lane: String? = nil
    /// What it shows with others on top of it, which is its first lines, or opened. It brings its own padding.
    let content: @MainActor (_ isOpen: Bool, _ now: Date) -> AnyView

    /// From the back to the front. Of the facts, those listed first lie nearest.
    static func pile(_ cards: [BoardCard]) -> [BoardCard] {
        cards.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if x.rank != y.rank { return x.rank.rawValue < y.rank.rawValue }
            let (since, other) = (x.since ?? .distantPast, y.since ?? .distantPast)
            if since != other { return x.rank == .needsYou ? since > other : since < other }
            return a.offset > b.offset
        }.map(\.element)
    }
}

extension View {
    /// The card around a `BoardCard`'s content. Its `tail` goes on below it, under the card in front of it.
    func boardCard(_ rank: BoardCard.Rank, tail: CGFloat = 0) -> some View { modifier(CardShape(rank: rank, tail: tail)) }
}

private extension BoardCard.Rank {
    var card: Theme.Card {
        switch self {
        case .past: .past
        case .rare, .needsYou: .plain       // the latter is yellow
        case .facts: .usage
        case .working: .working
        case .later: .seen
        case .warning: .warning
        case .finished: .finished
        }
    }
}

private struct CardShape: ViewModifier {
    let rank: BoardCard.Rank
    let tail: CGFloat
    @Environment(\.isOnGlass) private var isOnGlass

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.dock, style: .continuous), needsYou = rank == .needsYou
        content.foregroundStyle(needsYou ? Theme.attentionInk : Theme.ink)
            .frame(maxWidth: .infinity, alignment: .top)
            .background {
                ZStack {
                    shape.fill(needsYou ? Theme.attention : rank.card.solid).shadow(color: .black.opacity(rank == .past ? 0 : 0.18), radius: 7, y: -2)
                    if isOnGlass, !needsYou {
                        // A see-through card shows the glass, but not the cards behind it.
                        shape.fill(.black).blendMode(.destinationOut)
                        shape.fill(rank.card.onGlass)
                    }
                    shape.strokeBorder(needsYou ? Theme.attentionInk.opacity(0.18) : isOnGlass ? Theme.ink.opacity(0.08) : Theme.rule, lineWidth: 1)
                }
                .padding(.bottom, -tail)
            }
            .contentShape(shape)
    }
}

/// The large buttons of an opened card.
struct CardButtonStyle: ButtonStyle {
    /// The one of them that does what the card is about.
    var isMain = false
    var isOnAttention = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold)).lineLimit(1)
            .foregroundStyle(isOnAttention ? (isMain ? Theme.attention : Theme.attentionInk) : isMain ? Theme.selectedInk : Theme.ink)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Capsule().fill(isOnAttention ? Theme.attentionInk.opacity(isMain ? 1 : 0.14) : isMain ? Theme.selected : Theme.control))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

/// A number of a `TotalsCard`, with its name.
struct Total { let title: String, value: String }

/// A card with what was used today and the days before it as bars. Opened, it has more totals, and rows.
struct TotalsCard<Rows: View>: View {
    let today: Total
    let days: [DayBar]
    let others: [Total]
    let isOpen: Bool
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 18) {
                number(today, size: 32)
                DayBars(days: days).frame(height: 64)
            }
            if isOpen {
                HStack(spacing: 28) { ForEach(others, id: \.title) { number($0, size: 18) } }
                VStack(spacing: 4) { rows }
            }
        }
        .padding(18)
    }

    private func number(_ n: Total, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(n.title).font(.board).foregroundStyle(Theme.secondary)
            Text(n.value).font(.system(size: size, weight: .bold)).monospacedDigit()
        }
        .lineLimit(1).fixedSize()
    }
}

/// A name and its number, on a bar as long as its share of the largest.
struct ShareRow: View {
    let name: String
    /// Its color in the chart above.
    var color: Color? = nil
    var icon: AnyView? = nil
    let text: String
    let value: Double
    /// What the longest bar stands for.
    let most: Double
    var height: CGFloat = 34
    var bar = Theme.dataTrack

    var body: some View {
        HStack(spacing: 8) {
            if let color { Circle().fill(color).frame(width: 8, height: 8) }
            Text(name).truncationMode(.middle)
            icon
            Spacer(minLength: 4)
            Text(text).monospacedDigit().fixedSize()
        }
        .font(.system(size: 14)).lineLimit(1).padding(.horizontal, 10).frame(minHeight: height)
        .background(alignment: .leading) {
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(bar)
                    .frame(width: max(g.size.width * value / max(most, .leastNonzeroMagnitude), 2))
            }
        }
    }
}
