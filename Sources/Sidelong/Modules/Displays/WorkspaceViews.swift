import SwiftUI

/// A button per computer of the workspace, and the devices that didn't come along.
struct WorkspaceButtons: View {
    @ObservedObject var workspace: WorkspaceSwitcher
    @ObservedObject var store: WorkspaceStore

    var body: some View {
        let computers = workspace.computers
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: computers.count == 3 ? 3 : 2), spacing: 8) {
                ForEach(computers, id: \.raw) { button($0) }
            }
            if let p = workspace.problem ?? store.problem { ProblemLine(text: p) }
            if let c = workspace.searching {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Trying the monitor's inputs for \(store.name(of: c))").font(.boardSmall).fixedSize(horizontal: false, vertical: true)
                }
            }
            // It may tell another code than the one that switches it. The setup asks for its input.
            if workspace.failed?.wasThere ?? false, !store.isSettingUp { SetupButton("Choose its input") { store.beginSetup(looks: false) } }
            if workspace.needsPermission, !store.isSettingUp { InputMonitoringProblem(text: "Needs Input Monitoring to switch Logitech devices.") }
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
    }

    private func button(_ id: ComputerID) -> some View {
        ComputerButton(name: store.name(of: id), os: store.computer(id)?.os, isCurrent: workspace.current == id, isOn: store.isConnected(id),
                       isStacked: workspace.computers.count == 3) { workspace.switchTo(id) }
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
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let layout = isStacked ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                ComputerIcon(os: os, size: 20).foregroundStyle(isCurrent ? Theme.ink : Theme.secondary).frame(height: 24)
                Text(name).font(.system(size: 15, weight: isCurrent ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 62)
            .background(RoundedRectangle(cornerRadius: 12).fill(isCurrent ? Theme.dataTrack : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isCurrent ? Theme.data : .clear, lineWidth: 2))
            .overlay(alignment: .topTrailing) {
                if !isOn {
                    Image(systemName: "power").font(.boardSmall).foregroundStyle(Theme.secondary).padding(8).accessibilityLabel("Not connected")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(isCurrent ? .isSelected : [])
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
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: computers.count == 3 ? 3 : 2), spacing: 8) {
                ForEach(computers) { c in
                    ComputerButton(name: module.name(c), os: member.isThisMac(c.id) ? nil : c.os, isCurrent: member.workspace?.current == c.id,
                                   isOn: c.isOn, isStacked: computers.count == 3) { module.switchMember(to: c.id) }
                }
            }
            if !module.store.isSettingUp { MemberProblems(devices: devices) }
        }
    }
}

/// What this Mac still needs before it can switch along.
private struct MemberProblems: View {
    @ObservedObject var devices: MemberDevices

    var body: some View {
        if devices.needsDDC { InstallDDC() }
        if devices.needsPermission { InputMonitoringProblem(text: "Needs Input Monitoring for your keyboards and mice.") }
    }
}

/// The setup on a Mac that joined another one's workspace: the rest of it happens there.
struct MemberSetup: View {
    @ObservedObject var member: WorkspaceMember
    @ObservedObject var devices: MemberDevices
    let store: WorkspaceStore

