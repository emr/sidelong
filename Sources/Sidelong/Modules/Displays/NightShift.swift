import Foundation

/// Night Shift state from macOS's private CoreBrightness framework (there's no public API).
/// If the framework ever changes, `status()` returns nil and the app stays on day levels.
enum NightShift {
    struct Status: Equatable {
        /// Night Shift is on right now (by schedule or turned on by hand).
        let isOn: Bool
        /// 0 = no schedule, 1 = sunset to sunrise, 2 = custom.
        let mode: Int
        /// Custom schedule start and end as (hour, minute).
        let from: (Int, Int)
        let to: (Int, Int)

        static func == (a: Status, b: Status) -> Bool {
            a.isOn == b.isOn && a.mode == b.mode && a.from == b.from && a.to == b.to
        }

        var scheduleText: String? {
            switch mode {
            case 1: "sunset to sunrise"
            case 2: "\(Self.hm(from))–\(Self.hm(to))"
            default: nil
            }
        }
        private static func hm(_ t: (Int, Int)) -> String { String(format: "%02d:%02d", t.0, t.1) }
    }

    private static let client: NSObject? = {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        return (NSClassFromString("CBBlueLightClient") as? NSObject.Type)?.init()
    }()

    /// Reads CBBlueLightClient's status struct:
    /// { BOOL active; BOOL enabled; BOOL sunSchedulePermitted; int mode; {int h, m} from, to; UInt64 disableFlags; BOOL available }.
    /// `enabled` is whether it's on now; `active` is whether the feature is set up (checked:
    /// with an 18:00–03:00 schedule at 17:35 it read active 1, enabled 0).
    static func status() -> Status? {
        let sel = NSSelectorFromString("getBlueLightStatus:")
        guard let client, client.responds(to: sel) else { return nil }
        typealias Fn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        let fn = unsafeBitCast(client.method(for: sel), to: Fn.self)
        let buf = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
        defer { buf.deallocate() }
        buf.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
        guard fn(client, sel, buf), buf.load(fromByteOffset: 32, as: UInt8.self) != 0 else { return nil }
        func i(_ o: Int) -> Int { Int(buf.load(fromByteOffset: o, as: Int32.self)) }
        return Status(isOn: buf.load(fromByteOffset: 1, as: UInt8.self) != 0, mode: i(4),
                      from: (i(8), i(12)), to: (i(16), i(20)))
    }
}
