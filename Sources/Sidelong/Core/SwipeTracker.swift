import Foundation

/// Tells a swipe across a card from one along the pile, and whether it takes the card away.
struct SwipeTracker {
    enum Way { case open, across, along }
    private(set) var way = Way.open
    /// How far it went to the right, and down.
    private(set) var x: CGFloat = 0, y: CGFloat = 0
    /// In points per second.
    private var speed = CGSize.zero
    private var last: TimeInterval?
    /// So far it could still become either.
    private let start: CGFloat

    /// A finger wobbles before it moves. Two fingers on a trackpad have to be told apart at once, because the pile scrolls with them.
    static let finger = SwipeTracker(start: 14), trackpad = SwipeTracker(start: 2)

    private init(start: CGFloat) { self.start = start }

    mutating func move(_ dx: CGFloat, _ dy: CGFloat, at time: TimeInterval) {
        x += dx
        y += dy
        if way == .open, max(abs(x), abs(y)) >= start { way = abs(x) > abs(y) * 1.5 ? .across : .along }
        if let last, time > last {
            let step = CGFloat(time - last)
            speed = CGSize(width: speed.width * 0.4 + dx / step * 0.6, height: speed.height * 0.4 + dy / step * 0.6)
        }
        last = time
    }

    /// Where it rolls on to when it's let go now.
    func end(at time: TimeInterval) -> CGPoint {
        // One that came to rest first goes nowhere.
        guard let last, time - last < 0.1 else { return CGPoint(x: x, y: y) }
        return CGPoint(x: x + speed.width * 0.2, y: y + speed.height * 0.2)
    }

    /// Pulled half off, or thrown.
    static func isAway(x: CGFloat, end: CGFloat, width: CGFloat) -> Bool { x > width * 0.45 && end > width * 0.3 || x > 30 && end > width * 0.6 }

    /// A card that can't leave gives way a little, and so does any card to the left.
    static func place(_ x: CGFloat, canLeave: Bool) -> CGFloat { canLeave && x > 0 ? x : x / (1 + abs(x) / 50) }
}
