import SwiftUI

/// A button per computer of the workspace, and the devices that didn't come along.
struct WorkspaceButtons: View {
    @ObservedObject var workspace: WorkspaceSwitcher
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var agents: AgentStore
    @Environment(\.showSettings) private var showSettings

    var body: some View {
        let computers = workspace.computers
        VStack(alignment: .leading, spacing: 8) {
            ComputerGrid(count: computers.count) {
                ForEach(computers, id: \.raw) { button($0) }
            }
            Group {
                if let p = workspace.problem ?? store.problem { ProblemLine(text: p) }
                if let c = workspace.searching {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Trying the monitor's inputs for \(store.name(of: c))").font(.boardSmall).fixedSize(horizontal: false, vertical: true)
                    }
                }
                // It may tell another code than the one that switches it. The setup asks for its input.
                if workspace.failed?.wasThere ?? false, !store.isSettingUp { PillButton("Choose Its Input") { showSettings(DisplaysModule.workspacePage) } }
                if workspace.needsPermission, !store.isSettingUp { InputMonitoringProblem(text: "Needs Input Monitoring for your keyboards and mice.") }
                ForEach(workspace.leftBehind) { d in
                    HStack(spacing: 8) {
                        Image(systemName: d.kind.symbol).foregroundStyle(Theme.secondary).frame(width: 18)
                        Text(d.name).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(store.name(of: d.place)).lineLimit(1).foregroundStyle(Theme.secondary)
                    }
                    .font(.boardSmall).accessibilityLabel("\(d.name) is still on \(store.name(of: d.place))")
                }
            }
            .besideDockKeys()
        }
    }

    private func button(_ id: ComputerID) -> some View {
        ComputerButton(name: store.name(of: id), os: store.computer(id)?.os, isCurrent: workspace.current == id, isOn: store.isConnected(id),
                       isStacked: workspace.computers.count == 3, agents: id == .mac ? agents.sessions : store.agents[id]?.sessions ?? []) { workspace.switchTo(id) }
    }
}

/// Three in a row, or two.
private struct ComputerGrid<Buttons: View>: View {
    let count: Int
    @ViewBuilder let buttons: Buttons

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: count == 3 ? 3 : 2), spacing: 8) { buttons }
    }
}

/// Large tap targets: the dashboard runs on a touchscreen.
private struct ComputerButton: View {
    let name: String
    /// Nil for this Mac.
    let os: String?
    let isCurrent: Bool, isOn: Bool
    /// Three in a row leave no room for a name next to its icon.
    let isStacked: Bool
    /// Its AI sessions. The user sees on which one an agent waits before switching.
    var agents: [AgentSession] = []
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let layout = isStacked ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                ComputerIcon(os: os, size: 20).frame(height: 24)
                Text(name).font(.system(size: 15, weight: isCurrent ? .semibold : .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8).dockKey(isOn: isCurrent)
            .overlay(alignment: .topTrailing) {
                if !isOn {
                    Image(systemName: "power").font(.boardSmall).foregroundStyle(isCurrent ? Theme.selectedInk : Theme.secondary).padding(10)
                        .accessibilityLabel("Not connected")
                } else {
                    let asking = agents.filter { $0.status == .waiting }.count, isWorking = agents.contains { $0.status == .busy }
                    if asking > 0 || isWorking {
                        // On the selected button the colors of agents can't be read.
                        Image(systemName: asking > 0 ? "hand.raised.fill" : "circle.fill").font(.system(size: asking > 0 ? 13 : 8))
                            .foregroundStyle(isCurrent ? Theme.selectedInk : asking > 0 ? Theme.attentionMark : Theme.running).padding(10)
                            .accessibilityLabel(asking > 0 ? "\(asking) need you" : "Agents at work")
                    }
                }
            }
        }
        .buttonStyle(.plain).accessibilityAddTraits(isCurrent ? .isSelected : [])
        .disabled(!isEnabled).opacity(isEnabled ? 1 : 0.5)
    }
}

/// The same buttons on a Mac that joined another one's workspace.
struct MemberButtons: View {
    @ObservedObject var module: DisplaysModule
    @ObservedObject var member: WorkspaceMember
    @ObservedObject var devices: MemberDevices

    var body: some View {
        let computers = member.computers
        VStack(alignment: .leading, spacing: 8) {
            ComputerGrid(count: computers.count) {
                ForEach(computers) { c in
                    ComputerButton(name: member.name(of: c), os: member.isThisMac(c.id) ? nil : c.os, isCurrent: member.workspace?.current == c.id,
                                   isOn: c.isOn, isStacked: computers.count == 3, isEnabled: devices.canSwitch(to: c.id)) { devices.switchTo(c.id) }
                }
            }
            if !module.store.isSettingUp { MemberProblems(devices: devices).besideDockKeys() }
        }
    }
}

/// What this Mac still needs before it can switch along.
struct MemberProblems: View {
    @ObservedObject var devices: MemberDevices

    var body: some View {
        if devices.needsPermission { InputMonitoringProblem(text: "Needs Input Monitoring for your keyboards and mice.") }
    }
}
