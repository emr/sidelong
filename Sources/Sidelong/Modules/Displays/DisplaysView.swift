import SwiftUI

struct DisplaysView: View {
    @ObservedObject var module: DisplaysModule
    /// Brightness/contrast sliders are only needed now and then: hidden until opened, and remembered.
    @AppStorage("displays.showLevels") private var showLevels = false
    @State private var showStatus = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if SharedMonitor.isConfigured { sharedMonitorCard } else { problem }
            periodLabel
            if showLevels {
                ForEach(module.screens) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        screenRow(s)
                        if !module.noLevels.contains(s.name) { levelsRow(s) }
                    }
                }
            }
        }
    }

    private var sharedMonitorCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    ForEach(SharedMonitor.inputs) { input in inputButton(input) }
                }
                problem
                if module.canFollow { followRow }
            }
        }
    }

    @ViewBuilder private var problem: some View {
        if let m = module.message {
            Text(m).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The monitor follows the keyboards and the mouse follows the monitor (DisplaysModule, "Following the keyboards").
    private var followRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Toggle("Follow \(DisplaysSetup.current?.travellingKeyboard ?? "keyboard and mouse")", isOn: $module.followKeyboard)
                    .toggleStyle(.switch).controlSize(.small).font(.callout)
                Spacer(minLength: 4)
                if module.switching != nil { ProgressView().controlSize(.small).help("Confirming the switch") }
                if module.followKeyboard {
                    // Bright when linked to the PC. Tap for what that means and what it last did.
                    Button { showStatus.toggle() } label: {
                        Image(systemName: "link").frame(minWidth: 32, minHeight: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(module.pcLinked ? Color.accentColor : .secondary.opacity(0.6))
                    .help(module.pcLinked ? "Linked to the PC" : "Not linked to the PC")
                }
            }
            .help("A key on the Mac's keyboard or the travelling keyboard connecting here brings the monitor to this Mac; "
                  + "the PC takes it the same way. The mouse follows the monitor, "
                  + "and brings it here when you switch the mouse back from the PC with the button under it.")
            if module.followKeyboard && !module.keyboardPermission {
                HStack(spacing: 6) {
                    Text("Needs Input Monitoring to see key presses.").font(.caption).foregroundStyle(.orange)
                    Button("Open Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
                    }
                    .buttonStyle(.link).font(.caption)
                }
            }
            if module.followKeyboard, showStatus {
                Label(module.pcLinked ? "Linked to the PC: the mouse moves instantly"
                                      : "Not linked to the PC: the mouse follows within a second or two",
                      systemImage: module.pcLinked ? "link" : "link.badge.plus")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if module.followKeyboard, showStatus, let s = module.followStatus {
                Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Large tap targets: the dashboard runs on a touchscreen.
    private func inputButton(_ input: MonitorInput) -> some View {
        let active = module.current == input
        return Button { module.switchTo(input) } label: {
            HStack(spacing: 8) {
                Image(systemName: input.symbol).font(.title3)
                HStack(spacing: 5) {
                    Text(input.name).font(.callout.weight(active ? .semibold : .regular))
                    if input == SharedMonitor.pc, let system = module.pcSystem { PCSystemBadge(system: system) }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(active ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(active ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help((active ? "Showing \(input.name)" : "Switch \(SharedMonitor.name) to \(input.name)")
              + (input == SharedMonitor.pc ? module.pcSystem.map { " · running \($0.name)" } ?? "" : ""))
    }

    private func screenRow(_ s: ScreenInfo) -> some View {
        HStack(spacing: 8) {
            Image(systemName: s.isBuiltIn ? "laptopcomputer" : s.size.height > s.size.width ? "rectangle.portrait" : "display")
                .foregroundStyle(.secondary).frame(width: 18)
            Text(s.name).lineLimit(1)
            if s.isMain { badge("main") }
            Spacer()
            Text(verbatim: "\(Int(s.size.width))×\(Int(s.size.height)) · \(s.refreshRate) Hz")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    /// A slider per setting. The value reads "–" until the monitor reports it (the HDMI link often doesn't answer).
    /// Which set of levels the sliders change (night while Night Shift is on, day otherwise).
    /// Tapping it shows or hides the sliders.
    private var periodLabel: some View {
        Button { withAnimation(.easeInOut(duration: 0.15)) { showLevels.toggle() } } label: {
            HStack(spacing: 6) {
            Image(systemName: module.isNight ? "moon.fill" : "sun.max.fill")
                .foregroundStyle(module.isNight ? Color.indigo : Color.orange)
            Text(module.isNight ? "Night levels" : "Day levels").fontWeight(.medium)
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").foregroundStyle(.secondary)
                .rotationEffect(.degrees(showLevels ? 0 : -90))
            }
            .font(.callout)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Brightness and contrast. Night levels apply during Night Shift"
              + (module.nightShift == nil ? " (unavailable)." : module.nightShift?.scheduleText.map { " (\($0))." } ?? "."))
    }

    /// Brightness and contrast side by side on one line; a screen with only brightness keeps the same column width.
    private func levelsRow(_ s: ScreenInfo) -> some View {
        let controls = LevelBackend(s).controls
        return HStack(spacing: 16) {
            ForEach(controls) { c in levelSlider(s, c) }
            if controls.count < 2 { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
        }
        .padding(.leading, 26)
    }

    private func levelSlider(_ s: ScreenInfo, _ c: LevelControl) -> some View {
        let value = module.levels[s.name]?[c]
        return HStack(spacing: 6) {
            Image(systemName: c.symbol).font(.caption).foregroundStyle(.secondary).frame(width: 14)
                .help(c.label)
            Slider(value: Binding(get: { Double(value ?? 50) },
                                  set: { module.setLevel(s, c, Int($0.rounded())) }),
                   in: 0...100)
                .controlSize(.large)
                .accessibilityLabel("\(s.name) \(c.label.lowercased())")
            Text(value.map(String.init) ?? "–")
                .font(.caption.monospacedDigit()).foregroundStyle(value == nil ? .secondary : .primary)
                .frame(width: 24, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
    }

    private func badge(_ text: String) -> some View {
        Text(text).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.2)))
    }
}

/// Which system the PC is running: a Windows-like 2×2 grid, a penguin for Linux, or a power symbol when it's off.
struct PCSystemBadge: View {
    let system: PCSystem

    var body: some View {
        HStack(spacing: 3) {
            switch system {
            case .windows: Image(systemName: "square.grid.2x2.fill").foregroundStyle(Color(red: 0, green: 0.47, blue: 0.84))
            case .linux: Text(verbatim: "🐧")
            case .off: Image(systemName: "power").foregroundStyle(.secondary)
            }
            Text(system.name).foregroundStyle(.secondary)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }
}

struct DisplaysMenuItems: View {
    @ObservedObject var module: DisplaysModule

    var body: some View {
        if SharedMonitor.isConfigured { shared } else { Text("Screens: \(module.screens.count)") }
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
