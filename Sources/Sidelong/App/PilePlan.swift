import Foundation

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
