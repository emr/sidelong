import Foundation

enum Fmt {
    /// Compact count: 950 -> "950", 12_300 -> "12.3K", 4_500_000 -> "4.5M".
    static func compact(_ n: Int) -> String {
        let d = Double(n)
        switch d {
        // What would round up to a thousand already gets the next letter.
        case 999.95e6...: return String(format: "%.2fB", d / 1e9)
        case 999.95e3...: return String(format: "%.1fM", d / 1e6)
        case 1e3...: return String(format: "%.1fK", d / 1e3)
        default: return "\(n)"
        }
    }

    /// "now", "12m", "3h", "2d": how long ago something happened.
    static func ago(_ d: Date, now: Date) -> String {
        let s = now.timeIntervalSince(d)
        switch s {
        case ..<60: return "now"
        case ..<3600: return "\(Int(s / 60))m"
        case ..<86400: return "\(Int(s / 3600))h"
        default: return "\(Int(s / 86400))d"
        }
    }

    /// "5d 04h", "2h 05m", "14m", "<1m": time left.
    static func duration(_ t: TimeInterval) -> String {
        let m = Int(t / 60)
        if m < 1 { return "<1m" }
        if m >= 1440 { return String(format: "%dd %02dh", m / 1440, (m % 1440) / 60) }
        return m >= 60 ? String(format: "%dh %02dm", m / 60, m % 60) : "\(m)m"
    }

    /// Any of these times in words, for VoiceOver, which would read the letters: "2h 05m" is "2 hours 5 minutes".
    static func spoken(_ time: String) -> String {
        if time == "<1m" { return "less than a minute" }
        return time.split(separator: " ").compactMap { part in
            guard let unit = part.last.flatMap({ ["m": "minute", "h": "hour", "d": "day"][$0] }), let n = Int(part.dropLast()) else { return String(part) }
            return n == 0 ? nil : "\(n) \(unit)\(n == 1 ? "" : "s")"
        }.joined(separator: " ")
    }
}

extension Double {
    func rounded(toPlaces n: Int) -> Double { let p = pow(10.0, Double(n)); return (self * p).rounded() / p }
}

extension Calendar {
    /// For what's counted in UTC days, wherever the user is.
    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
}

extension Bundle {
    /// The app's version, such as "1.2.3". Empty when only the program runs, without the app around it.
    var version: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    /// Whether it's a build of the Releases page. Only those look for updates.
    var isRelease: Bool { object(forInfoDictionaryKey: "SUFeedURL") != nil }
}

extension ProcessInfo {
    /// Also false for an Intel build that runs on an Apple chip with Rosetta.
    static let isIntelMac: Bool = {
        var isAppleChip: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &isAppleChip, &size, nil, 0) != 0 || isAppleChip == 0
    }()
}
