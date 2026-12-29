import SwiftUI

/// A picture of the desk: the shared monitors, the computers under them, and each keyboard and mouse on the computer it's
/// connected to. Blue is where the workspace is. Dashed is what Sidelong can't switch yet. Faded is what isn't connected now, or
/// a monitor that the user leaves out. Tapping something opens its menu.
struct DeskMap: View {
    /// What the menus are about.
    struct Menus {
        let workspace: WorkspaceSwitcher, store: WorkspaceStore
        /// The user wants to add the first other computer.
        let add: () -> Void
    }

    let desk: Desk
    /// None in an example.
    var menus: Menus? = nil
    /// A tap on a computer of an example goes there.
    var go: (ComputerID) -> Void = { _ in }
    @State private var width: CGFloat = 0
    @Namespace private var places
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private static let gap: CGFloat = 8
    private static let monitorHeight: CGFloat = 99
    private var cableHeight: CGFloat { 32 + 12 * CGFloat(desk.monitors.count) }

    var body: some View {
        VStack(spacing: 0) {
            if !desk.monitors.isEmpty {
                GeometryReader { g in
                    let columns = Columns(width: g.size.width, gap: Self.gap, computers: desk.computers.count, monitors: desk.monitors.count)
                    ForEach(Array(desk.monitors.enumerated()), id: \.element.id) { i, m in
                        cables(m, i, columns).offset(y: Self.monitorHeight)
                        monitor(m).frame(width: columns.monitorWidth, height: Self.monitorHeight)
                            .position(x: columns.monitor(i), y: Self.monitorHeight / 2)
                    }
                }
                .frame(height: Self.monitorHeight + cableHeight)
            }
            HStack(spacing: Self.gap) {
                ForEach(desk.computers) { computer($0) }
                if desk.computers.count == 1 { addTile }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(reducesMotion ? nil : .smooth(duration: 0.4), value: desk)
    }

    /// A computer has only room for the icons of its devices.
    private var isNarrow: Bool { width > 0 && width / CGFloat(desk.computers.count) < 120 }

    /// Where the computers and monitors are, from left to right.
    private struct Columns {
        let width: CGFloat, gap: CGFloat, computers: Int, monitors: Int

        var monitorWidth: CGFloat { max(0, min(168, (width - gap * CGFloat(monitors - 1)) / CGFloat(monitors))) }
        func monitor(_ i: Int) -> CGFloat { width / 2 + (CGFloat(i) - CGFloat(monitors - 1) / 2) * (monitorWidth + gap) }
        func computer(_ i: Int) -> CGFloat {
            let tile = (width - gap * CGFloat(computers - 1)) / CGFloat(computers)
            return tile / 2 + CGFloat(i) * (tile + gap)
        }
        /// Several monitors' cables arrive next to each other.
        func plug(_ computer: Int, _ monitor: Int) -> CGFloat { self.computer(computer) + (CGFloat(monitor) - CGFloat(monitors - 1) / 2) * 12 }
    }

    // MARK: Monitors

    private func monitor(_ m: Desk.Monitor) -> some View {
        let shown = desk.computers.first { $0.id == m.shows }, isOn = shown != nil
        return menu { menus in
            // With one monitor, they're on its cables.
            if desk.monitors.count > 1 {
                ForEach(m.cables.filter { $0.port != nil }, id: \.computer.raw) { c in Text("\(menus.store.name(of: c.computer)): \(c.port ?? "")") }
            }
            Toggle("Switch This Monitor", isOn: Binding(get: { !m.staysPut }, set: { menus.workspace.setStaysPut(m.id, !$0) }))
            if !m.staysPut { Button("Learn Its Inputs Again") { menus.workspace.forgetInputs(m.id) } }
        } label: {
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    if let shown { ComputerIcon(os: shown.os, size: 26).frame(height: 30) }
                    Text(m.name).font(.boardSmall).foregroundStyle(Theme.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 8).fill(isOn ? Theme.dataTrack : Theme.background))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isOn ? Theme.data : Theme.surfaceRaised, lineWidth: 2))
                UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3).fill(isOn ? Theme.data : Theme.surfaceRaised)
                    .frame(width: 36, height: 5)
            }
            .opacity(m.staysPut ? 0.5 : 1).contentShape(Rectangle())
        }
        .accessibilityLabel(m.staysPut ? "\(m.name), not switched" : shown.map { "\(m.name) shows \($0.name)" } ?? m.name)
    }

    /// Something of the desk that opens a menu, unless it's in an example.
    @ViewBuilder private func menu(@ViewBuilder _ items: (Menus) -> some View, @ViewBuilder label: () -> some View) -> some View {
        if let menus {
            Menu { items(menus) } label: { label() }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        } else {
            label()
        }
    }

    private func cables(_ m: Desk.Monitor, _ index: Int, _ columns: Columns) -> some View {
        // The one in use is drawn over the others.
        let cables = m.cables.filter { $0.computer != m.shows } + m.cables.filter { $0.computer == m.shows }
        return ZStack(alignment: .topLeading) {
            ForEach(cables, id: \.computer.raw) { c in
                if let i = desk.computers.firstIndex(where: { $0.id == c.computer }) {
                    let isOn = c.computer == m.shows, end = columns.plug(i, index)
                    CableShape(start: columns.monitor(index), end: end, bend: CGFloat(14 + 12 * index))
                        .stroke(isOn ? Theme.data : Theme.secondary.opacity(0.5),
                                style: StrokeStyle(lineWidth: isOn ? 2.5 : 2, dash: c.isKnown ? [] : [4, 4]))
                    if desk.monitors.count == 1, let port = c.port {
                        Text(desk.computers.count > 2 ? port.replacingOccurrences(of: "DisplayPort", with: "DP") : port).font(.system(size: 11)).foregroundStyle(Theme.secondary).fixedSize().offset(x: end + 6, y: cableHeight - 19)
                    }
                }
            }
        }
        .frame(width: columns.width, height: cableHeight, alignment: .topLeading).accessibilityHidden(true)
    }

    private struct CableShape: Shape {
        var start: CGFloat, end: CGFloat
        let bend: CGFloat
        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { .init(start, end) }
            set { (start, end) = (newValue.first, newValue.second) }
        }

        func path(in rect: CGRect) -> Path {
            Path { p in
                let radius = min(6, abs(end - start) / 2)
                p.move(to: CGPoint(x: start, y: 0))
                p.addArc(tangent1End: CGPoint(x: start, y: bend), tangent2End: CGPoint(x: end, y: bend), radius: radius)
                p.addArc(tangent1End: CGPoint(x: end, y: bend), tangent2End: CGPoint(x: end, y: rect.maxY), radius: radius)
                p.addLine(to: CGPoint(x: end, y: rect.maxY))
            }
        }
    }

    // MARK: Computers

    @ViewBuilder private func computer(_ c: Desk.Computer) -> some View {
        let isCurrent = desk.current == c.id
        VStack(alignment: .leading, spacing: 6) {
            if c.id == .mac { title(c) } else {
                menu { menus in Button("Remove \(c.name)", role: .destructive) { menus.store.remove(c.id) } } label: { title(c) }
            }
            ForEach(desk.devices.filter { $0.place == c.id }) { d in
                device(d).matchedGeometryEffect(id: d.id, in: places)
            }
        }
        .padding(8).frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 12).fill(isCurrent ? Theme.dataTrack : .clear))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isCurrent ? Theme.data : Theme.surfaceRaised, lineWidth: 2))
        .modifier(Example(isOne: menus == nil, name: c.name, isCurrent: isCurrent) { go(c.id) })
    }

    private struct Example: ViewModifier {
        let isOne: Bool, name: String, isCurrent: Bool
        let go: () -> Void

        func body(content: Content) -> some View {
            if isOne {
                Button(action: go) { content.contentShape(RoundedRectangle(cornerRadius: 12)) }.buttonStyle(.plain)
                    .accessibilityLabel(name).accessibilityAddTraits(isCurrent ? .isSelected : [])
            } else {
                content
            }
        }
    }

    private func title(_ c: Desk.Computer) -> some View {
        let name = Text(c.name).font(.system(size: isNarrow ? 13 : 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                ComputerIcon(os: c.os, size: 17)
                if !isNarrow { name }
                Spacer(minLength: 0)
                if !c.isOn { Image(systemName: "power").font(.boardSmall).accessibilityLabel("Not connected") }
            }
            .frame(minHeight: isNarrow ? 20 : 28)
            if isNarrow { name }
        }
        .foregroundStyle(c.isOn ? Theme.ink : Theme.secondary).contentShape(Rectangle())
    }

    private var addTile: some View {
        Button { menus?.add() } label: {
            VStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 20))
                Text("Another computer").font(.board).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(Theme.data).padding(8).frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.data, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Keyboards and mice

    private func device(_ d: Desk.Device) -> some View {
        menu { menus in
            if isNarrow { Text(d.name) }
            if d.kind == .keyboard {
                Toggle("Typing on It Switches", isOn: Binding(get: { d.keysCount }, set: { menus.workspace.setKeysCount(d.id, $0) }))
            }
            Button("Forget") { menus.workspace.forget(d.id) }
        } label: {
            DeskChip(symbol: d.kind.symbol, name: isNarrow ? nil : d.name, isLearned: d.isLearned, color: Theme.control).opacity(d.isConnected ? 1 : 0.5)
        }
        .accessibilityLabel(d.isConnected ? d.name : "\(d.name), not connected")
    }
}

