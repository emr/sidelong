import Foundation
import IOKit.hid

/// Sends a Logitech Easy-Switch mouse (such as an MX Master) to another of its paired computers, as its Easy-Switch
/// button would, over HID++ 2.0 (the protocol Logi Options+ uses). Works over Bluetooth LE without any permission,
/// unless the user has turned Input Monitoring off for Sidelong.
///
/// Found by testing an MX Master 3S: the mouse has a vendor collection that takes 20-byte
/// "long" reports (ID 0x11, device index 0xFF). CHANGE_HOST (feature 0x1814) sat at index 0x0A, and reports
/// 3 hosts. Slots on the mouse are numbered from 1, hosts here from 0.
/// Blocking: call off the main actor.
enum LogiHost {
    enum Failure: LocalizedError {
        case notConnected, notAllowed, noReply, unsupported
        var errorDescription: String? {
            switch self {
            case .notConnected: "The mouse isn't connected to this Mac."
            case .notAllowed: "Sidelong needs Input Monitoring to switch the mouse."
            case .noReply: "The mouse didn't answer."
            case .unsupported: "The mouse can't be switched from here."
            }
        }
    }

    /// Part of the mouse's name, from the user's setup file; nil when no mouse follows the monitor.
    static let productName = DisplaysSetup.current?.mouse

    /// Feature indexes by device name and feature, looked up once (they're fixed for a device's firmware).
    private static let known = LockedValue<[String: UInt8]>([:])
    private static let deviceInfo: UInt16 = 0x0003, changeHost: UInt16 = 0x1814

    /// Sends the mouse of the setup file to `host` (0-based: slot 1 is host 0).
    static func switchTo(host: Int) throws {
        guard let productName else { throw Failure.notConnected }
        try send(productName, to: host)
    }

    /// Sends a device to `host` at once: a single write once the feature index is known. There's no point asking which host
    /// it's on first: if it's connected here, it's on this Mac's.
    static func send(_ name: String, serial: String? = nil, to host: Int) throws {
        guard (0..<7).contains(host) else { throw Failure.unsupported }
        let link = try Link(name, serial)
        defer { link.close() }
        // CHANGE_HOST.setCurrentHost(host): no reply, the device disconnects right away.
        link.send([try index(of: changeHost, name, link), 1 << 4 | HIDPP.softwareID, UInt8(host)])
    }

    /// The device's own number, the same on every computer, and which of its computers this is. No hosts: it can't be sent
    /// to another.
    static func describe(_ name: String, serial: String? = nil) throws -> (unit: String?, hosts: Int?, host: Int?) {
        let link = try Link(name, serial)
        defer { link.close() }
        guard let info = link.request([try index(of: deviceInfo, name, link), HIDPP.softwareID]), info.count >= 17 else { throw Failure.noReply }
        func hex(_ bytes: ArraySlice<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
        // Unique among devices of one model, so together with the model. The agent makes the same (agent/internal/input).
        let number = hex(info[5..<9]), unit = number == "00000000" ? nil : number + "-" + hex(info[11..<17])
        let i: UInt8
        do { i = try index(of: changeHost, name, link) } catch Failure.unsupported { return (unit, nil, nil) }
        guard let reply = link.request([i, HIDPP.softwareID]) else { throw Failure.noReply }
        let hosts = Int(reply[4]), host = Int(reply[5])
        return (2...7).contains(hosts) && host < hosts ? (unit, hosts, host) : (unit, nil, nil)
    }

    /// IRoot.getFeature(feature).
    private static func index(of feature: UInt16, _ name: String, _ link: Link) throws -> UInt8 {
        let key = "\(name)|\(feature)"
        if let index = known.withLock({ $0[key] }) { return index }
        guard let root = link.request([0x00, HIDPP.softwareID, UInt8(feature >> 8), UInt8(feature & 0xFF)]) else { throw Failure.noReply }
        guard root[4] != 0 else { throw Failure.unsupported }
        known.withLock { $0[key] = root[4] }
        return root[4]
    }

    /// A device's HID++ collection, opened for one exchange. Replies arrive on this thread's run loop.
    private final class Link {
        let device: IOHIDDevice
        private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        private var reply: [UInt8]?
        private var waitingFor: (UInt8, UInt8)?

        /// `productName`: part of its name. `serial`: its Bluetooth address, to tell two of the same model apart.
        init(_ productName: String, _ serial: String? = nil) throws {
            let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: HIDPP.vendorID] as CFDictionary)
            let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
            let parts = devices.filter { d in
                (IOHIDDeviceGetProperty(d, kIOHIDProductKey as CFString) as? String ?? "").contains(productName)
                    && (serial == nil || IOHIDDeviceGetProperty(d, kIOHIDSerialNumberKey as CFString) as? String == serial)
            }
            guard !parts.isEmpty else { throw Failure.notConnected }
            guard let d = parts.first(where: { d in
                HIDPP.hasLongReports([UInt8](IOHIDDeviceGetProperty(d, kIOHIDReportDescriptorKey as CFString) as? Data ?? Data()))
            }) else { throw Failure.unsupported }
            switch IOHIDDeviceOpen(d, IOOptionBits(kIOHIDOptionsTypeNone)) {
            case kIOReturnSuccess: break
            case kIOReturnNotPermitted: throw Failure.notAllowed
            default: throw Failure.notConnected
            }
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
            var report: [UInt8] = [HIDPP.longReport, 0xFF] + body
            report += Array(repeating: 0, count: HIDPP.longLength - report.count)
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
            // Some reports start with the report ID, some don't; normalise to [0x11, 0xFF, index, function…]. With older Bluetooth,
            // the second can be 0.
            let bytes = r.first == HIDPP.longReport ? r : [HIDPP.longReport] + r
            guard bytes.count >= 6, let (index, function) = waitingFor, bytes[1] == 0xFF || bytes[1] == 0 else { return }
            if bytes[2] == index && bytes[3] == function { reply = bytes }
            // HID++ error (feature 0xFF): give up waiting with no reply.
            else if bytes[2] == 0xFF && bytes[3] == index { waitingFor = nil; reply = nil }
        }
    }
}
