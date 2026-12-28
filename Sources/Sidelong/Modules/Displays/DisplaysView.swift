import SwiftUI

struct DisplaysView: View {
    @ObservedObject var module: DisplaysModule
    @ObservedObject var shared: SharedMonitorSwitcher
    @ObservedObject var levels: LevelStore
    /// A bar for each screen, and the switch for following, are only needed now and then: hidden until opened, and remembered.
    @AppStorage("displays.showLevels") private var showLevels = false
    @State private var showStatus = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if module.isMember {
                MemberButtons(module: module, member: module.member, devices: module.devices)
                problem
            } else if module.workspace.isActive {
                WorkspaceButtons(workspace: module.workspace, store: module.store, agents: module.agents)
                problem
            } else if shared.usesSetupFile {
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
            bars
        }
        .padding(.bottom, 4)
    }

    /// One bar for all screens. A tap on it shows one for each. Next to it is the workspace.
    private var bars: some View {
        let screens = levels.screens.filter { !$0.isAirPlay }, dimmable = levels.dimmable
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if !dimmable.isEmpty {
                    LevelBar(name: "Brightness of all screens", symbol: levels.isNight ? "moon.fill" : "sun.max.fill", value: levels.desk, isOpen: showLevels,
                             tap: { withAnimation(.snappy) { showLevels.toggle() } }, ask: { levels.ask(nil, .brightness, $0) }) { levels.setDesk($0) }
                    if shared.switching != nil { ProgressView().controlSize(.small).accessibilityLabel("Confirming the switch") }
                } else if screens.contains(where: { levels.levelProblems[$0.key] == .silent }) {
                    SilentScreen()
                } else {
                    Spacer(minLength: 0)
                }
                WorkspaceButton(module: module, store: module.store)
            }
            // Without a bar for all, there's nothing to show them with.
            if showLevels || dimmable.isEmpty {
                ForEach(screens.filter { !dimmable.isEmpty || !levels.controls($0).isEmpty }) { ScreenLevels(levels: levels, screen: $0) }
                if shared.canFollow, !dimmable.isEmpty { followRow.padding(.vertical, 4).besideDockKeys() }
            }
        }
    }

    private var sharedMonitorCard: some View {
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

    @ViewBuilder private var problem: some View {
        if let m = shared.message { ProblemLine(text: m).besideDockKeys() }
        if let m = module.member.problem, !module.store.isSettingUp { ProblemLine(text: m).besideDockKeys() }
    }

    /// The monitor follows the keyboards and the mouse follows the monitor (SharedMonitorSwitcher, "Following the keyboards").
    private var followRow: some View {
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

/// Opens the workspace's setup. It says what it is until there is one.
private struct WorkspaceButton: View {
    @ObservedObject var module: DisplaysModule
    @ObservedObject var store: WorkspaceStore

    var body: some View {
        let hasOne = module.workspace.isActive || module.isMember, isOn = store.isSettingUp
        let hasUpdate = !module.isMember && !store.outdated.isEmpty
        Button { withAnimation(.snappy) { isOn ? store.endSetup() : module.setUpWorkspace(true) } } label: {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.connected.to.line.below").font(.system(size: 16))
                if !hasOne { Text("Workspace").font(.system(size: 14, weight: .medium)) }
            }
            .levelKey(isOn: isOn).frame(minWidth: 52)
            .overlay(alignment: .topTrailing) {
                if hasUpdate, !isOn { Image(systemName: "arrow.down.circle.fill").font(.system(size: 13)).foregroundStyle(Theme.data).padding(5) }
            }
        }
        .buttonStyle(.plain).opensOnFirstClick().fixedSize().disabled(store.isUnreadable || isOn && module.isAddingComputer)
        .accessibilityLabel(hasOne ? "Change Workspace" : "Set Up Workspace").accessibilityValue(hasUpdate ? "A computer needs an update" : "").accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The brightness of one screen, and its contrast behind a button.
private struct ScreenLevels: View {
    @ObservedObject var levels: LevelStore
    let screen: ScreenInfo
    @State private var showsContrast = false

    var body: some View {
        let controls = levels.controls(screen)
        if !controls.isEmpty {
            HStack(spacing: 6) {
                let shown = controls.contains(.brightness) && !showsContrast ? LevelControl.brightness : controls.contains(.contrast) ? .contrast : .brightness
                LevelBar(name: "\(screen.name) \(shown.label.lowercased())", title: screen.name, symbol: shown == .contrast ? shown.symbol : icon,
                         value: levels.levels[screen.key]?[shown], ask: { levels.ask(screen, shown, $0) }) { levels.setLevel(screen, shown, $0) }
                if controls.count > 1 {
                    Button { showsContrast.toggle() } label: {
                        Image(systemName: LevelControl.contrast.symbol).font(.system(size: 16)).levelKey(isOn: showsContrast).frame(minWidth: 52)
                    }
                    .buttonStyle(.plain).opensOnFirstClick().fixedSize().accessibilityLabel("Contrast").accessibilityAddTraits(showsContrast ? .isSelected : [])
                }
            }
        } else if levels.levelProblems[screen.key] == .silent {
            SilentScreen(name: screen.name)
        }
    }

    private var icon: String { screen.isBuiltIn ? "laptopcomputer" : screen.size.height > screen.size.width ? "rectangle.portrait" : "display" }
}

private struct SilentScreen: View {
    var name = "The monitor"

    var body: some View {
        Text("\(name) doesn't answer. Turn on DDC/CI in its own menu.").font(.boardSmall).foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).besideDockKeys()
    }
}

/// A slider as large as a finger. Dragging anywhere on it changes the level by as much as the finger moves, so a touch alone
/// changes nothing.
private struct LevelBar: View {
    /// For VoiceOver.
    let name: String
    var title: String? = nil
    let symbol: String
    /// Nil until the monitor has told it.
    let value: Int?
    /// Whether what a tap shows is there.
    var isOpen = false
    var tap: (() -> Void)? = nil
    /// Gets how bright it really is, before it's changed.
    let ask: (@escaping @MainActor (Int) -> Void) -> Void
    let set: (Int) -> Void
    /// Where it was when the finger began, once the monitor has told, and how far the finger went.
    struct Drag { var start: Int?, moved = 0, before = 0, isOver = false }
    @State private var drag: Drag?
    @GestureState private var isDragging = false

    /// Also when macOS breaks it off, which `onEnded` doesn't tell.
    private func endDrag() {
        if drag?.start != nil { drag = nil } else { drag?.isOver = true }
    }

    private func follow() {
        guard let drag, let start = drag.start else { return }
        set(min(max(start + drag.moved, 0), 100))
        if drag.isOver { self.drag = nil }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.key, style: .continuous)
        GeometryReader { g in
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 16)).frame(width: 22)
                if let title { Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1) }
                Spacer(minLength: 4)
                if drag?.start != nil, let value { Text("\(value)").font(.system(size: 14, weight: .semibold)).monospacedDigit() }
                if tap != nil { Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary).rotationEffect(.degrees(isOpen ? 180 : 0)) }
            }
            .padding(.horizontal, 14).frame(width: g.size.width, height: g.size.height)
            .background(alignment: .leading) {
                Theme.dataTrack.overlay(alignment: .trailing) { Theme.data.frame(width: 3) }.frame(width: g.size.width * CGFloat(value ?? 0) / 100, alignment: .trailing)
            }
            .background(Theme.control).clipShape(shape).contentShape(shape)
            .gesture(DragGesture(minimumDistance: 4).updating($isDragging) { _, isDragging, _ in isDragging = true }.onChanged { d in
                let moved = Int((d.translation.width / max(g.size.width, 1) * 100).rounded())
                if drag == nil || drag?.isOver == true {
                    // The one before may still wait for the answer.
                    let before = drag?.moved ?? 0
                    drag = Drag(moved: before + moved, before: before)
                    ask { now in
                        if drag?.start == nil { drag?.start = now }
                        follow()
                    }
                } else {
                    let before = drag?.before ?? 0
                    drag?.moved = before + moved
                    follow()
                }
            }.onEnded { _ in endDrag() })
            .onChange(of: isDragging) { _, isDragging in if !isDragging { endDrag() } }
            .onTapGesture { tap?() }
        }
        .frame(height: 48).opensOnFirstClick()
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(value.map { "\($0)%" } ?? "Unknown")
        .accessibilityAdjustableAction { direction in ask { set(DeskLight.step($0, up: direction == .increment)) } }
        .modifier(Press(hint: isOpen ? "Hide each screen" : "Show each screen", action: tap))
    }

    /// For VoiceOver, only where a tap does something.
    private struct Press: ViewModifier {
        let hint: String
        let action: (() -> Void)?

        func body(content: Content) -> some View {
            if let action { content.accessibilityHint(hint).accessibilityAction { action() } } else { content }
        }
    }
}