    var body: some View {
        SetupCard {
            HStack(spacing: 8) {
                Text("Workspace").font(.boardTitle)
                Spacer(minLength: 4)
                SetupButton("Done", isMain: true) { store.endSetup() }
            }
            HStack(spacing: 8) {
                ComputerIcon(os: "mac", size: 14).foregroundStyle(Theme.secondary).frame(width: 20)
                Text(member.main?.name ?? "").lineLimit(1)
                if !member.isConnected { Image(systemName: "power").font(.boardSmall).foregroundStyle(Theme.secondary).accessibilityLabel("Not connected") }
                Spacer(minLength: 4)
                SetupButton("Leave") { member.leave() }
            }
            .frame(minHeight: 34)
            if let p = member.problem { ProblemLine(text: p) }
            MemberProblems(devices: devices)
            Text("This Mac switches along. Set up the rest there.").foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The first launch asks once. Nothing touches the network before the answer.
struct WorkspaceIntro: View {
    let module: DisplaysModule

    var body: some View {
        SetupCard {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.connected.to.line.below").foregroundStyle(Theme.data)
                Text("Other computers at this desk?").font(.boardTitle)
            }
            Text("Switch the monitor, keyboard and mouse between them together.").foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                SetupButton("Find them", isMain: true) { module.setUpWorkspace(true) }
                SetupButton("Not now") { module.setUpWorkspace(false) }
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
            HStack(spacing: 8) {
                Text("Workspace").font(.boardTitle)
                if store.isScanning { ProgressView().controlSize(.small).accessibilityLabel("Looking for computers") }
                Spacer(minLength: 4)
                SetupButton("Done", isMain: workspace.isActive) { store.endSetup() }
            }
            if let p = store.problem ?? member.problem { ProblemLine(text: p) }
            if let j = member.joining { joining(j) }
            ForEach(store.requests) { request($0) }
            DeskMap(desk: desk, workspace: workspace, store: store) { toggle("") }
            if workspace.isActive {
                monitors
                devices
            }
            ForEach(store.newMacs.filter { $0.id != member.joining?.mac.id }) { mac in
                row("mac", mac.name) {
                    // One of the two Macs has the workspace: where the user adds the other one.
                    if !mac.hasWorkspace { SetupButton("Add") { os = "mac"; toggle(mac.id.raw) } }
                    if !workspace.isActive { SetupButton("Join") { adding = nil; member.join(mac) } }
                }
                if adding == mac.id.raw { command(for: mac.name, asksSystem: false) }
            }
            ForEach(store.newComputers) { found in
                row(found.os ?? "", found.name ?? found.address) {
                    SetupButton("Add") {
                        os = found.os ?? "linux"
                        toggle(found.id)
                    }
                }
                if adding == found.id { command(for: found.name ?? found.address, near: found.address, asksSystem: found.os == nil) }
            }
            if workspace.isActive {
                row("+", store.newComputers.isEmpty && store.newMacs.isEmpty ? "Another computer" : "Not in the list") { SetupButton("Add") { toggle("") } }
            }
            if adding == "" { command(for: "the other computer", asksSystem: true) }
            if workspace.isActive, !desk.comeAlong.isEmpty || !desk.byHand.isEmpty { SwitchFlow(desk: desk).padding(.top, 6) }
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
    @ViewBuilder private func command(for name: String, near address: String? = nil, asksSystem: Bool) -> some View {
        let command = os == "mac" ? nil : AgentInstall.command(os, mac: NetworkScan.ownAddress(near: address))
        VStack(alignment: .leading, spacing: 8) {
            if asksSystem { TabPicker(options: [("linux", "Linux"), ("windows", "Windows"), ("mac", "Mac")], selection: $os) }
            Text(command == nil ? "Open Sidelong on \(name) too, set up the workspace there, and press Join next to \(WorkspaceStore.macName)."
                 : "Run this in \(os == "windows" ? "PowerShell" : "a terminal") on \(name):").fixedSize(horizontal: false, vertical: true)
            if let command {
                HStack(spacing: 8) {
                    Text(command).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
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
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Then a code shows up here.").foregroundStyle(Theme.secondary)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 8).fill(Theme.background))
        .onChange(of: os) { hasCopied = false }
    }

    private func request(_ r: WorkspaceStore.Request) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row(r.os, r.name) { Text(r.code).font(.system(size: 22, weight: .bold)).monospacedDigit() }
            Text(r.isConfirmed ? "Is this the code on \(r.name)?" : "Confirm the code on \(r.name) first.")
                .foregroundStyle(Theme.secondary)
            HStack(spacing: 8) {
                SetupButton("Add", isMain: true) { store.answer(r, true) }.disabled(!r.isConfirmed).opacity(r.isConfirmed ? 1 : 0.4)
                SetupButton("Not mine") { store.answer(r, false) }
            }
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.data, lineWidth: 1))
    }

    /// This Mac asks another one to be added.
    private func joining(_ j: WorkspaceMember.Joining) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row("mac", j.mac.name) {
                if case .code(let code) = j.step { Text(code).font(.system(size: 22, weight: .bold)).monospacedDigit() }
            }
            switch j.step {
            case .connecting, .agreed:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(j.step == .agreed ? "Now press Add on \(j.mac.name)." : "Connecting…").foregroundStyle(Theme.secondary)
                    Spacer(minLength: 4)
                    SetupButton("Cancel") { member.cancelJoin() }
                }
            case .code:
                Text("Is this the code on \(j.mac.name)?").foregroundStyle(Theme.secondary)
                HStack(spacing: 8) {
                    SetupButton("Yes", isMain: true) { member.answer(true) }
                    SetupButton("No") { member.answer(false) }
                }
            case .failed(let why):
                ProblemLine(text: why)
                HStack(spacing: 8) {
                    SetupButton("Try Again", isMain: true) { member.join(j.mac) }
                    SetupButton("Cancel") { member.cancelJoin() }
                }
            }
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.data, lineWidth: 1))
    }

    // MARK: Monitors

