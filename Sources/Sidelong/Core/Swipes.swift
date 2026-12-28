import SwiftUI
import AppKit

/// Takes back what the user just did.
typealias Undo = @MainActor () -> Void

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

/// Swiping cards, and rows on them, to the right: with a finger or the mouse, and with two fingers on a trackpad. There's one
/// gesture for the whole pile, which looks up what lies under it, because a gesture on each would take the taps of those on it.
@MainActor
final class Swipes: ObservableObject {
    /// Something that can be swiped.
    @MainActor
    final class Target {
        fileprivate(set) var frame = CGRect.zero
        fileprivate var clear: (@MainActor () -> Undo?)?
        fileprivate var move: @MainActor (CGFloat) -> Void = { _ in }
        fileprivate var end: @MainActor (_ x: CGFloat, _ end: CGFloat) -> Void = { _, _ in }
        /// A part of a card, and which one. None while the card doesn't show it.
        fileprivate var isRow = false
        fileprivate weak var card: Target?
        /// It's on its way out. Until it's gone, it still has its place.
        fileprivate(set) var isLeaving = false

        init(frame: CGRect = .zero, isRow: Bool = false, card: Target? = nil, clear: (@MainActor () -> Undo?)? = nil) {
            (self.frame, self.isRow, self.card, self.clear) = (frame, isRow, card, clear)
        }
    }

    /// The coordinates of the frames: the dashboard's, before it's scaled.
    nonisolated static let space = "swipes"

    /// Gets the way back after something was cleared.
    var didClear: @MainActor (@escaping Undo) -> Void = { _ in }
    /// The user moves something, so the pile is in use.
    var touched: @MainActor () -> Void = {}
    /// Between the buttons at the top and the dock, which lie over the pile.
    var area: ClosedRange<CGFloat> = 0...0
    /// How large the dashboard is drawn.
    var scale: CGFloat = 1
    /// Lies over the whole dashboard, to find the pointer.
    weak var anchor: NSView?
    /// Lies in the pile, to find what that scrolls in, which is this high.
    weak var pile: NSView?
    var pileHeight: CGFloat = 0

    private var targets: [ObjectIdentifier: Target] = [:]
    private var target: Target?
    private var tracker = SwipeTracker.finger
    /// Where the finger went down, and how far it has gone since.
    private var dragStart: CGPoint?
    private var dragged = CGSize.zero
    private var monitor: Any?
    /// Events of a trackpad that don't tell yet which way they go.
    private var held: [NSEvent] = []
    /// Ends a swipe of a device that doesn't say when it ends.
    private var ending: Task<Void, Never>?
    private var lastEvent: TimeInterval = 0

    fileprivate func add(_ t: Target) { targets[ObjectIdentifier(t)] = t }

    fileprivate func remove(_ t: Target) {
        targets[ObjectIdentifier(t)] = nil
        if target === t { target = nil }
        (t.move, t.end) = ({ _ in }, { _, _ in })
    }

    /// Clears something and remembers the way back. There's none if nothing was left to clear.
    fileprivate func clear(_ action: @MainActor () -> Undo?) {
        touched()
        withAnimation(.snappy) { if let undo = action() { didClear(undo) } }
    }

    /// What a swipe does, for a button on the card.
    func clear(_ t: Target?) {
        guard let t, !t.isLeaving, let action = t.clear else { return }
        leave(t)
        clear(action)
    }

