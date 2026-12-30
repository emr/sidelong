import SwiftUI
import AppKit
import ServiceManagement

/// Which page of the settings is open.
@MainActor
final class SettingsPlace: ObservableObject {
    @Published private(set) var page = SettingsPage.general
    private var opened: SettingsPage?

    func open(_ page: SettingsPage) {
        guard opened?.id != page.id else { return }
        close()
        opened = page
        self.page = page.id
        page.opened()
    }

    /// The window closed. It opens at the same page the next time.
    func close() {
        opened?.closed()
        opened = nil
    }
}

extension SettingsPage {
    static let general = "app.general", feedback = "app.feedback"

    /// The app's own, then the modules'.
    @MainActor static func all(_ modules: ModuleRegistry) -> [SettingsPage] { own + modules.settings }
    @MainActor static let own = [
        SettingsPage(id: general, title: "General", symbol: "gearshape") { AnyView(GeneralSettings()) },
        SettingsPage(id: "app.notifications", title: "Notifications", symbol: "bell") { AnyView(NotificationSettings()) },
        SettingsPage(id: feedback, title: "Feedback", symbol: "bubble.left") { AnyView(FeedbackSettings()) },
    ]
}

/// The settings window: a list of pages, and the one that's open.
struct SettingsView: View {
    @ObservedObject var place: SettingsPlace
    @EnvironmentObject var modules: ModuleRegistry

    var body: some View {
        let pages = SettingsPage.all(modules), page = pages.first { $0.id == place.page } ?? pages[0]
        NavigationSplitView {
            List(selection: Binding<String?> { page.id } set: { id in if let new = pages.first(where: { $0.id == id }) { place.open(new) } }) {
                Section { ForEach(SettingsPage.own, content: row) }
                Section { ForEach(modules.settings, content: row) }
            }
            .navigationSplitViewColumnWidth(180).toolbar(removing: .sidebarToggle)
        } detail: {
            Form { page.content() }.formStyle(.grouped).id(page.id).navigationTitle(page.title)
        }
        .tint(Theme.data)
        // Its module was turned off.
        .onChange(of: page.id) { place.open(page) }
    }

    private func row(_ page: SettingsPage) -> some View { Label(page.title, systemImage: page.symbol).tag(page.id) }
}

/// Where the dashboard is and what's on it, and the app itself.
private struct GeneralSettings: View {
    @EnvironmentObject var modules: ModuleRegistry
    @EnvironmentObject var panel: SidePanel
    @Environment(\.showIntroduction) private var showIntroduction
    @Environment(\.showPanel) private var showPanel
    @AppStorage(UIScale.key) private var uiScale = 1.0

    var body: some View {
        Section {
            Toggle(isOn: Binding { panel.isEnabled } set: { on in
                panel.setEnabled(on, shows: !on)
                if on { showPanel() }
            }) {
                SettingLabel("Side panel", "Rest the pointer at the right edge of the screen, or press ⌃⌥S.")
            }
            LabeledContent("Size of the dashboard") {
                HStack(spacing: 8) {
                    Slider(value: Binding { UIScale.clamped(uiScale) } set: { uiScale = $0.rounded(toPlaces: 2) }, in: UIScale.min...UIScale.max, step: 0.05) { editing in
                        // The user sees what it did. Not before they let go, because this window may have to make room.
                        if !editing, panel.isEnabled, !MainWindowController.isOpen { showPanel() }
                    }
                    .labelsHidden().frame(maxWidth: 220)
                    Text("\(Int((uiScale * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
                }
            }
        }
        Section("On the Dashboard") {
            ForEach(modules.all, id: \.id) { m in
                Toggle(isOn: Binding { modules.isEnabled(m.id) } set: { modules.setEnabled($0, m.id) }) {
                    Label { Text(m.title) } icon: { Image(systemName: m.symbol).frame(width: 26) }
                }
            }
        }
        Section("Sidelong") {
            LoginToggle()
            UpdateSettings()
            LabeledContent("Introduction") { Button("Show Again") { showIntroduction() } }
        }
        Section { Button("Quit Sidelong") { NSApp.terminate(nil) } }
    }
}

struct LoginToggle: View {
    @State private var isOn = SMAppService.mainApp.status == .enabled
    @State private var problem: String?

    var body: some View {
        // Only the user's own change registers or unregisters, not one read from macOS.
        Toggle("Open at login", isOn: Binding { isOn } set: { on in
            do {
                on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister()
                problem = nil
            } catch {
                // The user turned it off under Login Items: only they can turn it on again there.
                problem = SMAppService.mainApp.status == .requiresApproval ? "Turned off in macOS" : error.localizedDescription
            }
            isOn = SMAppService.mainApp.status == .enabled
        })
        .onAppear(perform: check)
        // The user may come back from macOS's settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in check() }
        if let problem {
            HStack {
                ProblemLine(text: problem)
                Spacer(minLength: 8)
                Button("Open Settings") { SMAppService.openSystemSettingsLoginItems() }
            }
        }
    }

    private func check() {
        isOn = SMAppService.mainApp.status == .enabled
        if isOn { problem = nil }
    }
}

extension EnvironmentValues {
    /// Opens the introduction.
    @Entry var showIntroduction: @MainActor () -> Void = {}
    /// Opens the side panel next to the settings.
    @Entry var showPanel: @MainActor () -> Void = {}
}
