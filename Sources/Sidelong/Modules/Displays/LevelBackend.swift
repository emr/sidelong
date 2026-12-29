import Foundation
import CoreGraphics
import IOKit

/// A picture setting adjustable per screen, on a 0–100 scale.
enum LevelControl: String, CaseIterable {
    case brightness = "luminance"   // as it's called in the settings since the first version
    case contrast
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

    /// The built-in screen is about to go, and isn't dark because of its brightness. False on a Mac without a lid.
    static var isLidClosed: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
    }
}
