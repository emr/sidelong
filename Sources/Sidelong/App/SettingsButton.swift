import SwiftUI
import AppKit
import ServiceManagement

/// App-wide settings: UI scale, which modules are on and what each lets the user set, side panel, notifications, launch at
/// login, refresh, quit.
struct SettingsButton: View {
    @EnvironmentObject var modules: ModuleRegistry
    @EnvironmentObject var panel: SidePanel
    @AppStorage(UIScale.key) private var uiScale = 1.0
    @State private var isOpen = false
    /// The scale while the slider is dragged. Applied on release: the popover moves with the layout.
    @State private var draft: Double?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?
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
                    UnderSwitch { settings }
                }
            }
            Divider()
            Toggle("Side panel at the right edge (⌃⌥S)", isOn: Binding { panel.isEnabled } set: { panel.setEnabled($0) })
            NotificationSettings()
            // Only the user's own change registers or unregisters, not one read from macOS.
            Toggle("Launch at login", isOn: Binding { launchAtLogin } set: { on in
                do {
                    on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister()
                    loginProblem = nil
                } catch {
                    // The user turned it off under Login Items: only they can turn it on again there.
                    loginProblem = SMAppService.mainApp.status == .requiresApproval ? "Turned off in macOS" : error.localizedDescription
                }
                launchAtLogin = SMAppService.mainApp.status == .enabled
            })
            .task { launchAtLogin = SMAppService.mainApp.status == .enabled }
            if let loginProblem {
                UnderSwitch {
                    HStack {
                        ProblemLine(text: loginProblem)
                        Spacer(minLength: 8)
                        Button("Open Settings") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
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

/// What belongs to a switch, below it.
struct UnderSwitch<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }.controlSize(.regular).padding(.leading, 28)
    }
}
