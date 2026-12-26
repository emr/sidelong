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

/// How the dashboard shows what the modules know.
enum BoardView: String, CaseIterable {
    /// The modules' sections along a vertical line that is now (`NowLine`).
    case line
    /// The day as a calendar: a column per agent, and below them what's coming up (`DayView`).
    case day
    /// A pile of cards, with the one that matters most in front (`StackView`).
    case stack

    var title: String { switch self { case .line: "Line"; case .day: "Day"; case .stack: "Stack" } }
}

/// What the main window and the side panel show: one column for a portrait monitor. The user picks the view at the top. It
/// scrolls behind the buttons there and the dock at the bottom, with what the user reaches for and new versions. It's light
/// or dark as the rest of the Mac.
struct DashboardView: View {
    var isPanel = false
    @EnvironmentObject var modules: ModuleRegistry
    @AppStorage("app.view") private var view = BoardView.line
    @AppStorage("app.uiScale") private var uiScale = 1.0
    @ObservedObject private var updater = Updater.shared
    @State private var dockHeight = SectionHeights["dock"] ?? 120

    /// Scales the whole UI: lay the content out at (window size / scale), then magnify it to fill the window.
    var body: some View {
        let s = min(max(uiScale, UIScale.min), UIScale.max)
        GeometryReader { geo in
            content(height: geo.size.height / s)
                .frame(width: geo.size.width / s, height: geo.size.height / s)
                .scaleEffect(s, anchor: .topLeading)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background { if !isPanel { Theme.background.ignoresSafeArea() } }   // the panel has its own
    }

    private func content(height: CGFloat) -> some View {
        let places = modules.places, waiting = modules.waiting(places)
        let docked = places.filter(\.isDocked)
        let dockHeight = docked.isEmpty && updater.offer == nil ? 0 : min(self.dockHeight, height * 0.6)
        // From the dock's middle down, nothing shows through or below it.
        let covered = dockHeight == 0 ? 0 : dockHeight / 2 + Theme.dockMargin
        return ZStack {
            if view == .line { NowLineMark().padding(.top, Self.topBarHeight).padding(.bottom, covered) }
            board(places, waiting: waiting, height: height, dockHeight: dockHeight)
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: UnitPoint(x: 0.5, y: 0.3), endPoint: .bottom)
                            .frame(height: Self.topBarHeight)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: dockHeight / 2)
                        Color.clear.frame(height: covered)
                    }
                }
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                if dockHeight > 0 { dock(docked, height: dockHeight) }
            }
        }
        .font(.board).foregroundStyle(Theme.ink).tint(Theme.data)
    }

    private static let topBarHeight: CGFloat = 58

    private var topBar: some View {
        HStack(spacing: 8) {
            Logo(size: 36)
            Spacer()
            if isPanel { PinButton() }
            SettingsButton()
        }
        .padding(.leading, Theme.margin).padding(.trailing, 12).frame(height: Self.topBarHeight)
        .overlay {
            TabPicker(options: BoardView.allCases.map { ($0, $0.title) }, selection: $view, height: 36)
                .glass(in: Capsule()).accessibilityElement(children: .contain).accessibilityLabel("View")
        }
        .background { tapStop }
    }

    private func board(_ places: [ModuleRegistry.Place], waiting: Set<String>, height: CGFloat, dockHeight: CGFloat) -> some View {
        let bottom = (dockHeight == 0 ? 0 : dockHeight + Theme.dockMargin) + Theme.margin
        let free = max(height - Self.topBarHeight - bottom, 0)
        let banners = modules.enabled.compactMap { m in m.makeBanner().map { (id: m.id, view: $0) } }
        // The pile's front is at the bottom. A setup goes above it all, and the user has just asked for it.
        let isFromBottom = view == .stack && banners.isEmpty
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(banners, id: \.id) { $0.view.padding(.bottom, 8) }
                if modules.enabled.isEmpty {
                    Text("All modules are off.").foregroundStyle(Theme.secondary).hidesNowLine().frame(maxWidth: .infinity).padding(.top, 20)
                } else {
                    switch view {
                    case .line: sections(places.filter { !$0.isDocked }, waiting: waiting)
                    case .day: DayView(height: free, isReady: modules.isReady(places))
                    case .stack: StackView(height: free, isReady: modules.isReady(places))
                    }
                }
            }
            .padding(.horizontal, view == .stack ? Theme.dockMargin : Theme.margin)
            .padding(.top, Self.topBarHeight).padding(.bottom, bottom)
        }
        // Touchscreen: scrolling is by swipe, so the scroll bar only takes width.
        .scrollIndicators(.never)
        .defaultScrollAnchor(isFromBottom ? .bottom : .top)
        .id("\(view) \(isFromBottom)")
    }

    private func sections(_ places: [ModuleRegistry.Place], waiting: Set<String>) -> some View {
        ForEach(places) { PlaceView(place: $0, isFirst: $0.id == places.first?.id, isWaiting: waiting.contains($0.id)) }
    }

    /// As tall as it needs. With all its sliders open in a small window, it scrolls too.
    private func dock(_ places: [ModuleRegistry.Place], height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.dock, style: .continuous)
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                UpdateRow()
                ForEach(places) { p in ForEach(p.tabs.indices, id: \.self) { p.tabs[$0].content } }
            }
            .padding([.horizontal, .top], Theme.dockPadding).padding(.bottom, 4)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                dockHeight = $0
                SectionHeights["dock"] = $0
            }
        }
        .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
        .frame(height: height).clipShape(shape).glass(in: shape)
        .padding([.horizontal, .bottom], Theme.dockMargin)
        .background { tapStop }
    }

    /// The mask only hides the rows behind the top bar and the dock: without this, a tap beside a button would still reach them.
    private var tapStop: some View {
        Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true)
    }
}

