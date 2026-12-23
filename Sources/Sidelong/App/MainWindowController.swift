import SwiftUI
import AppKit
import Combine

/// Opens the dashboard full screen on the XENEON EDGE the first time, then keeps the window where the user left it
/// across relaunches (display, frame, full screen).
///
/// SwiftUI marks this window "no full screen" (`.fullScreenNone`), which turns the green button into a plain
/// zoom; DashboardView opts back in with `.windowFullScreenBehavior(.enabled)`, and `allowFullScreen` covers
/// macOS 14 and the restore at launch.
///
/// SwiftUI autosaves the frame ("NSWindow Frame main") but never restores it, and overwrites it with its
/// default placement on launch, so the windowed frame is kept under our own key.
@MainActor
final class MainWindowController: ObservableObject {
    private weak var window: NSWindow?
    private var inTransition = false
    private var subscriptions: [AnyCancellable] = []

    private static let fullScreenKey = "app.fullScreen"
    private static let frameKey = "app.windowFrame"

    func attach(_ w: NSWindow) {
        guard window !== w else { return }
        window = w
        subscriptions = []
        Self.allowFullScreen(w)

        // Read before observing: SwiftUI's initial placement would otherwise overwrite it.
        let d = UserDefaults.standard
        let edge = d.object(forKey: Self.frameKey) == nil && d.object(forKey: Self.fullScreenKey) == nil ? Self.edge : nil
        let savedFrame = edge?.visibleFrame ?? d.string(forKey: Self.frameKey).map(NSRectFromString)
        let restoreFullScreen = edge != nil || d.bool(forKey: Self.fullScreenKey)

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
        on(NSWindow.didEndLiveResizeNotification) { $0.saveFrame() }

        // After SwiftUI has placed the window: put it back where it was (same display), then re-enter
        // full screen there if it was full screen when the app last ran.
        DispatchQueue.main.async {
            guard !w.styleMask.contains(.fullScreen) else { return }
            if let savedFrame { Self.move(w, to: savedFrame) }
            if restoreFullScreen {
                Self.allowFullScreen(w)
                w.toggleFullScreen(nil)
            }
        }
    }

    /// The Corsair XENEON EDGE, the screen this app is made for.
    private static var edge: NSScreen? {
        NSScreen.screens.first { $0.localizedName.localizedCaseInsensitiveContains("XENEON EDGE") }
    }

    private static func allowFullScreen(_ w: NSWindow) {
        w.collectionBehavior.remove(.fullScreenNone)
        w.collectionBehavior.insert(.fullScreenPrimary)
    }

    private func fullScreenChanged(_ on: Bool) {
        inTransition = false
        UserDefaults.standard.set(on, forKey: Self.fullScreenKey)
    }

    /// The windowed frame only: full-screen frames and transitions are skipped.
    private func saveFrame() {
        guard let w = window, !inTransition, !w.styleMask.contains(.fullScreen) else { return }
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
