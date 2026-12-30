import SwiftUI

/// The workspace's page in the settings, and what the introduction shows of it: how it works, then the setup.
struct WorkspaceSettings: View {
    @ObservedObject var module: DisplaysModule
    @ObservedObject var store: WorkspaceStore

    var body: some View {
        if store.isUnreadable {
            Section {
                if let p = store.problem { ProblemLine(text: p) }
                Button("Start Over") { store.startOver() }
            }
        } else if module.isMember {
            MemberSetup(member: module.member, devices: module.devices)
        } else if module.workspace.isActive || store.isSettingUp {
            WorkspaceSetup(workspace: module.workspace, store: store, member: module.member)
        } else {
            // Nothing touches the network before the user asks for it.
            Section {
                VStack(spacing: 18) {
                    DeskDemo()
                    Text("Your monitor, keyboard and mouse go to another computer together.").foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
                    PillButton("Find My Computers", isMain: true) { module.setUpWorkspace(true) }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                // Another Mac removed this one, for example.
                if let p = module.member.problem { ProblemLine(text: p) }
            }
        }
    }
}

/// The setup on a Mac that joined another one's workspace: the rest of it happens there.
private struct MemberSetup: View {
    @ObservedObject var member: WorkspaceMember
    @ObservedObject var devices: MemberDevices

    var body: some View {
        Section {
            SetupRow(os: "mac", name: member.main?.name ?? "") {
                if !member.isConnected { Image(systemName: "power").foregroundStyle(Theme.secondary).accessibilityLabel("Not connected") }
                // It undoes a setup on two Macs, so it takes a second tap.
                Menu {
                    Button(member.main.map { "Leave \($0.name)'s Workspace" } ?? "Leave the Workspace", role: .destructive) { member.leave() }
                } label: { PillLabel(title: "Leave", isMain: false) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            if let p = member.problem { ProblemLine(text: p) }
            MemberProblems(devices: devices)
            Text("This Mac switches along. Set up the rest there.").foregroundStyle(Theme.secondary)
        }
    }
}

/// On the dashboard until the user has answered whether there are other computers, here or in the introduction.
struct WorkspaceOffer: View {
    let module: DisplaysModule
    let isOpen: Bool
    @Environment(\.showSettings) private var showSettings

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
                    Button("Find Them") {
                        module.setUpWorkspace(true)
                        showSettings(DisplaysModule.workspacePage)
                    }
                    .buttonStyle(CardButtonStyle(isMain: true))
                    ClearCardButton("Not Now").buttonStyle(CardButtonStyle())
                }
                .opensOnFirstClick()
            }
        }
    }
}

/// What's left to do in the setup, on the dashboard too: a monitor may go to another computer on the way, with the settings window.
struct WorkspaceTasksCard: View {
    let module: DisplaysModule
    let isOpen: Bool

    var body: some View {
        SetupCard {
            SetupTitle()
            if isOpen { WorkspaceTasks(workspace: module.workspace, store: module.store, member: module.member) }
        }
    }
}

/// Guides the user through the whole setup: a picture of the desk with how far it is, what's left to do, the computers to add, and then
/// what a switch moves.
private struct WorkspaceSetup: View {
    @ObservedObject var workspace: WorkspaceSwitcher
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var member: WorkspaceMember
    /// The computer to show the command for: an address, or "" for one that wasn't found.
    @State private var adding: String?
    @State private var os = "linux"
    @State private var hasCopied = false

    var body: some View {
        let desk = Desk(store.config, current: workspace.current, shows: workspace.shows, away: workspace.away, isOn: store.isConnected)
        let progress = SetupProgress(workspace)
        Section {
            VStack(spacing: 18) {
                SetupSteps(progress: progress)
                DeskMap(desk: desk, menus: .init(workspace: workspace, store: store) { toggle("") })
                if store.config.monitors.isEmpty, workspace.maybes.isEmpty, store.config.computers.contains(where: { store.isConnected($0.id) }) {
                    Label("No monitor in common", systemImage: "display").foregroundStyle(Theme.secondary)
                }
            }
            .padding(.vertical, 10)
            if let p = store.problem ?? member.problem { ProblemLine(text: p) }
        }
        if WorkspaceTasks.areLeft(workspace, member) {
            Section("Still to Do") { WorkspaceTasks(workspace: workspace, store: store, member: member) }
        }
        Section { computers } header: {
            HStack(spacing: 8) {
                Text(workspace.isActive ? "Add Another Computer" : "Computers on Your Network")
                if store.isScanning { ProgressView().controlSize(.small).accessibilityLabel("Looking for computers") }
            }
        }
        .onChange(of: store.requests) { _, new in if !new.isEmpty { adding = nil } }
        if workspace.isActive, !desk.comeAlong.isEmpty || !desk.byHand.isEmpty {
            Section("When You Switch") { SwitchFlow(desk: desk).padding(.vertical, 6) }
        }
    }

