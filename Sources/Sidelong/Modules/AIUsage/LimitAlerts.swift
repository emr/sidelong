import Foundation

/// When each limit began to run out, once for each of its windows: the rate goes up and down, and so would the warning.
struct LimitAlerts: Equatable {
    struct Warning: Equatable {
        let since: Date
        /// Nil when it isn't known. Then it lasts as long as the warning does.
        let ends: Date?
    }

    private(set) var warnings: [String: Warning] = [:]
    private var isFirst = true

    /// A limit that looks like running out may still last, as long as most of it is left.
    static let nearlyUsed = 80.0

    static func isNews(_ limit: UsageLimit, now: Date) -> Bool {
        LimitPace(limit, now: now).isUrgent(now: now) && limit.usedPercent ?? 0 >= nearlyUsed
    }

    /// Call it with every reading. What was running out at the first one is on the dashboard, but isn't news.
    mutating func update(_ limits: [UsageLimit], now: Date) {
        let urgent = limits.filter { Self.isNews($0, now: now) }
        let keys = Set(urgent.map(\.key))
        warnings = warnings.filter { key, w in w.ends.map { now < $0 } ?? keys.contains(key) }
        for l in urgent where warnings[l.key] == nil {
            warnings[l.key] = Warning(since: isFirst ? .distantPast : now, ends: l.resetsAt)
        }
        if !limits.isEmpty { isFirst = false }
    }
}
