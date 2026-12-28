import SwiftUI

/// The logo of what runs agents. Multica and Orca have their Mac app's icon.
struct PlatformLogo: View {
    let platform: AgentPlatform
    let size: CGFloat

    var body: some View {
        ZStack {
            switch platform {
            case .claudeProjects: logo(ToolLogo.claude, "cloud.fill")
            case .multica: icon(Self.multica, "person.2.fill")
            case .orca: icon(Self.orca, "bubble.left.and.bubble.right.fill")
            case .chatGPT: logo(ToolLogo.chatGPT, "bubble.left.fill")
            case .tool(let tool): ToolLogo(tool: tool, size: size)
            }
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }

    @ViewBuilder private func logo(_ image: NSImage?, _ symbol: String) -> some View {
        if let image { Image(nsImage: image).resizable().scaledToFit() } else { Image(systemName: symbol).font(.system(size: size * 0.75)) }
    }

    /// Icons of apps have a margin.
    private func icon(_ image: NSImage?, _ symbol: String) -> some View { logo(image, symbol).padding(image == nil ? 0 : -size * 0.12) }

    private static let multica = appIcon(SessionWindow.multicaApp), orca = appIcon(SessionWindow.orcaApp)

    private static func appIcon(_ id: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }
}

extension PlatformStatus.Mark {
    var symbol: String {
        switch self {
        case .needsYou, .seen: "hand.raised.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .running, .background, .idle: "circle.fill"
        case .finished: "checkmark"
        case .queued: "clock"
        }
    }

    /// Of a chat. The others have the same mark as everywhere.
    var bubble: String? {
        switch self {
        case .needsYou, .seen, .failed, .background, .queued: nil
        case .running: "ellipsis.bubble.fill"
        case .finished: "checkmark.bubble.fill"
        case .idle: "bubble.left"
        }
    }

    var color: Color {
        switch self {
        case .needsYou: Theme.attention
        case .seen: Theme.attentionMark
        case .failed: Theme.warning
        case .running, .background: Theme.running
        case .finished: Theme.finished
        case .queued: Theme.secondary
        case .idle: Theme.ran
        }
    }

    /// Of text on `color`.
    var ink: Color {
        switch self {
        case .needsYou: Theme.attentionInk
        case .running, .background: Theme.runningInk
        case .seen, .failed, .finished: Theme.background
        case .queued, .idle: Theme.secondary
        }
    }

    /// For VoiceOver.
    var name: String {
        switch self {
        case .needsYou: "waiting for you"
        case .seen: "waiting for you, seen"
        case .failed: "failed"
        case .running: "working"
        case .background: "running a command"
        case .finished: "finished"
        case .queued: "queued"
        case .idle: "idle"
        }
    }

    /// For the menu bar's dropdown, which shows only text.
    var text: String {
        switch self { case .needsYou, .seen: "✋"; case .failed: "⚠"; case .running: "●"; case .background: "⌨"; case .queued: "○"; case .finished, .idle: "✓" }
    }
}

/// What a session does, as a mark that can be told by its shape too. One that works through a checklist has a ring that fills up.
struct MarkIcon: View {
    let mark: PlatformStatus.Mark
    var steps: RuntimeSession.Steps? = nil
    var isChat = false
    let size: CGFloat

    var body: some View {
        ZStack {
            if isChat, let bubble = mark.bubble {
                Image(systemName: bubble).font(.system(size: size * 0.95)).foregroundStyle(mark.color).fixedSize()
            } else {
                drawing
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mark.name + (steps.map { mark == .running ? ", \($0.done) of \($0.total) steps" : "" } ?? ""))
    }

    @ViewBuilder private var drawing: some View {
        switch mark {
        case .needsYou, .seen:
            let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous), isNew = mark == .needsYou
            if isNew { shape.fill(mark.color) }
            shape.strokeBorder(Theme.attentionMark, lineWidth: isNew ? 1 : 1.5)
            Image(systemName: mark.symbol).font(.system(size: size * 0.6)).foregroundStyle(isNew ? mark.ink : mark.color)
        case .running:
            if let steps {
                let line = size * 0.15, ring = Circle().inset(by: line / 2)
                ring.stroke(mark.color.opacity(0.28), lineWidth: line)
                ring.trim(from: 0, to: CGFloat(steps.done) / CGFloat(max(steps.total, 1))).stroke(mark.color, lineWidth: line).rotationEffect(.degrees(-90))
                Circle().fill(mark.color).frame(width: size * 0.47, height: size * 0.47)
            } else {
                Circle().fill(mark.color).frame(width: size * 0.8, height: size * 0.8)
            }
        case .background: Circle().inset(by: size * 0.1).strokeBorder(mark.color, lineWidth: size * 0.15)
        case .idle: Circle().fill(mark.color).frame(width: 7, height: 7)
        case .failed, .queued: Image(systemName: mark.symbol).font(.system(size: size * 0.85, weight: .semibold)).foregroundStyle(mark.color).fixedSize()
        case .finished: Image(systemName: mark.symbol).font(.system(size: size * 0.85, weight: .heavy)).foregroundStyle(mark.color).fixedSize()
        }
    }
}

/// How many there are of each mark, the most urgent first: a number only where there are several, unless it's a total.
struct MarkCounts: View {
    let count: (PlatformStatus.Mark) -> Int
    var steps: RuntimeSession.Steps? = nil
    var isChat = false
    var isTotal = false
    let size: CGFloat

