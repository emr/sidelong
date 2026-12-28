import Foundation

/// A computer of the workspace: this Mac, or one with an agent, known by its key.
struct ComputerID: Hashable, Codable, Sendable {
    let raw: String
    init(_ raw: String) { self.raw = raw }
    init(from decoder: Decoder) throws { raw = try decoder.singleValueContainer().decode(String.self) }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(raw) }

    static let mac = ComputerID("mac")
}

/// A keyboard or mouse as the computer it's connected to describes it. Agents send the same (agent/internal/input).
struct InputDevice: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case keyboard, mouse }

    /// What that computer calls it.
    let id: String
    var kind: Kind
    var name: String
    var bus: String
    var vendor: Int
    var product: Int
    /// A Logitech device's own number: the same on every computer.
    var unit: String? = nil
    /// How many computers it can be paired with, and which of them this is (from 0). Nil when it can't be sent to another.
    var hosts: Int? = nil
    var host: Int? = nil

    var canMove: Bool { (2...7).contains(hosts ?? 0) }

    /// Whether another computer may mean the same device. Names differ a little between systems, and the numbers between a
    /// cable and Bluetooth. Windows calls some keyboards after their Bluetooth chip.
    func isSame(as other: InputDevice) -> Bool {
        if let unit, let theirs = other.unit { return unit == theirs }
        let a = Self.plain(name), b = Self.plain(other.name)
        if a.isEmpty || b.isEmpty { return vendor == other.vendor && product == other.product }
        return a == b || a.contains(b) || b.contains(a)
    }

    /// Some systems don't tell a name.
    var title: String { name.isEmpty ? (kind == .mouse ? "Mouse" : "Keyboard") : name }

    private static func plain(_ name: String) -> String {
        name.lowercased().split { !$0.isLetter && !$0.isNumber }
            .filter { !["logitech", "wireless", "bluetooth", "broadcom", "hid", "device", "keyboard", "mouse", "mice"].contains($0) }.joined(separator: " ")
    }
}

/// A monitor as a computer reads it from the monitor's EDID.
struct MonitorIdentity: Codable, Hashable, Sendable {
    /// Three letters, e.g. "DEL".
    var maker: String
    var product: Int
    /// 0 when it has none.
    var serial: UInt32
    var name: String

    enum Match { case same, maybe, different }

    /// Whether it's the same monitor on another computer. The product number can differ between its HDMI and DisplayPort
    /// inputs, so the maker and serial number decide.
    func match(_ other: MonitorIdentity) -> Match {
        guard maker == other.maker else { return .different }
        if hasSerial, other.hasSerial { return serial == other.serial ? .same : .different }
        return product == other.product || name == other.name ? .maybe : .different
    }

    /// Some makers give every monitor the same number.
    private var hasSerial: Bool { ![0, 1, 0x0101_0101, .max].contains(serial) }

    static let lg = "GSM"

    /// The maker's letters from the number macOS and EDID pack them in.
    static func maker(_ packed: UInt32) -> String {
        String(String.UnicodeScalarView([10, 5, 0].compactMap { UnicodeScalar(64 + (packed >> $0) & 31) }))
    }
}

extension MonitorIdentity {
    /// From the first 128 bytes of an EDID. Nil if they're garbled.
    init?(edid: [UInt8]) {
        guard edid.count >= 128, edid.prefix(8) == [0, 255, 255, 255, 255, 255, 255, 0], edid.prefix(128).reduce(0, &+) == 0 else { return nil }
        // Its texts are in between the video modes, each up to a line break.
        let name = [54, 72, 90, 108].first { (at: Int) -> Bool in edid[at] == 0 && edid[at + 1] == 0 && edid[at + 3] == 0xFC }
        let text: ArraySlice<UInt8> = name.map { Array(edid[($0 + 5)..<($0 + 18)]).prefix { $0 != 0x0A } } ?? []
        self.init(maker: Self.maker(UInt32(edid[8]) << 8 | UInt32(edid[9])), product: Int(edid[11]) << 8 | Int(edid[10]),
                  serial: edid[12..<16].reversed().reduce(0) { $0 << 8 | UInt32($1) },
                  name: String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespaces))
    }
}