    /// Nothing hits it anymore. One that stays after all has something else to say by then.
    fileprivate func leave(_ t: Target) {
        t.isLeaving = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            t.isLeaving = false
        }
    }

    /// The row there, if the card has one that can go, or else the card. A row can reach further than what its card shows of it.
    static func hit(_ all: [Target], at point: CGPoint) -> Target? {
        let there = all.filter { $0.frame.contains(point) }
        guard let card = there.first(where: { !$0.isRow && !$0.isLeaving }) else { return nil }
        let rows = there.filter { $0.isRow && $0.card === card && $0.clear != nil }
        // Until the next row is in the place of one that leaves, the whole card isn't meant either.
        return rows.isEmpty ? card : rows.first { !$0.isLeaving }
    }

    private func find(at point: CGPoint) -> Target? { area.contains(point.y) ? Self.hit(Array(targets.values), at: point) : nil }

    // MARK: A finger or the mouse

    /// Up and down it scrolls the pile, which macOS doesn't do for a mouse. To macOS, a touchscreen is one.
    func drag(_ d: DragGesture.Value) {
        if d.startLocation != dragStart {
            cancel()
            (dragStart, dragged, tracker) = (d.startLocation, .zero, .finger)
            target = find(at: d.startLocation)
            stopRolling()
        }
        let step = CGSize(width: d.translation.width - dragged.width, height: d.translation.height - dragged.height)
        dragged = d.translation
        tracker.move(step.width, step.height, at: d.time.timeIntervalSinceReferenceDate)
        switch tracker.way {
        case .across: target?.move(tracker.x)
        case .along: scroll(by: step.height)
        case .open: break
        }
        touched()
    }

    func endDrag(_ d: DragGesture.Value) {
        guard dragStart != nil else { return }
        dragStart = nil
        let end = tracker.end(at: d.time.timeIntervalSinceReferenceDate)
        switch tracker.way {
        case .across: target?.end(tracker.x, end.x)
        // It rolls on further than a card flies.
        case .along: scroll(by: (end.y - tracker.y) * 2, isRolling: true)
        case .open: break
        }
        target = nil
    }

    /// It ended in some way. One that macOS broke off, such as for a menu, only says so here.
    fileprivate func dragStopped() {
        guard dragStart != nil else { return }
        dragStart = nil
        cancel()
    }

    private func scroll(by dy: CGFloat, isRolling: Bool = false) {
        guard let scroller = pile?.enclosingScrollView, let content = scroller.documentView, pileHeight > 0, dy != 0 else { return }
        let clip = scroller.contentView
        // AppKit may count in the points of the screen, which the dashboard's scale changes.
        let step = dy * clip.bounds.height / pileHeight * (content.isFlipped ? -1 : 1)
        let y = min(max(clip.bounds.minY + step, 0), max(content.frame.height - clip.bounds.height, 0))
        guard isRolling else {
            clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
            return scroller.reflectScrolledClipView(clip)
        }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.6
            c.timingFunction = CAMediaTimingFunction(controlPoints: 0.1, 0.8, 0.3, 1)
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
        }
    }

    private func stopRolling() {
        guard let clip = pile?.enclosingScrollView?.contentView else { return }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0
            clip.animator().setBoundsOrigin(clip.bounds.origin)
        }
    }

    // MARK: A trackpad

    /// SwiftUI has no gesture for two fingers, so they're taken from the window's events before the pile scrolls with them.
    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.takes(event) ?? false } ? nil : event
        }
    }

    func stop() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        cancel()
        dragStart = nil
    }

    /// Whether the event belongs to a swipe, so the pile must not see it.
    private func takes(_ event: NSEvent) -> Bool {
        guard let anchor, event.window === anchor.window else { return false }
        // It rolls on after the fingers are gone.
        if event.momentumPhase != [] { return tracker.way == .across && dragStart == nil }
        // A wheel's steps are for scrolling, and fingers that only rest do nothing yet.
        guard event.hasPreciseScrollingDeltas, !event.phase.contains(.mayBegin), dragStart == nil || NSEvent.pressedMouseButtons == 0 else { return false }
        let hasPhase = event.phase != []
        if hasPhase ? event.phase.contains(.began) : event.timestamp - lastEvent > 0.3 {
            cancel()
            dragStart = nil
            tracker = .trackpad
            // SwiftUI's own way to tell what the pointer is over only works while the app is in front.
            let point = anchor.convert(event.locationInWindow, from: nil)
            target = find(at: CGPoint(x: point.x / scale, y: (anchor.isFlipped ? point.y : anchor.bounds.height - point.y) / scale))
        }
        lastEvent = event.timestamp
        guard target != nil else { return false }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            let isMine = tracker.way == .across
            if tracker.way == .open { release() }
            if event.phase.contains(.ended) { finish(at: event.timestamp) } else { cancel() }
            return isMine
        }
        // The card follows the fingers, whichever way the user lets pages scroll.
        let direction: CGFloat = (event.isDirectionInvertedFromDevice ? 1 : -1) / scale
        tracker.move(event.scrollingDeltaX * direction, event.scrollingDeltaY * direction, at: event.timestamp)
        switch tracker.way {
        case .along:
            release()
            target = nil
            return false
        case .open:
            // Without phases, nothing would tell when to give it back.
            guard hasPhase else { return false }
            held.append(event)
            return true
        case .across: break
        }
        held = []
        target?.move(tracker.x)
        touched()
        if !hasPhase {
            ending?.cancel()
            ending = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                if !Task.isCancelled { self?.finish() }
            }
        }
        return true
    }

    /// It's no swipe, so the pile gets what was held back.
    private func release() {
        let events = held
        held = []
        for e in events { e.window?.sendEvent(e) }
    }

    private func finish(at time: TimeInterval = .infinity) {
        if let target, tracker.way == .across { target.end(tracker.x, tracker.end(at: time).x) }
        target = nil
        cancel()
    }

    /// The user didn't let go, so whatever they moved goes back.
    private func cancel() {
        ending?.cancel()
        ending = nil
        held = []
        if tracker.way == .across { target?.end(0, 0) }
        target = nil
    }
}

