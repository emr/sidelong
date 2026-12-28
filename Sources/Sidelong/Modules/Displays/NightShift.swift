import Foundation

/// Night Shift state from macOS's private CoreBrightness framework (there's no public API).
/// If the framework ever changes, `isOn()` returns nil and the app stays on day levels.
enum NightShift {
    private static let client: NSObject? = {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        return (NSClassFromString("CBBlueLightClient") as? NSObject.Type)?.init()
    }()

    /// Night Shift is on right now (by schedule or turned on by hand). Reads CBBlueLightClient's status struct:
    /// { BOOL active; BOOL enabled; BOOL sunSchedulePermitted; int mode; {int h, m} from, to; UInt64 disableFlags; BOOL available }.
    /// `enabled` is whether it's on now; `active` is whether the feature is set up (checked:
    /// with an 18:00–03:00 schedule at 17:35 it read active 1, enabled 0).
    static func isOn() -> Bool? {
        let sel = NSSelectorFromString("getBlueLightStatus:")
        guard let client, client.responds(to: sel) else { return nil }
        typealias Fn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        let fn = unsafeBitCast(client.method(for: sel), to: Fn.self)
        let buf = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
        defer { buf.deallocate() }
        buf.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
        guard fn(client, sel, buf), buf.load(fromByteOffset: 32, as: UInt8.self) != 0 else { return nil }
        return buf.load(fromByteOffset: 1, as: UInt8.self) != 0
    }
}
