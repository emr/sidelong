import Foundation

/// HID++ 2.0, which Logitech's devices speak. Nothing here talks to a device.
enum HIDPP {
    static let vendorID = 0x046D
    /// Every message is one of these "long" reports.
    static let longReport: UInt8 = 0x11, longLength = 20
    /// Goes along with each question, so an answer to another program isn't taken for ours. No other program is known to use it.
    static let softwareID: UInt8 = 0x0C

    /// Whether a device has the long reports, from its report descriptor. The page they're on differs: 0xFF43 with Bluetooth LE,
    /// others with older Bluetooth.
    static func hasLongReports(_ descriptor: [UInt8]) -> Bool {
        var id = 0, size = 0, count = 0, bits = 0, rest = descriptor[...]
        while let head = rest.first, head != 0xFE {     // a long item, which nobody uses
            let length = [0, 1, 2, 4][Int(head & 3)]
            guard rest.count > length else { break }
            let value = rest.dropFirst().prefix(length).reversed().reduce(0) { $0 << 8 | Int($1) }
            switch head & 0xFC {
            case 0x74: size = value
            case 0x84: id = value
            case 0x94: count = value
            case 0x80 where id == longReport: bits += size * count      // an input
            default: break
            }
            rest = rest.dropFirst(1 + length)
        }
        return bits == 8 * (longLength - 1)
    }
}
