import AppKit

extension NSScreen {
    /// The number macOS knows the screen by.
    var displayId: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}

extension NSScreen {
    /// What stays the same for a display across connections and restarts.
    var uuid: String? {
        displayId.flatMap { CGDisplayCreateUUIDFromDisplayID($0) }.map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
    }
}
