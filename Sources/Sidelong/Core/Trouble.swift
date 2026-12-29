import Foundation

/// A reading that fails. A server that doesn't answer usually does again before long, without the user, so it's only worth a line
/// after ten minutes. At once is what only the user can change, and the answer when they asked for the reading. What was told
/// stays until a reading works.
struct Trouble: Codable, Equatable, Sendable {
    private static let patience: TimeInterval = 10 * 60
    /// Nobody tried for so long that the Mac was asleep. What failed before that says nothing about now.
    private static let night: TimeInterval = 3600

    let text: String
    /// The first try that failed, and the last.
    private let since: Date, last: Date
    private let isTold: Bool

    /// `before` is what was wrong until now, nil if the last reading worked.
    init(_ text: String, atOnce: Bool = false, after before: Trouble?, now: Date = Date()) {
        let since = before.flatMap { now.timeIntervalSince($0.last) < Self.night ? $0.since : nil } ?? now
        self.text = text
        (self.since, last) = (since, now)
        isTold = atOnce || before?.isTold == true || now.timeIntervalSince(since) >= Self.patience
    }

    /// What to say about it; nil while it may still end by itself.
    var line: String? { isTold ? text : nil }

    /// From the first try that failed to the last.
    var lasted: TimeInterval { last.timeIntervalSince(since) }
}
