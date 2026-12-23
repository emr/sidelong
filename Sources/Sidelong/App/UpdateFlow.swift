/// Where Sidelong's own update stands. `Updater` tells it what happens and shows the result.
///
/// An update is only installed after a click. Until then each daily check just remembers what's out, so the click always
/// gets the newest version.
struct UpdateFlow: Equatable {
    enum Goal { case look, install }
    enum Phase: Equatable {
        case idle, checking, upToDate
        /// The part that's downloaded, once its size is known.
        case downloading(Double?)
        case installing
        case failed(String)
    }

    private(set) var phase = Phase.idle
    /// The newest version, if it's newer than this one.
    private(set) var available: String?
    /// What the user asked for and hasn't got yet. Nil during the daily check.
    private(set) var goal: Goal?
    private var expected: UInt64 = 0, received: UInt64 = 0

    var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .installing: true
        case .idle, .upToDate, .failed: false
        }
    }

    /// The user asked for something. False when that's already happening.
    mutating func begin(_ goal: Goal) -> Bool {
        guard !isBusy else { return false }
        self.goal = goal
        phase = .checking
        return true
    }

    /// True when it should be installed now.
    mutating func found(_ version: String) -> Bool {
        available = version
        defer { goal = nil }
        guard goal == .install else {
            if goal == .look { phase = .idle }
            return false
        }
        phase = .downloading(nil)
        return true
    }

    mutating func foundNothing() {
        available = nil
        goal = nil
        phase = .upToDate
    }

    mutating func failed(_ message: String) {
        goal = nil
        phase = .failed(message)
    }

    mutating func downloadStarted() { (expected, received) = (0, 0) }
    mutating func downloadExpects(_ bytes: UInt64) { expected = bytes }

    mutating func downloaded(_ bytes: UInt64) {
        received += bytes
        // In steps of 1%, so that not every packet redraws the window.
        let part = expected > 0 ? min(Double(received * 100 / expected) / 100, 1) : nil
        if phase != .downloading(part) { phase = .downloading(part) }
    }

    mutating func installing() { phase = .installing }

    /// A check ended, whatever came of it. True when the user asked for something while the daily check was running, which
    /// doesn't answer them: ask again.
    mutating func ended(daily: Bool) -> Bool {
        if daily, goal != nil { return true }
        goal = nil
        if isBusy { phase = .idle }
        return false
    }
}