    // MARK: Computers

    @ViewBuilder private var computers: some View {
        if workspace.isActive {
            ForEach(store.outdated) { c in
                SetupRow(os: c.os, name: c.name) {
                    PillButton("Update") {
                        os = c.os
                        toggle(c.id.raw)
                    }
                }
                if adding == c.id.raw { command(for: c.name, asksSystem: false, isUpdate: true) }
            }
        }
        ForEach(store.newMacs.filter { $0.id != member.joining?.mac.id }) { mac in
            SetupRow(os: "mac", name: mac.name) {
                // One of the two Macs has the workspace: where the user adds the other one.
                if !mac.hasWorkspace { PillButton("Add") { os = "mac"; toggle(mac.id.raw) } }
                if !workspace.isActive { PillButton("Join") { adding = nil; member.join(mac) } }
            }
            if adding == mac.id.raw { command(for: mac.name, asksSystem: false) }
        }
        ForEach(store.newComputers) { found in
            SetupRow(os: found.os ?? "", name: found.name ?? found.address) {
                PillButton("Add") {
                    os = found.os ?? "linux"
                    toggle(found.id)
                }
            }
            if adding == found.id { command(for: found.name ?? found.address, near: found.address, asksSystem: found.os == nil) }
        }
        SetupRow(os: "+", name: store.newComputers.isEmpty && store.newMacs.isEmpty ? "Another computer" : "Not in the list") { PillButton("Add") { toggle("") } }
        if adding == "" { command(for: "the other computer", asksSystem: true) }
    }

    private func toggle(_ id: String) {
        adding = adding == id ? nil : id
        hasCopied = false
    }

    /// Sidelong's agent has to run on the other computer: it's the one that sees its monitor, keyboards and AI tools.
    @ViewBuilder private func command(for name: String, near address: String? = nil, asksSystem: Bool, isUpdate: Bool = false) -> some View {
        let command = os == "mac" ? nil : AgentInstall.command(os, mac: NetworkScan.ownAddress(near: address))
        VStack(alignment: .leading, spacing: 10) {
            if asksSystem { TabPicker(options: [("linux", "Linux"), ("windows", "Windows"), ("mac", "Mac")], selection: $os) }
            Text(command == nil ? "Open Sidelong on \(name) too. Under Workspace in its settings, press Find My Computers, then Join next to \(WorkspaceStore.macName)."
                 : "Run this in \(os == "windows" ? "PowerShell" : "a terminal") on \(name):").fixedSize(horizontal: false, vertical: true)
            if let command {
                HStack(spacing: 8) {
                    Text(command).font(.system(size: 12, design: .monospaced)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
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
                .padding(.leading, 10).background(RoundedRectangle(cornerRadius: 8).fill(Theme.control))
            }
            if !isUpdate {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Then a code shows up here.").foregroundStyle(Theme.secondary)
                }
            }
        }
        .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: os) { hasCopied = false }
    }
}

/// How far the setup is. The user can do the parts in any order.
struct SetupProgress: Equatable {
    let computers: Bool, monitors: Bool, devices: Bool

    /// What it's about, from left to right.
    var steps: [(title: String, isDone: Bool)] { [("Computers", computers), ("Monitors", monitors), ("Keyboards and mice", devices)] }
}

extension SetupProgress {
    @MainActor init(_ workspace: WorkspaceSwitcher) {
        let isActive = workspace.isActive
        computers = isActive
        // The other computers tell their monitors a moment after they were added. There may be none in common, also while they're off.
        let agents = workspace.store.agents.values
        let areKnown = !workspace.store.config.monitors.isEmpty || agents.contains { !$0.monitors.isEmpty } || !agents.contains { $0.isConnected }
        monitors = isActive && areKnown && !WorkspaceTasks.monitorsAreLeft(workspace)
        devices = isActive && !WorkspaceTasks.devicesAreLeft(workspace)
    }
}

