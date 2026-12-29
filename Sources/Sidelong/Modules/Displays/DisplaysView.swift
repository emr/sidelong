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
                SharedMonitorButtons(shared: shared) { problem }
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
                if shared.canFollow, !dimmable.isEmpty { FollowRow(shared: shared, showStatus: $showStatus).padding(.vertical, 4).besideDockKeys() }
            }
        }
    }

    @ViewBuilder private var problem: some View {
        if let m = shared.message { ProblemLine(text: m).besideDockKeys() }
        if let m = module.member.problem, !module.store.isSettingUp { ProblemLine(text: m).besideDockKeys() }
    }
}

/// Opens the workspace's setup. It says what it is until there is one.
private struct WorkspaceButton: View {
    @ObservedObject var module: DisplaysModule
    @ObservedObject var store: WorkspaceStore
    @Environment(\.showSettings) private var showSettings

    var body: some View {
        let hasOne = module.workspace.isActive || module.isMember
        let hasUpdate = !module.isMember && !store.outdated.isEmpty
        Button { showSettings(DisplaysModule.workspacePage) } label: {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.connected.to.line.below").font(.system(size: 16))
                if !hasOne { Text("Workspace").font(.system(size: 14, weight: .medium)) }
            }
            .levelKey(isOn: false).frame(minWidth: 52)
            .overlay(alignment: .topTrailing) {
                if hasUpdate { Image(systemName: "arrow.down.circle.fill").font(.system(size: 13)).foregroundStyle(Theme.data).padding(5) }
            }
        }
        .buttonStyle(.plain).opensOnFirstClick().fixedSize()
        .accessibilityLabel(hasOne ? "Change Workspace" : "Set Up Workspace").accessibilityValue(hasUpdate ? "A computer needs an update" : "")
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
    @ObservedObject var shared: SharedMonitorSwitcher
    @ObservedObject var levels: LevelStore
    @ObservedObject var keys: LevelKeys
    @State private var seesKeys = InputMonitoring.isAllowed

    var body: some View {
        if shared.canFollow {
            Section { Toggle(isOn: $shared.followKeyboard) { SettingLabel("Follow keyboard and mouse", "The shared monitor goes where they go.") } }
        }
        if !levels.dimmable.isEmpty {
            Section("Brightness") {
                if levels.canFollowMac {
                    Toggle(isOn: $levels.followsMac) {
                        SettingLabel("Other screens follow this Mac's", "So the brightness keys, Control Center and the light sensor work for all of them.")
                    }
                }
                if keys.areFree {
                    Toggle(isOn: $keys.usesBrightnessKeys) { SettingLabel("The keyboard's brightness keys", "For the screen the pointer is on. Hold ⇧ for all.") }
                        // The user may come back from macOS's settings.
                        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                            seesKeys = InputMonitoring.isAllowed
                            keys.listen()
                        }
                    if keys.usesBrightnessKeys, !seesKeys { InputMonitoringProblem(text: "Needs Input Monitoring.") }
                }
                Toggle(isOn: $keys.hasShortcuts) { SettingLabel("\(keys.down) and \(keys.up)", "Darker and brighter, for the screen the pointer is on. Hold ⇧ for all.") }
            }
        }
        let silent = levels.screens.filter { levels.levelProblems[$0.key] == .silent }
        if !silent.isEmpty { Section { ForEach(silent) { ProblemLine(text: "\($0.name) doesn't answer. Turn on DDC/CI in its own menu.") } } }
        if levels.dimmable.isEmpty, silent.isEmpty, !shared.canFollow {
            Text("No screen here whose brightness Sidelong can change.").foregroundStyle(Theme.secondary)
        }
    }
}

struct DisplaysMenuItems: View {
    @ObservedObject var module: DisplaysModule

    var body: some View {
        if module.isMember {
            ForEach(module.member.computers) { c in
                Button("Switch to \(module.member.name(of: c))") { module.devices.switchTo(c.id) }
                    .disabled(module.member.workspace?.current == c.id || !module.devices.canSwitch(to: c.id))
            }
        } else if module.workspace.isActive {
            ForEach(module.workspace.computers, id: \.raw) { id in
                Button("Switch to \(module.store.name(of: id))") { module.workspace.switchTo(id) }
                    .disabled(module.workspace.current == id)
            }
        } else { ScreenMenuItems(shared: module.shared, levels: module.levels) }
    }
}

private struct ScreenMenuItems: View {
    @ObservedObject var shared: SharedMonitorSwitcher
    @ObservedObject var levels: LevelStore

    var body: some View {
        if shared.usesSetupFile { SharedMonitorMenuItems(shared: shared) } else { Text("Screens: \(levels.screens.count)") }
    }
}
