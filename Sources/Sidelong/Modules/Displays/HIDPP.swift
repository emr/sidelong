import Foundation

/// A way to a Logitech device or receiver. Blocking.
protocol HIDPPChannel: AnyObject {
    func write(_ report: [UInt8]) throws
    /// Nil when nothing came in time.
    func read(_ seconds: TimeInterval) throws -> [UInt8]?
}

/// HID++, which Logitech's devices (version 2) and receivers (version 1) speak. The agent has the same in Go
/// (agent/internal/input/hidpp.go and receiver.go).
enum HIDPP {
    static let vendorID = 0x046D

    enum Failure: Error {
        /// Behind a receiver: switched off, asleep, or on another computer.
        case gone
        case silent, unsupported
    }

    /// Messages are 7 or 20 bytes long.
    private static let short: UInt8 = 0x10, long: UInt8 = 0x11, longLength = 20
    /// The device number of one that isn't behind a receiver, and of a receiver itself.
    private static let own: UInt8 = 0xFF
    /// Goes along with each question, so an answer to another program isn't taken for ours. No other program is known to use it.
    private static let softwareID: UInt8 = 0x0C
    private static let deviceInfo: UInt16 = 0x0003, deviceName: UInt16 = 0x0005, changeHost: UInt16 = 0x1814, hostsInfo: UInt16 = 0x1815

    /// Whether a device has the long messages, from its report descriptor. The page they're on differs: 0xFF43 with Bluetooth LE,
    /// others with older Bluetooth and on receivers.
    static func isSpoken(by descriptor: [UInt8]) -> Bool {
        var id = 0, size = 0, count = 0, bits = 0, rest = descriptor[...]
        while let head = rest.first, head != 0xFE {     // a long item, which nobody uses
            let length = [0, 1, 2, 4][Int(head & 3)]
            guard rest.count > length else { break }
            let value = rest.dropFirst().prefix(length).reversed().reduce(0) { $0 << 8 | Int($1) }
            switch head & 0xFC {
            case 0x74: size = value
            case 0x84: id = value
            case 0x94: count = value
            case 0x80 where id == long: bits += size * count        // an input
            default: break
            }
            rest = rest.dropFirst(1 + length)
        }
        return bits == 8 * (longLength - 1)
    }

    /// What a device says about itself.
    struct Description: Equatable {
        /// Its own number: the same on every computer and however it's connected. Unique among devices of one model, so it
        /// comes with the model.
        var unit: String?
        /// How many computers it can be paired with, and which of them this is (from 0). Nil when it can't be sent to another.
        var hosts: Int?
        var host: Int?
        /// Those that it isn't paired with now. Sent there, it would be lost until the user presses its button.
        var emptyHosts: Set<Int> = []
        /// Only known behind a receiver. `kind` is nil when it's something else, such as a presenter.
        var name = ""
        var kind: InputDevice.Kind?
        var product = 0
        /// The number of its feature for changing computers.
        fileprivate(set) var changer: UInt8?
    }

    /// A conversation with one device.
    struct Talk {
        let channel: HIDPPChannel
        /// Behind a receiver, each device has a number from 1.
        var device = HIDPP.own
        /// Gets the messages that came in between, such as what a receiver tells about its other devices.
        var others: ([UInt8]) -> Void = { _ in }

        /// `function` of a feature, and the 16 bytes it answers.
        func ask(_ feature: UInt8, _ function: UInt8 = 0, _ body: [UInt8] = []) throws -> [UInt8] {
            let call = function << 4 | softwareID
            try tell(feature, function, body)
            let deadline = Date().addingTimeInterval(1)
            while case let left = deadline.timeIntervalSinceNow, left > 0 {
                guard let r = try channel.read(left) else { continue }
                // With older Bluetooth, the device number can be 0.
                guard r.count >= 7, r[1] == device || device == own && r[1] == 0 else { others(r); continue }
                if r[0] == long, r.count >= longLength, r[2] == feature, r[3] == call { return Array(r[4..<longLength]) }
                guard r[3] == feature, r[4] == call else { others(r); continue }
                switch (r[2], r[5]) {
                case (0xFF, 8): throw Failure.silent            // busy
                case (0xFF, _), (0x8F, 1): throw Failure.unsupported        // the second: only speaks the first version
                case (0x8F, _): throw Failure.gone              // says the receiver
                default: others(r)
                }
            }
            throw Failure.silent
        }

        private func tell(_ feature: UInt8, _ function: UInt8, _ body: [UInt8]) throws {
            let report = [long, device, feature, function << 4 | softwareID] + body
            try channel.write(report + Array(repeating: 0, count: longLength - report.count))
        }

        /// Features have a number of their own on every model.
        func number(of feature: UInt16) throws -> UInt8 {
            let number = try ask(0, 0, [UInt8(feature >> 8), UInt8(feature & 0xFF)])[0]
            guard number != 0 else { throw Failure.unsupported }
            return number
        }

        private func has(_ feature: UInt16) throws -> UInt8? {
            do { return try number(of: feature) } catch Failure.unsupported { return nil }
        }

