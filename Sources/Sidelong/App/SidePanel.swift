import SwiftUI
import AppKit
import Carbon.HIToolbox
import Combine

/// The dashboard as a panel that slides in from the right edge of the screen, for desks without a XENEON EDGE. It lies
/// over the other windows and doesn't take the keyboard from the app in front until it's needed.
///
/// It opens when the pointer rests at the edge, with ⌃⌥S, with the link `sidelong://panel`, and, while the main window is
/// closed, with a click on the menu-bar icon. It closes with a click elsewhere or on the icon, Esc or the shortcut, or when
/// the pointer that opened it leaves. Pinned, it stays.
@MainActor
final class SidePanel: ObservableObject {
    static let enabledKey = "app.sidePanel"
    private static let pinnedKey = "app.sidePanelPinned"

    @Published private(set) var isEnabled = UserDefaults.standard.bool(forKey: enabledKey)
    @Published private(set) var isPinned = UserDefaults.standard.bool(forKey: pinnedKey)

    /// Made each time it opens.
    var content: () -> AnyView = { AnyView(EmptyView()) }
    private let modules: ModuleRegistry
    private var window: Panel?
    /// By number, because macOS makes new objects when the screens change.
    private var screenNumber: CGDirectDisplayID?
    private var screen: NSScreen? { NSScreen.screens.first { $0.displayId == screenNumber } }
    @Published private(set) var isOpen = false
    private var opened = Date.distantPast
    /// Opened by the pointer and not clicked yet, so it also closes when the pointer leaves.
    private var followsPointer = false
    private var hotKey: HotKey?
    private var monitors: [Any] = []
    private var edgeTimer: Timer?, leaveTimer: Timer?
    private var subscriptions: [AnyCancellable] = []

