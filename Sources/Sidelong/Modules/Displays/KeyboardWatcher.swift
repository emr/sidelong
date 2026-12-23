import Foundation
import IOKit.hid

/// Watches the Bluetooth input devices that decide where the shared monitor goes (named in the user's DisplaysSetup):
/// the travelling keyboard that moves between this Mac and the PC, the keyboard that stays with the Mac, and the mouse
/// that follows the monitor (and brings it along when it comes back from the PC). Reports the travelling keyboard
/// connecting, key presses on the one that stays, and whether the mouse is here.
///
/// Key presses need the Input Monitoring permission (System Settings → Privacy & Security). Without it,
/// connects and disconnects are still reported but key presses aren't.
@MainActor
final class KeyboardWatcher {
    static let travellingName = DisplaysSetup.current?.travellingKeyboard
    static let stayingName = DisplaysSetup.current?.macKeyboard

    var onTravellingConnected: (() -> Void)?
    var onStayingKey: (() -> Void)?
    /// `initial`: it was already connected when watching started.
    var onMouseChange: ((_ connected: Bool, _ initial: Bool) -> Void)?
    private(set) var travellingConnected = false
    private(set) var mouseConnected = false

    private var manager: IOHIDManager?
    /// Devices present when watching started are reported as the initial state, not as a change.
    private var settled = false

    /// Only key presses on the keyboard that stays need it.
    static var hasPermission: Bool { stayingName == nil || IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }
    /// Shows the system prompt the first time; after a refusal only System Settings can change it.
    static func requestPermission() { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }

    func start() {
        guard manager == nil else { return }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(m, [
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard],
            [kIOHIDVendorIDKey: LogiHost.vendorID, kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
             kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse],
        ] as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { context, _, _, device in
            KeyboardWatcher.with(context) { $0.deviceChanged(device, connected: true) }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { context, _, _, device in
            KeyboardWatcher.with(context) { $0.deviceChanged(device, connected: false) }
        }, context)
        IOHIDManagerRegisterInputValueCallback(m, { context, _, _, value in
            KeyboardWatcher.with(context) { $0.received(value) }
        }, context)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))   // fails without Input Monitoring; matching still works
        manager = m
        settled = false
        // Matching callbacks for devices already connected arrive on the next run-loop passes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.settled = true }
    }

    func stop() {
        guard let m = manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = nil
        travellingConnected = false
        mouseConnected = false
    }

    /// Callbacks come on the main run loop.
    nonisolated private static func with(_ context: UnsafeMutableRawPointer?, _ body: @MainActor (KeyboardWatcher) -> Void) {
        guard let context else { return }
        let watcher = Unmanaged<KeyboardWatcher>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { body(watcher) }
    }

    private enum Kind { case travelling, staying, mouse }

    private static func kind(_ device: IOHIDDevice) -> Kind? {
        let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String ?? ""
        guard transport.hasPrefix("Bluetooth") else { return nil }   // not the MacBook's own keyboard
        let name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? ""
        if let n = travellingName, name.contains(n) { return .travelling }
        if let n = stayingName, name.contains(n) { return .staying }
        if let n = LogiHost.productName, name.contains(n) { return .mouse }
        return nil
    }

    private func deviceChanged(_ device: IOHIDDevice, connected: Bool) {
        switch Self.kind(device) {
        case .travelling:
            guard connected != travellingConnected else { return }
            travellingConnected = connected
            if connected, settled { onTravellingConnected?() }
        case .mouse:
            guard connected != mouseConnected else { return }
            mouseConnected = connected
            onMouseChange?(connected, !settled)
        case .staying, nil:
            break
        }
    }

    private func received(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == kHIDPage_KeyboardOrKeypad,
              (4...0xE7).contains(IOHIDElementGetUsage(element)), IOHIDValueGetIntegerValue(value) != 0,
              Self.kind(IOHIDElementGetDevice(element)) == .staying else { return }
        onStayingKey?()
    }
}
