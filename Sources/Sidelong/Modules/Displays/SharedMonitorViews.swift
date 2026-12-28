import SwiftUI

/// A button for the Mac and one for the PC of a shared monitor from the older setup file, and what it still needs.
struct SharedMonitorButtons<Problem: View>: View {
    @ObservedObject var shared: SharedMonitorSwitcher
    /// Right under the buttons.
    @ViewBuilder let problem: Problem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(SharedMonitor.inputs) { input in inputButton(input) }
            }
            problem
            if shared.canFollow, shared.followKeyboard, !shared.keyboardPermission {
                HStack(spacing: 6) {
                    ProblemLine(text: "Needs Input Monitoring to see key presses.")
                    Button("Open Settings") { InputMonitoring.openSettings() }.buttonStyle(.link).font(.boardSmall)
                }
                .besideDockKeys()
            }
        }
    }

    /// Large tap targets: the dashboard runs on a touchscreen.
    private func inputButton(_ input: MonitorInput) -> some View {
        let active = shared.current == input
        // Told by the ping: which system the PC runs now, if it's on.
        let system = input == SharedMonitor.pc ? shared.pcSystem : nil
        return Button { shared.switchTo(input) } label: {
            HStack(spacing: 8) {
                Group {
                    if let logo = system.flatMap({ SystemIcon.System(rawValue: $0.rawValue) }) {
                        SystemIcon(system: logo, size: 20)
                    } else {
                        Image(systemName: input.symbol).font(.system(size: 20))
                    }
                }
                .accessibilityHidden(true)
                HStack(spacing: 5) {
                    Text(input.name).font(.system(size: 15, weight: active ? .semibold : .medium))
                    if let system { Text(system.name).font(.boardSmall).foregroundStyle(active ? Theme.selectedInk : Theme.secondary) }
                }
            }
            .dockKey(isOn: active)
        }
        .buttonStyle(.plain)
        .help((active ? "Showing \(input.name)" : "Switch \(SharedMonitor.name) to \(input.name)")
              + (input == SharedMonitor.pc ? shared.pcSystem.map { " · running \($0.name)" } ?? "" : ""))
    }
}

/// The monitor follows the keyboards and the mouse follows the monitor (SharedMonitorSwitcher, "Following the keyboards").
struct FollowRow: View {
    @ObservedObject var shared: SharedMonitorSwitcher
    /// Whether it tells what it last did. Kept outside, so closing the bars doesn't forget it.
    @Binding var showStatus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Follow \(DisplaysSetup.current?.travellingKeyboard ?? "keyboard and mouse")").lineLimit(1)
                Spacer(minLength: 4)
                if shared.followKeyboard {
                    // Bright when linked to the PC. Tap for what that means and what it last did.
                    Button { showStatus.toggle() } label: {
                        Image(systemName: "link").frame(minWidth: 32, minHeight: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(shared.pcLinked ? Theme.data : Theme.secondary.opacity(0.6))
                    .help(shared.pcLinked ? "Linked to the PC" : "Not linked to the PC")
                }
                Toggle("Follow the keyboard and mouse", isOn: $shared.followKeyboard).toggleStyle(.switch).labelsHidden()
            }
            .help("A key on the Mac's keyboard or the travelling keyboard connecting here brings the monitor to this Mac; "
                  + "the PC takes it the same way. The mouse follows the monitor, "
                  + "and brings it here when you switch the mouse back from the PC with the button under it.")
            if shared.followKeyboard, showStatus {
                Label(shared.pcLinked ? "Linked to the PC: the mouse moves instantly"
                                      : "Not linked to the PC: the mouse follows within a second or two",
                      systemImage: shared.pcLinked ? "link" : "link.badge.plus")
                    .font(.boardSmall).foregroundStyle(Theme.secondary)
            }
            if shared.followKeyboard, showStatus, let s = shared.followStatus {
                Text(s).font(.boardSmall).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The same buttons in the menu bar.
struct SharedMonitorMenuItems: View {
    @ObservedObject var shared: SharedMonitorSwitcher

    var body: some View {
        Text("\(SharedMonitor.name): \(shared.current?.name ?? "unknown")")
        if let system = shared.pcSystem { Text("PC: \(system == .off ? "off" : "running \(system.name)")") }
        ForEach(SharedMonitor.inputs) { input in
            Button("Switch to \(input.name)") { shared.switchTo(input) }
                .disabled(shared.current == input || shared.switching != nil)
        }
        if shared.canFollow { Toggle("Follow keyboard and mouse", isOn: $shared.followKeyboard) }
    }
}
