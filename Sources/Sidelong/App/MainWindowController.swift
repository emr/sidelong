import SwiftUI
import AppKit
import Combine

/// Opens the dashboard full screen on the XENEON EDGE the first time, then keeps the window where the user left it
/// across relaunches (display, frame, full screen).
///
/// SwiftUI marks this window "no full screen" (`.fullScreenNone`), which turns the green button into a plain
/// zoom; DashboardWindow opts back in with `.windowFullScreenBehavior(.enabled)`, and `allowFullScreen` covers
/// macOS 14 and the restore at launch.
///
/// SwiftUI autosaves the frame ("NSWindow Frame main") but never restores it, and overwrites it with its
/// default placement on launch, so the windowed frame is kept under our own key.
@MainActor
final class MainWindowController: ObservableObject {
    private weak var window: NSWindow?
    private var inTransition = false
    /// It opened without the display it was full screen on: nothing is saved until it's back there, so its place isn't lost.
    private var isAway = false
    private var subscriptions: [AnyCancellable] = []

    private static let fullScreenKey = "app.fullScreen"
    private static var hasOpened = false
    private static let frameKey = "app.windowFrame"
    private static let displayKey = "app.fullScreenDisplay"

    /// Opens the window or brings it to the front. SwiftUI's action for it, set by the app.
    private static var open: () -> Void = {}
    static func setOpen(_ action: @escaping () -> Void) { open = action }
    static func show() {
        open()
        NSApp.activate(ignoringOtherApps: true)
    }
    /// Also when it's on another space or minimized, which is when `canBecomeMain` is false.
    static var isOpen: Bool { NSApp.windows.contains { isDashboard($0) && ($0.isMiniaturized || $0.isVisible) } }
    /// The panel can't become the main window, and the others are the settings and the introduction.
    static func isDashboard(_ w: NSWindow) -> Bool { (w.isMiniaturized || w.canBecomeMain) && !(w is SetupWindows.Window) }

    func attach(_ w: NSWindow) {
        guard window !== w else { return }
        let isLaunch = !Self.hasOpened
        Self.hasOpened = true
        // macOS 15 doesn't open it in the first place (`opensAtLaunch`).
        if isLaunch, SidePanel.replacesWindow, #unavailable(macOS 15.0) { return closeAtLaunch(w) }
        window = w
        subscriptions = []
        Self.allowFullScreen(w)
        w.acceptsMouseMovedEvents = true   // so the side panel's screen edge also works while this window is in front

        // Read before observing: SwiftUI's initial placement would otherwise overwrite it.
        let d = UserDefaults.standard
        let isFirstOnEdge = !Self.wasUsed && Self.edge != nil
        // A window that has always been full screen has no frame of its own. Without one, macOS may take another display.
        let savedFrame = d.string(forKey: Self.frameKey).map(NSRectFromString) ?? Self.edge?.visibleFrame
        let placement = Self.placement(isFirstOnEdge: isFirstOnEdge, wasFullScreen: d.bool(forKey: Self.fullScreenKey),
                                       display: d.string(forKey: Self.displayKey), connected: NSScreen.screens.compactMap(\.uuid))
        isAway = placement == .away

        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ action: @escaping (MainWindowController) -> Void) {
            nc.publisher(for: name, object: w)
                .sink { [weak self] _ in if let self { action(self) } }
                .store(in: &subscriptions)
        }
        on(NSWindow.willEnterFullScreenNotification) { $0.inTransition = true }
        on(NSWindow.willExitFullScreenNotification) { $0.inTransition = true }
        on(NSWindow.didEnterFullScreenNotification) { $0.fullScreenChanged(true) }
        on(NSWindow.didExitFullScreenNotification) { $0.fullScreenChanged(false) }
        on(NSWindow.didMoveNotification) { $0.saveFrame() }
        on(NSWindow.didChangeScreenNotification) { $0.saveDisplay() }
        on(NSWindow.didEndLiveResizeNotification) { $0.saveFrame() }

