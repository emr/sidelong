import CoreGraphics

enum UserPresence {
    /// Whether someone is at the Mac: not if nobody has touched it for a while.
    static var isHere: Bool {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 60
    }
}
