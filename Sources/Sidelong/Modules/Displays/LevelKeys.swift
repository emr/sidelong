import AppKit
import Combine
import Carbon.HIToolbox
import IOKit.hidsystem

/// Changes the brightness from the keyboard: with two shortcuts in every app, and with the keyboard's own brightness keys on a
/// Mac without a screen that macOS dims, where they do nothing. (With one, the other screens go along with it.)
@MainActor
final class LevelKeys: ObservableObject {
    @Published var hasShortcuts = UserDefaults.standard.object(forKey: "displays.shortcuts") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(hasShortcuts, forKey: "displays.shortcuts")
            if action != nil { setShortcuts() }
        }
    }
    /// They need Input Monitoring, so they're on by themselves only where the user has allowed that for the keyboards already.
    @Published var usesBrightnessKeys = UserDefaults.standard.object(forKey: "displays.brightnessKeys") as? Bool ?? InputMonitoring.isAllowed {
        didSet {
            UserDefaults.standard.set(usesBrightnessKeys, forKey: "displays.brightnessKeys")
            if usesBrightnessKeys, !InputMonitoring.isAllowed { InputMonitoring.request() }
            if action != nil { listen() }
        }
    }
    /// macOS doesn't use them itself.
    var areFree = false { didSet { if areFree != oldValue, action != nil { listen() } } }

    private var action: (@MainActor (_ up: Bool, _ ofAll: Bool) -> Void)?
    private var shortcuts: [HotKey] = []
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var voiceOver: AnyCancellable?

    /// `ofAll`: Shift was held too, for all screens instead of the one the pointer is on.
    func start(_ action: @escaping @MainActor (_ up: Bool, _ ofAll: Bool) -> Void) {
        stop()
        self.action = action
        setShortcuts()
        listen()
        // The keys lie elsewhere on another keyboard layout. Sidelong is hardly ever the app in front, and others hear of it later.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(layoutChanged), name: Self.layoutChange, object: nil, suspensionBehavior: .deliverImmediately)
        voiceOver = NSWorkspace.shared.publisher(for: \.isVoiceOverEnabled).dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.setShortcuts() }
    }

    private static let layoutChange = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
    @objc private func layoutChanged() { setShortcuts() }

    func stop() {
        action = nil
        DistributedNotificationCenter.default().removeObserver(self, name: Self.layoutChange, object: nil)
        voiceOver = nil
        setShortcuts()
        listen()
    }

    // MARK: Shortcuts

    /// As they're on the user's keyboard.
    @Published private(set) var down = "⌃⌥,"
    @Published private(set) var up = "⌃⌥."

    private func setShortcuts() {
        shortcuts.forEach { $0.remove() }
        shortcuts = []
        guard let action else { return }
        // Only as a pair: nobody wants a screen that only gets darker.
        var keys = (down: (code: kVK_ANSI_Comma, name: ","), up: (code: kVK_ANSI_Period, name: "."))
        if let down = HotKey.key(for: ","), let up = HotKey.key(for: "."), down.code != up.code { keys = (down, up) }
        (down, up) = ("⌃⌥\(keys.down.name)", "⌃⌥\(keys.up.name)")
        // They're VoiceOver's own for dragging.
        guard hasShortcuts, !NSWorkspace.shared.isVoiceOverEnabled else { return }
        for (key, isUp) in [(keys.down.code, false), (keys.up.code, true)] {
            for ofAll in [false, true] {
                HotKey(key: key, modifiers: controlKey | optionKey | (ofAll ? shiftKey : 0), repeats: true) { action(isUp, ofAll) }.map { shortcuts.append($0) }
            }
        }
    }

    // MARK: The brightness keys

    /// Follows a change of the permission too.
    func listen() {
        let isWanted = action != nil && usesBrightnessKeys && areFree && InputMonitoring.isAllowed
        guard isWanted != (tap != nil) else { return }
        if let tap, let source {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFMachPortInvalidate(tap)
            (self.tap, self.source) = (nil, nil)
            return
        }
        // Only the keys for brightness, sound and the like, not what the user types. It can't hold any of them back.
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: 1 << CGEventMask(NX_SYSDEFINED), callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            // It's on the main run loop.
            MainActor.assumeIsolated { Unmanaged<LevelKeys>.fromOpaque(context).takeUnretainedValue().pressed(type, event) }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return }
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func pressed(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { return tap.map { CGEvent.tapEnable(tap: $0, enable: true) } ?? () }
        guard let e = NSEvent(cgEvent: event), e.type == .systemDefined, let isUp = Self.isUp(subtype: Int(e.subtype.rawValue), data: e.data1) else { return }
        action?(isUp, e.modifierFlags.contains(.shift))
    }

    /// Whether it's the key for brighter, or nil when neither of the two went down. A held key comes again and again.
    nonisolated static func isUp(subtype: Int, data: Int) -> Bool? {
        guard subtype == Int(NX_SUBTYPE_AUX_CONTROL_BUTTONS), data >> 8 & 0xFF == Int(NX_KEYDOWN) else { return nil }
        switch data >> 16 & 0xFFFF {
        case Int(NX_KEYTYPE_BRIGHTNESS_UP): return true
        case Int(NX_KEYTYPE_BRIGHTNESS_DOWN): return false
        default: return nil
        }
    }
}
