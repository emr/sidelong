import Carbon.HIToolbox

/// A keyboard shortcut that works in every app. It needs no permission, unlike watching the keyboard.
@MainActor
final class HotKey {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: @MainActor () -> Void

    /// `key` is a kVK_ code and `modifiers` a sum of Carbon's, such as controlKey. Nil when macOS refuses it.
    init?(key: Int, modifiers: Int, action: @escaping @MainActor () -> Void) {
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            // Carbon calls this on the main thread.
            MainActor.assumeIsolated { Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue().action() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let id = EventHotKeyID(signature: 0x53444C47 /* SDLG */, id: 1)
        guard installed == noErr, RegisterEventHotKey(UInt32(key), UInt32(modifiers), id, GetApplicationEventTarget(), 0,
                                                      &hotKey) == noErr else { remove(); return nil }
    }

    /// Call it before letting go of the object: macOS keeps a plain pointer to it.
    func remove() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }
}