/// The sockets of a monitor, by the code that selects each on most monitors.
enum MonitorPort: Int, CaseIterable, Identifiable {
    case displayPort1 = 15, displayPort2 = 16, hdmi1 = 17, hdmi2 = 18, usbC = 27
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .displayPort1: "DisplayPort 1"
        case .displayPort2: "DisplayPort 2"
        case .hdmi1: "HDMI 1"
        case .hdmi2: "HDMI 2"
        case .usbC: "USB-C"
        }
    }

    /// What LG's own command calls it. USB-C counts as another DisplayPort, so its number depends on how many there are.
    var lgCodes: [Int] {
        switch self {
        case .displayPort1: [0xD0]
        case .displayPort2: [0xD1]
        case .hdmi1: [0x90]
        case .hdmi2: [0x91]
        case .usbC: [0xD1, 0xD2]
        }
    }

    /// Codes that some makers use instead, as their users found out. One code can mean another socket at the next maker.
    private static let othersCodes: [String: [(title: String, code: Int)]] = [
        "BNQ": [("HDMI 1", 23), ("HDMI 2", 24), ("USB-C", 19)],
        "DEL": [("USB-C", 25)],
        "HWP": [("DisplayPort 2", 19)],
        "IVM": [("USB-C", 16)],
        "LEN": [("USB-C", 49)],
        "LHC": [("DisplayPort 1", 7), ("HDMI 1", 5), ("HDMI 3", 19)],
        "MSI": [("USB-C", 16)],
        samsung: [("DisplayPort 1", 9), ("DisplayPort 2", 3), ("HDMI 1", 5), ("HDMI 2", 6), ("HDMI 3", 19)],
    ]
    private static let samsung = "SAM"

    /// The sockets that a user can choose from, most likely first.
    static func choices(_ maker: String) -> [(title: String, code: Int)] {
        let usual = allCases.map { ($0.title, $0.rawValue) }
        return usual + (othersCodes[maker] ?? []).map { other in
            (usual.contains { $0.0 == other.title } ? "\(other.title), other code" : other.title, other.code)
        }
    }

    /// Nil for a code that nobody knows, or that can mean two sockets.
    static func title(of code: Int, _ maker: String) -> String? {
        let titles = [MonitorPort(rawValue: code)?.title, othersCodes[maker]?.first { $0.code == code }?.title].compactMap { $0 }
        return titles.count == 1 ? titles[0] : nil
    }

    /// Worth a try without asking the user. Some Samsungs tell the usual codes, but only listen to their own.
    func otherCodes(_ maker: String) -> [Int] {
        maker == Self.samsung ? Self.othersCodes[maker]!.filter { $0.title == title }.map(\.code) : []
    }
}

/// The user's workspace, kept in `~/.config/sidelong/workspace.json`. Sidelong writes it.
struct WorkspaceConfig: Codable, Equatable, Sendable {
    struct Computer: Codable, Equatable, Identifiable, Sendable {
        let id: ComputerID
        var name: String
        /// "linux", "windows" or "mac".
        var os: String
        var user: String
        var home: String
        /// Its agent's public key.
        var key: Data
    }

    /// Which input shows a computer. Some monitors report another code than the one that selects an input.
    struct Input: Codable, Equatable, Sendable {
        var write: Int
        var read: Int
        /// The code for LG's own command, when that's the one that works. Then the standard one does nothing.
        var lg: Int?
        /// Sidelong found out by itself that this selects the input. Then it may look again if it fails.
        var works: Bool?
        /// Only one byte of a code counts. Some monitors put something in the next one too.
        init(write: Int, read: Int? = nil, lg: Int? = nil, works: Bool? = nil) {
            (self.write, self.read, self.lg, self.works) = (write & 0xFF, (read ?? write) & 0xFF, lg, works)
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(write: try c.decode(Int.self, forKey: .write), read: try c.decode(Int.self, forKey: .read), lg: try c.decodeIfPresent(Int.self, forKey: .lg), works: try c.decodeIfPresent(Bool.self, forKey: .works))
        }

        /// The monitor told a code of its own, which may not be the one that selects the input.
        var isGuess: Bool { write == read && lg == nil && works != true && MonitorPort(rawValue: write) == nil }
    }

    /// A monitor that several computers share.
    struct Monitor: Codable, Equatable, Identifiable, Sendable {
        /// As this Mac sees it. The name is what `DDC` knows it by.
        var identity: MonitorIdentity
        /// What each agent calls it.
        var keys: [ComputerID: String] = [:]
        var inputs: [ComputerID: Input] = [:]
        /// The user doesn't want it to move with the workspace.
        var staysPut: Bool?
        var id: String { "\(identity.maker)-\(identity.serial)-\(identity.name)" }

        var isReady: Bool { inputs[.mac] != nil && keys.keys.allSatisfy { inputs[$0] != nil } }
        /// Several when a PC starts one of two systems, each with an agent of its own.
        func computers(showing code: Int) -> [ComputerID] {
            let read = inputs.filter { $0.value.read == code }
            return (read.isEmpty ? inputs.filter { $0.value.write == code } : read).keys.sorted { $0.raw < $1.raw }
        }

        enum Outcome: Equatable {
            /// It shows the computer, selected this way.
            case arrived(Input)
            case tryNext(Input)
            /// Nothing worked.
            case stuck
            /// Nobody can tell, or it shows something that isn't in the workspace.
            case unknown
        }

