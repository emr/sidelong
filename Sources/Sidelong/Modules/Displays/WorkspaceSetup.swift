import SwiftUI

/// The setup on a Mac that joined another one's workspace: the rest of it happens there.
struct MemberSetup: View {
    @ObservedObject var member: WorkspaceMember
    @ObservedObject var devices: MemberDevices
    let store: WorkspaceStore

    var body: some View {
        SetupCard {
            SetupTitle()
            HStack(spacing: 8) {
                ComputerIcon(os: "mac", size: 14).foregroundStyle(Theme.secondary).frame(width: 20)
                Text(member.main?.name ?? "").lineLimit(1)
                if !member.isConnected { Image(systemName: "power").font(.boardSmall).foregroundStyle(Theme.secondary).accessibilityLabel("Not connected") }
                Spacer(minLength: 4)
                // It undoes a setup on two Macs, so it takes a second tap.
                Menu {
                    Button(member.main.map { "Leave \($0.name)'s Workspace" } ?? "Leave the Workspace", role: .destructive) { member.leave() }
                } label: { PillLabel(title: "Leave", isMain: false) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            .frame(minHeight: 34)
            if let p = member.problem { ProblemLine(text: p) }
            MemberProblems(devices: devices)
            Text("This Mac switches along. Set up the rest there.").foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            DoneButton(store: store)
        }
    }
}

/// The first launch asks once. Nothing touches the network before the answer.
struct WorkspaceOffer: View {
    let module: DisplaysModule
    let isOpen: Bool

    var body: some View {
        SetupCard {
            HStack(spacing: 9) {
                SetupTitle(text: "Other computers at this desk?")
                if !isOpen { Image(systemName: "plus.circle.fill").font(.system(size: 18)).foregroundStyle(Theme.data) }
            }
            if isOpen {
                Text("Switch the monitor, keyboard and mouse between them together.").font(.system(size: 15)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Find Them") { module.setUpWorkspace(true) }.buttonStyle(CardButtonStyle(isMain: true))
                    ClearCardButton("Not Now").buttonStyle(CardButtonStyle())
                }
                .opensOnFirstClick()
            }
        }
    }
}

/// Guides the user through the whole setup: a picture of the desk, under it what's left to do, and then what a switch moves.
/// Each step goes away by itself once it's done.
struct WorkspaceSetup: View {
    @ObservedObject var workspace: WorkspaceSwitcher
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var member: WorkspaceMember
    /// The computer to show the command for: an address, or "" for one that wasn't found.
    @State private var adding: String?
    @State private var os = "linux"
    @State private var hasCopied = false

    var body: some View {
        let desk = Desk(store.config, current: workspace.current, shows: workspace.shows, away: workspace.away, isOn: store.isConnected)
        SetupCard {
            SetupTitle(isBusy: store.isScanning)
            DeskMap(desk: desk, workspace: workspace, store: store) { toggle("") }
            if workspace.isActive {
                monitors
                devices
                ForEach(store.outdated) { c in
                    row(c.os, c.name) {
                        PillButton("Update") {
                            os = c.os
                            toggle(c.id.raw)
                        }
                    }
                    if adding == c.id.raw { command(for: c.name, asksSystem: false, isUpdate: true) }
                }
            }
            ForEach(store.newMacs.filter { $0.id != member.joining?.mac.id }) { mac in
                row("mac", mac.name) {
                    // One of the two Macs has the workspace: where the user adds the other one.
                    if !mac.hasWorkspace { PillButton("Add") { os = "mac"; toggle(mac.id.raw) } }
                    if !workspace.isActive { PillButton("Join") { adding = nil; member.join(mac) } }
                }
                if adding == mac.id.raw { command(for: mac.name, asksSystem: false) }
            }
            ForEach(store.newComputers) { found in
                row(found.os ?? "", found.name ?? found.address) {
                    PillButton("Add") {
                        os = found.os ?? "linux"
                        toggle(found.id)
                    }
                }
                if adding == found.id { command(for: found.name ?? found.address, near: found.address, asksSystem: found.os == nil) }
            }
            if workspace.isActive {
                row("+", store.newComputers.isEmpty && store.newMacs.isEmpty ? "Another computer" : "Not in the list") { PillButton("Add") { toggle("") } }
            }
            if adding == "" { command(for: "the other computer", asksSystem: true) }
            if workspace.isActive, !desk.comeAlong.isEmpty || !desk.byHand.isEmpty { SwitchFlow(desk: desk).padding(.top, 6) }
            // At the end, which is always in sight, however tall the rest is.
            if let p = store.problem ?? member.problem { ProblemLine(text: p) }
            if let j = member.joining { joining(j) }
            ForEach(store.requests) { request($0) }
            DoneButton(store: store, isMain: workspace.isActive)
        }
        .onChange(of: store.requests) { _, new in if !new.isEmpty { adding = nil } }
    }

    private func toggle(_ id: String) {
        adding = adding == id ? nil : id
        hasCopied = false
    }

    private func row(_ os: String, _ name: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 8) {
            ComputerIcon(os: os, size: 14).foregroundStyle(Theme.secondary).frame(width: 20)
            Text(name).lineLimit(1)
            Spacer(minLength: 4)
            trailing()
        }
        .frame(minHeight: 34)
    }

    // MARK: Computers

    /// Sidelong's agent has to run on the other computer: it's the one that sees its monitor, keyboards and AI tools.
    @ViewBuilder private func command(for name: String, near address: String? = nil, asksSystem: Bool, isUpdate: Bool = false) -> some View {
        let command = os == "mac" ? nil : AgentInstall.command(os, mac: NetworkScan.ownAddress(near: address))
        VStack(alignment: .leading, spacing: 8) {
            if asksSystem { TabPicker(options: [("linux", "Linux"), ("windows", "Windows"), ("mac", "Mac")], selection: $os) }
            Text(command == nil ? "Open Sidelong on \(name) too, set up the workspace there, and press Join next to \(WorkspaceStore.macName)."
                 : "Run this in \(os == "windows" ? "PowerShell" : "a terminal") on \(name):").fixedSize(horizontal: false, vertical: true)
            if let command {
                HStack(spacing: 8) {
                    Text(command).font(.system(size: 12, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        hasCopied = true
                    } label: {
                        Image(systemName: hasCopied ? "checkmark" : "doc.on.doc").frame(width: 34, height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.data).accessibilityLabel("Copy")
                }
            }
            if !isUpdate {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Then a code shows up here.").foregroundStyle(Theme.secondary)
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 8).fill(Theme.background))
        .onChange(of: os) { hasCopied = false }
    }

    /// Two computers agree on a code.
    private func pairing(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(10).background(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.data, lineWidth: 1))
    }

    private func codeText(_ code: String) -> some View { Text(code).font(.system(size: 22, weight: .bold)).monospacedDigit() }

    private func request(_ r: WorkspaceStore.Request) -> some View {
        pairing {
            row(r.os, r.name) { codeText(r.code) }
            Text(r.isConfirmed ? "Is this the code on \(r.name)?" : "Confirm the code on \(r.name) first.")
                .foregroundStyle(Theme.secondary)
            HStack(spacing: 8) {
                PillButton("Add", isMain: true) { store.answer(r, true) }.disabled(!r.isConfirmed).opacity(r.isConfirmed ? 1 : 0.4)
                PillButton("Not mine") { store.answer(r, false) }
            }
        }
    }

    /// This Mac asks another one to be added.
    private func joining(_ j: WorkspaceMember.Joining) -> some View {
        pairing {
            row("mac", j.mac.name) {
                if case .code(let code) = j.step { codeText(code) }
            }
            switch j.step {
            case .connecting, .agreed:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(j.step == .agreed ? "Now press Add on \(j.mac.name)." : "Connecting…").foregroundStyle(Theme.secondary)
                    Spacer(minLength: 4)
                    PillButton("Cancel") { member.cancelJoin() }
                }
            case .code:
                Text("Is this the code on \(j.mac.name)?").foregroundStyle(Theme.secondary)
                HStack(spacing: 8) {
                    PillButton("Yes", isMain: true) { member.answer(true) }
                    PillButton("No") { member.answer(false) }
                }
            case .failed(let why):
                ProblemLine(text: why)
                HStack(spacing: 8) {
                    PillButton("Try Again", isMain: true) { member.join(j.mac) }
                    PillButton("Cancel") { member.cancelJoin() }
                }
            }
        }
    }

    // MARK: Monitors

    @ViewBuilder private var monitors: some View {
        ForEach(workspace.maybes) { m in
            SetupQuestion("\(m.monitor.name): the one \(store.name(of: m.computer)) uses too?") {
                PillButton("Yes", isMain: true) { workspace.answer(m, isSame: true) }
                PillButton("No") { workspace.answer(m, isSame: false) }
            }
        }
        ForEach(workspace.monitors) { monitor($0) }
        if store.config.monitors.isEmpty, workspace.maybes.isEmpty, store.config.computers.contains(where: { store.isConnected($0.id) }) {
            HStack(spacing: 8) {
                Image(systemName: "display").foregroundStyle(Theme.secondary).frame(width: 20)
                Text("No monitor in common")
            }
        }
    }

    @ViewBuilder private func monitor(_ m: WorkspaceConfig.Monitor) -> some View {
        let missing = workspace.missing(m)
        let toChoose = workspace.toChoose(m)
        ForEach(toChoose, id: \.raw) { id in
            SetupQuestion("Which input of \(m.identity.name) is \(store.name(of: id)) plugged into?") {
                Menu {
                    ForEach(workspace.choices(m, for: id)) { c in Button(c.title) { workspace.choose(c, for: id, on: m) } }
                } label: { PillLabel(title: "Choose", isMain: true) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
        }
        if toChoose.isEmpty, !missing.isEmpty {
            if workspace.shows[m.id] == nil {
                if workspace.unreachable.contains(m.id) || workspace.unanswered.contains(m.id) {
                    // Most monitors have this setting on; some call it "DDC/CI" in their own menu.
                    ProblemLine(text: workspace.unreachable.contains(m.id) ? "This Mac can't switch \(m.identity.name) through its dock or adapter."
                        : "\(m.identity.name) doesn't answer. Turn on DDC/CI in its own menu.")
                }
            } else if workspace.asks(m) {
                SetupQuestion("What does \(m.identity.name) show now?") {
                    ForEach(missing.filter(store.isConnected), id: \.raw) { id in
                        PillButton(store.name(of: id), isMain: true) { workspace.shows(id, on: m) }
                    }
                }
            } else {
                ForEach(missing, id: \.raw) { id in
                    step("display", to: id, "Switch \(m.identity.name) to \(store.name(of: id)) once, with its own buttons.")
                }
            }
        }
    }

    // MARK: Keyboards and mice

    @ViewBuilder private var devices: some View {
        if workspace.needsPermission { InputMonitoringProblem(text: "Needs Input Monitoring for your keyboards and mice.") }
        ForEach(Array(workspace.toLearn.enumerated()), id: \.offset) { _, d in
            step(d.device.kind.symbol, to: d.missing, "Switch \(d.device.title) to \(store.name(of: d.missing)) once, so it can follow.")
        }
    }

    /// Something the user has to do once.
    private func step(_ symbol: String, to computer: ComputerID, _ text: String) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 17)).frame(width: 24)
                Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.data)
                ComputerIcon(os: store.computer(computer)?.os, size: 17).frame(width: 22)
            }
            .accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Theme.background))
    }
}
