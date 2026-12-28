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
    @EnvironmentObject var modules: ModuleRegistry
    @EnvironmentObject var swipes: Swipes
    @State private var place = PilePlace()

    var body: some View {
        pile()
            .onAppear {
                swipes.touched = { [place] in place.touches += 1 }
                swipes.didClear = { [modules] in modules.cleared.canUndo($0) }
                swipes.start()
            }
            .onDisappear { swipes.stop() }
            .onChange(of: [top, height - bottom, height], initial: true) { _, new in
                (swipes.area, swipes.pileHeight) = (new[0]...max(new[1], new[0]), new[2])
            }
    }

    private func pile() -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            // While the first readings come in, there would be more past than there is.
            let (cards, lanes, hidden) = isReady ? modules.pile(now: ctx.date) : ([], [], 0)
            pile(cards, hidden: hidden, now: ctx.date)
                .environment(\.lanes, Dictionary(lanes.map { ($0.id, $0) }) { first, _ in first })
        }
    }

    private func pile(_ cards: [BoardCard], hidden: Int, now: Date) -> some View {
        let front = cards.last, needsYou = cards.reduce(0) { $0 + ($1.rank == .needsYou ? $1.count : 0) }
        // The button lies between the front card and the dock.
        let dock = bottom, bottom = hidden > 0 ? dock + HiddenButton.space : dock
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
                                    let card = $0.frame(in: .scrollView), end = height - dock
                                    // One that's taller than the screen still fills most of it while the user reads its upper part.
                                    return card.maxY - end > min(card.height / 2, 100) && end - max(card.minY, top) < (end - top) / 2
                                } action: { if let isHidden = $0 { place.front(card.id, isHidden: isHidden) } }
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
                    .overlay(alignment: .bottom) {
                        if hidden > 0 {
                            HiddenButton(count: hidden) {
                                withAnimation(.snappy) { modules.showHidden() }
                                goToEnd(scroll)
                            }
                            .padding(.bottom, dock - HiddenButton.margin).transition(.opacity)
                        }
                    }
                    .animation(.snappy, value: hidden > 0)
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
            // It was opened from the dock, the settings or a card further back.
            .onChange(of: front?.rank == .setup) { _, isSetup in
                if isSetup { goToEnd(scroll) }
            }
            // Touchscreen: scrolling is by swipe, so the scroll bar only takes width.
            .scrollIndicators(.never)
            // The pile's front is at the bottom.
            .defaultScrollAnchor(.bottom)
            .overlay { if isReady, cards.isEmpty { NothingCard("Nothing to show").padding(.horizontal, Theme.dockMargin) } }
            .overlay(alignment: .bottomTrailing) {
                BackToNow(place: place, front: front?.id, needsYou: needsYou) { goToEnd(scroll) }
                    .padding(.trailing, Theme.margin).padding(.bottom, dock)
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

/// Brings back what the user swiped away. It lies at the pile's end, in reach but out of the way of what's there.
private struct HiddenButton: View {
    let count: Int
    let action: () -> Void
    private static let height: CGFloat = 32
    /// How far a finger may miss it.
    static let margin: CGFloat = 6
    /// How much higher the front card ends.
    static let space = height + 10

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "eye.slash")
                Text("\(count) hidden").monospacedDigit()
            }
            .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.secondary).padding(.horizontal, 14).frame(height: Self.height)
            // Solid, because it lies on glass on the side panel.
            .background { Capsule().fill(Theme.Card.plain); Capsule().strokeBorder(Theme.rule, lineWidth: 1) }
            .padding(Self.margin).contentShape(Capsule())
        }
        .buttonStyle(.plain).opensOnFirstClick().accessibilityLabel("Show \(count) hidden")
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

    /// The front card, while it's off the screen, or most of it. One that has just left may still say so too.
    @Published private var hiddenFront: String?
    /// The pile lies at its end, or is on its way there. Only the user scrolls it away from it.
    @Published private(set) var staysAtEnd = true
    /// Goes up whenever the user scrolls or taps.
    @Published var touches = 0
    private var spot = Spot()
    /// When it was sent back to its end. It may still roll the other way for a moment.
    private var returned = Date.distantPast

    var isMissingEnd: Bool { staysAtEnd && spot.below >= 1 }

    func isAway(from front: String?) -> Bool { front != nil && hiddenFront == front && !staysAtEnd }

    func front(_ id: String, isHidden: Bool) {
        if isHidden { hiddenFront = id } else if hiddenFront == id { hiddenFront = nil }
    }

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
        // While the cards change, it isn't always where it should be, but only by a few points.
        let stays = new.below < 5 || staysAtEnd && !(isScroll && new.below > old.below && -returned.timeIntervalSinceNow > 0.6)
        if staysAtEnd != stays { staysAtEnd = stays }
        return !isScroll && stays && new.below >= 1
    }
}

/// The way back from the past, at the lower right. It's yellow when something down there needs the user. After a few
/// minutes the pile goes back by itself, because the dashboard is there to show what's going on now.
private struct BackToNow: View {
    @ObservedObject var place: PilePlace
    let front: String?
    let needsYou: Int
    let action: () -> Void

    private var isAway: Bool { place.isAway(from: front) }

    var body: some View {
        // Not a Group: an empty one runs no task.
        ZStack {
            if isAway {
                Button(action: action) { label }
                    .buttonStyle(.plain).opensOnFirstClick()
                    .accessibilityLabel(needsYou > 0 ? "Back to now, \(needsYou) need you" : "Back to now")
                    .transition(.opacity)
            }
        }
        .animation(.snappy, value: isAway)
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
