import Foundation

/// When each limit began to run out, once for each of its windows: the rate goes up and down, and so would the warning. It's
/// over earlier when there's suddenly a lot left, because of a bigger plan or another account.
struct LimitAlerts: Equatable {
    struct Warning: Equatable {
        let since: Date
        /// Nil when it isn't known. Then it lasts as long as the warning does.
        let ends: Date?
    }

    private(set) var warnings: [String: Warning] = [:]
    private var isFirst = true

    /// A limit that looks like running out may still last, as long as most of it is left.
    static let nearlyUsed = 80.0, farFromUsed = 50.0

    static func isNews(_ limit: UsageLimit, now: Date) -> Bool {
        LimitPace(limit, now: now).isUrgent(now: now) && limit.usedPercent ?? 0 >= nearlyUsed
    }

    func isWarned(_ limit: UsageLimit) -> Bool { warnings[limit.key] != nil }

    /// Call it with every reading. What was running out at the first one is on the dashboard, but isn't news.
    mutating func update(_ limits: [UsageLimit], now: Date) {
        let urgent = limits.filter { Self.isNews($0, now: now) }
        let keys = Set(urgent.map(\.key))
        let relaxed = Set(limits.filter { $0.usedPercent.map { $0 < Self.farFromUsed } ?? false }.map(\.key))
        warnings = warnings.filter { key, w in !relaxed.contains(key) && w.ends.map { now < $0 } ?? keys.contains(key) }
        for l in urgent where warnings[l.key] == nil {
            warnings[l.key] = Warning(since: isFirst ? .distantPast : now, ends: l.resetsAt)
        }
        if !limits.isEmpty { isFirst = false }
    }
}
