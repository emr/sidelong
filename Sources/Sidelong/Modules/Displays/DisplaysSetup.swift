import Foundation

/// The user's desk, read once at launch from `~/.config/sidelong/displays.json`: the monitor a Mac and a PC
/// share, and the keyboards and mouse that move between them. Optional: without the file the Displays module only
/// shows brightness and contrast. docs/shared-monitor.md explains every field; examples/displays.json is a template.
struct DisplaysSetup: Decodable {
    /// The shared monitor's name in System Settings → Displays.
    let monitor: String
    /// What to write to the monitor's input select (VCP 0x60) to show each computer.
    let macInput: Int
    let pcInput: Int
    /// What the monitor reports for those inputs, when that differs from what's written.
    let macInputReads: Int?
    let pcInputReads: Int?
    /// The PC's address, to tell which system it runs and to link with its watcher (companions/linux).
    let pcHost: String?
    /// Part of the Bluetooth name of the keyboard that moves between the computers. Connecting it here brings the monitor.
    let travellingKeyboard: String?
    /// Part of the Bluetooth name of a keyboard that stays with this Mac. A key press on it brings the monitor.
    let macKeyboard: String?
    /// Part of the Bluetooth name of a Logitech Easy-Switch mouse that follows the monitor.
    let mouse: String?
    /// The mouse's channels (1–3, as printed under it) for the PC's Windows and Linux.
    let mouseWindowsChannel: Int?
    let mouseLinuxChannel: Int?

    /// Something to follow is set up.
    var follows: Bool { travellingKeyboard != nil || macKeyboard != nil || mouse != nil }

    static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/sidelong/displays.json")

    static let current = try? loaded.get()
    /// Why an existing file couldn't be used.
    static var problem: String? {
        guard case .failure(let e) = loaded else { return nil }
        return "Can't read \((file.path as NSString).abbreviatingWithTildeInPath): \(describe(e))"
    }

    private static let loaded: Result<DisplaysSetup?, Error> = Result {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(DisplaysSetup.self, from: Data(contentsOf: file))
    }

    private static func describe(_ e: Error) -> String {
        switch e {
        case DecodingError.keyNotFound(let key, _): "\"\(key.stringValue)\" is missing."
        case DecodingError.typeMismatch(_, let c), DecodingError.valueNotFound(_, let c):
            "\"\(c.codingPath.map(\.stringValue).joined(separator: "."))\" has the wrong type."
        case DecodingError.dataCorrupted: "it isn't valid JSON."
        default: e.localizedDescription
        }
    }
}

/// One input of the shared monitor, i.e. one computer.
struct MonitorInput: Identifiable, Equatable {
    let id: String
    let name: String
    let symbol: String
    /// What the monitor reports for this input when read (VCP 0x60).
    let readCode: Int
    /// What to write to select it. Not always the read code: some monitors report one code and are selected with another.
    let writeCode: Int
}

/// The monitor shared between this Mac and a PC, from the user's setup file (DisplaysSetup).
/// Without one, `isConfigured` is false and nothing here is used.
enum SharedMonitor {
    static let isConfigured = DisplaysSetup.current != nil
    /// Its name in System Settings → Displays.
    static let name = DisplaysSetup.current?.monitor ?? ""
    static let mac = input(id: "mac", name: "This Mac", symbol: "apple.logo",
                           write: DisplaysSetup.current?.macInput, read: DisplaysSetup.current?.macInputReads)
    static let pc = input(id: "pc", name: "PC", symbol: "pc",
                          write: DisplaysSetup.current?.pcInput, read: DisplaysSetup.current?.pcInputReads)
    static let inputs = [mac, pc]

    private static func input(id: String, name: String, symbol: String, write: Int?, read: Int?) -> MonitorInput {
        let write = write ?? -1
        return MonitorInput(id: id, name: name, symbol: symbol, readCode: (read ?? write) & 0xFF, writeCode: write)
    }
}
