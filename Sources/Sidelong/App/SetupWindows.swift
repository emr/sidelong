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
    private var launch: AnyCancellable?

    init(_ modules: ModuleRegistry, _ panel: SidePanel, _ alerts: AlertCenter) {
        self.modules = modules
        self.panel = panel
        self.alerts = alerts
        super.init()
        launch = NotificationCenter.default.publisher(for: NSApplication.didFinishLaunchingNotification).first().sink { [weak self] _ in
            MainActor.assumeIsolated { if Introduction.isPending { self?.showIntroduction() } }
        }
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
        w.contentMinSize = NSSize(width: 520, height: 480)
        if !isSettings {
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
        }
        let content = NSHostingController(rootView: content(of: kind))
        content.sizingOptions = []      // the window sets the size
        content.sceneBridgingOptions = isSettings ? .all : []
        w.contentViewController = content
        if let screen { w.setFrame(Self.frame(NSSize(width: size.width, height: size.height), in: screen.visibleFrame, beside: panel.openFrame), display: false) }
        return w
    }

    private func content(of kind: Kind) -> AnyView {
        let view = switch kind {
        case .settings: AnyView(SettingsView(place: place))
        case .introduction: AnyView(IntroductionView(introduction: introduction) { [weak self] in self?.windows[.introduction]?.close() })
        }
        return AnyView(view.environmentObject(modules).environmentObject(panel).environmentObject(alerts)
            .environment(\.showSettings) { [weak self] in self?.showSettings($0) }
            .environment(\.showIntroduction) { [weak self] in self?.showIntroduction() })
    }

    func windowWillClose(_ notification: Notification) {
        guard let kind = windows.first(where: { $0.value === notification.object as? NSWindow })?.key, let w = windows.removeValue(forKey: kind) else { return }
        // It isn't done closing yet.
        DispatchQueue.main.async { w.contentViewController = nil }
        switch kind {
        case .settings: place.close()
        case .introduction: introductionEnded()
        }
    }

    /// The user went through it, or closed it on the way.
    private func introductionEnded() {
        introduction.close()
        guard Introduction.isPending else { return }
        Introduction.isPending = false
        alerts.introductionEnded()
        if panel.isEnabled { panel.introduce() } else if !MainWindowController.isOpen { MainWindowController.show() }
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

    /// In the middle, or of what the open panel leaves free, so that both are seen.
    nonisolated static func frame(_ size: NSSize, in area: NSRect, beside panel: NSRect?) -> NSRect {
        var free = area
        if let panel, panel.intersects(area), panel.minX - area.minX >= size.width { free.size.width = panel.minX - area.minX }
        let width = min(size.width, free.width), height = min(size.height, free.height)
        return NSRect(x: (free.midX - width / 2).rounded(), y: (free.midY - height / 2).rounded(), width: width, height: height)
    }
}

extension ModuleRegistry {
    var coveredScreens: Set<CGDirectDisplayID> { enabled.reduce(into: []) { $0.formUnion($1.coveredScreens) } }
}