    init(of group: PlatformStatus.Group, isChat: Bool = false, size: CGFloat) {
        (count, steps, self.isChat, self.size) = (group.count, group.steps, isChat, size)
    }

    init(of platform: PlatformStatus, size: CGFloat) { (count, isTotal, self.size) = (platform.count, true, size) }

    var body: some View {
        // The queue is worth a total only if nothing else goes on.
        let all = PlatformStatus.Mark.allCases.filter { $0 != .idle && count($0) > 0 }
        let marks = isTotal && all.count > 1 ? all.filter { $0 != .queued } : all
        HStack(spacing: size * (isTotal ? 0.6 : 0.35)) {
            ForEach(marks, id: \.self) { m in
                let n = count(m)
                HStack(spacing: size * 0.22) {
                    MarkIcon(mark: m, steps: m == .running ? steps : nil, isChat: isChat, size: size)
                    if n > 1 || isTotal { Text("\(n)").font(.system(size: isTotal ? size + 1 : size * 0.8, weight: .bold)).monospacedDigit() }
                }
                .accessibilityElement(children: .ignore).accessibilityLabel("\(n) \(m.name)")
            }
            if marks.isEmpty, !isTotal { MarkIcon(mark: .idle, isChat: isChat, size: size) }
        }
        .fixedSize()
    }
}

/// What a part of a card lies on. Where nothing goes on it has an outline, and is filled only while it's open.
struct Tile: View {
    var isFaint = false
    var isOpen = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PlatformCard.tileRadius, style: .continuous)
        ZStack {
            if isOpen { shape.fill(Theme.openTile) } else if !isFaint { shape.fill(Theme.tile) }
            if isFaint { shape.strokeBorder(Theme.control, lineWidth: 1) }
        }
    }
}

/// The name of a computer other than this Mac. Its system's logo tells which one, unless there are more like it. Claude
/// Projects are always in the cloud, so they don't say it.
struct MachineName: View {
    let host: RuntimeHost
    @ObservedObject var module: RuntimesModule
    /// Also this Mac's.
    var isAlways = false

    var body: some View {
        if isAlways || !host.isCurrent, host.id != ClaudeCloud.hostId {
            HostIcon(host: host)
            if !host.isCloud, module.machines.filter({ $0.os == host.os }).count > 1 { Text(host.shortName).font(.system(size: 13)).lineLimit(1) }
        }
    }
}

/// A project's icon or its first letter, or one of Orca's bots or worktrees.
struct GroupIcon: View {
    let group: PlatformStatus.Group
    let size: CGFloat

    var body: some View {
        ZStack {
            if let emoji = group.emoji {
                Text(emoji).font(.system(size: size * 0.8)).fixedSize()
            } else if group.items[0].session.isBot {
                Robot(size: size)
            } else {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(Theme.control)
                if group.items[0].session.platform == .orca {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: size * 0.5, weight: .semibold))
                } else {
                    Text(group.name.prefix(1).uppercased()).font(.system(size: size * 0.55, weight: .bold))
                }
            }
        }
        .frame(width: size, height: size).opacity(group.mark == .idle ? 0.5 : 1).accessibilityHidden(true)
    }
}

private struct Robot: View {
    let size: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Circle().frame(width: size * 0.16, height: size * 0.16)
            Rectangle().frame(width: size * 0.07, height: size * 0.1)
            HStack(spacing: size * 0.05) {
                Capsule().frame(width: size * 0.07, height: size * 0.24)
                RoundedRectangle(cornerRadius: size * 0.17, style: .continuous).frame(width: size * 0.7, height: size * 0.54)
                    .overlay { HStack(spacing: size * 0.15) { eye; eye } }
                Capsule().frame(width: size * 0.07, height: size * 0.24)
            }
        }
        .foregroundStyle(Theme.secondary).frame(width: size, height: size)
    }

    private var eye: some View { Capsule().fill(Theme.background).frame(width: size * 0.11, height: size * 0.2) }
}