private struct SetupSteps: View {
    let progress: SetupProgress

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(isShort: false)
            row(isShort: true)
        }
    }

    /// The short one only names what's next.
    private func row(isShort: Bool) -> some View {
        let steps = progress.steps, next = steps.firstIndex { !$0.isDone }
        return HStack(spacing: 8) {
            ForEach(steps.indices, id: \.self) { i in
                if i > 0 { Capsule().fill(steps[i - 1].isDone ? Theme.data : Theme.outline).frame(maxWidth: 44, maxHeight: 2) }
                HStack(spacing: 5) {
                    Image(systemName: steps[i].isDone ? "checkmark.circle.fill" : "circle.dashed").font(.system(size: 15))
                        .foregroundStyle(steps[i].isDone || i == next ? Theme.data : Theme.secondary)
                    if !isShort || i == next {
                        Text(steps[i].title).fontWeight(i == next ? .semibold : .regular).foregroundStyle(i == next ? Theme.ink : Theme.secondary).lineLimit(1)
                    }
                }
                .accessibilityElement(children: .ignore).accessibilityLabel("\(steps[i].title), \(steps[i].isDone ? "done" : "to do")")
            }
        }
    }
}

/// What only the user can do or knows, one after the other. Each goes away by itself once it's done.
struct WorkspaceTasks: View {
    @ObservedObject var workspace: WorkspaceSwitcher
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var member: WorkspaceMember

    @MainActor static func areLeft(_ workspace: WorkspaceSwitcher, _ member: WorkspaceMember) -> Bool {
        !workspace.store.requests.isEmpty || member.joining != nil || workspace.isActive && (monitorsAreLeft(workspace) || devicesAreLeft(workspace))
    }

    @MainActor static func monitorsAreLeft(_ workspace: WorkspaceSwitcher) -> Bool {
        !workspace.maybes.isEmpty || workspace.monitors.contains { !workspace.missing($0).isEmpty || !workspace.toChoose($0).isEmpty }
    }

    @MainActor static func devicesAreLeft(_ workspace: WorkspaceSwitcher) -> Bool { workspace.needsPermission || !workspace.toLearn.isEmpty }

    var body: some View {
        ForEach(store.requests) { request($0) }
        if let j = member.joining { joining(j) }
        if workspace.isActive {
            monitors
            devices
        }
    }

    // MARK: Computers

    /// Two computers agree on a code.
    private func pairing(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(10).background(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.data, lineWidth: 1))
    }

    private func codeText(_ code: String) -> some View { Text(code).font(.system(size: 22, weight: .bold)).monospacedDigit() }

    private func request(_ r: WorkspaceStore.Request) -> some View {
        pairing {
            SetupRow(os: r.os, name: r.name) { codeText(r.code) }
            Text(r.isConfirmed ? "Is this the code on \(r.name)?" : "Confirm the code on \(r.name) first.")
                .foregroundStyle(Theme.secondary)
            HStack(spacing: 8) {
                PillButton("Add", isMain: true) { store.answer(r, true) }.disabled(!r.isConfirmed).opacity(r.isConfirmed ? 1 : 0.4)
                PillButton("Not Mine") { store.answer(r, false) }
            }
        }
    }

    /// This Mac asks another one to be added.
    private func joining(_ j: WorkspaceMember.Joining) -> some View {
        pairing {
            SetupRow(os: "mac", name: j.mac.name) {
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
    }

    @ViewBuilder private func monitor(_ m: WorkspaceConfig.Monitor) -> some View {
        let missing = workspace.missing(m), toChoose = workspace.toChoose(m), name = m.identity.name
        ForEach(toChoose, id: \.raw) { id in
            SetupQuestion("Which input of \(name) is \(store.name(of: id)) plugged into?") {
                Menu {
                    ForEach(workspace.choices(m, for: id)) { c in Button(c.title) { workspace.choose(c, for: id, on: m) } }
                } label: { PillLabel(title: "Choose", isMain: true) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
        }
        if toChoose.isEmpty, !missing.isEmpty {
            let on = missing.filter(store.isConnected)
            if workspace.shows[m.id] == nil {
                if workspace.unreachable.contains(m.id) || workspace.unanswered.contains(m.id) {
                    // Most monitors have this setting on; some call it "DDC/CI" in their own menu.
                    ProblemLine(text: workspace.unreachable.contains(m.id) ? "This Mac can't switch \(name) through its dock or adapter."
                        : "\(name) doesn't answer. Turn on DDC/CI in its own menu.")
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Asking \(name) for its inputs…").foregroundStyle(Theme.secondary)
                    }
                }
            } else if workspace.asks(m), !on.isEmpty {
                SetupQuestion("What does \(name) show now?") {
                    ForEach(on, id: \.raw) { id in
                        PillButton(store.name(of: id), isMain: true) { workspace.shows(id, on: m) }
                    }
                }
            } else {
                ForEach(missing, id: \.raw) { id in
                    step("display", to: id, "Switch \(name) to \(store.name(of: id)) once, with its own buttons.")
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
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 17)).frame(width: 24)
                Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.data)
                ComputerIcon(os: store.computer(computer)?.os, size: 17).frame(width: 22)
            }
            .accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 34)
    }
}
