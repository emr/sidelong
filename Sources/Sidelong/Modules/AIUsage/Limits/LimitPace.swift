import Foundation

/// Whether a limit lasts until its reset at the current rate.
struct LimitPace {
    /// How much of the window has passed, 0–1; nil when the window isn't known or hasn't started.
    private(set) var elapsed: Double?
    /// Percent used at the reset, at the current rate; nil when it would run out first.
    private(set) var projected: Double?
    private(set) var runsOut: Date?
    private let now: Date
    private var isUsedUp = false
    /// Nearly used up, with no known window to tell whether it lasts.
    private var isLow = false
    private var spansDays = true

    init(_ l: UsageLimit, now: Date) {
        self.now = now
        // Once the reset has passed, the percentage is from the window before.
        let hasReset = l.resetsAt.map { $0 <= now } ?? false
        let percent = l.usedPercent ?? 0
        isUsedUp = percent >= 100 && !hasReset
        isLow = (percent >= 90 || l.severity == .critical) && !hasReset && (l.windowStart == nil || l.resetsAt == nil)
        guard let start = l.windowStart, let end = l.resetsAt, end > start else { return }
        let total = end.timeIntervalSince(start)
        let passed = min(max(now.timeIntervalSince(start), 0), total)
        spansDays = total > 86400
        elapsed = passed / total
        // Skipped at the start of a window, when it would be noise.
        guard let used = l.usedPercent, used > 0, !isUsedUp, passed >= max(10 * 60, total * 0.03), passed < total else { return }
        let rate = used / passed   // percent per second
        let hitAt = start.addingTimeInterval(100 / rate)
        if hitAt < end { runsOut = hitAt } else { projected = rate * total }
    }

    var warning: String? {
        if isUsedUp { return "Used up" }
        if isLow { return "Almost used up" }
        return timeLeft.map { "Out in \($0)" }
    }

    /// It's used up, or will be within the hour.
    func isUrgent(now: Date) -> Bool { runsOut.map { $0.timeIntervalSince(now) < 3600 } ?? (warning != nil) }

    /// Until it runs out, if that's before the reset.
    var timeLeft: String? { runsOut.map { Fmt.duration($0.timeIntervalSince(now)) } }

    /// Clock time, with the weekday when the window spans days, or the date when there's more than one such weekday until then.
    func time(_ d: Date, _ style: Date.FormatStyle = .dateTime) -> String {
        if d.timeIntervalSince(now) > 6 * 86400 { return d.formatted(style.month(.abbreviated).day().hour().minute()) }
        return d.formatted(spansDays ? style.weekday(.abbreviated).hour().minute() : style.hour().minute())
    }
}