/// An agent of a Multica team, in the color of what it does. On its lower edge is what else there is to say.
struct Avatar: View {
    let group: PlatformStatus.Group
    var size: CGFloat = 38

    var body: some View {
        let mark = group.mark, isIdle = mark == .idle || mark == .queued, runs = group.count(.running)
        let badge: String? = switch mark { case .needsYou, .seen, .failed, .finished: mark.symbol; default: nil }
        ZStack {
            if isIdle {
                Circle().strokeBorder(Theme.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: group.host.isOnline ? [] : [3, 3]))
            } else {
                Circle().fill(mark.color)
            }
            Text(Self.initials(group.name)).font(.system(size: size * 0.36, weight: .bold, design: .rounded)).foregroundStyle(mark.ink)
            if badge != nil || runs > 1 { Circle().frame(width: size * 0.5).position(x: size * 0.89, y: size * 0.89).blendMode(.destinationOut) }
        }
        .frame(width: size, height: size).compositingGroup()
        .overlay {
            ZStack {
                if let badge {
                    Image(systemName: badge).font(.system(size: size * 0.24, weight: .black)).foregroundStyle(mark == .needsYou ? Theme.attentionMark : mark.color)
                } else if runs > 1 {
                    Text("\(runs)").font(.system(size: size * 0.32, weight: .heavy)).monospacedDigit().foregroundStyle(Theme.ink)
                }
            }
            .position(x: size * 0.89, y: size * 0.89)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("\(group.name), \(mark.name)")
    }

    /// "Docs writer" is "DW", "Reviewer" is "Re".
    static func initials(_ name: String) -> String {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        if words.count > 1 { return words.prefix(2).compactMap(\.first).map { $0.uppercased() }.joined() }
        return words.first.map { $0.prefix(1).uppercased() + $0.dropFirst().prefix(1) } ?? String(name.prefix(1))
    }
}

/// When a session worked in the last two hours. Its right end is now.
struct SessionBars: View {
    let item: PlatformStatus.Item
    let host: RuntimeHost
    @ObservedObject var module: RuntimesModule
    let now: Date

    var body: some View {
        let s = item.session
        TurnBars(past: module.history.past(of: s, on: host), state: s.state, since: module.history.start(of: s, on: host) ?? s.since, now: now)
            .frame(height: 10).background(Capsule().fill(Theme.control)).clipShape(Capsule())
    }
}

// MARK: Closed cards

/// Each project or bot with how its threads or chats are doing, two in a line.
struct GroupTiles: View {
    let groups: [PlatformStatus.Group]
    var isChat = false

    var body: some View {
        // Those that do nothing go first when there are many.
        let all = Array(groups.prefix(max(groups.filter { $0.mark != .idle }.count, 4))), shown = all.count > 6 ? all.mostUrgent(5) : all
        let height: CGFloat = shown.count > 4 ? 32 : 40
        Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(Array(stride(from: 0, to: shown.count, by: 2)), id: \.self) { i in
                GridRow {
                    tile(shown[i], height).gridCellColumns(shown.count == 1 ? 2 : 1)
                    if i + 1 < shown.count {
                        tile(shown[i + 1], height)
                    } else if all.count > shown.count {
                        Text("+\(all.count - shown.count)").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: height, maxHeight: .infinity).background(Tile(isFaint: true))
                    } else if shown.count > 1 {
                        Color.clear.frame(height: 1)
                    }
                }
            }
        }
        // As tall as they need to be, and both tiles of a line alike.
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ g: PlatformStatus.Group, _ height: CGFloat) -> some View {
        let icon = GroupIcon(group: g, size: 22)
        // The name needs some room too.
        let name = Text(g.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
            .frame(minWidth: 0, idealWidth: 62, maxWidth: .infinity, alignment: .leading)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) { icon; name; MarkCounts(of: g, isChat: isChat, size: 18) }
            HStack(spacing: 7) { icon; name; MarkCounts(of: g, isChat: isChat, size: 15) }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) { icon; name }
                MarkCounts(of: g, isChat: isChat, size: 18)
            }
            .padding(.vertical, 8)
        }
        .foregroundStyle(g.mark == .idle ? Theme.secondary : Theme.ink)
        .padding(.leading, 9).padding(.trailing, 10).frame(maxWidth: .infinity, minHeight: height, maxHeight: .infinity).background(Tile(isFaint: g.mark == .idle))
    }
}

