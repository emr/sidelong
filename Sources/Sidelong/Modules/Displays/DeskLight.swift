import Foundation

/// How bright all screens are together, from 0 to 100. It's the brightness of the Mac's own screen, if there is one.
///
/// Each of the others goes along in its own way: through what the user set on it when the desk was as bright as then, up to its
/// brightest and down to its darkest at the same time as the desk. So each has to be set only once, however different they are.
enum DeskLight {
    /// What the user set on a screen, and how bright the desk was.
    struct Point: Equatable { let desk: Int, value: Int }

    static func value(_ p: Point, at desk: Int) -> Int {
        let desk = min(max(desk, 0), 100)
        if desk == p.desk { return p.value }
        let value = desk < p.desk ? Double(p.value * desk) / Double(p.desk)
            : Double(p.value) + Double((100 - p.value) * (desk - p.desk)) / Double(100 - p.desk)
        return Int(value.rounded())
    }

    /// How bright the desk is when the screen is as bright as `value`. Nil when it never is.
    static func desk(_ p: Point, for value: Int) -> Int? {
        if value == p.value { return p.desk }
        if value < p.value { return p.desk == 0 ? nil : Int((Double(value * p.desk) / Double(p.value)).rounded()) }
        return p.desk == 100 ? nil : p.desk + Int((Double((value - p.value) * (100 - p.desk)) / Double(100 - p.value)).rounded())
    }

    /// One press of a key: to the next twentieth.
    static func step(_ value: Int, up: Bool) -> Int { min(max(up ? (value / 5 + 1) * 5 : ((value + 4) / 5 - 1) * 5, 0), 100) }

    /// "+10", "-10" or "60", as a link has it.
    static func parse(_ text: String, from now: Int) -> Int? {
        guard let n = Int(text) else { return nil }
        return min(max(text.first == "+" || text.first == "-" ? now + min(max(n, -100), 100) : n, 0), 100)
    }
}

/// Decides when the other screens go along with the Mac's own, whose brightness the brightness keys, Control Center and the
/// light sensor change. They go all the way down with it, and come back with it.
struct MacFollower: Equatable {
    /// How bright the desk is for the others.
    private(set) var at: Int?
    private var last: Int?
    /// When the last reading differed from the one before.
    private var changed = Date.distantPast
    private enum Own {
        /// The others were set without it, and it wasn't read since.
        case unknown
        /// Only this one is dark. The user turned it off on its own, or it was like that before.
        case off
        case on
    }
    private var own = Own.unknown

    init(at: Int?) { self.at = at }

    /// The Mac's screen was on, so the others go dark with it.
    var goesDark: Bool { own == .on }

    /// A new reading of the Mac's screen. Returns from where to where the others should go.
    mutating func read(_ now: Int, _ time: Date = Date()) -> (from: Int, to: Int)? {
        let isStill = now == last
        if !isStill { (last, changed) = (now, time) }
        guard let at else {
            if now > 0 { self.at = now }
            return nil
        }
        if now == 0 {
            guard at > 0 else { return nil }
            if own != .on { own = .off }
            // One reading alone says little.
            guard own == .on, isStill else { return nil }
        } else if own == .off {
            // On its way back, the others wait for where it ends.
            guard isStill, time.timeIntervalSince(changed) >= 1.5 else { return nil }
            own = .on
        } else {
            own = .on
            // The light sensor goes in tiny steps, and a monitor needs a moment for each.
            guard abs(now - at) >= 4 || isStill else { return nil }
        }
        guard now != at else { return nil }
        self.at = now
        return (at, now)
    }

    /// Whether the Mac's screen has stopped changing, which someone who has just set it hasn't yet.
    mutating func isAtRest(_ now: Int, _ time: Date = Date()) -> Bool {
        if now != last { (last, changed) = (now, time) }
        return time.timeIntervalSince(changed) >= 1.4
    }

    /// Nobody looks at the Mac's screen for now, so if it's dark later, the others didn't see it go.
    mutating func pause() { own = .unknown }

    /// The desk is as bright as this for the others now. `mac`: and so is the Mac's own screen.
    mutating func set(_ now: Int, mac: Bool = true) {
        at = now
        own = mac && now > 0 ? .on : .unknown
        if mac { last = now }
    }
}
