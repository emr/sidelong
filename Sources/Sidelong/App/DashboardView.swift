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

/// What the main window and the side panel show: one scrolling column for a portrait monitor, most urgent first. What needs
/// the user goes on top, then the modules' sections, each of which collapses.
struct DashboardView: View {
    var isPanel = false
    @EnvironmentObject var modules: ModuleRegistry
    @AppStorage("app.uiScale") private var uiScale = 1.0

    /// Scales the whole UI: lay the content out at (window size / scale), then magnify it to fill the window.
    var body: some View {
        let s = min(max(uiScale, UIScale.min), UIScale.max)
        GeometryReader { geo in
            content
                .frame(width: geo.size.width / s, height: geo.size.height / s)
                .scaleEffect(s, anchor: .topLeading)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background(Theme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                topBar
                ForEach(modules.enabled, id: \.id) { m in m.makeBanner() }
                UpdateRow()
                ForEach(modules.places) { PlaceView(place: $0) }
                if modules.enabled.isEmpty { Text("All modules are off.").foregroundStyle(Theme.secondary) }
            }
            .padding(Theme.margin)
        }
        // Touchscreen: scrolling is by swipe, so the scroll bar only takes width.
        .scrollIndicators(.never)
        .font(.board).foregroundStyle(Theme.ink).tint(Theme.data)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Logo()
            ForEach(modules.enabled, id: \.id) { m in m.makeStatus() }
            Spacer(minLength: 4)
            if isPanel { PinButton() }
            SettingsButton()
        }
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
            Image(systemName: "slider.horizontal.3").font(.system(size: 15))
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface)).contentShape(Rectangle())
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

/// A place on the dashboard: a title that collapses it, tabs when several sections share it, then the content.
struct PlaceView: View {
    let place: ModuleRegistry.Place
    @EnvironmentObject var modules: ModuleRegistry
    @AppStorage private var tab: String

    init(place: ModuleRegistry.Place) {
        self.place = place
        _tab = AppStorage(wrappedValue: "", "app.tab.\(place.id)")
    }

    var body: some View {
        let collapsed = modules.isCollapsed(place.id)
        let section = place.tabs.first { $0.tab == tab } ?? place.tabs[0]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { modules.toggleCollapsed(place.id) } label: {
                    HStack(spacing: 6) {
                        Text(place.title).font(.boardTitle)
                        if collapsed {
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.secondary)
                            if let s = place.subtitle { Text(s).foregroundStyle(Theme.secondary) }
                        }
                    }
                    .lineLimit(1).frame(minHeight: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint(collapsed ? "Expand" : "Collapse")
                Spacer(minLength: 4)
                if !collapsed {
                    if place.tabs.count > 1 {
                        TabPicker(options: place.tabs.map { ($0.tab ?? $0.title, $0.tab ?? $0.title) },
                                  selection: Binding(get: { section.tab ?? section.title }, set: { tab = $0 }))
                    }
                    section.accessory
                }
            }
            if !collapsed { section.content }
        }
    }
}
