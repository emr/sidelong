import AppKit

/// This Mac's external screens, also those that show another computer now if the monitor lets go of the Mac.
@MainActor
struct MacScreens {
    private(set) var all: [MonitorIdentity] = []
    /// Those that macOS sees now.
    private(set) var connected: [MonitorIdentity] = []
    /// What macOS knows each of them by.
    private var keys: [MonitorIdentity: String] = [:]
    private static let writeQueue = DispatchQueue(label: "workspace.write", qos: .userInteractive)

    mutating func update() {
        connected = []
        for s in ScreenInfo.all() where !s.isBuiltIn && !s.isAirPlay {
            let m = s.identity
            if !all.contains(m) { all.append(m) }
            if !connected.contains(m) { connected.append(m) }
            keys[m] = s.key
        }
    }

    /// What `DDC` finds a monitor by. Nil when only another one of the same model is connected to this Mac.
    func ddcName(_ m: MonitorIdentity) -> String? {
        let alike = all.filter { $0.name == m.name }
        guard let it = alike.first(where: { $0 == m || $0.match(m) == .same }) else {
            return alike.allSatisfy { $0.match(m) == .maybe } ? m.name : nil
        }
        return keys[it]
    }

    /// Asks a monitor to show an input, without waiting for it. False when this Mac has no way to it.
    @discardableResult func select(_ input: WorkspaceConfig.Input, on m: MonitorIdentity) -> Bool {
        guard let name = ddcName(m) else { return false }
        Self.writeQueue.async { try? DDC.selectInput(name, input.lg ?? input.write, lg: input.lg != nil) }
        return true
    }
}

extension ScreenInfo {
    /// What the monitor says about itself, for telling whether another computer has the same one.
    var identity: MonitorIdentity {
        .init(maker: MonitorIdentity.maker(CGDisplayVendorNumber(id)), product: Int(CGDisplayModelNumber(id)),
              serial: CGDisplaySerialNumber(id), name: model)
    }
}
