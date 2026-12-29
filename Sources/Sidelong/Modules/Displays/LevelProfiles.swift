import Foundation

/// What the user set, kept separately for day (false) and night (true), and where the screens go from there.
struct LevelProfiles: Equatable {
    typealias Levels = [LevelControl: Int]
    /// By screen, and by model for one that's new here. Sidelong 1.0 knew screens only by their name.
    private var saved: [Bool: [String: Levels]] = [:]
    /// How bright the desk (`DeskLight`) was when a screen's brightness was set. Not known from versions before it had that.
    private var desks: [Bool: [String: Int]] = [:]
    /// How bright it is.
    private var desk: [Bool: Int] = [:]
    /// The Mac's own screen that the others go along with. Empty: how they relate to it isn't known, so they're anchored to where
    /// it is next.
    private var macs: [Bool: String] = [:]
    /// Screens that were here before.
    private var seen: Set<String>

    private static let seenKey = "displays.levels.screens"
    private static func key(night: Bool) -> String { night ? "displays.levels.night" : "displays.levels.day" }
    private static func deskKey(night: Bool) -> String { night ? "displays.desk.night" : "displays.desk.day" }
    private static func macKey(night: Bool) -> String { night ? "displays.desk.screen.night" : "displays.desk.screen.day" }
    /// How the desk itself is called among the screens.
    private static let all = "*"

    init(_ defaults: UserDefaults) {
        seen = Set(defaults.stringArray(forKey: Self.seenKey) ?? [])
        // Levels saved before day/night profiles existed become the day profile.
        if defaults.object(forKey: Self.key(night: false)) == nil, let old = defaults.dictionary(forKey: "displays.levels") {
            defaults.set(old, forKey: Self.key(night: false))
            defaults.removeObject(forKey: "displays.levels")
        }
        for night in [false, true] {
            for (k, v) in defaults.dictionary(forKey: Self.key(night: night)) as? [String: Int] ?? [:] {
                let parts = k.split(separator: "|", maxSplits: 1).map(String.init)
                if parts.count == 2, let c = LevelControl(rawValue: parts[1]) { saved[night, default: [:]][parts[0], default: [:]][c] = v }
            }
            desks[night] = defaults.dictionary(forKey: Self.deskKey(night: night)) as? [String: Int] ?? [:]
            desk[night] = desks[night]?.removeValue(forKey: Self.all)
            macs[night] = defaults.string(forKey: Self.macKey(night: night))
        }
    }

    func save(_ defaults: UserDefaults) {
        for night in [false, true] {
            var d: [String: Int] = [:]
            for (screen, levels) in saved[night] ?? [:] { for (c, v) in levels { d["\(screen)|\(c.rawValue)"] = v } }
            defaults.set(d, forKey: Self.key(night: night))
            var at = desks[night] ?? [:]
            at[Self.all] = desk[night]
            defaults.set(at, forKey: Self.deskKey(night: night))
            defaults.set(macs[night], forKey: Self.macKey(night: night))
        }
        defaults.set(seen.sorted(), forKey: Self.seenKey)
    }

    /// One that's new here starts with what the user last set on another one of the model. Only once: from then on each has its own.
    mutating func meet(_ s: ScreenInfo) {
        guard seen.insert(s.key).inserted else { return }
        for night in [false, true] where saved[night]?[s.key] == nil {
            guard let levels = saved[night]?[s.name] ?? saved[night]?[s.model] else { continue }
            saved[night]?[s.key] = levels
            let desk = desks[night]?[s.model]
            desks[night]?[s.key] = desk
        }
    }

    /// The user has set something on it, or it started with something.
    func know(_ s: ScreenInfo) -> Bool { [false, true].contains { !levels(of: s, night: $0).isEmpty } }

    func levels(of s: ScreenInfo, night: Bool) -> Levels { saved[night]?[s.key] ?? [:] }

    mutating func set(_ c: LevelControl, _ v: Int, on s: ScreenInfo, night: Bool) {
        for key in [s.key, s.model] { saved[night, default: [:]][key, default: [:]][c] = v }
    }

    // MARK: All screens at once

    /// The other half of the day's counts until the user sets something in this one.
    func desk(night: Bool) -> Int? { desk[night] ?? (hasBrightness(night: night) ? nil : desk[!night]) }

    private func hasBrightness(night: Bool) -> Bool { saved[night]?.values.contains { $0[.brightness] != nil } ?? false }

