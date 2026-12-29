import SwiftUI

/// What a new user sees first, step by step: what Sidelong is, where it is, and what it needs to know. Everything in it can be
/// skipped, and is in the settings too.
@MainActor
final class Introduction: ObservableObject {
    private static let key = "app.introduced"
    /// A new user hasn't been through it yet, nor closed it.
    static var isPending = false { didSet { UserDefaults.standard.set(!isPending, forKey: key) } }

    /// Call it at launch before anything saves a setting: that's how a new user is told from one who had an earlier version.
    static func prepare() {
        let saved = UserDefaults.standard.object(forKey: key) as? Bool
        isPending = isNew(introduced: saved, ranBefore: MainWindowController.ranBefore || UserDefaults.standard.object(forKey: SidePanel.enabledKey) != nil)
    }

    nonisolated static func isNew(introduced: Bool?, ranBefore: Bool) -> Bool { !(introduced ?? ranBefore) }

    @Published private(set) var step = 0
    /// The user opened the side panel in the step that shows how.
    @Published var hasOpenedPanel = false
    private var opened: IntroStep?
    /// How big the XENEON EDGE is, if there's one.
    var edge: () -> CGSize? = { MainWindowController.edge?.frame.size }

    /// The one on screen.
    func open(_ new: IntroStep) {
        guard opened?.id != new.id else { return }
        opened?.closed()
        opened = new
        new.opened()
    }

    func go(_ steps: Int) { step = max(0, step + steps) }

    func close() {
        opened?.closed()
        (opened, step, hasOpenedPanel) = (nil, 0, false)
    }
}

struct IntroductionView: View {
    @ObservedObject var introduction: Introduction
    let close: () -> Void
    @EnvironmentObject var modules: ModuleRegistry
    @EnvironmentObject var panel: SidePanel
    @EnvironmentObject var alerts: AlertCenter
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var goesBack = false

    var body: some View {
        let steps = steps, i = min(introduction.step, steps.count - 1), step = steps[i]
        VStack(spacing: 0) {
            IntroPage(step: step).id(step.id).transition(reducesMotion ? .opacity : .push(from: goesBack ? .leading : .trailing))
                .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            buttons(step, at: i, of: steps.count)
        }
        .foregroundStyle(Theme.ink).tint(Theme.data).background(Theme.surface).ignoresSafeArea()
        .onChange(of: step.id, initial: true) { introduction.open(step) }
        .onChange(of: panel.isOpen) { _, isOpen in if isOpen { introduction.hasOpenedPanel = true } }
        // The user rotated the XENEON EDGE, or plugged it in.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in introduction.objectWillChange.send() }
    }

    // MARK: Steps

    private var steps: [IntroStep] { [welcome, place] + modules.enabled.compactMap(\.introduction) + [notifications, ready] }

    private var welcome: IntroStep {
        IntroStep(id: "welcome", title: "Welcome to Sidelong", text: "Your coding agents, their limits and your desk on one pile of cards.\nWhat needs you is in front.") {
            AnyView(PilePicture())
        }
    }

    private var place: IntroStep {
        let edge = introduction.edge(), isLying = edge.map { $0.width > $0.height } ?? false
        let text = isLying ? "Stand it upright, and set its rotation in macOS."
            : introduction.hasOpenedPanel ? "That's it. A click in another app closes it again."
            // That shortcut is VoiceOver's own.
            : panel.isEnabled && NSWorkspace.shared.isVoiceOverEnabled ? "Try it: press Sidelong's icon in the menu bar."
            : panel.isEnabled ? "Try it: rest the pointer at the right edge of your screen, or press ⌃⌥S."
            : edge != nil ? "In full screen, always in sight." : "Put it where you like. The icon in the menu bar brings it back."
        return IntroStep(id: "place", title: edge != nil ? "On your XENEON EDGE" : panel.isEnabled ? "At the edge of your screen" : "In a window of its own", text: text,
                         closed: { [panel] in if !panel.isPinned { panel.close() } }) {
            AnyView(PlacePicture(hasEdge: edge != nil, isLying: isLying))
        }
    }

    private var notifications: IntroStep {
        // With the side panel they're on from the start, but macOS still has to ask a new user.
        let asks = !alerts.isOn || Introduction.isPending && !alerts.isChosen
        return IntroStep(id: "notifications", title: "Hear when an agent needs you", text: "Only once, and not when another app has told you already.",
                  choice: !asks ? nil : .init(yes: "Allow Notifications", no: "Not Now") { [alerts] in alerts.setOn($0) }) {
            AnyView(NotificationPicture())
        }
    }

    private var ready: IntroStep {
        IntroStep(id: "ready", title: "That's all", text: "Everything here is in the settings too.") { AnyView(TipsPicture()) }
    }

    // MARK: Buttons

    private func buttons(_ step: IntroStep, at i: Int, of count: Int) -> some View {
        let isLast = i == count - 1
        return HStack(spacing: 8) {
            // Also when it's empty, so that the dots stay in the middle.
            HStack(spacing: 0) {
                if i > 0 { PillButton("Back") { go(-1) } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 7) {
                ForEach(0..<count, id: \.self) { Circle().fill($0 == i ? Theme.data : Theme.surfaceRaised).frame(width: 7, height: 7) }
            }
            .accessibilityElement().accessibilityLabel("Step \(i + 1) of \(count)")
            HStack(spacing: 8) {
                if let choice = step.choice {
                    PillButton(choice.no) { answer(choice, false) }
                    PillButton(choice.yes, isMain: true) { answer(choice, true) }.keyboardShortcut(.defaultAction)
                } else {
                    PillButton(isLast ? "Done" : "Continue", isMain: true) { isLast ? close() : go(1) }.keyboardShortcut(.defaultAction)
                }
            }
            .fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 20).frame(height: 66)
    }

    private func answer(_ choice: IntroStep.Choice, _ yes: Bool) {
        choice.answer(yes)
        if !yes || !choice.staysOnYes { go(1) }
    }

    private func go(_ steps: Int) {
        goesBack = steps < 0
        withAnimation(.smooth(duration: 0.35)) { introduction.go(steps) }
    }
}

private struct IntroPage: View {
    let step: IntroStep

    var body: some View {
        VStack(spacing: 0) {
            if step.isLarge {
                Text(step.title).font(.system(size: 20, weight: .bold)).padding(.top, 36).padding(.bottom, 4)
                step.content().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                step.content().padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.background)
                VStack(spacing: 8) {
                    Text(step.title).font(.system(size: 26, weight: .bold))
                    Text(step.text).font(.system(size: 15)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                }
                // The title stays where it is, also over two lines.
                .multilineTextAlignment(.center).padding(.horizontal, 48).padding(.top, 30).frame(height: 128, alignment: .top)
            }
        }
    }
}
