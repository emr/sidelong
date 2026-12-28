import Foundation
import IOKit.hid

/// A Logitech device or receiver, opened for HID++. What it says arrives on the run loop of the thread that opened it, and only that one
/// may use it.
final class HIDChannel: HIDPPChannel {
    private let device: IOHIDDevice
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var heard: [[UInt8]] = []

    static func speaksHIDPP(_ device: IOHIDDevice) -> Bool {
        HIDPP.isSpoken(by: [UInt8](device.property(kIOHIDReportDescriptorKey) as Data? ?? Data()))
    }

    init(_ device: IOHIDDevice) throws {
        switch IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) {
        case kIOReturnSuccess: break
        case kIOReturnNotPermitted: throw LogiHost.Failure.notAllowed
        default: throw LogiHost.Failure.notConnected
        }
        self.device = device
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, { context, _, _, _, id, report, length in
            guard let context else { return }
            let bytes = Array(UnsafeBufferPointer(start: report, count: length)), id = UInt8(truncatingIfNeeded: id)
            // Some reports start with their number, some don't.
            Unmanaged<HIDChannel>.fromOpaque(context).takeUnretainedValue().heard.append(bytes.first == id ? bytes : [id] + bytes)
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    }

    func close() {
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        buffer.deallocate()
    }

    func write(_ report: [UInt8]) throws {
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(report[0]), report, report.count)
        // It can be gone by the time it has heard that it should leave.
        if result == kIOReturnNoDevice || result == kIOReturnNotOpen { throw HIDPP.Failure.gone }
    }

    func read(_ seconds: TimeInterval) throws -> [UInt8]? {
        if heard.isEmpty, CFRunLoopRunInMode(.defaultMode, seconds, true) == .finished { throw HIDPP.Failure.gone }
        return heard.isEmpty ? nil : heard.removeFirst()
    }
}

extension IOHIDDevice {
    /// Nil when it has none, or one of another type.
    func property<T>(_ key: String) -> T? { IOHIDDeviceGetProperty(self, key as CFString) as? T }
}