/// The team, on the computers it works on.
struct TeamTiles: View {
    let groups: [PlatformStatus.Group]
    @ObservedObject var module: RuntimesModule

    var body: some View {
        // More agents than fit in a line are a number.
        let shown = Set((groups.count > 8 ? groups.mostUrgent(7) : groups).map(\.id))
        Flow(spacing: 6, isFilled: true) {
            ForEach(module.hosts.filter { h in groups.contains { $0.host.id == h.id } }) { h in
                let there = groups.filter { $0.host.id == h.id }, avatars = there.filter { shown.contains($0.id) }
                VStack(spacing: 7) {
                    Flow(spacing: 5) {
                        ForEach(avatars) { g in
                            HStack(spacing: 5) {
                                Avatar(group: g)
                                if g.mark == .queued { MarkCounts(of: g, size: 16).foregroundStyle(Theme.secondary) }
                            }
                        }
                        if avatars.count < there.count {
                            Text("+\(there.count - avatars.count)").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.secondary).frame(minWidth: 26, minHeight: 38)
                        }
                    }
                    HStack(spacing: 5) { MachineName(host: h, module: module, isAlways: true) }.foregroundStyle(Theme.secondary).frame(height: 15)
                }
                .padding(8).frame(maxWidth: .infinity).background(Tile(isFaint: !h.isOnline || there.allSatisfy { $0.mark == .idle }))
            }
        }
    }
}

/// Each session's project, and what it works on, which tells those in the same project apart.
struct SessionLines: View {
    let groups: [PlatformStatus.Group]
    @ObservedObject var module: RuntimesModule
    let now: Date
    private static let most = 4

    var body: some View {
        // One more takes no more room than their number.
        let shown = groups.count > Self.most + 1 ? groups.mostUrgent(Self.most) : groups
        VStack(alignment: .leading, spacing: 4) {
            ForEach(shown) { g in
                let s = g.items[0].session
                HStack(spacing: 8) {
                    MarkIcon(mark: g.mark, size: 18).frame(width: 22)
                    Text(g.name).font(.system(size: 14, weight: .semibold)).layoutPriority(1)
                    MachineName(host: g.host, module: module).foregroundStyle(Theme.secondary)
                    Text(s.title ?? s.activity ?? "").foregroundStyle(Theme.secondary)
                    Spacer(minLength: 0)
                    if let since = module.history.since(of: s, on: g.host) { Text(Fmt.ago(since, now: now)).monospacedDigit().foregroundStyle(Theme.secondary).fixedSize() }
                }
                .font(.system(size: 14)).lineLimit(1).frame(height: 22)
            }
            if shown.count < groups.count { MoreCount(count: groups.count - shown.count) }
        }
    }
}

/// How many more lines there are on the opened card.
struct MoreCount: View {
    let count: Int
    var body: some View { Text("+\(count)").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.secondary).padding(.leading, 30).accessibilityLabel("\(count) more") }
}

/// Lays views next to each other, and goes on below when a line is full.
struct Flow: Layout {
    var spacing: CGFloat = 8
    /// The views of a line share what's left of it.
    var isFilled = false

    private struct Line { var views: [(view: LayoutSubview, width: CGFloat)] = [], width: CGFloat = 0, height: CGFloat = 0 }

    private func lines(_ subviews: Subviews, _ available: CGFloat) -> [Line] {
        var lines: [Line] = []
        for view in subviews {
            let width = min(view.sizeThatFits(.unspecified).width, available)
            if let last = lines.last, last.width + spacing + width <= available {
                lines[lines.count - 1].width += spacing + width
            } else {
                lines.append(Line(width: width))
            }
            lines[lines.count - 1].views.append((view, width))
        }
        for i in lines.indices {
            if isFilled, available.isFinite {
                let more = max(available - lines[i].width, 0) / CGFloat(lines[i].views.count)
                for j in lines[i].views.indices { lines[i].views[j].width += more }
                lines[i].width = available
            }
            lines[i].height = lines[i].views.map { $0.view.sizeThatFits(ProposedViewSize(width: $0.width, height: nil)).height }.max() ?? 0
        }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(subviews, proposal.width ?? .infinity)
        return CGSize(width: lines.map(\.width).max() ?? 0, height: lines.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(lines.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, bounds.width) {
            var x = bounds.minX
            for (view, width) in line.views {
                view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: width, height: line.height))
                x += width + spacing
            }
            y += line.height + spacing
        }
    }
}
