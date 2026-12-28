import Foundation
import IOKit.hid

/// Sends a Logitech Easy-Switch keyboard or mouse (such as an MX Master) to another of its paired computers, as its Easy-Switch
/// button would, over HID++ 2.0 (the protocol Logi Options+ uses). Works over Bluetooth LE without any permission,
/// unless the user has turned Input Monitoring off for Sidelong. Those behind a receiver are `LogiReceiver`'s.
///
/// Slots on the device are numbered from 1, hosts here from 0.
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

    /// What the devices said about themselves, by name and serial number, for sending one away with a single message.
    private static let known = LockedValue<[String: HIDPP.Description]>([:])

    /// Sends the mouse of the setup file to `host` (0-based: slot 1 is host 0).
    static func switchTo(host: Int) throws {
        guard let productName else { throw Failure.notConnected }
        try send(productName, to: host)
    }

    /// Sends a device to `host` at once. There's no point asking which host it's on first: if it's connected here, it's on this
    /// Mac's.
    static func send(_ name: String, serial: String? = nil, to host: Int) throws {
        try talk(name, serial) { talk in
            var d = try known.withLock { $0[key(name, serial)] } ?? describe(name, serial, talk)
            // It may have been paired since.
            if d.emptyHosts.contains(host) { d = try describe(name, serial, talk) }
            guard let changer = d.changer(to: host) else { throw Failure.unsupported }
            try talk.change(to: host, changer)
        }
    }

    /// The device's own number, the same on every computer, and which of its computers this is. No hosts: it can't be sent
    /// to another.
    static func describe(_ name: String, serial: String? = nil) throws -> HIDPP.Description {
        try talk(name, serial) { try describe(name, serial, $0) }
    }

    private static func describe(_ name: String, _ serial: String?, _ talk: HIDPP.Talk) throws -> HIDPP.Description {
        let d = try talk.describe()
        known.withLock { $0[key(name, serial)] = d }
        return d
    }

    private static func key(_ name: String, _ serial: String?) -> String { "\(name)|\(serial ?? "")" }

    /// `name`: part of the device's name. `serial`: its Bluetooth address, to tell two of the same model apart.
    private static func talk<T>(_ name: String, _ serial: String?, _ body: (HIDPP.Talk) throws -> T) throws -> T {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: HIDPP.vendorID] as CFDictionary)
        let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
        let parts = devices.filter { d in
            (d.property(kIOHIDProductKey) as String? ?? "").contains(name) && (serial == nil || d.property(kIOHIDSerialNumberKey) as String? == serial)
        }
        guard !parts.isEmpty else { throw Failure.notConnected }
        guard let device = parts.first(where: HIDChannel.speaksHIDPP) else { throw Failure.unsupported }
        let channel = try HIDChannel(device)
        defer { channel.close() }
        do { return try body(HIDPP.Talk(channel: channel)) } catch let error as HIDPP.Failure {
            switch error {
            case .gone: throw Failure.notConnected
            case .silent: throw Failure.noReply
            case .unsupported: throw Failure.unsupported
            }
        }
    }
}
