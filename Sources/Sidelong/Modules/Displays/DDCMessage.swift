import Foundation

/// What Sidelong asks of a monitor, by its number in the standard for it (VESA MCCS).
enum DDCControl: UInt8, Sendable {
    case brightness = 0x10, contrast = 0x12, input = 0x60
    /// LG's own way to select an input.
    case lgInput = 0xF4
}

/// The messages of DDC/CI, in which a computer talks to a monitor over the monitor's cable. `AppleDDC` and `IntelDDC` send
/// them. The agent has the same (agent/internal/monitor/ddc.go).
enum DDCMessage {
    enum Answer: Equatable, Sendable {
        case value(Int, maximum: Int)
        /// The monitor doesn't have this control.
        case unsupported
    }

    /// Every message starts with who sends it.
    static let computer: UInt8 = 0x51

    static func request(_ control: DDCControl) -> [UInt8] { message(from: computer, [0x01, control.rawValue]) }

    /// LG monitors only take their own command from another sender. No other command may ever go out from that one: it can
    /// break an LG monitor.
    static func change(_ control: DDCControl, to value: Int) -> [UInt8] {
        message(from: control == .lgInput ? 0x50 : computer, [0x03, control.rawValue, UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }

    private static func message(from sender: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let m = [sender, 0x80 | UInt8(payload.count)] + payload
        return m + [m.reduce(0x6E, ^)]
    }

    static let answerLength = 11

    /// Nil if it's garbled, empty or about something else.
    static func answer(in reply: [UInt8], about control: DDCControl) -> Answer? {
        // Some LG monitors put the sender where the length (0x88) belongs, but count the length in the checksum.
        guard reply.count >= answerLength, reply[0] == 0x6E, reply[1] == 0x88 || reply[1] == computer, reply[2] == 0x02,
              reply[4] == control.rawValue, reply[2..<10].reduce(0x50 ^ 0x6E ^ 0x88, ^) == reply[10] else { return nil }
        guard reply[3] == 0 else { return .unsupported }
        return .value(Int(reply[8]) << 8 | Int(reply[9]), maximum: Int(reply[6]) << 8 | Int(reply[7]))
    }
}