        func describe() throws -> Description {
            var d = Description()
            if let i = try has(deviceInfo) {
                let info = try ask(i)
                func hex(_ bytes: ArraySlice<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
                let number = hex(info[1..<5])
                if number != "00000000" { d.unit = number + "-" + hex(info[7..<13]) }
            }
            if let i = try has(changeHost) {
                let answer = try ask(i), hosts = Int(answer[0]), host = Int(answer[1])
                if (2...7).contains(hosts), host < hosts { (d.hosts, d.host, d.changer) = (hosts, host, i) }
            }
            if let hosts = d.hosts, let host = d.host, let i = try has(hostsInfo) {
                let isPaired = try (0..<hosts).map { try ask(i, 1, [UInt8($0)])[1] == 1 }
                // Some call even the one they're on not paired, which tells nothing.
                if isPaired[host] { d.emptyHosts = Set((0..<hosts).filter { !isPaired[$0] }) }
            }
            guard device != own, let i = try has(deviceName) else { return d }
            let length = Int(try ask(i)[0])
            var name: [UInt8] = []
            while name.count < length, name.count < 64 { name += try ask(i, 1, [UInt8(name.count)]) }
            d.name = String(decoding: name.prefix(length).prefix { $0 != 0 }, as: UTF8.self)
                .replacingOccurrences(of: "^Wireless (Mobile )?(Mouse|Keyboard) ", with: "", options: .regularExpression)
            d.kind = [0: .keyboard, 2: .keyboard, 3: .mouse, 4: .mouse, 5: .mouse][try ask(i, 2)[0]]
            return d
        }

        /// Sends the device to another of its computers, as its Easy-Switch button would. It doesn't answer.
        func change(to host: Int, _ changer: UInt8) throws { try tell(changer, 1, [UInt8(host)]) }
    }

    /// A receiver and the devices on it. One thread runs it.
    final class Receiver {
        /// Those that are switched on and on this computer, by their number.
        private(set) var devices: [UInt8: Description] = [:]
        private let channel: HIDPPChannel
        /// Devices that still have to say what they are, and how often they were asked.
        private var asked: [UInt8: Int] = [:]
        /// What the receiver itself knows of them.
        private var paired: [UInt8: (kind: InputDevice.Kind?, product: Int)] = [:]

        init(_ channel: HIDPPChannel) { self.channel = channel }

        /// Has it tell which devices are here, now and each time that changes. It forgets this without power, and what it tells can
        /// get lost.
        func start() throws {
            let notifications: UInt8 = 0x00, connection: UInt8 = 0x02, read: UInt8 = 0x81, write: UInt8 = 0x80
            var flags = try register(read, notifications)
            if flags[1] & 1 == 0 {
                flags[1] |= 1       // the others belong to other programs
                _ = try register(write, notifications, flags)
            }
            _ = try register(write, connection, [2, 0, 0])
        }

        private func register(_ action: UInt8, _ number: UInt8, _ body: [UInt8] = [0, 0, 0]) throws -> [UInt8] {
            try channel.write([short, own, action, number] + body)
            let deadline = Date().addingTimeInterval(1)
            while case let left = deadline.timeIntervalSinceNow, left > 0 {
                guard let r = try channel.read(left) else { continue }
                guard r.count >= 7, r[1] == own else { heard(r); continue }
                if r[2] == action, r[3] == number { return Array(r[4..<7]) }
                if r[2] == 0x8F, r[3] == action, r[4] == number { throw Failure.unsupported }
            }
            throw Failure.silent
        }

        /// Waits until it has told something, or for so long.
        func wait(_ seconds: TimeInterval) throws {
            if let r = try channel.read(asked.isEmpty ? seconds : min(seconds, 1)) { heard(r) }
            for (device, times) in asked.sorted(by: { $0.key < $1.key }) {
                do {
                    try learn(device) { asked.removeValue(forKey: device) != nil }
                } catch let error as Failure {
                    // It may need a moment.
                    if asked[device] != nil { asked[device] = error == .gone || times == 5 ? nil : times + 1 }
                }
            }
        }

        /// `isHere`: it may have left meanwhile.
        private func learn(_ device: UInt8, isHere: () -> Bool) throws {
            var d: Description
            // One of the first version tells nothing, but the receiver does.
            do { d = try Talk(channel: channel, device: device, others: heard).describe() } catch Failure.unsupported { d = Description() }
            if let known = paired[device] { (d.kind, d.product) = (known.kind ?? d.kind, known.product) }
            if isHere() { devices[device] = d }
        }

        private func heard(_ r: [UInt8]) {
            guard r.count >= 7, (1...15).contains(r[1]) else { return }
            switch (r[0], r[2]) {
            case (short, 0x41):
                paired[r[1]] = ([1: .keyboard, 2: .mouse, 3: .keyboard, 8: .mouse, 9: .mouse][r[4] & 0x0F], Int(r[5]) | Int(r[6]) << 8)
                isHere(r[1], r[4] & 0x40 == 0)
            case (short, 0x40): isHere(r[1], false)             // not paired any more
            case (0x20, 0x42): isHere(r[1], r[3] & 1 == 0)      // as it tells it while Linux's driver has it
            default: break
            }
        }

        private func isHere(_ device: UInt8, _ isHere: Bool) {
            if !isHere { (devices[device], asked[device]) = (nil, nil) }
            else if devices[device] == nil, asked[device] == nil { asked[device] = 0 }
        }

        /// Sends a device to another of its computers, and waits until it has left.
        func send(_ device: UInt8, to host: Int) throws {
            guard var d = devices[device] else { throw Failure.gone }
            if d.emptyHosts.contains(host) {
                // It may have been paired since.
                try learn(device) { devices[device] != nil }
                guard let now = devices[device] else { throw Failure.gone }
                d = now
            }
            guard let changer = d.changer, let hosts = d.hosts, host < hosts, !d.emptyHosts.contains(host) else { throw Failure.unsupported }
            for _ in 0..<3 {
                try Talk(channel: channel, device: device).change(to: host, changer)
                let deadline = Date().addingTimeInterval(0.7)
                while case let left = deadline.timeIntervalSinceNow, left > 0 {
                    try wait(left)
                    if devices[device] == nil { return }
                }
            }
            throw Failure.silent
        }
    }
}
