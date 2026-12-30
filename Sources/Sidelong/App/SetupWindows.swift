import SwiftUI
import AppKit
import Combine

/// Sidelong's windows besides the dashboard: the settings, and the introduction for a new user. A page of either can be the setup of the
/// workspace, so they open on a screen that has room for them and shows this Mac.
@MainActor
final class SetupWindows: NSObject, NSWindowDelegate {
    /// Not taken for the dashboard's window.
    final class Window: NSWindow {}

    private enum Kind { case settings, introduction }

    private let modules: ModuleRegistry
    private let panel: SidePanel
    private let alerts: AlertCenter
    private let place = SettingsPlace()
    private let introduction = Introduction()
    private var windows: [Kind: Window] = [:]
    private var subscriptions: [AnyCancellable] = []
    /// The settings opened the panel, to show what they change.
    private var hasOpenedPanel = false

    init(_ modules: ModuleRegistry, _ panel: SidePanel, _ alerts: AlertCenter) {
        self.modules = modules
        self.panel = panel
        self.alerts = alerts
        super.init()
        NotificationCenter.default.publisher(for: NSApplication.didFinishLaunchingNotification).first().sink { [weak self] _ in
            MainActor.assumeIsolated { if Introduction.isPending { self?.showIntroduction() } }
        }
        .store(in: &subscriptions)
        // Once it was closed, it's the user who opens it again.
        panel.$isOpen.filter { !$0 }.sink { [weak self] _ in self?.hasOpenedPanel = false }.store(in: &subscriptions)
        // Full screen, the dashboard takes the only screen to a space of its own. What's open there comes along.
        NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification).sink { [weak self] note in
            let dashboard = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let dashboard, MainWindowController.isDashboard(dashboard) else { return }
                for w in self.windows.values where w.isVisible && w.screen == dashboard.screen { w.makeKeyAndOrderFront(nil) }
            }
        }
        .store(in: &subscriptions)
    }

    /// At the page it was at last, if none is given.
    func showSettings(_ page: String? = nil) {
        let pages = SettingsPage.all(modules)
        if let page = pages.first(where: { $0.id == page ?? place.page }) ?? pages.first { place.open(page) }
        show(.settings)
    }

    func showIntroduction() { show(.introduction) }

    private func show(_ kind: Kind) {
        let w = windows[kind] ?? make(kind)
        windows[kind] = w
        if w.isMiniaturized { w.deminiaturize(nil) }
        // The setup itself can take the monitor it's on to another computer.
        if w.screen?.displayId.map(modules.coveredScreens.contains) ?? true { place(w) }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    private func make(_ kind: Kind) -> Window {
        let isSettings = kind == .settings, size = isSettings ? NSSize(width: 760, height: 680) : NSSize(width: 640, height: 640)
        let w = Window(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                       backing: .buffered, defer: true)
        w.title = isSettings ? "Settings" : "Introduction"
        w.isReleasedWhenClosed = false
        w.delegate = self
        // Over another app's full screen, and not on the space where it was last.
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.contentMinSize = Self.minSize
        if !isSettings {
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
        }
        let content = NSHostingController(rootView: content(of: kind))
        content.sizingOptions = []      // the window sets the size
        content.sceneBridgingOptions = isSettings ? .all : []
        w.contentViewController = content
        w.setContentSize(size)
        place(w)
        return w
    }

    private func place(_ w: NSWindow) {
        if let screen { w.setFrame(Self.frame(w.frame.size, in: screen.visibleFrame, beside: panel.openFrame), display: true) }
    }

    /// The panel comes out next to the settings, so that the user sees what they've changed on it.
    private func showPanel() {
        guard let w = windows[.settings] else { return }
        if !panel.isOpen {
            panel.open(takesKeyboard: false)
            hasOpenedPanel = true
        }
        guard let open = panel.openFrame, open.intersects(w.frame), let area = w.screen?.visibleFrame else { return }
        w.setFrame(Self.frame(w.frame.size, in: area, beside: open), display: true, animate: true)
    }

    private func content(of kind: Kind) -> AnyView {
        let view = switch kind {
        case .settings: AnyView(SettingsView(place: place))
        case .introduction: AnyView(IntroductionView(introduction: introduction) { [weak self] in self?.windows[.introduction]?.close() })
        }
        return AnyView(view.environmentObject(modules).environmentObject(panel).environmentObject(alerts)
            .environment(\.showSettings) { [weak self] in self?.showSettings($0) }
            .environment(\.showIntroduction) { [weak self] in self?.showIntroduction() }
            .environment(\.showPanel) { [weak self] in self?.showPanel() })
    }

    func windowWillClose(_ notification: Notification) {
        guard let kind = windows.first(where: { $0.value === notification.object as? NSWindow })?.key, let w = windows.removeValue(forKey: kind) else { return }
        // It isn't done closing yet.
        DispatchQueue.main.async { w.contentViewController = nil }
        switch kind {
        case .settings:
            place.close()
            if hasOpenedPanel, !panel.isPinned { panel.close() }
            hasOpenedPanel = false      // pinned, it's the user's
        case .introduction: introductionEnded()
        }
    }

    /// The user went through it, or closed it on the way.
    private func introductionEnded() {
        introduction.close()
        // The user may have turned the panel off in it. The menu-bar icon shouldn't be all that's left.
        if !panel.isEnabled, !MainWindowController.isOpen { MainWindowController.show() }
        guard Introduction.isPending else { return }
        Introduction.isPending = false
        alerts.introductionEnded()
        if panel.isEnabled { panel.introduce() }
    }

    // MARK: Place

    private var screen: NSScreen? {
        let all = NSScreen.screens, edge = MainWindowController.edge, covered = modules.coveredScreens
        let best = Self.best(all.map { s in
            .init(isCovered: s.displayId.map(covered.contains) ?? false, isEdge: s == edge, hasPointer: NSMouseInRect(NSEvent.mouseLocation, s.frame, false))
        })
        return best.map { all[$0] }
    }

    struct Screen { var isCovered = false, isEdge = false, hasPointer = false }

    /// Which screen to open on: one that shows this Mac, rather not the narrow XENEON EDGE, and of those the one the user is at.
    nonisolated static func best(_ screens: [Screen]) -> Int? {
        func order(_ s: Screen) -> (Int, Int, Int) { (s.isCovered ? 1 : 0, s.isEdge ? 1 : 0, s.hasPointer ? 0 : 1) }
        return screens.indices.min { order(screens[$0]) < order(screens[$1]) }
    }

    private nonisolated static let minSize = NSSize(width: 520, height: 480)

    /// In the middle, or of what the open panel leaves free, so that both are seen.
    nonisolated static func frame(_ size: NSSize, in area: NSRect, beside panel: NSRect?) -> NSRect {
        var free = area
        if let panel, panel.intersects(area), panel.minX - area.minX >= minSize.width { free.size.width = panel.minX - area.minX }
        let width = min(size.width, free.width), height = min(size.height, free.height)
        return NSRect(x: (free.midX - width / 2).rounded(), y: (free.midY - height / 2).rounded(), width: width, height: height)
    }
}

extension ModuleRegistry {
    var coveredScreens: Set<CGDirectDisplayID> { enabled.reduce(into: []) { $0.formUnion($1.coveredScreens) } }
}
