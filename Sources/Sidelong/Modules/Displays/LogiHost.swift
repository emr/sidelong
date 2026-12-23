import Foundation
import IOKit.hid

/// Sends a Logitech Easy-Switch mouse (such as an MX Master) to another of its paired computers, as its Easy-Switch
/// button would, over HID++ 2.0 (the protocol Logi Options+ uses). Works over Bluetooth LE without any permission.
///
/// Found by testing an MX Master 3S: the mouse has a vendor collection (usage page 0xFF43) that takes 20-byte
/// "long" reports (ID 0x11, device index 0xFF). CHANGE_HOST (feature 0x1814) sat at index 0x0A, and reports
/// 3 hosts. Slots on the mouse are numbered from 1, hosts here from 0.
/// Blocking: call off the main actor.
enum LogiHost {
    enum Failure: LocalizedError {
        case notConnected, noReply, unsupported
        var errorDescription: String? {
            switch self {
            case .notConnected: "The mouse isn't connected to this Mac."
            case .noReply: "The mouse didn't answer."
            case .unsupported: "The mouse can't be switched from here."
            }
        }
    }

    static let vendorID = 0x046D
    /// Part of the mouse's name, from the user's setup; nil when no mouse follows the monitor.
    static let productName = DisplaysSetup.current?.mouse

    /// CHANGE_HOST's feature index, looked up once (it's fixed for the mouse's firmware).
    private static let cachedIndex = Cache()

    /// Sends the mouse to `host` (0-based: slot 1 is host 0) at once: a single write once the feature index is
    /// known. There's no point asking which host it's on first: if it's connected here, it's on this Mac's.
    static func switchTo(host: Int) throws {
        let link = try Link()
        defer { link.close() }
        let index: UInt8
        if let known = cachedIndex.value {
            index = known
        } else {
            // IRoot.getFeature(0x1814) → index of CHANGE_HOST.
            guard let root = link.request([0x00, 0x0A, 0x18, 0x14]) else { throw Failure.noReply }
            guard root[4] != 0 else { throw Failure.unsupported }
            index = root[4]
            cachedIndex.value = index
        }
        // CHANGE_HOST.setCurrentHost(host): no reply, the mouse disconnects right away.
        link.send([index, 0x1A, UInt8(host)])
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: UInt8?
        var value: UInt8? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// The mouse's HID++ collection, opened for one exchange. Replies arrive on this thread's run loop.
    private final class Link {
        let device: IOHIDDevice
        private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        private var reply: [UInt8]?
        private var waitingFor: (UInt8, UInt8)?

        init() throws {
            guard let productName = LogiHost.productName else { throw Failure.notConnected }
            let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: LogiHost.vendorID] as CFDictionary)
            let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
            guard let d = devices.first(where: { d in
                let name = IOHIDDeviceGetProperty(d, kIOHIDProductKey as CFString) as? String ?? ""
                let pairs = IOHIDDeviceGetProperty(d, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]] ?? []
                return name.contains(productName) && pairs.contains { $0[kIOHIDDeviceUsagePageKey] == 0xFF43 }
            }) else { throw Failure.notConnected }
            guard IOHIDDeviceOpen(d, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { throw Failure.notConnected }
            device = d
            IOHIDDeviceRegisterInputReportCallback(d, buffer, 64, { context, _, _, _, _, report, length in
                guard let context else { return }
                let link = Unmanaged<Link>.fromOpaque(context).takeUnretainedValue()
                link.received(Array(UnsafeBufferPointer(start: report, count: length)))
            }, Unmanaged.passUnretained(self).toOpaque())
            IOHIDDeviceScheduleWithRunLoop(d, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        }

        func close() {
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            buffer.deallocate()
        }

        /// `body` is [feature index, function << 4 | software id, params…]; header and padding are added.
        func send(_ body: [UInt8]) {
            var report: [UInt8] = [0x11, 0xFF] + body
            report += Array(repeating: 0, count: 20 - report.count)
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(report[0]), &report, report.count)
        }

        /// Sends and waits up to a second for the reply to the same feature and function.
        func request(_ body: [UInt8]) -> [UInt8]? {
            reply = nil
            waitingFor = (body[0], body[1])
            send(body)
            let deadline = Date().addingTimeInterval(1)
            while reply == nil, waitingFor != nil, Date() < deadline { CFRunLoopRunInMode(.defaultMode, 0.05, true) }
            waitingFor = nil
            return reply
        }

        private func received(_ r: [UInt8]) {
            // Some reports start with the report ID, some don't; normalise to [0x11, 0xFF, index, function…].
            let bytes = r.first == 0x11 ? r : [0x11] + r
            guard bytes.count >= 6, let (index, function) = waitingFor, bytes[1] == 0xFF else { return }
            if bytes[2] == index && bytes[3] == function { reply = bytes }
            // HID++ error (feature 0xFF): give up waiting with no reply.
            else if bytes[2] == 0xFF && bytes[3] == index { waitingFor = nil; reply = nil }
        }
    }
}