        /// Other ways to select a computer's input, in the order to try them. A computer that's off can't tell which is right.
        func otherWays(to computer: ComputerID, isOn: Bool) -> [Input] {
            guard let usual = inputs[computer] else { return [] }
            if usual.isGuess {
                let taken = Set(inputs.values.filter { $0 != usual }.flatMap { [$0.write, $0.read] })
                let ports: [MonitorPort] = [.displayPort1, .hdmi1, .displayPort2, .hdmi2, .usbC]
                return isOn ? ports.map(\.rawValue).filter { !taken.contains($0) }.map { .init(write: $0, read: usual.read, works: true) } : []
            }
            let port = MonitorPort(rawValue: usual.write)
            guard identity.maker == MonitorIdentity.lg else {
                return isOn && usual.works != true ? (port?.otherCodes(identity.maker) ?? []).map { .init(write: $0, read: usual.read, works: true) } : []
            }
            return ((port?.lgCodes ?? []) + [nil]).filter { $0 != usual.lg }
                .map { .init(write: usual.write, read: usual.read, lg: $0) }
        }

        /// How a switch to a computer went, from what the monitor tells now. `sent`: the ways it was asked in so far. The usual
        /// one comes first, then the others, then the usual one again: a command can get lost. `isOn`: the computer is.
        /// `tells`: it has told what this monitor shows before, so it would tell now. `isMac`: a Mac often gets no answer through
        /// its HDMI port, which says nothing.
        func outcome(after sent: [Input], to computer: ComputerID, codes: [Int], isOn: Bool, tells: Bool, isMac: Bool = false) -> Outcome {
            guard let usual = inputs[computer] else { return .unknown }
            let shown = codes.map(computers), others = otherWays(to: computer, isOn: isOn), isRetry = sent.count > 1
            if shown.contains(where: { $0.contains(computer) }) { return .arrived(sent.last ?? usual) }
            // Another way can lead to an input that isn't in the workspace, or where the monitor answers nobody. So can LG's code
            // for USB-C, which is a guess at first.
            let lgCodes = MonitorPort(rawValue: usual.write)?.lgCodes ?? []
            let isGuess = lgCodes.count > 1 && usual.lg == lgCodes.first || usual.isGuess && isOn && computer != .mac && !isMac
            let isKnown = lgCodes.dropFirst().contains(usual.lg ?? 0)       // only one that worked, or that the user chose
            let isLost = codes.isEmpty ? isOn && !others.isEmpty && (isRetry || isGuess && tells) : isRetry || isGuess
            guard isLost || shown.contains(where: { !$0.isEmpty }) else { return .unknown }
            if let new = ([usual] + others).first(where: { !sent.contains($0) }) { return .tryNext(new) }
            let isLast = sent.filter { $0 == usual }.count > 1
            // Without an answer, one of the ways may have worked. The usual one again would undo that, unless it's right for sure.
            if codes.isEmpty, !tells, isLast || !isKnown { return .unknown }
            return isLast ? .stuck : .tryNext(usual)
        }

        /// Changes how a computer's input is selected: also for the PC's other system, which has the same one. A monitor that
        /// takes LG's command for one input takes it for all.
        mutating func use(_ input: Input, for computer: ComputerID) {
            let before = inputs[computer]
            for (id, other) in inputs {
                if other == before { inputs[id] = input }
                else if (other.lg == nil) != (input.lg == nil) {
                    inputs[id]?.lg = input.lg == nil ? nil : MonitorPort(rawValue: other.write)?.lgCodes.first
                }
            }
            inputs[computer] = input
        }
    }

    /// A keyboard or mouse that was seen on any of the computers.
    struct Device: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var device: InputDevice
        /// Where it was last.
        var place: ComputerID
        /// Where it has been, with its Easy-Switch channel there (from 0; nil when it has none).
        var channels: [ComputerID: Int?] = [:]
        /// A key press on it brings the workspace: for a keyboard that stays with one computer.
        var keysCount = false
    }

    var computers: [Computer] = []
    var monitors: [Monitor] = []
    var devices: [Device] = []
    /// Monitors of the same model that the user said are two different ones: monitor id and the agent's key for it.
    var notShared: [String] = []
    /// Removed computers whose agent hasn't heard it yet. Until then it goes on bringing the monitors there.
    var leaving: [ComputerID: Date] = [:]

    static func load(_ url: URL) throws -> WorkspaceConfig? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(WorkspaceConfig.self, from: Data(contentsOf: url))
    }

    func save(_ url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

extension WorkspaceConfig {
    /// A file from an older version lacks what's new since.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ none: T) throws -> T { try c.decodeIfPresent(T.self, forKey: key) ?? none }
        self.init(computers: try value(.computers, []), monitors: try value(.monitors, []), devices: try value(.devices, []),
                  notShared: try value(.notShared, []), leaving: try value(.leaving, [:]))
    }
}

/// Makes `[ComputerID: …]` a JSON object with the ids as its keys.
extension ComputerID: CodingKeyRepresentable {
    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
    var codingKey: CodingKey { Key(stringValue: raw) }
    init?<T: CodingKey>(codingKey: T) { raw = codingKey.stringValue }
}
