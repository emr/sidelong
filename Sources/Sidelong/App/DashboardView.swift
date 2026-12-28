import SwiftUI
import AppKit
import ServiceManagement

/// The main window.
struct DashboardWindow: View {
    @EnvironmentObject var modules: ModuleRegistry
    @StateObject private var window = MainWindowController()
    @AppStorage("app.uiScale") private var uiScale = 1.0

    var body: some View {
        let s = min(max(uiScale, UIScale.min), UIScale.max)
        DashboardView()
            // The unscaled layout reflows down to 380 pt wide; the window's minimum grows with the scale.
            .frame(minWidth: 380 * s, idealWidth: 540, minHeight: 500, idealHeight: 1400)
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
    @AppStorage("app.uiScale") private var uiScale = 1.0
    @ObservedObject private var updater = Updater.shared
    @StateObject private var swipes = Swipes()
    /// As tall as last time, so nothing moves at launch.
    @State private var dockHeight = CGFloat(UserDefaults.standard.object(forKey: dockKey) as? Double ?? 120)
    private static let dockKey = "app.dockHeight"

    /// Scales the whole UI: lay the content out at (window size / scale), then magnify it to fill the window.
    var body: some View {
        let s = min(max(uiScale, UIScale.min), UIScale.max)
        GeometryReader { geo in
            content(height: geo.size.height / s)
                .frame(width: geo.size.width / s, height: geo.size.height / s)
                .coordinateSpace(.named(Swipes.space))
                .scaleEffect(s, anchor: .topLeading)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background { SwipeAnchor(role: .dashboard, swipes: swipes) }
        .background { if !isPanel { Theme.background.ignoresSafeArea() } }   // the panel has its own
        .environmentObject(swipes)
        .onChange(of: s, initial: true) { swipes.scale = s }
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
            StackView(top: Self.topBarHeight, bottom: bottom, height: height, isReady: modules.isReady,
                      banners: modules.enabled.compactMap { m in m.makeBanner().map { (id: m.id, view: $0) } })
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

/// Takes back the last swipe, for a few seconds.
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

/// App-wide settings: UI scale, which modules are on and what each lets the user set, side panel, notifications, launch at
/// login, refresh, quit.
struct SettingsButton: View {
    @EnvironmentObject var modules: ModuleRegistry
    @EnvironmentObject var panel: SidePanel
    @AppStorage("app.uiScale") private var uiScale = 1.0
    @State private var isOpen = false
    /// The scale while the slider is dragged. Applied on release: the popover moves with the layout.
    @State private var draft: Double?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var settingsHeight: CGFloat = 500

    var body: some View {
        Button { isOpen.toggle() } label: {
            Image(systemName: "slider.horizontal.3").font(.system(size: 16)).roundButton()
        }
        .buttonStyle(.plain).accessibilityLabel("Settings")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                // With many tools it could be taller than a small screen.
                let screen = NSScreen.screens.map(\.visibleFrame.height).min() ?? 800
                ScrollView { settings.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { settingsHeight = $0 } }
                    .scrollBounceBehavior(.basedOnSize).frame(width: 340, height: min(settingsHeight, screen - 100))
            }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "textformat.size").foregroundStyle(.secondary)
                Slider(value: Binding(get: { draft ?? uiScale }, set: { draft = $0 }),
                       in: UIScale.min...UIScale.max, step: 0.05) { editing in
                    if !editing, let d = draft { uiScale = d.rounded(toPlaces: 2); draft = nil }
                }
                .frame(width: 170).help("Also: ⌘= zoom in, ⌘- zoom out, ⌘0 actual size")
                Text("\(Int(((draft ?? uiScale) * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 42, alignment: .trailing)
            }
            Divider()
            ForEach(modules.all, id: \.id) { m in
                Toggle(isOn: Binding(get: { modules.isEnabled(m.id) }, set: { modules.setEnabled($0, m.id) })) {
                    HStack(spacing: 6) {
                        Image(systemName: m.symbol).frame(width: 22)
                        Text(m.title)
                    }
                }
                if modules.isEnabled(m.id), let settings = m.makeSettings() {
                    VStack(alignment: .leading, spacing: 8) { settings }.controlSize(.regular).padding(.leading, 28)
                }
            }
            Divider()
            Toggle("Side panel at the right edge (⌃⌥S)", isOn: Binding { panel.isEnabled } set: { panel.setEnabled($0) })
            NotificationSettings()
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in
                    do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
                    catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                }
            UpdateSettings()
            HStack {
                Button("Refresh") { modules.refreshAll(.user) }
                let hidden = modules.enabled.flatMap(\.cards).filter { !modules.cleared.isShown($0, now: Date()) }.count
                if hidden > 0 { Button("Show \(hidden) Hidden") { modules.cleared.showAll() } }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .controlSize(.large).padding(16)
    }
}