private extension View {
    /// A small key next to a `LevelBar`.
    func levelKey(isOn: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.key, style: .continuous)
        return foregroundStyle(isOn ? Theme.selectedInk : Theme.ink).padding(.horizontal, 14).frame(minHeight: 48)
            .background(shape.fill(isOn ? Theme.selected : Theme.control)).contentShape(shape)
    }
}

struct DisplaysSettings: View {
    @ObservedObject var module: DisplaysModule
    @ObservedObject var shared: SharedMonitorSwitcher
    @ObservedObject var levels: LevelStore
    @ObservedObject var keys: LevelKeys

    var body: some View {
        Button(module.workspace.isActive || module.isMember ? "Change Workspace…" : "Set Up Workspace…") { module.setUpWorkspace(true) }
            .disabled(module.store.isUnreadable || module.store.isSettingUp)
        if shared.canFollow { Toggle("Follow keyboard and mouse", isOn: $shared.followKeyboard) }
        if !levels.dimmable.isEmpty {
            if levels.canFollowMac { Toggle("Other screens follow this Mac's", isOn: $levels.followsMac) }
            if keys.areFree {
                Toggle("The keyboard's brightness keys", isOn: $keys.usesBrightnessKeys)
                if keys.usesBrightnessKeys, !InputMonitoring.isAllowed { InputMonitoringProblem(text: "Needs Input Monitoring.") }
            }
            Toggle("Brightness with \(keys.down) and \(keys.up) (⇧ for all)", isOn: $keys.hasShortcuts)
        }
    }
}

