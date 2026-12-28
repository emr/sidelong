import Carbon.HIToolbox

/// A keyboard shortcut that works in every app. It needs no permission, unlike watching the keyboard.
@MainActor
final class HotKey {
    private static let signature: OSType = 0x53444C47   // SDLG
    private static var count: UInt32 = 0
    private let id: UInt32
    private let repeats: Bool
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var repeating: Task<Void, Never>?
    private let action: @MainActor () -> Void

    /// `key` is a kVK_ code and `modifiers` a sum of Carbon's, such as controlKey. `repeats`: while it's held. Nil when macOS
    /// refuses it.
    init?(key: Int, modifiers: Int, repeats: Bool = false, action: @escaping @MainActor () -> Void) {
        Self.count += 1
        id = Self.count
        self.repeats = repeats
        self.action = action
        let events = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            let id = pressed.id, isDown = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            // Carbon calls this on the main thread, for each shortcut's handler until one takes it.
            return MainActor.assumeIsolated {
                let key = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
                guard key.id == id else { return OSStatus(eventNotHandledErr) }
                key.changed(isDown)
                return noErr
            }
        }, events.count, events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr, RegisterEventHotKey(UInt32(key), UInt32(modifiers), EventHotKeyID(signature: Self.signature, id: id),
                                                      GetApplicationEventTarget(), 0, &hotKey) == noErr else { remove(); return nil }
    }

    private func changed(_ isDown: Bool) {
        repeating?.cancel()
        repeating = nil
        guard isDown else { return }
        action()
        guard repeats else { return }
        repeating = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            // Not forever, if macOS doesn't tell that it was let go.
            for _ in 0..<60 {
                guard !Task.isCancelled, let self else { return }
                self.action()
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    /// Call it before letting go of the object: macOS keeps a plain pointer to it.
    func remove() {
        repeating?.cancel()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }

    /// The key that types a character on the user's keyboard, and what's on it. It lies elsewhere on a Turkish one than on an
    /// American, and on a French one some characters need Shift.
    static func key(for character: Character) -> (code: Int, name: String)? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            func typed(_ code: Int, _ modifiers: Int) -> String? {
                var dead: UInt32 = 0, length = 0, typed = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), UInt32(modifiers >> 8) & 0xFF, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, typed.count, &length, &typed)
                return status == noErr && length > 0 ? String(utf16CodeUnits: typed, count: length) : nil
            }
            for modifiers in [0, shiftKey] {
                // The keys that type, without the number pad.
                guard let code = (0...50).first(where: { typed($0, modifiers) == String(character) }) else { continue }
                return (code, typed(code, 0) ?? String(character))
            }
            return nil
        }
    }
}
