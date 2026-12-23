import SwiftUI
import AppKit
import ServiceManagement

/// The main window: one scrolling column (suits a portrait monitor) of collapsible module sections.
struct DashboardView: View {
    @EnvironmentObject var modules: ModuleRegistry
    @StateObject private var window = MainWindowController()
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

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(modules.enabled, id: \.id) { m in
                    // The gear shares the first section's header, so it takes no space of its own.
                    ModuleSection(module: m, showsSettings: m.id == modules.enabled.first?.id)
                }
                if modules.enabled.isEmpty {
                    HStack {
                        Text("All modules are off.").foregroundStyle(.secondary)
                        Spacer()
                        SettingsButton()
                    }
                }
            }
            .padding(12)
        }
        // Touchscreen: scrolling is by swipe, so the scroll bar only takes width.
        .scrollIndicators(.never)
    }
}

/// App-wide settings: UI scale, which modules are on, launch at login, quit.
struct SettingsButton: View {
    @EnvironmentObject var modules: ModuleRegistry
    @AppStorage("app.uiScale") private var uiScale = 1.0
    @State private var isOpen = false
    /// The scale while the slider is dragged. Applied on release: the popover moves with the layout.
    @State private var draft: Double?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Button { isOpen.toggle() } label: { Image(systemName: "gearshape") }
            .buttonStyle(.borderless).help("Settings")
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
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in
                    do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
                    catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                }
            Button("Quit") { NSApp.terminate(nil) }
        }
        .controlSize(.large).padding(16)
    }
}

/// A module's section: a header that collapses it (plus the module's own status on the right), then its content.
struct ModuleSection: View {
    let module: any MonitorModule
    var showsSettings = false
    @EnvironmentObject var modules: ModuleRegistry

    var body: some View {
        let collapsed = modules.isCollapsed(module.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { modules.toggleCollapsed(module.id) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(collapsed ? 0 : 90))
                            .frame(width: 10)
                        Image(systemName: module.symbol).foregroundStyle(.secondary)
                        Text(module.title).font(.headline)
                        if collapsed, let s = module.subtitle { Text(s).font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(minHeight: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(collapsed ? "Expand" : "Collapse")
                Spacer()
                module.makeHeaderAccessory()
                if showsSettings { SettingsButton() }
            }
            if !collapsed { module.makeDashboard() }
        }
    }
}
