import Foundation

/// The desk as the setup draws it: what's connected to which computer, and what a switch moves.
struct Desk: Equatable {
    struct Computer: Equatable, Identifiable {
        let id: ComputerID, name: String
        /// Nil for this Mac.
        let os: String?
        let isOn: Bool
    }

    struct Cable: Equatable {
        let computer: ComputerID
        /// Sidelong knows which input it's plugged into, so it can switch the monitor to it.
        let isKnown: Bool
        /// What the monitor calls that input, if it's one of the usual ones.
        let port: String?
    }

    struct Monitor: Equatable, Identifiable {
        let id: String, name: String
        /// Nil when it shows something else.
        let shows: ComputerID?
        /// It tells what it shows, so switching it with its own buttons starts a switch.
        let tells: Bool
        /// The user doesn't want it to be switched.
        let staysPut: Bool
        let cables: [Cable]
    }

    struct Device: Equatable, Identifiable {
        let id: UUID, name: String, kind: InputDevice.Kind, place: ComputerID
        /// Software can switch it, so it comes along.
        let follows: Bool
        /// It can go to every computer that's on. Before that, the user has to switch it there once.
        let isLearned: Bool
        /// The user can switch it to another computer.
        let travels: Bool
        let keysCount: Bool
        let isConnected: Bool
    }

    /// Something that starts a switch or takes part in it.
    struct Item: Equatable, Identifiable {
        enum Kind: Equatable { case device(InputDevice.Kind), typing, monitor, button }
        let id: String, kind: Kind, name: String
        var isLearned = true
    }

    let computers: [Computer]
    let monitors: [Monitor]
    let devices: [Device]
    let current: ComputerID?

    /// `shows`: what each monitor last said it shows, by its id. `away`: devices that aren't connected now.
    init(_ config: WorkspaceConfig, current: ComputerID?, shows: [String: Int], away: Set<UUID> = [], isOn: (ComputerID) -> Bool) {
        self.current = current
        computers = [Computer(id: .mac, name: "This Mac", os: nil, isOn: true)]
            + config.computers.map { Computer(id: $0.id, name: $0.name, os: $0.os, isOn: isOn($0.id)) }
        let on = computers.filter(\.isOn).map(\.id)
        monitors = config.monitors.map { m in
            let shown: ComputerID?, staysPut = m.staysPut == true
            // 0 tells nothing. Then the monitor is where the workspace is.
            if let code = shows[m.id], code != 0 {
                let all = m.computers(showing: code)
                shown = all.first { $0 == current } ?? all.first(where: on.contains) ?? all.first
            } else {
                shown = staysPut ? nil : current.flatMap { m.inputs[$0] == nil ? nil : $0 }
            }
            let connected = [.mac] + config.computers.map(\.id).filter { m.keys[$0] != nil }
            return Monitor(id: m.id, name: m.identity.name, shows: shown, tells: (shows[m.id] ?? 0) != 0, staysPut: staysPut, cables: connected.map { id in
                Cable(computer: id, isKnown: m.inputs[id] != nil, port: m.inputs[id].flatMap { MonitorPort.title(of: $0.write, m.identity.maker) })
            })
        }
        /// Two systems of one PC count as one: they have the same input on a monitor.
        func place(_ id: ComputerID) -> String {
            for m in config.monitors { if let input = m.inputs[id] { return "\(m.id) \(input.write)" } }
            return id.raw
        }
        /// Of the receivers, those that may have a keyboard, which can count, and those that move.
        func isShown(_ d: WorkspaceConfig.Device) -> Bool {
            d.device.isReceiver != true || d.keysCount || d.device.tells != true && (d.device.kind == .keyboard || d.isSwitchedReceiver)
        }
        devices = config.devices.filter(isShown).map { d in
            let hasMoved = Set(d.channels.keys.map(place)).count > 1
            // One that never moved may be able to. Not Apple's, which pair with one computer. Others use Apple's USB number too.
            let isApples = d.device.vendor == 0x004C || d.device.vendor == 0x05AC && ["Magic", "Apple"].contains(where: d.device.name.contains)
            let mayMove = d.device.bus == "bluetooth" && !isApples && !d.keysCount
            return Device(id: d.id, name: d.device.title, kind: d.device.kind, place: d.place, follows: d.device.canMove,
                   isLearned: !d.device.canMove || on.allSatisfy { (d.channels[$0] ?? nil) != nil },
                   travels: d.device.canMove || hasMoved || mayMove, keysCount: d.keysCount, isConnected: !away.contains(d.id))
        }
    }

    /// Each of these brings the whole workspace along.
    var starts: [Item] {
        devices.filter(\.travels).map(item) + devices.filter(\.keysCount).map { Item(id: "typing \($0.id)", kind: .typing, name: "Typing on \($0.name)") }
            + monitors.filter { $0.tells && !$0.staysPut }.map(item) + [Item(id: "button", kind: .button, name: "A button here")]
    }

    var comeAlong: [Item] { monitors.filter { !$0.staysPut }.map(item) + devices.filter(\.follows).map(item) }

    /// What the user has to switch: software can't.
    var byHand: [Item] { devices.filter { $0.travels && !$0.follows }.map(item) }

    private func item(_ d: Device) -> Item { Item(id: d.id.uuidString, kind: .device(d.kind), name: d.name, isLearned: d.isLearned) }
    private func item(_ m: Monitor) -> Item { Item(id: m.id, kind: .monitor, name: m.name, isLearned: m.cables.allSatisfy(\.isKnown)) }
}
