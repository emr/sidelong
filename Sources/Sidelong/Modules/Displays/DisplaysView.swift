import SwiftUI

struct DisplaysView: View {
    @ObservedObject var module: DisplaysModule
    /// Sliders for brightness and contrast, and the switch for following, are only needed now and then: hidden until opened, and
    /// remembered.
    @AppStorage("displays.showLevels") private var showLevels = false
    @State private var showStatus = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if module.isMember {
                MemberButtons(module: module, member: module.member, devices: module.devices)
                problem
            } else if module.workspace.isActive {
                WorkspaceButtons(workspace: module.workspace, store: module.store)
                problem
            } else if module.usesSetupFile {
                sharedMonitorCard
            } else {
                problem
            }
            if module.store.isUnreadable, let p = module.store.problem {
                VStack(alignment: .leading, spacing: 6) {
                    ProblemLine(text: p)
                    Button("Start Over") { module.store.startOver() }.controlSize(.large)
                }
                .besideDockKeys()
            }
            VStack(alignment: .leading, spacing: 6) {
                levelsRow
                if showLevels {
                    if module.canFollow { followRow }
                    ForEach(module.screens) { s in
                        VStack(alignment: .leading, spacing: 2) {
                            screenRow(s)
                            if module.controls(s).isEmpty { noLevels(s) } else { sliders(s) }
                        }
                    }
                }
            }
            .besideDockKeys().padding(.bottom, showLevels ? 10 : 0)
        }
    }

    private var sharedMonitorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(SharedMonitor.inputs) { input in inputButton(input) }
            }
            problem
            if module.canFollow, module.followKeyboard, !module.keyboardPermission {
                HStack(spacing: 6) {
                    ProblemLine(text: "Needs Input Monitoring to see key presses.")
                    Button("Open Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
                    }
                    .buttonStyle(.link).font(.boardSmall)
                }
                .besideDockKeys()
            }
        }
    }

    @ViewBuilder private var problem: some View {
        if let m = module.message { ProblemLine(text: m).besideDockKeys() }
        if let m = module.member.problem, !module.store.isSettingUp { ProblemLine(text: m).besideDockKeys() }
    }

    /// The monitor follows the keyboards and the mouse follows the monitor (DisplaysModule, "Following the keyboards").
    private var followRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Follow \(DisplaysSetup.current?.travellingKeyboard ?? "keyboard and mouse")").lineLimit(1)
                Spacer(minLength: 4)
                if module.followKeyboard {
                    // Bright when linked to the PC. Tap for what that means and what it last did.
                    Button { showStatus.toggle() } label: {
                        Image(systemName: "link").frame(minWidth: 32, minHeight: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(module.pcLinked ? Theme.data : Theme.secondary.opacity(0.6))
                    .help(module.pcLinked ? "Linked to the PC" : "Not linked to the PC")
                }
                Toggle("Follow the keyboard and mouse", isOn: $module.followKeyboard).toggleStyle(.switch).labelsHidden()
            }
            .help("A key on the Mac's keyboard or the travelling keyboard connecting here brings the monitor to this Mac; "
                  + "the PC takes it the same way. The mouse follows the monitor, "
                  + "and brings it here when you switch the mouse back from the PC with the button under it.")
            if module.followKeyboard, showStatus {
                Label(module.pcLinked ? "Linked to the PC: the mouse moves instantly"
                                      : "Not linked to the PC: the mouse follows within a second or two",
                      systemImage: module.pcLinked ? "link" : "link.badge.plus")
                    .font(.boardSmall).foregroundStyle(Theme.secondary)
            }
            if module.followKeyboard, showStatus, let s = module.followStatus {
                Text(s).font(.boardSmall).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Large tap targets: the dashboard runs on a touchscreen.
    private func inputButton(_ input: MonitorInput) -> some View {
        let active = module.current == input
        // Told by the ping: which system the PC runs now, if it's on.
        let system = input == SharedMonitor.pc ? module.pcSystem : nil
        return Button { module.switchTo(input) } label: {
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
              + (input == SharedMonitor.pc ? module.pcSystem.map { " · running \($0.name)" } ?? "" : ""))
    }

    private func screenRow(_ s: ScreenInfo) -> some View {
        HStack(spacing: 8) {
            Image(systemName: s.isBuiltIn ? "laptopcomputer" : s.size.height > s.size.width ? "rectangle.portrait" : "display")
                .foregroundStyle(Theme.secondary).frame(width: 18)
            Text(s.name).lineLimit(1)
            if s.isMain { badge("main") }
            Spacer()
            Text(verbatim: "\(Int(s.size.width))×\(Int(s.size.height)) · \(s.refreshRate) Hz")
                .font(.boardSmall.monospacedDigit()).foregroundStyle(Theme.secondary)
        }
    }

    /// Which set of levels the sliders change (night while Night Shift is on, day otherwise). Tapping it shows or hides them.
    /// Next to it is the menu with what's rarely needed.
    private var levelsRow: some View {
        HStack(spacing: 4) {
            Button { withAnimation(.easeInOut(duration: 0.15)) { showLevels.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: module.isNight ? "moon.fill" : "sun.max.fill").foregroundStyle(Theme.secondary)
                    Text(module.isNight ? "Night levels" : "Day levels")
                    Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(Theme.secondary)
                        .rotationEffect(.degrees(showLevels ? 0 : -90))
                    Spacer(minLength: 4)
                    if module.switching != nil { ProgressView().controlSize(.small).help("Confirming the switch") }
                }
                .frame(minHeight: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Brightness and contrast. Night levels apply during Night Shift"
                  + (module.nightShift == nil ? " (unavailable)." : module.nightShift?.scheduleText.map { " (\($0))." } ?? "."))
            MoreMenu(label: "Displays options") {
                if module.canFollow { Toggle("Follow Keyboard and Mouse", isOn: $module.followKeyboard) }
                Button(module.workspace.isActive || module.isMember ? "Change Workspace…" : "Set Up Workspace…") { module.setUpWorkspace(true) }
                    .disabled(module.store.isUnreadable)
            }
        }
    }

    /// Brightness and contrast side by side on one line; a screen with only brightness keeps the same column width. A value
    /// reads "–" until the monitor reports it (the HDMI link often doesn't answer).
    private func sliders(_ s: ScreenInfo) -> some View {
        let controls = module.controls(s)
        return HStack(spacing: 16) {
            ForEach(controls) { c in levelSlider(s, c) }
            if controls.count < 2 { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
        }
        .padding(.leading, 26)
    }

    @ViewBuilder private func noLevels(_ s: ScreenInfo) -> some View {
        if module.levelProblems[s.key] == .silent {
            Text("Doesn't answer. Turn on DDC/CI in its own menu.").font(.boardSmall).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true).padding(.leading, 26)
        }
    }

    private func levelSlider(_ s: ScreenInfo, _ c: LevelControl) -> some View {
        let value = module.levels[s.key]?[c]
        return HStack(spacing: 6) {
            Image(systemName: c.symbol).font(.caption).foregroundStyle(Theme.secondary).frame(width: 14)
                .help(c.label)
            Slider(value: Binding(get: { Double(value ?? 50) },
                                  set: { module.setLevel(s, c, Int($0.rounded())) }),
                   in: 0...100)
                .controlSize(.large)
                .accessibilityLabel("\(s.name) \(c.label.lowercased())")
            Text(value.map(String.init) ?? "–")
                .font(.boardSmall.monospacedDigit()).foregroundStyle(value == nil ? Theme.secondary : Theme.ink)
                .frame(width: 24, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
    }

    private func badge(_ text: String) -> some View {
        Text(text).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.2)))
    }
}

struct DisplaysMenuItems: View {
    @ObservedObject var module: DisplaysModule

    var body: some View {
        if module.isMember {
            ForEach(module.member.computers) { c in
                Button("Switch to \(module.name(c))") { module.switchMember(to: c.id) }
                    .disabled(module.member.workspace?.current == c.id || !module.member.isConnected && !module.member.isThisMac(c.id))
            }
        } else if module.workspace.isActive {
            ForEach(module.workspace.computers, id: \.raw) { id in
                Button("Switch to \(module.store.name(of: id))") { module.workspace.switchTo(id) }
                    .disabled(module.workspace.current == id)
            }
        } else if module.usesSetupFile { shared } else { Text("Screens: \(module.screens.count)") }
    }

    @ViewBuilder private var shared: some View {
        Text("\(SharedMonitor.name): \(module.current?.name ?? "unknown")")
        if let system = module.pcSystem { Text("PC: \(system == .off ? "off" : "running \(system.name)")") }
        ForEach(SharedMonitor.inputs) { input in
            Button("Switch to \(input.name)") { module.switchTo(input) }
                .disabled(module.current == input || module.switching != nil)
        }
        if module.canFollow { Toggle("Follow keyboard and mouse", isOn: $module.followKeyboard) }
    }
}
