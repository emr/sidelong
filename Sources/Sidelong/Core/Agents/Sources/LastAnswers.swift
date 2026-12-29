import Foundation

/// What a tool's database said last about its sessions, by their ids, for the moments when it can't be read. Otherwise a session would
/// change its title or its process for one look.
final class LastAnswers<Answer: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var known: [String: Answer] = [:]

    /// `new` with what's known of the others if it isn't complete.
    func filled(_ new: [String: Answer], isComplete: Bool) -> [String: Answer] {
        lock.lock(); defer { lock.unlock() }
        known = isComplete ? new : new.merging(known) { a, _ in a }
        return known
    }
}
