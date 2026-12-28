import AppKit

extension NSScreen {
    /// The number macOS knows the screen by.
    var displayId: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}