struct DisplaysMenuItems: View {
    @ObservedObject var module: DisplaysModule
    @ObservedObject var shared: SharedMonitorSwitcher

    var body: some View {
        if module.isMember {
            ForEach(module.member.computers) { c in
                Button("Switch to \(module.member.name(of: c))") { module.devices.switchTo(c.id) }
                    .disabled(module.member.workspace?.current == c.id || !module.member.isConnected && !module.member.isThisMac(c.id))
            }
        } else if module.workspace.isActive {
            ForEach(module.workspace.computers, id: \.raw) { id in
                Button("Switch to \(module.store.name(of: id))") { module.workspace.switchTo(id) }
                    .disabled(module.workspace.current == id)
            }
        } else if shared.usesSetupFile { sharedMonitor } else { Text("Screens: \(module.levels.screens.count)") }
    }

    @ViewBuilder private var sharedMonitor: some View {
        Text("\(SharedMonitor.name): \(shared.current?.name ?? "unknown")")
        if let system = shared.pcSystem { Text("PC: \(system == .off ? "off" : "running \(system.name)")") }
        ForEach(SharedMonitor.inputs) { input in
            Button("Switch to \(input.name)") { shared.switchTo(input) }
                .disabled(shared.current == input || shared.switching != nil)
        }
        if shared.canFollow { Toggle("Follow keyboard and mouse", isOn: $shared.followKeyboard) }
    }
}
