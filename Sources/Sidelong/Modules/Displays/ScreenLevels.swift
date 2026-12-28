import Foundation
import CoreGraphics

/// A picture setting adjustable per screen, on a 0–100 scale.
enum LevelControl: String, CaseIterable, Identifiable {
    case brightness = "luminance"   // as it's called in the settings since the first version
    case contrast
    var id: String { rawValue }
    var label: String { self == .brightness ? "Brightness" : "Contrast" }
    var symbol: String { self == .brightness ? "sun.max" : "circle.lefthalf.filled" }
    var ddc: DDCControl { self == .brightness ? .brightness : .contrast }
}

/// How a screen's levels are changed. Blocking: call off the main actor.
/// - The built-in display and Apple's own monitors: brightness only, through macOS's private DisplayServices (what the
///   brightness keys use).
/// - Other monitors: brightness and contrast over DDC/CI (DDC.swift). Monitors without DDC simply never answer, and some have
///   only one of the two.
enum LevelBackend {
    case apple(CGDirectDisplayID)
    case ddc(String)

    init(_ s: ScreenInfo) { self = s.isBuiltIn || AppleBrightness.isSupported(s.id) ? .apple(s.id) : .ddc(s.key) }

    var controls: [LevelControl] {
        switch self {
        case .apple: [.brightness]
        case .ddc: LevelControl.allCases
        }
    }

    /// Reading costs next to nothing.
    var isApple: Bool { if case .apple = self { true } else { false } }

    func read(_ c: LevelControl) throws -> DDC.Level? {
        switch self {
        case .apple(let id): AppleBrightness.get(id).map { .percent(Int(($0 * 100).rounded())) }
        case .ddc(let key): try DDC.readLevel(key, c.ddc)
        }
    }

    func write(_ c: LevelControl, _ v: Int) throws {
        switch self {
        case .apple(let id): AppleBrightness.set(id, Float(v) / 100)
        case .ddc(let key): try DDC.writeLevel(key, c.ddc, v)
        }
    }
}

/// What the user set with the sliders, kept separately for day (false) and night (true). Only slider moves change these;
/// values read from the monitors (auto-brightness, brightness keys) don't.
struct LevelProfiles: Equatable {
    typealias Levels = [LevelControl: Int]
    /// By screen, and by model for one that's new here. Sidelong 1.0 knew screens only by their name.
    private var saved: [Bool: [String: Levels]] = [:]
    /// Screens that were here before.
    private var seen: Set<String>

    private static let seenKey = "displays.levels.screens"
    private static func key(night: Bool) -> String { night ? "displays.levels.night" : "displays.levels.day" }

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
        }
    }

    func save(_ defaults: UserDefaults) {
        for night in [false, true] {
            var d: [String: Int] = [:]
            for (screen, levels) in saved[night] ?? [:] { for (c, v) in levels { d["\(screen)|\(c.rawValue)"] = v } }
            defaults.set(d, forKey: Self.key(night: night))
        }
        defaults.set(seen.sorted(), forKey: Self.seenKey)
    }

    /// One that's new here starts with what the user last set on another one of the model. Only once: from then on each has its own.
    mutating func meet(_ s: ScreenInfo) {
        guard seen.insert(s.key).inserted else { return }
        for night in [false, true] where saved[night]?[s.key] == nil {
            if let levels = saved[night]?[s.name] ?? saved[night]?[s.model] { saved[night]?[s.key] = levels }
        }
    }

    /// The user has set something on it, or it started with something.
    func know(_ s: ScreenInfo) -> Bool { [false, true].contains { !levels(of: s, night: $0).isEmpty } }

    func levels(of s: ScreenInfo, night: Bool) -> Levels { saved[night]?[s.key] ?? [:] }

    mutating func set(_ c: LevelControl, _ v: Int, on s: ScreenInfo, night: Bool) {
        for key in [s.key, s.model] { saved[night, default: [:]][key, default: [:]][c] = v }
    }
}

/// DisplayServices is private, so it's loaded at run time; if it's ever missing, these sliders just never appear.
enum AppleBrightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CanChange = @convention(c) (CGDirectDisplayID) -> Bool
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static let getFn = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: Get.self) }
    private static let setFn = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: Set.self) }

    private static let canChangeFn = handle.flatMap { dlsym($0, "DisplayServicesCanChangeBrightness") }
        .map { unsafeBitCast($0, to: CanChange.self) }

    static func isSupported(_ id: CGDirectDisplayID) -> Bool { canChangeFn?(id) ?? false }

    /// 0...1, or nil if unavailable.
    static func get(_ id: CGDirectDisplayID) -> Float? {
        guard let getFn else { return nil }
        var b: Float = -1
        return getFn(id, &b) == 0 && b >= 0 ? b : nil
    }

    static func set(_ id: CGDirectDisplayID, _ v: Float) { _ = setFn?(id, min(max(v, 0), 1)) }
}
