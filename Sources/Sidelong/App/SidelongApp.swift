import SwiftUI
import AppKit

@main
struct SidelongApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var modules = ModuleRegistry(ModuleCatalog.make())
    @AppStorage("app.uiScale") private var uiScale = 1.0

    var body: some Scene {
        Window("Sidelong", id: "main") {
            DashboardView().environmentObject(modules)
        }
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
            MenuBarMenu().environmentObject(modules)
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
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ForEach(modules.enabled, id: \.id) { m in
            if let items = m.makeMenuItems() {
                Section(m.title) { items }
            }
        }
        Section {
            Button("Open Sidelong") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut("o")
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
