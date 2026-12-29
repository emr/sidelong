import Foundation

/// A reading that fails. A server that doesn't answer usually does again before long, without the user, so it's only worth a line
/// after ten minutes. At once is what only the user can change, and the answer when they asked for the reading. What was told
/// stays until a reading works.
struct Trouble: Codable, Equatable, Sendable {
    static let patience: TimeInterval = 10 * 60

    let text: String
    private let since: Date
    private let isTold: Bool

    /// `before` is what was wrong until now, nil if the last reading worked.
    init(_ text: String, atOnce: Bool = false, after before: Trouble?, now: Date = Date()) {
        self.text = text
        since = before?.since ?? now
        isTold = atOnce || before?.line(now: now) != nil
    }

    /// What to say about it; nil while it may still end by itself.
    func line(now: Date) -> String? { isTold || now.timeIntervalSince(since) >= Self.patience ? text : nil }
}
