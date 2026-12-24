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
            // It may tell another code than the one that switches it. The setup asks for its input.
            if workspace.failed?.wasThere ?? false, !store.isSettingUp { SetupButton("Choose its input") { store.beginSetup(looks: false) } }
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

    /// Large tap targets: the dashboard runs on a touchscreen.
    private func button(_ id: ComputerID) -> some View {
        let active = workspace.current == id, isOn = store.isConnected(id)
        return Button { workspace.switchTo(id) } label: {
            // Three in a row leave no room for a name next to its icon.
            let layout = workspace.computers.count == 3 ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                ComputerIcon(os: store.computer(id)?.os, size: 20).foregroundStyle(active ? Theme.ink : Theme.secondary).frame(height: 24)
                Text(store.name(of: id)).font(.system(size: 15, weight: active ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 62)
            .background(RoundedRectangle(cornerRadius: 12).fill(active ? Theme.dataTrack : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(active ? Theme.data : .clear, lineWidth: 2))
            .overlay(alignment: .topTrailing) {
                if !isOn {
                    Image(systemName: "power").font(.boardSmall).foregroundStyle(Theme.secondary).padding(8).accessibilityLabel("Not connected")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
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

/// Guides the user through the whole setup: the computers, then the monitors they share, then the keyboards and mice. Each
/// line goes away or gets a check mark by itself once it's done.
struct WorkspaceSetup: View {
    @ObservedObject var workspace: WorkspaceSwitcher
    @ObservedObject var store: WorkspaceStore
    /// The computer to show the command for: an address, or "" for one that wasn't found.
    @State private var adding: String?
    @State private var os = "linux"
    @State private var hasCopied = false
    @StateObject private var ddcInstaller = DDCInstaller()

    var body: some View {
        SetupCard {
            HStack(spacing: 8) {
                Text("Workspace").font(.boardTitle)
                if store.isScanning { ProgressView().controlSize(.small).accessibilityLabel("Looking for computers") }
                Spacer(minLength: 4)
                SetupButton("Done", isMain: workspace.isActive) { store.endSetup() }
            }
            if let p = store.problem { ProblemLine(text: p) }
            ForEach(store.requests) { request($0) }
            ForEach(store.config.computers) { computer($0) }
            ForEach(store.newComputers) { found in
                row(found.os ?? "", found.name ?? found.address) {
                    SetupButton("Add") {
                        os = found.os ?? "linux"
                        toggle(found.id)
                    }
                }
                if adding == found.id { command(for: found.name ?? found.address, near: found.address, asksSystem: found.os == nil) }
            }
            row("+", store.newComputers.isEmpty ? "Another computer" : "Not in the list") { SetupButton("Add") { toggle("") } }
            if adding == "" { command(for: "the other computer", asksSystem: true) }
            if workspace.isActive {
                monitors
                devices
            }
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

    private func computer(_ c: WorkspaceConfig.Computer) -> some View {
        row(c.os, c.name) {
            if store.isConnected(c.id) { done } else { Text("Offline").foregroundStyle(Theme.secondary) }
            MoreMenu { Button("Remove \(c.name)", role: .destructive) { store.remove(c.id) } }
        }
    }

    private var done: some View { Image(systemName: "checkmark").foregroundStyle(Theme.data).accessibilityLabel("Ready") }

    /// Sidelong's agent has to run on the other computer: it's the one that sees its monitor, keyboards and AI tools.
    @ViewBuilder private func command(for name: String, near address: String? = nil, asksSystem: Bool) -> some View {
        let command = AgentInstall.command(os, mac: NetworkScan.ownAddress(near: address))
        VStack(alignment: .leading, spacing: 8) {
            if asksSystem { TabPicker(options: [("linux", "Linux"), ("windows", "Windows")], selection: $os) }
            Text("Run this in \(os == "windows" ? "PowerShell" : "a terminal") on \(name):").fixedSize(horizontal: false, vertical: true)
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
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Then a code shows up here.").foregroundStyle(Theme.secondary)
            }
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Theme.background))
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

    // MARK: Monitors

    @ViewBuilder private var monitors: some View {
        ForEach(workspace.maybes) { m in
            question("\(m.monitor.name): the one \(store.name(of: m.computer)) uses too?") {
                SetupButton("Yes", isMain: true) { workspace.answer(m, isSame: true) }
                SetupButton("No") { workspace.answer(m, isSame: false) }
            }
        }
        if !workspace.monitors.isEmpty, !DDC.isInstalled { installDDC }
        ForEach(workspace.monitors) { monitor($0) }
        if workspace.monitors.isEmpty, workspace.maybes.isEmpty, store.config.computers.contains(where: { store.isConnected($0.id) }) {
            line("display", "No monitor in common") { EmptyView() }
        }
    }

    @ViewBuilder private func monitor(_ m: WorkspaceConfig.Monitor) -> some View {
        let missing = workspace.missing(m)
        line("display", m.identity.name) {
            if missing.isEmpty { done }
            MoreMenu { Button("Learn Its Inputs Again") { workspace.forgetInputs(m) } }
        }
        let toChoose = workspace.toChoose(m)
        ForEach(toChoose, id: \.raw) { id in
            question("Which input is \(store.name(of: id)) plugged into?") {
                Menu {
                    ForEach(workspace.choices(m, for: id)) { c in Button(c.title) { workspace.choose(c, for: id, on: m) } }
                } label: { SetupLabel(title: "Choose", isMain: true) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
        }
        if toChoose.isEmpty, !missing.isEmpty, DDC.isInstalled || workspace.shows[m.id] != nil {
            if workspace.shows[m.id] == nil {
                // Most monitors have this setting on; some call it "DDC/CI" in their own menu.
                ProblemLine(text: "It doesn't answer. Turn on DDC/CI in the monitor's own menu.")
            } else if workspace.asks(m) {
                question("What does it show now?") {
                    ForEach(missing.filter(store.isConnected), id: \.raw) { id in
                        SetupButton(store.name(of: id), isMain: true) { workspace.shows(id, on: m) }
                    }
                }
            } else {
                let names = missing.map(store.name).joined(separator: ", then ")
                Label("Switch it to \(names) once, with the monitor's buttons.", systemImage: "arrow.right")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The tool that talks to the monitor isn't part of macOS.
    @ViewBuilder private var installDDC: some View {
        if ddcInstaller.canInstall {
            question("Switching monitors needs m1ddc.") {
                SetupButton(ddcInstaller.isRunning ? "Installing…" : "Install", isMain: true) { ddcInstaller.install() }.disabled(ddcInstaller.isRunning)
            }
            if ddcInstaller.hasFailed { ProblemLine(text: "Homebrew couldn't install it. Run: brew install m1ddc") }
        } else {
            question("Switching monitors needs BetterDisplay and its command-line tool.") {
                SetupButton("Get it", isMain: true) { NSWorkspace.shared.open(URL(string: "https://github.com/waydabber/betterdisplaycli")!) }
            }
        }
    }

    // MARK: Keyboards and mice

    @ViewBuilder private var devices: some View {
        if workspace.needsPermission {
            question("Needs Input Monitoring to switch Logitech devices.") { openSettings }
        }
        ForEach(store.config.devices) { d in
            line(d.device.kind.symbol, d.device.title) {
                Text(store.name(of: d.place)).lineLimit(1).foregroundStyle(Theme.secondary)
                MoreMenu {
                    if d.device.kind == .keyboard {
                        Toggle("Typing on It Switches", isOn: Binding(get: { d.keysCount }, set: { workspace.setKeysCount(d.id, $0) }))
                    }
                    Button("Forget") { workspace.forget(d.id) }
                }
            }
            ForEach(workspace.toLearn.filter { $0.device.id == d.device.id }.map(\.missing), id: \.raw) { id in
                Label("Switch it to \(store.name(of: id)) once, so it can follow.", systemImage: "arrow.right")
                    .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if d.keysCount, d.place == .mac, !MacInputs.hasPermission {
                question("Needs Input Monitoring to see key presses.") { openSettings }
            }
        }
    }

    private var openSettings: some View {
        SetupButton("Open Settings", isMain: true) {
            MacInputs.requestPermission()       // puts Sidelong in the list there
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        }
    }

    private func line(_ symbol: String, _ name: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Theme.secondary).frame(width: 20)
            Text(name).lineLimit(1)
            Spacer(minLength: 4)
            trailing()
        }
        .frame(minHeight: 34)
    }

    private func question(_ text: String, @ViewBuilder answers: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { answers() }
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

private struct ComputerIcon: View {
    /// Nil for this Mac, "" when it isn't known, "+" for one to add.
    let os: String?
    let size: CGFloat

    var body: some View {
        switch os {
        case "linux": Text(verbatim: "🐧").font(.system(size: size)).grayscale(1).accessibilityLabel("Linux")
        case "windows": Image(systemName: "pc").font(.system(size: size)).accessibilityLabel("Windows")
        case "+": Image(systemName: "plus").font(.system(size: size)).accessibilityHidden(true)
        case "": Image(systemName: "desktopcomputer").font(.system(size: size)).accessibilityHidden(true)
        default: Image(systemName: "laptopcomputer").font(.system(size: size)).accessibilityHidden(true)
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