    init(_ modules: ModuleRegistry) {
        self.modules = modules
        if Self.setDefault() { isEnabled = true }
        // Windows and events need the app to be running.
        NotificationCenter.default.publisher(for: NSApplication.didFinishLaunchingNotification).first().sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isEnabled else { return }
                self.start()
                // It comes back, and doesn't take the keys from another app.
                if self.isPinned { self.open(takesKeyboard: false) }
            }
        }
        .store(in: &subscriptions)
    }

    /// The panel is on from the start for a new user without a XENEON EDGE. True if this turned it on.
    private static func setDefault() -> Bool {
        let d = UserDefaults.standard
        guard d.object(forKey: enabledKey) == nil else { return false }
        let on = MainWindowController.edge == nil && !MainWindowController.ranBefore
        d.set(on, forKey: enabledKey)
        return on
    }

    /// With the panel on, the window only opens at launch for who uses it full screen, such as on a XENEON EDGE.
    static var replacesWindow: Bool {
        UserDefaults.standard.bool(forKey: enabledKey) && MainWindowController.edge == nil
            && !MainWindowController.wasFullScreen
    }

    /// `shows`: the user sees at once what they've turned on, or what's there instead.
    func setEnabled(_ on: Bool, shows: Bool = true) {
        guard on != isEnabled else { return }
        isEnabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on {
            start()
            if shows { open() }
        } else {
            stop()
            // The menu-bar icon shouldn't be all that's left.
            if shows, !MainWindowController.isOpen { MainWindowController.show() }
        }
    }

    func setPinned(_ on: Bool) {
        isPinned = on
        followsPointer = false
        UserDefaults.standard.set(on, forKey: Self.pinnedKey)
    }

    // MARK: Opening and closing

    func toggle() { isOpen ? close() : open() }

    /// Opens it on the screen with the pointer. `takesKeyboard`: so that Esc closes it.
    func open(takesKeyboard: Bool = true) {
        guard isEnabled else { return }
        if !isOpen {
            isOpen = true
            opened = Date()
            followsPointer = false
            let w = window ?? makeWindow()
            window = w
            if !(w.contentView is Content) {
                w.contentView = Content(rootView: content())
            }
            screenNumber = Self.screenWithPointer?.displayId
            guard let end = frame else { return isOpen = false }
            if !w.isVisible {
                w.alphaValue = 0
                w.setFrame(Self.reducesMotion ? end : startFrame(end), display: false)
            }
            w.orderFrontRegardless()
            animate { $0.setFrame(end, display: true); $0.alphaValue = 1 }
            modules.refreshAll(.windowActivated)
        }
        if takesKeyboard { window?.makeKey() }
    }

    /// Shows a new user where it is, until they touch it: answering macOS's questions of a first launch is a click elsewhere.
    func introduce() {
        open(takesKeyboard: false)
        isIntroduction = isOpen
    }

    /// Where it is while it's open.
    var openFrame: NSRect? { isOpen ? frame : nil }

    func close() {
        guard isOpen, let w = window else { return }
        isOpen = false
        isIntroduction = false
        leaveTimer?.invalidate()
        let end = Self.reducesMotion ? w.frame : startFrame(w.frame)
        animate { $0.setFrame(end, display: true); $0.alphaValue = 0 } then: { [weak self] in
            guard let self, !self.isOpen else { return }
            w.orderOut(nil)
            w.contentView = nil   // a closed panel costs nothing
        }
    }

    /// Fits it to its screen again, e.g. after the UI scale changed.
    func place() {
        guard isOpen, let frame else { return }
        window?.setFrame(frame, display: true)
    }

    private func makeWindow() -> Panel {
        let w = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        w.title = "Sidelong"
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = true
        w.onEscape = { [weak self] in self?.close() }
        w.onClick = { [weak self] in
            self?.followsPointer = false
            self?.isIntroduction = false
        }
        return w
    }

    private static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func animate(_ change: (Panel) -> Void, then done: @escaping @MainActor () -> Void = {}) {
        guard let window else { return }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.22
            c.timingFunction = CAMediaTimingFunction(name: .easeOut)
            change(window.animator())
        } completionHandler: { MainActor.assumeIsolated { done() } }
    }

    // MARK: Place

    nonisolated private static let margin: CGFloat = 8

    private var frame: NSRect? {
        screen.map { Self.frame(in: $0.visibleFrame, scale: UIScale.saved) }
    }

    nonisolated static func frame(in area: NSRect, scale: Double) -> NSRect {
        let width = min(400 * scale, area.width - 2 * margin)
        return NSRect(x: area.maxX - margin - width, y: area.minY + margin, width: width, height: area.height - 2 * margin)
    }

    /// Where it slides in from: outside the screen, or from close by when another screen begins there.
    private func startFrame(_ end: NSRect) -> NSRect {
        guard let screen else { return end }
        let all = NSScreen.screens.map(\.frame)
        let outside = Self.isOuterEdge(NSPoint(x: screen.frame.maxX - 1, y: screen.frame.midY), all, corner: 0)
        return end.offsetBy(dx: outside ? screen.frame.maxX - end.minX : 40, dy: 0)
    }

    /// Not the XENEON EDGE, where the dashboard has its window and every touch moves the pointer.
    private static var screenWithPointer: NSScreen? {
        let all = NSScreen.screens, edge = MainWindowController.edge, others = all.filter { $0 != edge }
        return others.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? others.first ?? all.first
    }

    /// Whether a point lies at the right edge of a screen where no other screen begins. The corners don't count: they
    /// belong to the menu bar and to macOS's hot corners.
    nonisolated static func isOuterEdge(_ p: NSPoint, _ screens: [NSRect], corner: CGFloat = 40) -> Bool {
        guard let s = screens.first(where: { NSMouseInRect(p, $0, false) }) else { return false }
        return p.x >= s.maxX - 1.5 && p.y > s.minY + corner && p.y < s.maxY - corner
            && !screens.contains { abs($0.minX - s.maxX) < 1 && p.y > $0.minY && p.y < $0.maxY }
    }

    // MARK: Pointer and shortcut

    private func start() {
        guard monitors.isEmpty else { return }
        setShortcut()
        // Other apps' events come in through a global monitor and Sidelong's own through a local one. Watching the pointer
        // needs no permission.
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
            },
            NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                // Of its own clicks only those in the main window: the others are in the panel and its menus, or in the settings, whose
                // changes the user can see on the panel.
                MainActor.assumeIsolated {
                    if event.type == .mouseMoved || event.window.map(MainWindowController.isDashboard) ?? false { self?.handle(event) }
                }
                return event
            },
        ].compactMap { $0 }
        // The user went on in another app, e.g. in the window a card opened.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    // Just after it opened, that's the app that had the focus before.
                    guard let self, self.isOpen, app?.processIdentifier != getpid(),
                          Date().timeIntervalSince(self.opened) > 1, !self.staysOpen else { return }
                    self.close()
                }
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.screensChanged() } }
            .store(in: &subscriptions)
        NSWorkspace.shared.publisher(for: \.isVoiceOverEnabled).dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.setShortcut() } }
            .store(in: &subscriptions)
    }

    /// ⌃⌥S is VoiceOver's own, for reading a sentence.
    private func setShortcut() {
        hotKey?.remove()
        hotKey = NSWorkspace.shared.isVoiceOverEnabled ? nil : HotKey(key: kVK_ANSI_S, modifiers: controlKey | optionKey) { [weak self] in self?.toggle() }
    }

    private func stop() {
        close()
        hotKey?.remove()
        hotKey = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        edgeTimer?.invalidate()
        subscriptions = []
    }

    private func screensChanged() {
        guard isOpen else { return }
        if screen == nil { screenNumber = Self.screenWithPointer?.displayId }
        place()
    }

    private func handle(_ event: NSEvent) {
        if event.type == .mouseMoved { return pointerMoved() }
        guard isOpen else { return }
        // macOS may report a click on the menu-bar icon here too, but that one is up to the icon.
        let isOnIcon = event.window == nil && Self.contains(event.locationInWindow, Self.iconFrames)
        if !isOnIcon, !staysOpen { close() }
    }

    private var staysOpen: Bool { isPinned || isIntroduction }
    /// It opened by itself after the introduction, and the user hasn't touched it yet.
    private var isIntroduction = false

    /// Every screen's menu bar has a copy of the icon, in a window of its own. One that isn't shown, for example without
    /// room next to the notch, can have a place that isn't in any menu bar.
    private static var iconFrames: [NSRect] {
        inMenuBar(NSApp.windows.filter { $0.level == .statusBar }.map(\.frame), screens: NSScreen.screens.map(\.frame))
    }

    nonisolated static func inMenuBar(_ frames: [NSRect], screens: [NSRect]) -> [NSRect] {
        frames.filter { f in screens.contains { $0.intersects(f) && abs($0.maxY - f.maxY) < 10 } }
    }

    /// Also up to the very top of the screen, where the pointer stops.
    nonisolated static func contains(_ p: NSPoint, _ frames: [NSRect]) -> Bool {
        frames.contains { p.x >= $0.minX && p.x <= $0.maxX && p.y >= $0.minY && p.y <= $0.maxY + 1 }
    }

    private func pointerMoved() {
        if isOpen {
            if followsPointer { watchLeaving() }
        } else if edgeTimer?.isValid != true, Self.isAtEdge {
            // A pointer that only passes by, or drags a scroll bar, doesn't open it.
            edgeTimer = .scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isOpen, Self.isAtEdge else { return }
                    self.open(takesKeyboard: false)
                    self.followsPointer = true
                }
            }
        }
    }

    private static var isAtEdge: Bool {
        let p = NSEvent.mouseLocation
        guard NSEvent.pressedMouseButtons == 0, isOuterEdge(p, NSScreen.screens.map(\.frame)),
              let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }), screen != MainWindowController.edge else { return false }
        let dock = UserDefaults(suiteName: "com.apple.dock")
        return !dockIsOnRight(frame: screen.frame, visible: screen.visibleFrame, orientation: dock?.string(forKey: "orientation"),
                              hides: dock?.bool(forKey: "autohide") ?? false)
    }

    /// Whether the Dock is at the right edge of this screen: there the pointer goes to reach it. One that hides itself can come up on any
    /// screen.
    nonisolated static func dockIsOnRight(frame: NSRect, visible: NSRect, orientation: String?, hides: Bool) -> Bool {
        visible.maxX < frame.maxX - 1 || hides && orientation == "right"
    }

    private var isPointerNear: Bool {
        guard let frame, let screen else { return false }
        // Up to the edge of the screen, where the pointer was when it opened.
        let area = NSRect(x: frame.minX - 12, y: screen.frame.minY, width: screen.frame.maxX - frame.minX + 13,
                          height: screen.frame.height)
        return NSMouseInRect(NSEvent.mouseLocation, area, false)
    }

    private func watchLeaving() {
        guard leaveTimer?.isValid != true, !isPointerNear else { return }
        leaveTimer = .scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.followsPointer, !self.isPointerNear, !self.staysOpen else { return }
                self.close()
            }
        }
    }

    // MARK: Window

    private final class Panel: NSPanel {
        var onEscape: () -> Void = {}
        var onClick: () -> Void = {}
        // Borderless windows can't by default: Esc and the API key fields need it.
        override var canBecomeKey: Bool { true }
        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown, event.keyCode == kVK_Escape { return onEscape() }
            if event.type == .leftMouseDown { onClick() }
            super.sendEvent(event)
        }
    }

    /// Takes the first click, although the app isn't in front.
    private final class Content: NSHostingView<AnyView> {
        required init(rootView: AnyView) {
            super.init(rootView: rootView)
            sizingOptions = []   // the panel sets the size
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

struct SidePanelView: View {
    let panel: SidePanel
    @AppStorage(UIScale.key) private var uiScale = 1.0

    var body: some View {
        let radius = Theme.Radius.panel * UIScale.clamped(uiScale)   // the dock's corners grow too
        DashboardView(isPanel: true)
            .environment(\.isOnGlass, true)
            .background { GlassSheet(radius: radius) }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onChange(of: uiScale) { panel.place() }
    }
}

/// Keeps the panel open, whatever the user does elsewhere.
struct PinButton: View {
    @EnvironmentObject var panel: SidePanel

    var body: some View {
        Button { panel.setPinned(!panel.isPinned) } label: {
            Image(systemName: panel.isPinned ? "pin.fill" : "pin").font(.system(size: 15))
                .foregroundStyle(panel.isPinned ? Theme.data : Theme.ink).roundButton()
        }
        .buttonStyle(.plain).accessibilityLabel("Keep open").accessibilityAddTraits(panel.isPinned ? .isSelected : [])
    }
}
