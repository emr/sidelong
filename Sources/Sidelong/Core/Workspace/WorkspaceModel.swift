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

    /// The maker's letters from the number macOS and EDID pack them in.
    static func maker(_ packed: UInt32) -> String {
        String(String.UnicodeScalarView([10, 5, 0].compactMap { UnicodeScalar(64 + (packed >> $0) & 31) }))
    }
}

/// The user's workspace, kept in `~/.config/sidelong/workspace.json`. Sidelong writes it.
struct WorkspaceConfig: Codable, Equatable, Sendable {
    struct Computer: Codable, Equatable, Identifiable, Sendable {
        let id: ComputerID
        var name: String
        /// "linux" or "windows".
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
        init(write: Int, read: Int? = nil) { self.write = write; self.read = read ?? write }
    }

    /// A monitor that several computers share.
    struct Monitor: Codable, Equatable, Identifiable, Sendable {
        /// As this Mac sees it. The name is what `DDC` knows it by.
        var identity: MonitorIdentity
        /// What each agent calls it.
        var keys: [ComputerID: String] = [:]
        var inputs: [ComputerID: Input] = [:]
        var id: String { "\(identity.maker)-\(identity.serial)-\(identity.name)" }

        var isReady: Bool { inputs[.mac] != nil && keys.keys.allSatisfy { inputs[$0] != nil } }
        /// Several when a PC starts one of two systems, each with an agent of its own.
        func computers(showing code: Int) -> [ComputerID] {
            inputs.filter { $0.value.read == code || $0.value.write == code }.keys.sorted { $0.raw < $1.raw }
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
