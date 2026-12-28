import Foundation

/// The sockets of a monitor, by the code that selects each on most monitors.
enum MonitorPort: Int, CaseIterable {
    case displayPort1 = 15, displayPort2 = 16, hdmi1 = 17, hdmi2 = 18, usbC = 27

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

extension WorkspaceConfig.Input {
    /// The monitor told a code of its own, which may not be the one that selects the input.
    var isGuess: Bool { write == read && lg == nil && works != true && MonitorPort(rawValue: write) == nil }
}

extension WorkspaceConfig.Monitor {
    enum Outcome: Equatable {
        /// It shows the computer, selected this way.
        case arrived(WorkspaceConfig.Input)
        case tryNext(WorkspaceConfig.Input)
        /// Nothing worked.
        case stuck
        /// Nobody can tell, or it shows something that isn't in the workspace.
        case unknown
    }

    /// Other ways to select a computer's input, in the order to try them. A computer that's off can't tell which is right.
    func otherWays(to computer: ComputerID, isOn: Bool) -> [WorkspaceConfig.Input] {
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
    /// its HDMI port, which says nothing. `wasSilent`: nobody could tell anything after the first try.
    func outcome(after sent: [WorkspaceConfig.Input], to computer: ComputerID, codes: [Int], isOn: Bool, tells: Bool, isMac: Bool = false, wasSilent: Bool = false) -> Outcome {
        guard let usual = inputs[computer] else { return .unknown }
        let shown = codes.map(computers), others = otherWays(to: computer, isOn: isOn), isRetry = sent.count > 1
        if shown.contains(where: { $0.contains(computer) }) { return .arrived(sent.last ?? usual) }
        // Another way can lead to an input that isn't in the workspace, or where the monitor answers nobody. So can LG's code
        // for USB-C, which is a guess at first.
        let lgCodes = MonitorPort(rawValue: usual.write)?.lgCodes ?? []
        let isGuess = lgCodes.count > 1 && usual.lg == lgCodes.first || usual.isGuess && isOn && computer != .mac && !isMac
        let isKnown = lgCodes.dropFirst().contains(usual.lg ?? 0)       // only one that worked, or that the user chose
        let triedOthers = sent.contains { $0 != usual }
        let isLost = codes.isEmpty ? isOn && !others.isEmpty && (triedOthers || isGuess && tells) : isRetry || isGuess
        guard isLost || shown.contains(where: { !$0.isEmpty }) else {
            // It would tell if the monitor showed it. The same way once more can't undo another one that worked.
            return codes.isEmpty && isOn && tells && sent == [usual] ? .tryNext(usual) : .unknown
        }
        // Now somebody can tell, so the first try may have worked, and the user pressed the monitor's own button since.
        if isRetry, wasSilent { return .stuck }
        if let new = ([usual] + others).first(where: { !sent.contains($0) }) { return .tryNext(new) }
        let isLast = sent.filter { $0 == usual }.count > 1
        // Without an answer, one of the ways may have worked. The usual one again would undo that, unless it's right for sure.
        if codes.isEmpty, !tells, isLast || !isKnown { return .unknown }
        return isLast ? .stuck : .tryNext(usual)
    }

    /// Changes how a computer's input is selected: also for the PC's other system, which has the same one. A monitor that
    /// takes LG's command for one input takes it for all.
    mutating func use(_ input: WorkspaceConfig.Input, for computer: ComputerID) {
        let before = inputs[computer]
        for (id, other) in inputs {
            if other == before { inputs[id] = input }
            else if (other.lg == nil) != (input.lg == nil) {
                inputs[id]?.lg = input.lg == nil ? nil : MonitorPort(rawValue: other.write)?.lgCodes.first
            }
        }
        inputs[computer] = input
    }

    struct Choice: Identifiable { let title: String, input: WorkspaceConfig.Input; var id: String { title } }

    /// What the user can choose a computer's input from. `tellsNothing`: the monitor answers, but not what it shows.
    func choices(for computer: ComputerID, tellsNothing: Bool) -> [Choice] {
        let read = inputs[computer]?.read
        // An LG that doesn't tell what it shows needs LG's command. On others, switching finds out.
        let isLG = identity.maker == MonitorIdentity.lg && (tellsNothing || inputs.values.contains { $0.lg != nil })
        guard isLG else { return MonitorPort.choices(identity.maker).map { Choice(title: $0.title, input: .init(write: $0.code, read: read)) } }
        return MonitorPort.allCases.flatMap { port in
            port.lgCodes.enumerated().map { n, code in
                Choice(title: port.title + (n > 0 ? ", other code" : ""), input: .init(write: port.rawValue, read: read, lg: code))
            }
        }
    }
}
