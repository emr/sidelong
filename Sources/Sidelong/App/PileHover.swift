import SwiftUI
import AppKit

/// Which card of the pile is open because the pointer rests on it. It closes when the pointer leaves it, and when the pile
/// scrolls, because then that opens the cards. After that, the pointer has to move first.
@MainActor
final class PileHover: ObservableObject {
    struct Card: Equatable {
        let id: String
        /// Where the pointer was on the screen when the card opened, how tall it opened, and whether it was open already.
        let pointer: CGFloat, height: CGFloat, wasOpen: Bool
    }

    /// A pointer that only passes by opens nothing, and one that just slips off a card doesn't close it.
    private static let opens = Duration.milliseconds(150), closes = Duration.milliseconds(300)
    /// A wheel or a finger moves the pointer a little, too.
    private static let still: CGFloat = 6

    @Published private(set) var card: Card?
    /// From the back to the front. The last one is always open.
    var cards: [String] = [] {
        didSet {
            places = places.filter { cards.contains($0.key) }
            heights = heights.filter { cards.contains($0.key) }
        }
    }
    /// Where the cards are on the screen, and how tall they are when they're open.
    var places: [String: ClosedRange<CGFloat>] = [:]
    var heights: [String: CGFloat] = [:]
    /// When the pointer last moved over the pile.
    private(set) var moved = Date.distantPast
    private var pointer: CGFloat?
    /// Where the pointer was when the pile scrolled.
    private var rested: CGFloat?
    private var next: String?
    /// The cards that are open without the pointer.
    private var openAnyway: Set<String> = []
    /// How far the pile's end was below the screen when the user last scrolled or its length changed, and when it did.
    private var below: CGFloat = 0, length: CGFloat = 0, changed = Date.distantPast
    private(set) var waiting: Task<Void, Never>?
    /// Whether a mouse button or a finger is down, anywhere on the Mac.
    var isPressed: @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }

    /// Whether the card is open for no other reason.
    func isOpen(_ id: String) -> Bool { card?.id == id && card?.wasOpen == false }

    /// The pointer moved to this height of the screen, or off the cards.
    func move(to y: CGFloat?) {
        if y != nil { moved = Date() }
        if let y, let rested, abs(y - rested) < Self.still { return }
        rested = nil
        pointer = y
        let hit = y.flatMap { y in cards.last { places[$0]?.contains(y) == true } }
        // Between two cards it stays as it is.
        let id = hit == nil ? y.flatMap { isBetweenCards($0) ? card?.id : nil } : hit == cards.last ? nil : hit
        guard id != card?.id else { return stopWaiting() }
        guard waiting == nil || id != next else { return }
        stopWaiting()
        next = id
        // The front card may have been moved, and is about to be clicked.
        let time = id != nil ? Self.opens : hit != nil ? .zero : Self.closes
        waiting = Task { [weak self] in
            try? await Task.sleep(for: time)
            // Nothing moves in the middle of a click or a tap. A card that's to close does so afterwards, because the pointer
            // may be gone and not say anything anymore.
            while id == nil, !Task.isCancelled, self?.isPressed() == true { try? await Task.sleep(for: .milliseconds(50)) }
            guard !Task.isCancelled, let self else { return }
            self.waiting = nil
            if id == nil || !self.isPressed() { self.open(id) }
        }
    }

    /// The pile moved. When its cards change, it can miss its end by a few points and goes back there a moment later, which
    /// isn't the user.
    func scroll(to below: CGFloat, length: CGFloat, now: Date = Date()) {
        if abs(length - self.length) > 0.5 { return (self.below, self.length, changed) = (below, length, now) }
        guard abs(below - self.below) > (now.timeIntervalSince(changed) < 1.5 ? 40 : 1) else { return }
        self.below = below
        rest()
    }

    /// The pile scrolls, or is about to.
    func rest() {
        stopWaiting()
        rested = pointer
        open(nil)
    }

    private func stopWaiting() {
        waiting?.cancel()
        waiting = nil
    }

    private func open(_ id: String?) {
        if self.card == nil {
            openAnyway = Set(cards.filter { id in places[id].map { $0.upperBound - $0.lowerBound > (heights[id] ?? .infinity) - 4 } == true })
        }
        var card: Card?
        if let id, let pointer, let height = heights[id] {
            card = Card(id: id, pointer: pointer, height: height, wasOpen: openAnyway.contains(id))
        }
        guard card != self.card else { return }
        withAnimation(.snappy) { self.card = card }
    }

    private func isBetweenCards(_ y: CGFloat) -> Bool {
        places.values.contains { $0.upperBound < y } && places.values.contains { $0.lowerBound > y }
    }
}

/// How far the pointer is from the view's upper end, or nil once it has left, or is over another window on top. SwiftUI's own
/// `onHover` only works while the app is in front, which the dashboard rarely is.
struct PointerReader: NSViewRepresentable {
    let moved: (CGFloat?) -> Void

    func makeNSView(context: Context) -> Reader { Reader() }
    func updateNSView(_ v: Reader, context: Context) { v.moved = moved }

    final class Reader: NSView {
        var moved: (CGFloat?) -> Void = { _ in }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard trackingAreas.isEmpty else { return }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved], owner: self))
        }

        override func mouseMoved(with event: NSEvent) {
            let isOnTop = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window?.windowNumber
            moved(isOnTop ? convert(event.locationInWindow, from: nil).y : nil)
        }

        override func mouseExited(with event: NSEvent) { moved(nil) }
    }
}