    mutating func setDesk(_ v: Int, night: Bool) { desk[night] = v }

    /// The day or the night begins. If all were dark when it last ended, it goes on from how bright they are now.
    mutating func begin(night: Bool) {
        if desk[night] == 0, let now = desk[!night] { desk[night] = now }
    }

    /// As with the desk, the other half's counts until the user sets something in this one.
    func mac(night: Bool) -> String? { macs[night] ?? (hasBrightness(night: night) ? nil : macs[!night]) }
    mutating func setMac(_ screen: String?, night: Bool) { macs[night] = screen ?? "" }
    mutating func forgetMac() { macs = [:] }

    mutating func set(_ p: DeskLight.Point, on s: ScreenInfo, night: Bool) {
        // One that's turned up while all are dark is only needed now. It says nothing about how it goes with the others.
        if p.desk == 0, let known = point(of: s, night: night), known.desk > 0 { return }
        // From now on the other half's doesn't count here anymore.
        if desk[night] == nil { desk[night] = desk(night: night) }
        if macs[night] == nil { macs[night] = mac(night: night) }
        set(.brightness, p.value, on: s, night: night)
        for key in [s.key, s.model] { desks[night, default: [:]][key] = p.desk }
    }

    func point(of s: ScreenInfo, night: Bool) -> DeskLight.Point? {
        for n in [night, !night] {
            if let v = saved[n]?[s.key]?[.brightness] { return desks[n]?[s.key].map { .init(desk: $0, value: v) } }
        }
        return nil
    }

    /// What it should be at in this half of the day. Nil: as it is.
    func brightness(of s: ScreenInfo, night: Bool) -> Int? {
        let own = saved[night]?[s.key]?[.brightness]
        guard let p = point(of: s, night: night), let now = desk(night: night), own != nil || now != desk(night: !night) else { return own }
        // It doesn't go dark by itself because the others are, only when the user turns them down.
        if now == 0, p.desk > 0, p.value > 0 { return nil }
        return DeskLight.value(p, at: now)
    }

    /// What a screen should show now, with its brightness.
    func wanted(of s: ScreenInfo, night: Bool) -> Levels {
        var all = levels(of: s, night: night)
        all[.brightness] = brightness(of: s, night: night)
        return all
    }

    /// A screen that goes along, how bright it is, and whether macOS changes it too, as Apple's own monitors.
    /// `isDark`: Sidelong turned it all the way down. Not every monitor then says 0.
    struct Follower {
        let screen: ScreenInfo, now: Int?, isApple: Bool
        var isDark = false
    }

    /// The desk gets as bright as `new`, and the others go along, each from what the user set on it. Returns what to set on them.
    /// `byMac`: because the Mac's own screen did. Then one that macOS has changed as well stays as it is.
    mutating func go(from old: Int, to new: Int, _ others: [Follower], night: Bool, byMac: Bool) -> [(screen: ScreenInfo, value: Int)] {
        var changes: [(screen: ScreenInfo, value: Int)] = []
        // What was set in the other half was for a desk that has nothing to do with this one's.
        let isNew = self.desk(night: night) == nil
        for o in others {
            var point = isNew ? nil : self.point(of: o.screen, night: night)
            // How it was set while all were dark isn't how it goes with the others.
            if old > 0, point?.desk == 0, o.now != nil { point = nil }
            if o.isApple, !o.isDark, old > 0, new > 0, let p = point, let now = o.now, abs(DeskLight.value(p, at: old) - now) > 3 {
                point = nil
                if byMac {
                    set(.init(desk: new, value: now), on: o.screen, night: night)
                    continue
                }
            }
            if point == nil, let now = o.now {
                point = .init(desk: old, value: now)
                set(.init(desk: old, value: now), on: o.screen, night: night)
            }
            guard let p = point else { continue }
            let v = DeskLight.value(p, at: new)
            if v != o.now { changes.append((o.screen, v)) }
        }
        setDesk(new, night: night)
        return changes
    }

    /// The others stay as they are now, and go along from there. One that's only dark because all were goes on as before.
    mutating func anchor(_ others: [Follower], at desk: Int, night: Bool) {
        for o in others {
            guard let now = o.now, now > 0 && !o.isDark || point(of: o.screen, night: night)?.value ?? 0 == 0 else { continue }
            set(.init(desk: desk, value: now), on: o.screen, night: night)
        }
        setDesk(desk, night: night)
    }
}