    @ViewBuilder private var monitors: some View {
        ForEach(workspace.maybes) { m in
            SetupQuestion("\(m.monitor.name): the one \(store.name(of: m.computer)) uses too?") {
                SetupButton("Yes", isMain: true) { workspace.answer(m, isSame: true) }
                SetupButton("No") { workspace.answer(m, isSame: false) }
            }
        }
        if !workspace.monitors.isEmpty, !DDC.isInstalled { InstallDDC() }
        ForEach(workspace.monitors) { monitor($0) }
        if workspace.monitors.isEmpty, workspace.maybes.isEmpty, store.config.computers.contains(where: { store.isConnected($0.id) }) {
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
                } label: { SetupLabel(title: "Choose", isMain: true) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
        }
        if toChoose.isEmpty, !missing.isEmpty, DDC.isInstalled || workspace.shows[m.id] != nil {
            if workspace.shows[m.id] == nil {
                // Most monitors have this setting on; some call it "DDC/CI" in their own menu.
                ProblemLine(text: "\(m.identity.name) doesn't answer. Turn on DDC/CI in its own menu.")
            } else if workspace.asks(m) {
                SetupQuestion("What does \(m.identity.name) show now?") {
                    ForEach(missing.filter(store.isConnected), id: \.raw) { id in
                        SetupButton(store.name(of: id), isMain: true) { workspace.shows(id, on: m) }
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
        if workspace.needsPermission { InputMonitoringProblem(text: "Needs Input Monitoring to switch Logitech devices.") }
        if !MacInputs.hasPermission, store.config.devices.contains(where: { $0.keysCount && $0.place == .mac }) {
            InputMonitoringProblem(text: "Needs Input Monitoring to see key presses.")
        }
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

/// The tool that talks to the monitor isn't part of macOS.
private struct InstallDDC: View {
    @StateObject private var installer = DDCInstaller()

    var body: some View {
        if installer.canInstall {
            SetupQuestion("Switching monitors needs m1ddc.") {
                SetupButton(installer.isRunning ? "Installing…" : "Install", isMain: true) { installer.install() }.disabled(installer.isRunning)
            }
            if installer.hasFailed { ProblemLine(text: "Homebrew couldn't install it. Run: brew install m1ddc") }
        } else {
            SetupQuestion("Switching monitors needs BetterDisplay and its command-line tool.") {
                SetupButton("Get it", isMain: true) { NSWorkspace.shared.open(URL(string: "https://github.com/waydabber/betterdisplaycli")!) }
            }
        }
    }
}

private struct SetupQuestion<Answers: View>: View {
    let text: String
    let answers: Answers

    init(_ text: String, @ViewBuilder answers: () -> Answers) {
        self.text = text
        self.answers = answers()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { answers }
        }
    }
}

/// macOS only lets Sidelong do this once the user allows it in System Settings.
private struct InputMonitoringProblem: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProblemLine(text: text)
            SetupButton("Open Settings", isMain: true) {
                MacInputs.requestPermission()       // puts Sidelong in the list there
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
            }
        }
    }
}

/// How the agent gets on the other computers (agent/install.sh and install.ps1).
enum AgentInstall {
    private static let folder = "https://github.com/emr/sidelong/raw/main/agent/"

    /// With this Mac's address, the agent doesn't have to look for it.
    static func command(_ os: String, mac: String?) -> String {
        os == "windows" ? (mac.map { "$env:SIDELONG_MAC='\($0)'; " } ?? "") + "irm \(folder)install.ps1 | iex"
            : "curl -fL \(folder)install.sh | sh" + (mac.map { " -s -- \($0)" } ?? "")
    }
}

/// Installs m1ddc with the user's Homebrew, when they ask for it.
@MainActor
final class DDCInstaller: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var hasFailed = false

    /// m1ddc only works on Apple chips, and Homebrew has it only for those.
    private static let brew = "/opt/homebrew/bin/brew"
    var canInstall: Bool { FileManager.default.isExecutableFile(atPath: Self.brew) }

    func install() {
        guard !isRunning else { return }
        isRunning = true
        hasFailed = false
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.brew)
        p.arguments = ["install", "m1ddc"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { p in
            let ok = p.terminationStatus == 0
            Task { @MainActor in self.finished(ok) }
        }
        do { try p.run() } catch { finished(false) }
    }

    private func finished(_ ok: Bool) {
        isRunning = false
        hasFailed = !ok
    }
}

extension InputDevice.Kind {
    var symbol: String { self == .mouse ? "computermouse" : "keyboard" }
}

struct ComputerIcon: View {
    /// Nil for this Mac, "" when it isn't known, "+" for one to add.
    let os: String?
    let size: CGFloat

    var body: some View {
        switch os {
        case "linux": SystemIcon(system: .linux, size: size)
        case "windows": SystemIcon(system: .windows, size: size)
        case "mac": SystemIcon(system: .mac, size: size)
        case "+": Image(systemName: "plus").font(.system(size: size)).accessibilityHidden(true)
        case nil: SystemIcon(system: .mac, size: size).accessibilityHidden(true)
        default: Image(systemName: "desktopcomputer").font(.system(size: size)).accessibilityHidden(true)
        }
    }
}

private struct SetupCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
    }
}

private struct SetupButton: View {
    let title: String
    let isMain: Bool
    let action: () -> Void

    init(_ title: String, isMain: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.isMain = isMain
        self.action = action
    }

    var body: some View {
        Button(action: action) { SetupLabel(title: title, isMain: isMain) }.buttonStyle(.plain)
    }
}

private struct SetupLabel: View {
    let title: String
    let isMain: Bool

    var body: some View {
        Text(title).fontWeight(.semibold).lineLimit(1).foregroundStyle(isMain ? Color.white : Theme.ink)
            .padding(.horizontal, 14).frame(minHeight: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(isMain ? Theme.data : Theme.surfaceRaised))
            .contentShape(Rectangle())
    }
}
