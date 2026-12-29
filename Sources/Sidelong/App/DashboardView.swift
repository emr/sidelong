import SwiftUI
import AppKit

/// The main window.
struct DashboardWindow: View {
    @EnvironmentObject var modules: ModuleRegistry
    @StateObject private var window = MainWindowController()
    @AppStorage(UIScale.key) private var uiScale = 1.0

    var body: some View {
        let s = UIScale.clamped(uiScale)
        DashboardView()
            // The unscaled layout reflows down to 380 pt wide; the window's minimum grows with the scale.
            .frame(minWidth: min(380 * s, NSScreen.screens.map(\.frame.width).min() ?? 380), idealWidth: 540, minHeight: 500, idealHeight: 1400)
            .background(WindowAccessor { window.attach($0) })
            .allowsNativeFullScreen()
            .onAppear { modules.refreshAll(.windowActivated) }
            // Refresh whenever the window comes to the front.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                modules.refreshAll(.windowActivated)
            }
    }
}

/// What the main window and the side panel show, as one column for a portrait monitor: a pile of cards (`StackView`). It
/// scrolls behind the buttons at the top and the dock at the bottom, with what the user reaches for and new versions. It's
/// light or dark as the rest of the Mac.
struct DashboardView: View {
    var isPanel = false
    @EnvironmentObject var modules: ModuleRegistry
    @AppStorage(UIScale.key) private var uiScale = 1.0
    @ObservedObject private var updater = Updater.shared
    @StateObject private var swipes = Swipes()
    /// As tall as last time, so nothing moves at launch.
    @State private var dockHeight = CGFloat(UserDefaults.standard.object(forKey: dockKey) as? Double ?? 120)
    private static let dockKey = "app.dockHeight"

    /// Scales the whole UI: lay the content out at (window size / scale), then magnify it to fill the window.
    var body: some View {
        GeometryReader { geo in
            // No more than fits the window: in full screen it can't grow.
            let s = UIScale.fitting(uiScale, width: geo.size.width)
            content(height: geo.size.height / s)
                .frame(width: geo.size.width / s, height: geo.size.height / s)
                .coordinateSpace(.named(Swipes.space))
                .scaleEffect(s, anchor: .topLeading)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .onChange(of: s, initial: true) { swipes.scale = s }
        }
        .background { SwipeAnchor(role: .dashboard, swipes: swipes) }
        .background { if !isPanel { Theme.background.ignoresSafeArea() } }   // the panel has its own
        .environmentObject(swipes)
    }

    private func content(height: CGFloat) -> some View {
        let docks = modules.enabled.compactMap { m in m.makeDock().map { (id: m.id, view: $0) } }
        let dockHeight = docks.isEmpty && updater.offer == nil ? 0 : min(self.dockHeight, height * 0.6)
        // The pile ends behind the dock's middle, so nothing shows through or below its lower half. The panel's dock
        // isn't glass, so nothing would show through it: there the pile ends above it.
        let fade = isPanel ? Theme.margin : dockHeight / 2
        let covered = dockHeight == 0 ? 0 : isPanel ? dockHeight + Theme.dockMargin : dockHeight / 2 + Theme.dockMargin
        return ZStack {
            board(height: height, bottom: (dockHeight == 0 ? 0 : dockHeight + Theme.dockMargin) + Theme.margin)
                .mask {
                    VStack(spacing: 0) {
                        // The pile always goes on up there, so it ends below the buttons.
                        LinearGradient(colors: [.clear, .black], startPoint: UnitPoint(x: 0.5, y: 0.8), endPoint: .bottom)
                            .frame(height: Self.topBarHeight)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: dockHeight == 0 ? 0 : fade)
                        Color.clear.frame(height: covered)
                    }
                }
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                if dockHeight > 0 { dock(docks, height: dockHeight) }
            }
        }
        .font(.board).foregroundStyle(Theme.ink).tint(Theme.data)
        // On the EDGE another app is nearly always in front: a tap on any control does its work at once.
        .opensOnFirstClick()
    }

    private static let topBarHeight: CGFloat = 58

    private var topBar: some View {
        HStack(spacing: 8) {
            Logo(size: 36)
            Spacer()
            UndoButton(cleared: modules.cleared)
            if isPanel { PinButton() }
            SettingsButton()
        }
        .padding(.leading, Theme.margin).padding(.trailing, 12).frame(height: Self.topBarHeight)
        .background { tapStop }
    }

    @ViewBuilder private func board(height: CGFloat, bottom: CGFloat) -> some View {
        if modules.enabled.isEmpty {
            NothingCard("All modules are off").padding(.horizontal, Theme.dockMargin).frame(maxHeight: .infinity)
        } else {
            StackView(top: Self.topBarHeight, bottom: bottom, height: height, isReady: modules.isReady)
        }
    }

    /// As tall as it needs. With all its sliders open in a small window, it scrolls too.
    private func dock(_ docks: [(id: String, view: AnyView)], height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.dock, style: .continuous)
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                UpdateRow()
                ForEach(docks, id: \.id) { $0.view }
            }
            .padding([.horizontal, .top], Theme.dockPadding).padding(.bottom, 4)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                dockHeight = $0
                UserDefaults.standard.set(Double($0), forKey: Self.dockKey)
            }
        }
        .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
        .frame(height: height).clipShape(shape).glass(in: shape)
        .padding([.horizontal, .bottom], Theme.dockMargin)
        .background { tapStop }
    }

    /// The mask only hides the cards behind the top bar and the dock: without this, a tap beside a button would still reach them.
    private var tapStop: some View {
        Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true)
    }
}

/// Takes back the last swipe, or the button that brings back what was swiped away, for a few seconds.
private struct UndoButton: View {
    @ObservedObject var cleared: ClearedCards

    var body: some View {
        ZStack {
            if cleared.undo != nil {
                Button { withAnimation(.snappy) { cleared.takeBack() } } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward").font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 16).frame(height: 40).glass(in: Capsule(), isButton: true).contentShape(Capsule())
                }
                .buttonStyle(.plain).opensOnFirstClick().keyboardShortcut("z").transition(.opacity)
            }
        }
        .animation(.snappy, value: cleared.undo != nil)
    }
}