private struct SwipedCard: EnvironmentKey { static let defaultValue: Swipes.Target? = nil }

extension EnvironmentValues {
    /// The card that something is on, or nil in a part of it that doesn't show.
    var swipedCard: Swipes.Target? {
        get { self[SwipedCard.self] }
        set { self[SwipedCard.self] = newValue }
    }
}

extension View {
    /// Around everything that can be swiped, and that scrolls with it.
    func swipes(_ swipes: Swipes) -> some View { modifier(SwipeGesture(swipes: swipes)) }

    /// Lets the user swipe a card to the right. `clear` takes note of what they know now, and returns the way back. Without it
    /// the card only gives way a little.
    func swipeable(_ name: String, isRow: Bool = false, clear: (@MainActor () -> Undo?)?) -> some View {
        modifier(Swipeable(name: name, isRow: isRow, clear: clear))
    }
}

private struct SwipeGesture: ViewModifier {
    let swipes: Swipes
    @GestureState private var isDragging = false

    func body(content: Content) -> some View {
        // Before the buttons on the cards, which would take the end of a swipe for a tap.
        content.highPriorityGesture(DragGesture(minimumDistance: 14, coordinateSpace: .named(Swipes.space))
            .updating($isDragging) { _, isDragging, _ in isDragging = true }.onChanged(swipes.drag).onEnded(swipes.endDrag))
            // Without this, a swipe while another app is in front would only bring this one there.
            .opensOnFirstClick()
            .onChange(of: isDragging) { _, isDragging in if !isDragging { swipes.dragStopped() } }
    }
}

private struct Swipeable: ViewModifier {
    let name: String
    let isRow: Bool
    let clear: (@MainActor () -> Undo?)?
    @EnvironmentObject private var swipes: Swipes
    @State private var target = Swipes.Target()
    @State private var x: CGFloat = 0
    @Environment(\.swipedCard) private var card
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    func body(content: Content) -> some View {
        // What a card says, and so what clearing it means, changes while it lies there.
        let _ = update()
        let width = max(target.frame.width, 1), way = min(max(x / width, 0), 1)
        content
            .environment(\.swipedCard, isRow ? card : target)
            .opacity(reducesMotion && x > 0 ? 1 - way : 1 - 0.5 * way).offset(x: reducesMotion ? 0 : x)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Swipes.space)) } action: { [target] in target.frame = $0 }
            .onAppear {
                target.move = { x = SwipeTracker.place($0, canLeave: target.clear != nil) }
                target.end = end
                swipes.add(target)
            }
            .onDisappear { swipes.remove(target) }
            .contextMenu { if clear != nil { Button(name) { [target] in swipes.clear(target) } } }
            .accessibilityActions { if clear != nil { Button(name) { [target] in swipes.clear(target) } } }
    }

    private func update() {
        target.clear = clear
        target.isRow = isRow
        target.card = isRow ? card : nil
    }

    private func end(_ x: CGFloat, _ end: CGFloat) {
        let width = max(target.frame.width, 1)
        guard target.clear != nil, SwipeTracker.isAway(x: x, end: end, width: width) else { return withAnimation(.snappy) { self.x = 0 } }
        swipes.leave(target)
        withAnimation(.easeOut(duration: 0.18)) { self.x = width + 2 * Theme.margin } completion: {
            if let clear = target.clear { swipes.clear(clear) }
            // A card that's still there afterwards has something else to say.
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                withAnimation(.snappy) { self.x = 0 }
            }
        }
    }
}

/// Finds the AppKit views behind the pile.
struct SwipeAnchor: NSViewRepresentable {
    enum Role { case dashboard, pile }
    let role: Role
    let swipes: Swipes

    func makeNSView(context: Context) -> Anchor { Anchor(role: role, swipes: swipes) }
    func updateNSView(_ v: Anchor, context: Context) {}

    final class Anchor: NSView {
        private let role: Role
        private let swipes: Swipes

        init(role: Role, swipes: Swipes) {
            (self.role, self.swipes) = (role, swipes)
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            switch role {
            case .dashboard: swipes.anchor = self
            case .pile: swipes.pile = self
            }
        }
    }
}
