import Foundation

/// A keyboard or mouse as the computer it's connected to describes it. Agents send the same (agent/internal/input).
struct InputDevice: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case keyboard, mouse

        /// What the name says. Many keyboards also have a mouse in them, and the other way around.
        init?(named name: String) {
            if name.matches("mouse|trackpad|trackball|touchpad|mx master|mx anywhere|mx vertical|mx ergo|keychron (m|g|bm|lm)\\d") { self = .mouse }
            else if name.matches(#"keyboard|\bkeys\b|\bkb\b|keychron"#) { self = .keyboard }
            else { return nil }
        }
    }

    /// What that computer calls it.
    let id: String
    var kind: Kind
    var name: String
    var bus: String
    var vendor: Int
    var product: Int
    /// The own number of a Logitech device or a receiver: the same on every computer.
    var unit: String? = nil
    /// How many computers it can be paired with, and which of them this is (from 0). Nil when it can't be sent to another.
    var hosts: Int? = nil
    var host: Int? = nil
    /// A wireless receiver. Its keyboard or mouse comes and goes without it, so it only tells something when it moves itself, with a
    /// USB switch.
    var isReceiver: Bool? = nil
    /// A receiver that tells what's on it. Those are listed as devices of their own.
    var tells: Bool? = nil

    var canMove: Bool { (2...7).contains(hosts ?? 0) }

    /// Whether another computer may mean the same device. Names differ a little between systems, and the numbers between a
    /// cable and Bluetooth. Windows calls some keyboards after their Bluetooth chip.
    func isSame(as other: InputDevice) -> Bool {
        let isSameModel = vendor == other.vendor && product == other.product
        guard isReceiver == other.isReceiver, isReceiver != true || isSameModel else { return false }
        if let unit, let theirs = other.unit { return unit == theirs }
        // Many are called just "USB Receiver".
        if isReceiver == true { return true }
        // Every system tells the numbers of one on a cable.
        if bus == "usb", other.bus == "usb", !isSameModel { return false }
        // A brand's keyboard and mouse can have nothing else to tell them apart.
        if let a = Kind(named: name), let b = Kind(named: other.name), a != b { return false }
        let a = Self.plain(name), b = Self.plain(other.name)
        if a.isEmpty || b.isEmpty { return isSameModel }
        // "Keychron K2" is the "Keychron K2 Pro", but not the "Keychron K20".
        if a == b || Self.has(a, b) || Self.has(b, a) { return true }
        return isSameModel && bus == "bluetooth" && other.bus == bus && Self.withoutSlot(name) == Self.withoutSlot(other.name)
    }

    /// Some systems don't tell a name.
    var title: String { name.isEmpty ? (kind == .mouse ? "Mouse" : "Keyboard") : name }

    private static func plain(_ name: String) -> [Substring] {
        name.lowercased().split { !$0.isLetter && !$0.isNumber }
            .filter { !["logitech", "wireless", "bluetooth", "broadcom", "hid", "device", "keyboard", "mouse", "mice"].contains($0) }
    }

    /// Whether these words come one after the other in `all`.
    private static func has(_ all: [Substring], _ words: [Substring]) -> Bool {
        all.count >= words.count && (0...all.count - words.count).contains { all[$0..<$0 + words.count].elementsEqual(words) }
    }

    /// Some keyboards call themselves something else for each of their computers: "HHKB-Studio1", "Kick75 IO-2", "Akko 3098BT-1" and
    /// "AKKO 3098 BT3.0".
    private static func withoutSlot(_ name: String) -> String {
        plain(name.replacingOccurrences(of: #"([ _-]?bt(\d\.\d)?([ _-]?[1-5])?|[ _-][1-5]|(?<=[a-z]{3})[1-5])( keyboard| mouse)?$"#, with: "",
                                        options: [.regularExpression, .caseInsensitive])).joined(separator: " ")
    }
}

extension InputDevice {
    /// It as Sidelong should see it: a receiver marked as one, and nil for what isn't a keyboard or mouse that someone types on or
    /// points with. Agents do the same, but one from before may not.
    var sorted: InputDevice? {
        var d = self
        if isReceiver != true, looksLikeReceiver { d.isReceiver = true }
        return d.isReceiver != true && name.matches("touch ?screen|yubikey|security key|fido|barcode|scanner|card reader") ? nil : d
    }

    private var looksLikeReceiver: Bool {
        bus == "usb" && (vendor == 0x046D && product >> 8 == 0xC5 || name.matches(#"receiver|transceiver|dongle|\bbridge\b"#)
            || Self.receivers.contains(model))
    }

    private var model: String { String(format: "%04x:%04x", vendor, product) }

    /// What a receiver is called in the rules for an agent.
    var receiverUnit: String { unit ?? model }

    /// Whether this is the receiver that the rules mean. A system may not tell the serial number.
    func isReceiver(_ rule: String) -> Bool { rule == unit || rule == model || unit == nil && rule.hasPrefix(model + ":") }

    /// The number of a receiver, from the serial number that its maker may have given it.
    func receiverUnit(serial: String) -> String? { serial.isEmpty ? nil : "\(model):\(Self.hash(serial.lowercased()))" }

    /// FNV-1a. The agent makes the same.
    static func hash(_ text: String) -> String {
        String(format: "%08x", text.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 })
    }

    /// Receivers whose name doesn't say so, by vendor and product. The agent has the same list (agent/internal/input/device.go).
    static let receivers = Set("""
        045e:0745 045e:07a5 045e:07b1 045e:0800
        0b05:1ace
        1532:0062 1532:006f 1532:0072 1532:0077 1532:007b 1532:007d 1532:0088 1532:0090 1532:0094 1532:009a
        1532:009f 1532:00a6 1532:00ab 1532:00b3 1532:00b4 1532:00b7 1532:0271 1532:0290 1532:0296
        17ef:6042
        1b1c:1b66 1b1c:1bdc 1b1c:2b00
        24ae:1205 24ae:1422 24ae:1870
        3434:d024 3434:d026 3434:d027 3434:d028 3434:d029 3434:d030 3434:d031 3434:d05a 3434:d05b 3434:d078
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}

private extension String {
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
}
