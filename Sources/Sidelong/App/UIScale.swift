import Foundation

/// How much the whole UI is magnified. The side panel's window and what's in it have to agree on it.
enum UIScale {
    static let min = 0.7, max = 2.0, step = 0.1
    static let key = "app.uiScale"

    static func clamped(_ saved: Double) -> Double { Swift.min(Swift.max(saved, min), max) }

    /// For what isn't a view, and has no `@AppStorage`.
    static var saved: Double { clamped(UserDefaults.standard.object(forKey: key) as? Double ?? 1) }
}
