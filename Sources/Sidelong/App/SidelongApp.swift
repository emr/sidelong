import SwiftUI
import AppKit

@main
struct SidelongApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var modules: ModuleRegistry
    @StateObject private var panel: SidePanel
    @StateObject private var alerts: AlertCenter
    @AppStorage("app.uiScale") private var uiScale = 1.0
    @Environment(\.openWindow) private var openWindow

    init() {
        let modules = ModuleRegistry(ModuleCatalog.make())
        let panel = SidePanel(modules), alerts = AlertCenter(modules, panel)
        _modules = StateObject(wrappedValue: modules)
        _panel = StateObject(wrappedValue: panel)
        _alerts = StateObject(wrappedValue: alerts)
        panel.content = {
            AnyView(SidePanelView(panel: panel).environmentObject(modules).environmentObject(panel).environmentObject(alerts))
        }
        URLRouter.panel = panel
    }

    var body: some Scene {
        // Only SwiftUI can open it, but not only views need to.
        let _ = MainWindowController.setOpen { openWindow(id: "main") }
        Window("Sidelong", id: "main") {
            DashboardWindow().environmentObject(modules).environmentObject(panel).environmentObject(alerts)
        }
        .opensAtLaunch(!SidePanel.replacesWindow)
        .defaultSize(width: 540, height: 1400)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Zoom In") { uiScale = min(UIScale.max, (uiScale + UIScale.step).rounded(toPlaces: 2)) }
                    .keyboardShortcut("=")
                Button("Zoom Out") { uiScale = max(UIScale.min, (uiScale - UIScale.step).rounded(toPlaces: 2)) }
                    .keyboardShortcut("-")
                Button("Actual Size") { uiScale = 1.0 }
                    .keyboardShortcut("0")
            }
        }

        MenuBarExtra {
            MenuBarMenu().environmentObject(modules).environmentObject(panel)
        } label: {
            // One Image + one Text: the menu-bar label renders only simple content.
            let status = modules.enabled.compactMap { $0.menuBarText }
            HStack(spacing: 3) {
                Image(systemName: "gauge.with.dots.needle.33percent")
                if !status.isEmpty { Text(status.joined(separator: " | ")) }
            }
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Menu-bar dropdown: each module's quick numbers, plus a way back to the window.
struct MenuBarMenu: View {
    @EnvironmentObject var modules: ModuleRegistry
    @EnvironmentObject var panel: SidePanel

    var body: some View {
        ForEach(modules.enabled, id: \.id) { m in
            if let items = m.makeMenuItems() {
                Section(m.title) { items }
            }
        }
        Section {
            if panel.isEnabled {
                Button("Side Panel") { panel.toggle() }.keyboardShortcut("s", modifiers: [.control, .option])
            }
            Button("Open Sidelong") { MainWindowController.show() }.keyboardShortcut("o")
            Button("Refresh") { modules.refreshAll(.user) }.keyboardShortcut("r")
        }
        Section {
            UpdateMenuItem()
            Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
    }
}

enum UIScale {
    static let min = 0.7, max = 2.0, step = 0.1
}
