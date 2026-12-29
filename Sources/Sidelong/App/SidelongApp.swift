import SwiftUI
import AppKit

@main
struct SidelongApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var modules: ModuleRegistry
    @StateObject private var panel: SidePanel
    @StateObject private var alerts: AlertCenter
    private let statusItem: StatusItem
    private let windows: SetupWindows
    @AppStorage(UIScale.key) private var uiScale = 1.0
    @Environment(\.openWindow) private var openWindow

    init() {
        Introduction.prepare()
        let modules = ModuleRegistry(ModuleCatalog.make())
        let panel = SidePanel(modules), alerts = AlertCenter(modules, panel), windows = SetupWindows(modules, panel, alerts)
        _modules = StateObject(wrappedValue: modules)
        _panel = StateObject(wrappedValue: panel)
        _alerts = StateObject(wrappedValue: alerts)
        panel.content = {
            AnyView(SidePanelView(panel: panel).environmentObject(modules).environmentObject(panel).environment(\.showSettings) { windows.showSettings($0) })
        }
        self.windows = windows
        statusItem = StatusItem(modules, panel) { windows.showSettings($0) }
        URLRouter.panel = panel
    }

    var body: some Scene {
        // Only SwiftUI can open it, but not only views need to.
        let _ = MainWindowController.setOpen { openWindow(id: "main") }
        Window("Sidelong", id: "main") {
            DashboardWindow().environmentObject(modules).environmentObject(panel).environment(\.showSettings) { [windows] in windows.showSettings($0) }
        }
        .opensAtLaunch(!SidePanel.replacesWindow)
        .defaultSize(width: 540, height: 1400)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { windows.showSettings() }.keyboardShortcut(",")
            }
            // In place of a help book, which Sidelong doesn't have.
            CommandGroup(replacing: .help) {
                Button("Send Feedback…") { windows.showSettings(SettingsPage.feedback) }
            }
            CommandGroup(after: .toolbar) {
                Button("Refresh") { modules.refreshAll(.user) }.keyboardShortcut("r")
                Button("Zoom In") { uiScale = min(UIScale.max, (uiScale + UIScale.step).rounded(toPlaces: 2)) }
                    .keyboardShortcut("=")
                Button("Zoom Out") { uiScale = max(UIScale.min, (uiScale - UIScale.step).rounded(toPlaces: 2)) }
                    .keyboardShortcut("-")
                Button("Actual Size") { uiScale = 1.0 }
                    .keyboardShortcut("0")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            Updater.shared.start()
            NewCopy.shared.start()
        }
    }

    /// SwiftUI would quit an app whose only window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { URLRouter.open(urls) }
    }
}