        // After SwiftUI has placed the window: put it back where it was (same display), then re-enter
        // full screen there if it was full screen when the app last ran.
        DispatchQueue.main.async {
            guard !w.styleMask.contains(.fullScreen) else { return }
            if let savedFrame { Self.move(w, to: savedFrame) }
            if placement == .fullScreen {
                Self.allowFullScreen(w)
                w.toggleFullScreen(nil)
            }
        }
        // Back at the desk, it goes back to its place.
        nc.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.cameBack() } }
            .store(in: &subscriptions)
    }

    enum Placement: Equatable { case fullScreen, windowed, away }

    /// How the window opens. `display` is the one it was full screen on, which an older version didn't remember.
    nonisolated static func placement(isFirstOnEdge: Bool, wasFullScreen: Bool, display: String?, connected: [String]) -> Placement {
        if isFirstOnEdge { return .fullScreen }
        guard wasFullScreen else { return .windowed }
        return display.map(connected.contains) ?? true ? .fullScreen : .away
    }

    private func cameBack() {
        guard isAway, let w = window, let display = UserDefaults.standard.string(forKey: Self.displayKey),
              let screen = NSScreen.screens.first(where: { $0.uuid == display }) else { return }
        isAway = false
        if w.styleMask.contains(.fullScreen) { return }
        Self.move(w, to: screen.visibleFrame)
        Self.allowFullScreen(w)
        w.toggleFullScreen(nil)
    }

    /// Nothing is saved until the user opens it: SwiftUI's placement would replace the user's.
    private func closeAtLaunch(_ w: NSWindow) {
        DispatchQueue.main.async { [weak self] in
            w.close()
            guard let self else { return }
            NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification, object: w).first()
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.attach(w) } }
                .store(in: &self.subscriptions)
        }
    }

    /// Whether the window was open before, and whether it was full screen when it was last used.
    static var wasUsed: Bool { [frameKey, fullScreenKey].contains { UserDefaults.standard.object(forKey: $0) != nil } }
    /// Whether Sidelong ran before in this account. Only before there's a window: SwiftUI's own key is there as soon as one opens.
    static var ranBefore: Bool { wasUsed || UserDefaults.standard.object(forKey: "NSWindow Frame main") != nil }
    static var wasFullScreen: Bool { UserDefaults.standard.bool(forKey: fullScreenKey) }

    /// The Corsair XENEON EDGE, the screen the window is made for.
    static var edge: NSScreen? {
        NSScreen.screens.first { $0.localizedName.localizedCaseInsensitiveContains("XENEON EDGE") }
    }

    private static func allowFullScreen(_ w: NSWindow) {
        w.collectionBehavior.remove(.fullScreenNone)
        w.collectionBehavior.insert(.fullScreenPrimary)
    }

    private func fullScreenChanged(_ on: Bool) {
        inTransition = false
        guard !isAway || on else { return }
        isAway = false
        UserDefaults.standard.set(on, forKey: Self.fullScreenKey)
        saveDisplay()
    }

    private func saveDisplay() {
        guard let w = window, w.styleMask.contains(.fullScreen), !inTransition, let display = w.screen?.uuid else { return }
        UserDefaults.standard.set(display, forKey: Self.displayKey)
    }

    /// The windowed frame only: full-screen frames and transitions are skipped.
    private func saveFrame() {
        guard let w = window, !inTransition, !isAway, !w.styleMask.contains(.fullScreen) else { return }
        UserDefaults.standard.set(NSStringFromRect(w.frame), forKey: Self.frameKey)
    }

    /// Puts the window on the display the frame overlaps most, clamped to that display.
    /// (`setFrame(from:)` isn't used: when the saved frame doesn't fit exactly, it moves the window to another display.)
    private static func move(_ w: NSWindow, to frame: NSRect) {
        func overlap(_ s: NSScreen) -> CGFloat { let r = s.frame.intersection(frame); return r.isNull ? 0 : r.width * r.height }
        guard frame.width > 0, frame.height > 0,
              let screen = NSScreen.screens.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0
        else { return }
        let area = screen.visibleFrame
        var f = frame
        f.size.width = min(f.width, area.width)
        f.size.height = min(f.height, area.height)
        f.origin.x = min(max(f.minX, area.minX), area.maxX - f.width)
        f.origin.y = min(max(f.minY, area.minY), area.maxY - f.height)
        w.setFrame(f, display: true)
    }
}

extension Scene {
    /// Whether macOS opens this window at launch, or only when the user asks for it.
    func opensAtLaunch(_ on: Bool) -> some Scene {
        if #available(macOS 15.0, *) {
            return defaultLaunchBehavior(on ? .automatic : .suppressed).restorationBehavior(on ? .automatic : .disabled)
        } else {
            return self
        }
    }
}

extension View {
    /// Lets the green button (and ⌃⌘F) enter macOS full screen; SwiftUI disables it for this window otherwise.
    @ViewBuilder func allowsNativeFullScreen() -> some View {
        if #available(macOS 15.0, *) { windowFullScreenBehavior(.enabled) } else { self }
    }
}

/// Hands the hosting NSWindow to `onWindow` once the view is in a window.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { Probe(onWindow) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Probe: NSView {
        let onWindow: (NSWindow) -> Void
        init(_ onWindow: @escaping (NSWindow) -> Void) { self.onWindow = onWindow; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow(window) }
        }
    }
}
