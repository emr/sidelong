import SwiftUI
import AppKit
import Combine

/// The icon in the menu bar, with the modules' short statuses. A click shows the menu, except while the side panel is on and
/// the main window closed: then it opens and closes the panel, and a right-click or Control-click shows the menu.
///
/// It isn't SwiftUI's `MenuBarExtra`, because that always shows the menu.
@MainActor
final class StatusItem: NSObject {
    private let modules: ModuleRegistry
    private let panel: SidePanel
    private let showSettings: (_ page: String?) -> Void
    private var item: NSStatusItem?
    private lazy var menu = makeMenu()
    private var title: String?
    private var subscriptions: [AnyCancellable] = []

    init(_ modules: ModuleRegistry, _ panel: SidePanel, showSettings: @escaping (_ page: String?) -> Void) {
        self.modules = modules
        self.panel = panel
        self.showSettings = showSettings
        super.init()
        on(NSApplication.didFinishLaunchingNotification) { $0.start() }
    }

    private func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        guard let button = item.button else { return }
        button.image = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        // For VoiceOver, which has no right-click.
        button.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Show menu") { [weak self] in
            DispatchQueue.main.async { self?.showMenu() }
            return true
        }])
        menu.update()
        hideExtraSeparators()

        // The modules and the panel say so just before something changes.
        let soon = OncePerTurn { [weak self] in self?.updateTitle() }
        modules.objectWillChange.sink { MainActor.assumeIsolated { soon() } }.store(in: &subscriptions)
        panel.$isEnabled.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.attachMenu() }
        }
        .store(in: &subscriptions)
        // Everything that can open or close the main window. A window is still there while it says that it will close.
        for name in [NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSWindow.didChangeOcclusionStateNotification] {
            on(name) { me in DispatchQueue.main.async { me.attachMenu() } }
        }
        on(NSMenu.didBeginTrackingNotification, of: menu) { $0.hideExtraSeparators() }
        for name in [NSMenu.didAddItemNotification, NSMenu.didRemoveItemNotification] {
            on(name, of: menu) { me in DispatchQueue.main.async { me.hideExtraSeparators() } }
        }
        updateTitle()
    }

    private func on(_ name: Notification.Name, of object: AnyObject? = nil,
                    _ action: @escaping @MainActor (StatusItem) -> Void) {
        NotificationCenter.default.publisher(for: name, object: object).sink { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        .store(in: &subscriptions)
    }

    private func updateTitle() {
        let title = modules.enabled.compactMap(\.menuBarText).joined(separator: " | ")
        guard let button = item?.button, title != self.title else { return }
        self.title = title
        button.title = title
        button.setAccessibilityLabel(title.isEmpty ? "Sidelong" : "Sidelong, \(title)")
    }

    // MARK: Clicks

    nonisolated static func clickOpensPanel(isPanelOn: Bool, isWindowOpen: Bool) -> Bool { isPanelOn && !isWindowOpen }

    /// `keys` are the ones held down now: newer macOS versions may leave them out of the event. VoiceOver presses the icon
    /// with Control and Option, which isn't a Control-click.
    nonisolated static func wantsMenu(_ type: NSEvent.EventType?, _ flags: NSEvent.ModifierFlags,
                                      keys: NSEvent.ModifierFlags) -> Bool {
        let all = flags.union(keys)
        return type == .rightMouseUp || type == .rightMouseDown || all.contains(.control) && !all.contains(.option)
    }

    /// While the item has a menu, macOS shows it with every click and `clicked` isn't called.
    private func attachMenu() {
        let opensPanel = Self.clickOpensPanel(isPanelOn: panel.isEnabled, isWindowOpen: MainWindowController.isOpen)
        let wanted = opensPanel ? nil : menu
        if item?.menu !== wanted { item?.menu = wanted }
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let wantsMenu = Self.wantsMenu(event?.type, event?.modifierFlags ?? [], keys: NSEvent.modifierFlags)
        if wantsMenu { showMenu() } else { panel.toggle() }
    }

    private func showMenu() {
        item?.menu = menu
        item?.button?.performClick(nil)   // returns when the menu closes
        attachMenu()
    }

    // MARK: Menu

    private func makeMenu() -> NSMenu {
        if #available(macOS 14.4, *) {
            return NSHostingMenu(rootView: MenuBarMenu(showSettings: showSettings).environmentObject(modules).environmentObject(panel))
        }
        // Without the modules' numbers, which are SwiftUI views.
        let menu = NSMenu()
        for (title, action, key) in [("Open Sidelong", #selector(openWindow), "o"), ("Refresh", #selector(refresh), "r"),
                                     ("Settings…", #selector(openSettings), ","), ("Send Feedback…", #selector(sendFeedback), ""), ("Quit", #selector(quit), "q")] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
        }
        return menu
    }

    private func hideExtraSeparators() { Self.hideExtraSeparators(in: menu) }

    /// SwiftUI puts a separator before and after each section, also at the ends and twice between two of them.
    static func hideExtraSeparators(in menu: NSMenu) {
        var last: NSMenuItem?   // the separator to keep if an item follows
        var hasItems = false
        for item in menu.items where item.isSeparatorItem || !item.isHidden {
            if item.isSeparatorItem {
                item.isHidden = !hasItems || last != nil
                if !item.isHidden { last = item }
            } else {
                hasItems = true
                last = nil
            }
        }
        last?.isHidden = true
    }

    @objc private func openWindow() { MainWindowController.show() }
    @objc private func openSettings() { showSettings(nil) }
    @objc private func sendFeedback() { showSettings(SettingsPage.feedback) }
    @objc private func refresh() { modules.refreshAll(.user) }
    @objc private func quit() { NSApp.terminate(nil) }
}

/// The menu of the menu-bar icon: each module's quick numbers, plus a way back to the window.
private struct MenuBarMenu: View {
    let showSettings: (_ page: String?) -> Void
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
            Button("Settings…") { showSettings(nil) }.keyboardShortcut(",")
            Button("Send Feedback…") { showSettings(SettingsPage.feedback) }
            UpdateMenuItem()
            Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
    }
}