/// App-wide settings: UI scale, which modules are on, side panel, notifications, launch at login, refresh, quit.
struct SettingsButton: View {
    @EnvironmentObject var modules: ModuleRegistry
    @EnvironmentObject var panel: SidePanel
    @EnvironmentObject var alerts: AlertCenter
    @AppStorage("app.uiScale") private var uiScale = 1.0
    @State private var isOpen = false
    /// The scale while the slider is dragged. Applied on release: the popover moves with the layout.
    @State private var draft: Double?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Button { isOpen.toggle() } label: {
            Image(systemName: "slider.horizontal.3").font(.system(size: 16)).roundButton()
        }
        .buttonStyle(.plain).accessibilityLabel("Settings")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) { settings }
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
                    Label(m.title, systemImage: m.symbol)
                }
            }
            Divider()
            Toggle("Side panel at the right edge (⌃⌥S)", isOn: Binding { panel.isEnabled } set: { panel.setEnabled($0) })
            Toggle("Notify when something needs you", isOn: Binding { alerts.isOn } set: { alerts.setOn($0) })
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in
                    do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
                    catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                }
            UpdateSettings()
            HStack {
                Button("Refresh") { modules.refreshAll(.user) }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .controlSize(.large).padding(16)
    }
}

/// A place on the dashboard: a hairline with its "…" menu, then the content, or its skeleton while it loads. Collapsed, only
/// its title is left, and a tap on that brings it back.
struct PlaceView: View {
    let place: ModuleRegistry.Place
    /// Nothing to separate it from.
    let isFirst: Bool
    /// Something above it is still loading and may push it down.
    let isWaiting: Bool
    @EnvironmentObject var modules: ModuleRegistry
    @AppStorage private var tab: String

    init(place: ModuleRegistry.Place, isFirst: Bool, isWaiting: Bool) {
        self.place = place
        self.isFirst = isFirst
        self.isWaiting = isWaiting
        _tab = AppStorage(wrappedValue: "", place.tabKey)
    }

    var body: some View {
        let section = place.section(tab)
        if modules.isCollapsed(place.id) {
            Button { modules.toggleCollapsed(place.id) } label: {
                NowRow {
                    HStack(spacing: 6) {
                        Text(place.title).font(.boardTitle)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
                        Spacer(minLength: 0)
                    }
                    .lineLimit(1).beforeNowLine()
                } present: {
                    Text(place.subtitle ?? "").foregroundStyle(Theme.secondary).lineLimit(1).frame(minHeight: 44)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint("Expand")
            section.urgent
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    if let header = section.header { header } else if !isFirst {
                        Rectangle().fill(Theme.rule).frame(height: 1).padding(.trailing, 26)
                        NowLineMark().frame(height: 1)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement().accessibilityLabel(section.title).accessibilityAddTraits(.isHeader)
                .frame(height: 36).overlay(alignment: .trailing) { menu(section) }
                section.urgent
                content(section)
            }
        }
    }

    private func menu(_ section: DashboardSection) -> some View {
        MoreMenu(label: "\(section.title) options") {
            if place.tabs.count > 1 {
                Picker("Show", selection: Binding(get: { section.tab ?? section.title }, set: {
                    tab = $0
                    modules.objectWillChange.send()   // what's below may wait for another tab now
                })) {
                    ForEach(place.tabs.map { $0.tab ?? $0.title }, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.inline)
                Divider()
            }
            if let items = section.menu {
                items
                Divider()
            }
            Button("Collapse") { modules.toggleCollapsed(place.id) }
        }
    }

    @ViewBuilder private func content(_ section: DashboardSection) -> some View {
        let key = "\(place.id).\(section.tab ?? "")"
        if section.isLoading {
            section.skeleton.frame(height: SectionHeights[key], alignment: .top).clipped()
        } else {
            // Its height is known already, so it only stays out of sight.
            section.content
                .frame(maxWidth: .infinity, alignment: .leading)   // the skeleton gets the full width, also over narrow content
                .opacity(isWaiting ? 0 : 1).allowsHitTesting(!isWaiting).accessibilityHidden(isWaiting)
                .overlay {
                    if isWaiting { section.skeleton.frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped() }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { SectionHeights[key] = $0 }
        }
    }
}

/// How tall each section was last, so its skeleton takes the same space at the next launch.
@MainActor
enum SectionHeights {
    private static let key = "app.sectionHeights"

    static subscript(section: String) -> CGFloat? {
        get { (UserDefaults.standard.dictionary(forKey: key)?[section] as? Double).map { CGFloat($0) } }
        set {
            guard let height = newValue?.rounded(), height > 0, height != self[section] else { return }
            var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
            all[section] = Double(height)
            UserDefaults.standard.set(all, forKey: key)
        }
    }
}
