import Foundation

/// A computer of the workspace: this Mac, or one with an agent, known by its key.
struct ComputerID: Hashable, Codable, Sendable {
    let raw: String
    init(_ raw: String) { self.raw = raw }
    init(from decoder: Decoder) throws { raw = try decoder.singleValueContainer().decode(String.self) }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(raw) }

    static let mac = ComputerID("mac")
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

        /// Several when a PC starts one of two systems, each with an agent of its own.
        func computers(showing code: Int) -> [ComputerID] {
            let read = inputs.filter { $0.value.read == code }
            return (read.isEmpty ? inputs.filter { $0.value.write == code } : read).keys.sorted { $0.raw < $1.raw }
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

        /// Nil when it hasn't been there, or has no channel there.
        func channel(on id: ComputerID) -> Int? { channels[id] ?? nil }

        /// It's a wireless receiver that a USB switch takes to other computers. Most stay plugged in.
        var isSwitchedReceiver: Bool { device.isReceiver == true && channels.count > 1 }
    }

    var computers: [Computer] = []
    var monitors: [Monitor] = []
    var devices: [Device] = []
    /// Monitors of the same model that the user said are two different ones: monitor id and the agent's key for it.
    var notShared: [String] = []
    /// Removed computers whose agent hasn't heard it yet. Until then it goes on bringing the monitors there.
    var leaving: [ComputerID: Date] = [:]

    /// The computers that a monitor is connected to, this Mac first.
    func computers(sharing m: Monitor) -> [ComputerID] { [.mac] + computers.map(\.id).filter { m.keys[$0] != nil } }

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
        self.init(computers: try value(.computers, []), monitors: try value(.monitors, []),
                  // Older versions took some receivers for a keyboard or mouse.
                  devices: try value(.devices, []).filter { $0.device.sorted == $0.device },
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
