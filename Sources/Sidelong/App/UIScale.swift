import Foundation

/// How much the whole UI is magnified. The side panel's window and what's in it have to agree on it.
enum UIScale {
    static let min = 0.7, max = 2.0, step = 0.1
    static let key = "app.uiScale"

    static func clamped(_ saved: Double) -> Double { Swift.min(Swift.max(saved, min), max) }

    /// No more than lets the layout keep its narrowest width of 380 pt in this one: what's beyond would be cut off, the settings button too.
    static func fitting(_ saved: Double, width: CGFloat) -> Double {
        width <= 0 ? clamped(saved) : Swift.min(clamped(saved), Swift.max(min, Double(width) / 380))
    }

    /// For what isn't a view, and has no `@AppStorage`.
    static var saved: Double { clamped(UserDefaults.standard.object(forKey: key) as? Double ?? 1) }
}
