import SwiftUI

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
                .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity).background(Tile(isFaint: !h.isOnline || there.allSatisfy { $0.mark == .idle }))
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
                    if let since = module.history.since(of: s, on: g.host) { Text(time: Fmt.ago(since, now: now)).monospacedDigit().foregroundStyle(Theme.secondary).fixedSize() }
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
private struct Flow: Layout {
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

// MARK: Opened cards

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

/// An agent's turns in the last two hours, dim once they're over. The right end is now.
private struct TurnBars: View {
    let past: [AgentHistory.Turn]
    /// What it does now.
    let state: RuntimeSession.State
    let since: Date?
    let now: Date

    /// Where a moment lies, 0 to 1.
    private func place(_ date: Date) -> CGFloat { min(max(1 - now.timeIntervalSince(date) / AgentHistory.span, 0), 1) }

    var body: some View {
        Canvas { context, size in
            var context = context
            context.clip(to: Path(CGRect(origin: .zero, size: size)))
            func bar(_ from: Date, _ to: Date, height: CGFloat = 12, atLeast: CGFloat = 3, _ color: Color) {
                let end = place(to) * size.width
                guard end > 0 else { return }
                let start = min(place(from) * size.width, end - atLeast)
                // One that still runs goes on, so only its start is round.
                let rect = CGRect(x: start, y: (size.height - height) / 2, width: end - start + (end < size.width ? 0 : height), height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: height / 2), with: .color(color))
            }
            for t in past { if let end = t.end { bar(t.start, end, Theme.ran) } }
            let since = since ?? now
            switch state {
            case .running: bar(since, now, atLeast: 9, Theme.running)     // one that just began must be seen too
            case .background: bar(since, now, height: 4, atLeast: 9, Theme.running)
            case .needsYou: bar(since, now, atLeast: 9, Theme.attentionMark)
            case .queued, .done: break
            }
        }
        .accessibilityHidden(true)
    }
}