/// What starts a switch, and what comes along.
struct SwitchFlow: View {
    let desk: Desk

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            column { list("Switch any of these", desk.starts) }
            Image(systemName: "arrow.right").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.data)
                .frame(maxHeight: .infinity).accessibilityHidden(true)
            column {
                list("These come along", desk.comeAlong)
                if !desk.byHand.isEmpty { list("Switch these yourself", desk.byHand).padding(.top, desk.comeAlong.isEmpty ? 0 : 6) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func column(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6, content: content).frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func list(_ title: String, _ items: [Desk.Item]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.boardSmall.weight(.semibold)).foregroundStyle(Theme.secondary).accessibilityAddTraits(.isHeader)
                ForEach(items) { DeskChip(symbol: symbol($0.kind), name: $0.name, isLearned: $0.isLearned, color: Theme.rule) }
            }
        }
    }

    private func symbol(_ kind: Desk.Item.Kind) -> String {
        switch kind {
        case .device(let kind): kind.symbol
        case .typing: "keyboard.badge.ellipsis"
        case .monitor: "display"
        case .button: "hand.tap"
        }
    }
}

private struct DeskChip: View {
    let symbol: String
    /// Nil when there's only room for the icon.
    let name: String?
    let isLearned: Bool
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 18).accessibilityHidden(name != nil)
            if let name {
                Text(name).font(.boardSmall).lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(Theme.ink).padding(.horizontal, 6).padding(.vertical, 3)
        .frame(maxWidth: .infinity, minHeight: 30, alignment: name == nil ? .center : .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(color))
        .overlay { if !isLearned { RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.data, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])) } }
        .contentShape(Rectangle())
    }
}
