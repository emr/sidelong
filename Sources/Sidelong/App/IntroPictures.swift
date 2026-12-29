import SwiftUI

/// The pile, with what each color says. The cards come in one after the other, the one that matters most at the end.
struct PilePicture: View {
    private struct Card { let rank: BoardCard.Rank, title: String, symbol: String, color: Color }
    private static let cards = [
        Card(rank: .past, title: "Over", symbol: "clock", color: Theme.secondary),
        Card(rank: .facts, title: "Limits and usage", symbol: "gauge.with.dots.needle.33percent", color: Theme.data),
        Card(rank: .working, title: "At work", symbol: "circle.fill", color: Theme.running),
        Card(rank: .finished, title: "Finished", symbol: "checkmark.circle.fill", color: Theme.finished),
        Card(rank: .needsYou, title: "Needs you", symbol: "hand.raised.fill", color: Theme.attentionInk),
    ]
    @State private var shown = 0
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Self.cards.indices, id: \.self) { i in
                let card = Self.cards[i], isFront = i == Self.cards.count - 1, isThere = reducesMotion || i < shown
                HStack(spacing: 12) {
                    Image(systemName: card.symbol).font(.system(size: isFront ? 22 : 17)).foregroundStyle(card.color).frame(width: 28)
                    Text(card.title).font(.system(size: isFront ? 22 : 17, weight: .semibold))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20).frame(height: isFront ? 104 : 56).boardCard(card.rank, tail: isFront ? 0 : 40)
                // Further back is a little smaller, as on the dashboard.
                .padding(.horizontal, CGFloat(Self.cards.count - 1 - i) * 7)
                .opacity(isThere ? 1 : 0).offset(y: isThere ? 0 : 60)
            }
        }
        .frame(maxWidth: 380)
        .task {
            for i in shown..<Self.cards.count {
                try? await Task.sleep(for: .milliseconds(i == 0 ? 250 : 160))
                if Task.isCancelled { return }
                withAnimation(.spring(duration: 0.5)) { shown = i + 1 }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Where the dashboard is, with the choice between a panel and a window.
struct PlacePicture: View {
    let hasEdge: Bool
    /// The XENEON EDGE isn't upright.
    let isLying: Bool
    @EnvironmentObject var panel: SidePanel
    /// The panel in the picture has come in.
    @State private var isIn = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        VStack(spacing: 26) {
            HStack(alignment: .bottom, spacing: 16) {
                screen
                if hasEdge {
                    MiniPile().padding(6).frame(width: 66, height: 214).background(display(radius: 10, Theme.background))
                        .rotationEffect(.degrees(isLying ? 90 : 0)).padding(.horizontal, isLying ? 74 : 0)
                }
            }
            .accessibilityHidden(true)
            if isLying {
                PillButton("Open Displays Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") { NSWorkspace.shared.open(url) }
                }
            } else if hasEdge {
                Toggle("Also as a side panel on your other screens", isOn: isPanelOn).toggleStyle(.switch)
            } else {
                TabPicker(options: [(true, "Side Panel"), (false, "Window")], selection: isPanelOn, height: 32)
            }
        }
        .task(id: panel.isEnabled) {
            if !reducesMotion {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
            }
            withAnimation(reducesMotion ? nil : .spring(duration: 0.6)) { isIn = panel.isEnabled }
        }
    }

    /// The introduction stays in front.
    private var isPanelOn: Binding<Bool> { Binding { panel.isEnabled } set: { panel.setEnabled($0, shows: false) } }

    private var screen: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .trailing) {
                // Another app.
                VStack(alignment: .leading, spacing: 9) {
                    ForEach([0.9, 0.6, 0.75, 0.4], id: \.self) { Capsule().fill(Theme.surfaceRaised).frame(width: 130 * $0, height: 7) }
                }
                .padding(16).frame(width: 170, height: 120, alignment: .topLeading).background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
                .frame(maxWidth: .infinity).padding(.trailing, isIn || !hasEdge ? 70 : 0)
                if !hasEdge, !panel.isEnabled {
                    MiniPile().padding(6).frame(width: 78, height: 158)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.background).shadow(color: .black.opacity(0.2), radius: 6, y: 2)).padding(.trailing, 26)
                        .transition(.opacity)
                }
                ZStack(alignment: .trailing) {
                    MiniPile().padding(6).frame(width: 78)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.background).shadow(color: .black.opacity(0.2), radius: 6, x: -2)).padding(6)
                        .offset(x: isIn ? 0 : 100)
                    Image(systemName: "cursorarrow").font(.system(size: 20)).foregroundStyle(Theme.ink).offset(x: isIn ? -4 : -40, y: 30)
                        .opacity(panel.isEnabled ? 1 : 0)
                }
            }
            .frame(width: 330, height: 200).background(display(radius: 12)).clipShape(RoundedRectangle(cornerRadius: 12))
            Rectangle().fill(Theme.surfaceRaised).frame(width: 40, height: 14)
            Capsule().fill(Theme.surfaceRaised).frame(width: 110, height: 6)
        }
    }

    private func display(radius: CGFloat, _ color: Color = Theme.dataTrack) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return shape.fill(color).overlay(shape.strokeBorder(Theme.surfaceRaised, lineWidth: 3))
    }
}

/// The pile from far away.
private struct MiniPile: View {
    var body: some View {
        VStack(spacing: 4) {
            Spacer(minLength: 0)
            ForEach(0..<5, id: \.self) { i in
                let shape = RoundedRectangle(cornerRadius: 5)
                shape.fill(Theme.rule)
                    .overlay(shape.inset(by: 1).fill([Theme.surfaceRaised, Theme.Card.usage, Theme.Card.working, Theme.Card.finished, Theme.attention][i]))
                    .frame(height: i == 4 ? 36 : 18)
            }
            Capsule().fill(Theme.surfaceRaised).frame(height: 14).padding(.top, 2)
        }
    }
}

struct NotificationPicture: View {
    @State private var isIn = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let isIn = isIn || reducesMotion
        HStack(spacing: 14) {
            Logo(size: 44).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("atlas-web needs you").font(.system(size: 15, weight: .semibold))
                Text("May I run the end-to-end tests?").font(.system(size: 14)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16).frame(maxWidth: 380)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.surface).shadow(color: .black.opacity(0.15), radius: 14, y: 5))
        .opacity(isIn ? 1 : 0).offset(x: isIn ? 0 : 120)
        .task {
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled { withAnimation(.spring(duration: 0.6)) { self.isIn = true } }
        }
        .accessibilityElement(children: .combine)
    }
}

/// How to use the dashboard, and the last thing to choose.
struct TipsPicture: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            tip("hand.point.right", "Swipe a card to the right once you've seen it")
            tip("arrow.up", "Scroll up to see what's over")
            tip("gauge.with.dots.needle.33percent", "Find Sidelong in the menu bar")
            tip("slider.horizontal.3", "Change anything with the button at the top right")
            Divider()
            LoginToggle().toggleStyle(WideSwitch()).font(.system(size: 15))
        }
        .frame(maxWidth: 400)
    }

    /// The switch at the other end of the row, as in a form.
    private struct WideSwitch: ToggleStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack {
                configuration.label.accessibilityHidden(true)
                Spacer(minLength: 8)
                Toggle(isOn: configuration.$isOn) { configuration.label }.labelsHidden().toggleStyle(.switch)
            }
        }
    }

    private func tip(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(Theme.data).frame(width: 42, height: 42)
                .background(Circle().fill(Theme.surface)).accessibilityHidden(true)
            Text(text).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
        }
    }
}
