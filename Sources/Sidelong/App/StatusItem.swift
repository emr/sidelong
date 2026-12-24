import SwiftUI
import AppKit
import Combine

/// The icon in the menu bar, with the modules' short statuses. A click opens and closes the side panel, and a right-click
/// or Control-click shows the menu. Without the panel every click shows the menu.
///
/// It isn't SwiftUI's `MenuBarExtra`, because that can't tell the clicks apart.
@MainActor
final class StatusItem: NSObject {
    private let modules: ModuleRegistry
    private let panel: SidePanel
    private var item: NSStatusItem?
    private var subscriptions: [AnyCancellable] = []

    init(_ modules: ModuleRegistry, _ panel: SidePanel) {
        self.modules = modules
        self.panel = panel
        super.init()
        NotificationCenter.default.publisher(for: NSApplication.didFinishLaunchingNotification).first().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.start() }
        }
        .store(in: &subscriptions)
    }

    private func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        guard let button = item.button else { return }
        button.image = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent", accessibilityDescription: "Sidelong")
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])   // when a menu opens too
        // The modules say so just before something changes.
        modules.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
            MainActor.assumeIsolated { self?.update() }
        }
        .store(in: &subscriptions)
        update()
    }

    private func update() {
        let title = modules.enabled.compactMap(\.menuBarText).joined(separator: " | ")
        if item?.button?.title != title { item?.button?.title = title }
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true
        if panel.isEnabled, !wantsMenu { panel.menuBarClicked() } else { showMenu() }
    }

    private func showMenu() {
        // The item only has a menu while it's open: with one, every click would show it.
        item?.menu = makeMenu()
        item?.button?.performClick(nil)
        item?.menu = nil
    }

    func makeMenu() -> NSMenu {
        if #available(macOS 14.4, *) {
            return NSHostingMenu(rootView: MenuBarMenu().environmentObject(modules).environmentObject(panel))
        }
        // Without the modules' numbers, which are SwiftUI views.
        let menu = NSMenu()
        for (title, action, key) in [("Open Sidelong", #selector(openWindow), "o"), ("Refresh", #selector(refresh), "r"),
                                     ("Quit", #selector(quit), "q")] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
        }
        return menu
    }

    @objc private func openWindow() { MainWindowController.show() }
    @objc private func refresh() { modules.refreshAll(.user) }
    @objc private func quit() { NSApp.terminate(nil) }
}
