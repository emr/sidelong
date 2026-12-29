import SwiftUI

/// How a platform's agents are doing. Closed, it's a picture of them that suits the platform: the projects or bots with the
/// marks of their threads, the team on its computers, or what each session works on. Opened, there's a row for each, and with
/// another tap what's behind it.
struct PlatformCard: View {
    let status: PlatformStatus
    @ObservedObject var module: RuntimesModule
    let isOpen: Bool
    let now: Date
    /// Opens and closes it, as one of several on a card. By itself it opens as the pile scrolls.
    var toggle: (() -> Void)? = nil
    @Environment(\.lanes) private var lanes
    /// The rows that the user opened. An only one always is.
    @State private var opened: Set<String> = []
    /// The lists that show everything: the card's by the platform's id, a row's by its own.
    @State private var whole: Set<String> = []

    /// Tiles lie this far inside the card.
    static let inset: CGFloat = 10, tileRadius = Theme.Radius.dock - inset

    private typealias Group = PlatformStatus.Group
    private typealias Item = PlatformStatus.Item

    private var isTool: Bool { if case .tool = status.platform { true } else { false } }
    private var isChat: Bool { status.platform == .orca }
    /// The only session of a tool needs no line of its own for the project.
    private var single: Group? { isTool && !isOpen && status.groups.count == 1 ? status.groups[0] : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Four counts and a long name are too much for the side panel.
            let line = ViewThatFits(in: .horizontal) { head(18); head(15) }.padding(.horizontal, 18 - Self.inset)
            if let toggle {
                // As high as its row on the card, but not over what's below it when it's open.
                let below: CGFloat = isOpen ? 10 : 14
                Button(action: toggle) { line.padding(.top, 13).padding(.bottom, below).contentShape(Rectangle()) }
                    .buttonStyle(.plain).opensOnFirstClick().accessibilityHint(isOpen ? "Close" : "Open").padding(.top, -13).padding(.bottom, -below)
            } else {
                line
            }
            if isOpen { rows } else if status.kind != .idle { glance }
        }
        .onChange(of: status.groups.map(\.id)) { old, new in
            // The only one was open, and stays so when there are more.
            if old.count == 1, new.count > 1 { opened.insert(old[0]) }
        }
        .padding(.horizontal, Self.inset).padding(.top, 13).padding(.bottom, isOpen || status.kind != .idle && !isTool ? Self.inset : 14)
    }

    private func head(_ size: CGFloat) -> some View {
        HStack(spacing: 8) {
            PlatformLogo(platform: status.platform, size: 22)
            Text(status.platform.name).font(.system(size: 18, weight: .semibold))
            if let single {
                Text(single.name).font(.system(size: 15)).foregroundStyle(Theme.secondary)
                MachineName(host: single.host, module: module).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 4)
            if status.kind == .idle, status.count(.queued) == 0 {
                Text(time: ago(status.groups.map(\.lastActive).max())).font(.system(size: 15)).monospacedDigit().foregroundStyle(Theme.secondary)
            }
            if let single { if single.mark != .idle { MarkIcon(mark: single.mark, size: size) } } else { MarkCounts(of: status, size: size) }
        }
        .lineLimit(1).frame(minHeight: 24)
    }

    @ViewBuilder private var glance: some View {
        switch status.platform {
        case .claudeProjects, .orca, .chatGPT: GroupTiles(groups: status.groups, isChat: isChat)
        case .multica: TeamTiles(groups: status.groups, module: module)
        case .tool:
            ZStack {
                if let single {
                    HStack(spacing: 8) {
                        Text(single.items[0].session.title ?? single.items[0].session.activity ?? "")
                        Spacer(minLength: 0)
                        Text(time: ago(module.history.since(of: single.items[0].session, on: single.host))).monospacedDigit().fixedSize()
                    }
                    .font(.system(size: 14)).lineLimit(1).foregroundStyle(Theme.secondary)
                } else {
                    SessionLines(groups: status.groups.filter { $0.mark != .idle }, module: module, now: now)
                }
            }
            .padding(.horizontal, 18 - Self.inset)
        }
    }

    // MARK: Opened

    private var rows: some View {
        let quiet = status.groups.filter { $0.mark == .idle && now.timeIntervalSince($0.lastActive) >= PlatformStatus.lately }
        let shown = cut(status.groups, to: max(status.groups.count - quiet.count, 4), in: status.id)
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(shown) { row($0) }
            more(status.groups.count - shown.count, in: status.id)
        }
    }

    /// The list without its last ones, until the user wants to see it whole.
    private func cut<T>(_ list: [T], to most: Int, in id: String) -> [T] { whole.contains(id) ? list : list.shortened(to: most) }

    @ViewBuilder private func more(_ count: Int, in id: String) -> some View {
        if count > 0 { MoreButton(count: count) { whole.insert(id) } }
    }

    private var isOnly: Bool { status.groups.count == 1 }
    private func isOpened(_ g: Group) -> Bool { isOnly || opened.contains(g.id) }
    private func toggle(_ id: String) { withAnimation(.snappy) { opened.formSymmetricDifference([id]) } }

    private func row(_ g: Group) -> some View {
        let isOpened = isOpened(g), isIdle = g.mark == .idle, hasList = status.platform == .claudeProjects || g.items.count > 1
        return VStack(alignment: .leading, spacing: 0) {
            Button { toggle(g.id) } label: {
                HStack(spacing: 10) {
                    icon(g)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text(g.name).font(.system(size: 16, weight: .semibold)).layoutPriority(1)
                            MachineName(host: g.host, module: module, isAlways: status.platform == .multica).foregroundStyle(Theme.secondary)
                            if status.platform != .multica, !isOpened, let title = g.only?.session.title { Text(title).font(.system(size: 14)).foregroundStyle(Theme.secondary) }
                        }
                        if status.platform == .multica, !isOpened, let line = work(of: g) { line.font(.system(size: 14)).foregroundStyle(Theme.secondary) }
                        if isTool, !isIdle { SessionBars(item: g.items[0], host: g.host, module: module, now: now).padding(.top, 3) }
                    }
                    Spacer(minLength: 0)
                    if isOpened, hasList {
                        if !isOnly { Image(systemName: "chevron.up").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.secondary) }
                    } else {
                        if status.platform != .multica, !isTool { MarkCounts(of: g, isChat: isChat, size: 20) }
                        if g.mark == .queued { MarkCounts(of: g, size: 16).foregroundStyle(Theme.secondary) }
                        else { Text(time: ago(module.history.since(of: g.items[0].session, on: g.host) ?? g.lastActive)).font(.system(size: 14)).monospacedDigit().foregroundStyle(Theme.secondary).fixedSize() }
                    }
                }
                .lineLimit(1).foregroundStyle(isIdle ? Theme.secondary : Theme.ink)
                .padding(.vertical, 7).frame(minHeight: isIdle ? 46 : 52).contentShape(Rectangle())
            }
            .buttonStyle(.plain).opensOnFirstClick().allowsHitTesting(!isOnly).accessibilityHint(isOnly ? "" : isOpened ? "Close" : "Open")
            if isOpened { opened(g).padding(.bottom, hasList ? 4 : 12) }
        }
        .padding(.horizontal, 18 - Self.inset)
        // Sessions are lines, and only the one that's opened is a tile.
        .background { if !isTool || isOpened { Tile(isFaint: isIdle || status.kind == .idle, isOpen: isOpened && !hasList) } }
    }

    /// The issues an agent works on. A single one also has its title.
    private func work(of g: Group) -> Text? {
        let live = g.items.filter { $0.mark != .idle }.map(\.session), keys = live.compactMap(\.key).joined(separator: "  ")
        let title = live.count == 1 ? live[0].title : nil
        guard !keys.isEmpty || title != nil else { return nil }
        return Text(keys).fontWeight(.semibold) + Text(keys.isEmpty ? "" : "  ") + Text(title ?? "")
    }

    @ViewBuilder private func icon(_ g: Group) -> some View {
        if isTool { MarkIcon(mark: g.mark, size: 20).frame(width: 24) }
        else if status.platform == .multica { Avatar(group: g).padding(.trailing, 2) }
        else { GroupIcon(group: g, size: 28).frame(width: 34) }
    }

    @ViewBuilder private func opened(_ g: Group) -> some View {
        // All that goes on, and of the rest as many as make it six.
        let shown = cut(g.items, to: max(g.items.filter { $0.mark != .idle }.count, 6), in: g.id), rest = g.items.count - shown.count
        if status.platform == .claudeProjects {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { thread($0, g) }
                more(rest, in: g.id)
                // What threads did that are over by now.
                if rest == 0 {
                    EarlierWork(lane: lane(of: g.items[0], g), now: now, isLastTold: false, besides: Set(g.items.compactMap(\.session.title))).padding(.vertical, 10)
                }
            }
        } else if g.items.count == 1 {
            details(g.items[0], g)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { i in
                    let isOpened = opened.contains(i.id)
                    VStack(alignment: .leading, spacing: 0) {
                        Button { toggle(i.id) } label: { line(i, g, lines: isOpened ? nil : 1) }.buttonStyle(.plain).opensOnFirstClick()
                        if isOpened { details(i, g).padding(.bottom, 12) }
                    }
                    .background { if isOpened { Tile(isFaint: status.kind == .idle, isOpen: true).padding(.horizontal, -6) } }
                }
                more(rest, in: g.id)
            }
        }
    }

    /// A thread opens in Claude right away, where all of it is.
    private func thread(_ i: Item, _ g: Group) -> some View {
        Button { Task { _ = await module.openWindow(of: i.session) } } label: { line(i, g, lines: 2, isLink: true) }
            .buttonStyle(.plain).opensOnFirstClick().disabled(!module.canOpenWindow(of: i.session))
    }

    /// `lines`: how many its title may take.
    private func line(_ i: Item, _ g: Group, lines: Int?, isLink: Bool = false) -> some View {
        let s = i.session
        return HStack(spacing: 10) {
            MarkIcon(mark: i.mark, steps: s.steps, isChat: isChat, size: 20).frame(width: 34)
            title(s).font(.system(size: 15)).lineLimit(lines).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, lines == 1 ? 0 : 7)
            Spacer(minLength: 0)
            if i.mark == .running, let steps = s.steps { Text("\(steps.done)/\(steps.total)").foregroundStyle(Theme.secondary) }
            Text(time: ago(module.history.since(of: s, on: g.host))).foregroundStyle(Theme.secondary).fixedSize()
            if isLink { Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.secondary).accessibilityHidden(true) }
        }
        .font(.system(size: 14)).monospacedDigit().lineLimit(1).foregroundStyle(i.mark == .idle ? Theme.secondary : Theme.ink)
        .frame(minHeight: 44).contentShape(Rectangle())
    }

    private func details(_ i: Item, _ g: Group) -> some View {
        let s = i.session
        return VStack(alignment: .leading, spacing: 12) {
            // One of several has it in its line.
            if g.items.count == 1, s.title != nil {
                title(s).font(.system(size: 16, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            }
            SessionDetails(session: s, host: g.host, now: now)
            if module.canOpenWindow(of: s) {
                Button("Open") { Task { _ = await module.openWindow(of: s) } }.buttonStyle(CardButtonStyle()).opensOnFirstClick()
            }
            // An agent's history is that of all its runs. Of one that's over, it may be all there is to tell.
            if i.id == g.items[0].id || status.platform != .multica {
                EarlierWork(lane: lane(of: i, g), now: now, isLastTold: s.state != .done || s.activity != nil)
            }
        }
        .font(.system(size: 14))
    }

    private func title(_ s: RuntimeSession) -> Text { Text(s.key.map { "\($0)  " } ?? "").fontWeight(.semibold) + Text(s.title ?? s.agent) }

    private func lane(of i: Item, _ g: Group) -> WorkLane? { lanes[module.laneId(i.session, on: g.host)] }

    private func ago(_ date: Date?) -> String { date.map { $0 == .distantPast ? "" : Fmt.ago($0, now: now) } ?? "" }
}
