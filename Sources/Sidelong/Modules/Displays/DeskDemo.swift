import SwiftUI

/// What a workspace does, on a made-up desk: everything goes to the computer that the user taps. It goes once by itself, so that they
/// see it can.
struct DeskDemo: View {
    @State private var current = ComputerID.mac
    @State private var hasMoved = false

    private static let pc = ComputerID("pc")

    var body: some View {
        DeskMap(desk: Self.desk(at: current)) { move(to: $0) }.frame(maxWidth: 400)
            .task {
                try? await Task.sleep(for: .seconds(1.2))
                if !Task.isCancelled, !hasMoved { move(to: Self.pc) }
            }
    }

    private func move(to computer: ComputerID) { (current, hasMoved) = (computer, true) }

    static func desk(at current: ComputerID) -> Desk {
        func device(_ name: String, _ kind: InputDevice.Kind, _ id: String) -> WorkspaceConfig.Device {
            // The same ids each time, so that they move.
            .init(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(id)")!,
                  device: .init(id: name, kind: kind, name: name, bus: "bluetooth", vendor: 0, product: 0, hosts: 3), place: current, channels: [.mac: 0, pc: 1])
        }
        var config = WorkspaceConfig()
        config.computers = [.init(id: pc, name: "PC", os: "windows", user: "", home: "", key: Data())]
        config.monitors = [.init(identity: .init(maker: "", product: 0, serial: 0, name: "Monitor"), keys: [pc: ""], inputs: [.mac: .init(write: 17), pc: .init(write: 15)])]
        config.devices = [device("Keyboard", .keyboard, "1"), device("Mouse", .mouse, "2")]
        return Desk(config, current: current, shows: [:]) { _ in true }
    }
}
