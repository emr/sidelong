import SwiftUI

/// What's rarely changed, in the section's menu.
struct RuntimesMenu: View {
    @ObservedObject var module: RuntimesModule

    var body: some View {
        Toggle("Claude Projects (sends your Claude login to Anthropic)",
               isOn: Binding { module.showsClaudeProjects } set: { module.setShowsClaudeProjects($0) })
    }
}

/// The agents along the line: when each worked in the last two hours on the left, what it's doing on the right. Sessions that
/// need you aren't here until you open them: they're the yellow blocks above (`NeedsYouCards`). Details open with a tap, and
/// so does what's behind the last row: the machines, with their queues and idle agents.
struct RuntimesView: View {
    @ObservedObject var module: RuntimesModule
    @State private var open: Set<String> = []
    @State private var showsMachines = false

    private struct Row: Identifiable {
        let host: RuntimeHost, session: RuntimeSession
        var id: String { session.id }
    }

    /// Machine by machine, this Mac first. What's done comes last.
    private var rows: [Row] {
        let all = module.hosts.flatMap { h in
            h.sessions.filter { $0.state != .queued && ($0.state != .needsYou || module.isSeen($0)) }.map { Row(host: h, session: $0) }
        }
        return all.filter { $0.session.state != .done } + all.filter { $0.session.state == .done }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let rows = rows
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row($0, now: ctx.date) }
                if rows.isEmpty, module.needYou.isEmpty, !module.isLoading {
                    NowRow { Text("No agents running").foregroundStyle(Theme.secondary).frame(minHeight: 44) }
                }
                if module.machines.count > 1 || module.hosts.contains(where: { !$0.idle.isEmpty || $0.count(.queued) > 0 }) {
                    machinesRow
                    if showsMachines { machines(now: ctx.date).openedCard() }
                }
                ForEach(module.problems, id: \.self) { ProblemLine(text: $0).hidesNowLine() }
            }
        }
    }

    @ViewBuilder private func row(_ r: Row, now: Date) -> some View {
        let s = r.session
        Button { open.formSymmetricDifference([s.id]) } label: { AgentRow(session: s, host: r.host, history: module.history, now: now) }
            .buttonStyle(.plain)
        if open.contains(s.id) {
            HStack(alignment: .top, spacing: 8) {
                SessionDetails(session: s, host: r.host, now: now)
                Spacer(minLength: 0)
                if module.canOpenWindow(of: s) { OpenButton(session: s, module: module) }
            }
            .openedCard()
        }
    }

    // MARK: Machines

    private var machinesRow: some View {
        let queued = module.hosts.reduce(0) { $0 + $1.count(.queued) }, offline = module.machines.filter { !$0.isOnline }.count
        return Button { showsMachines.toggle() } label: {
            NowRow {
                HStack(spacing: 8) {
                    if offline > 0 {
                        Text("\(offline) offline")
                    } else {
                        Text(module.machines.count == 1 ? "1 machine" : "\(module.machines.count) machines")
                    }
                    CountBadge(symbol: "clock", count: queued, color: Theme.secondary, label: "queued")
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").imageScale(.small).rotationEffect(.degrees(showsMachines ? 0 : -90))
                }
                .foregroundStyle(Theme.secondary).lineLimit(1).frame(minHeight: 38)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityValue(showsMachines ? "Expanded" : "Collapsed")
    }

    private func machines(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(module.hosts) { h in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        HostIcon(host: h).frame(width: 18)
                        Text(h.shortName).fontWeight(.semibold).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(!h.isOnline ? "Offline" + (h.lastSeen.map { " \(Fmt.ago($0, now: now))" } ?? "") : h.sessions.isEmpty ? "Idle" : "")
                            .foregroundStyle(Theme.secondary)
                    }
                    ForEach(h.sessions.filter { $0.state == .queued }) { s in
                        agent(s.agent, s.title, s.since, now: now) { Image(systemName: "clock").accessibilityLabel("Queued") }
                    }
                    ForEach(h.idle) { agent($0.name, $0.title, $0.lastActive, now: now) { EmptyView() } }
                }
            }
        }
    }

    private func agent(_ name: String, _ title: String?, _ since: Date?, now: Date, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 6) {
            Text(name).lineLimit(1).layoutPriority(1)
            icon()
            if let title { Text(title).opacity(0.7).lineLimit(1) }
            Spacer(minLength: 4)
            if let since { Text(Fmt.ago(since, now: now)).monospacedDigit().fixedSize() }
        }
        .font(.boardSmall).foregroundStyle(Theme.secondary).padding(.leading, 25)
    }
}

/// One agent: its turns up to the line, then its name, how long it's been at it, and what it works on.
struct AgentRow: View {
    let session: RuntimeSession
    let host: RuntimeHost
    let history: AgentHistory
    let now: Date
    static let height: CGFloat = 62

    var body: some View {
        let s = session, since = history.start(of: s, on: host) ?? s.since
        NowRow {
            TurnBars(past: history.past(of: s, on: host), state: s.state, since: since, now: now)
        } present: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(s.agent).font(.system(size: 15, weight: .semibold)).layoutPriority(1)
                        .foregroundStyle(s.state == .done ? Theme.secondary : Theme.ink)
                    // This Mac's need no logo: you're sitting at it.
                    if !host.isCurrent { HostIcon(host: host).foregroundStyle(Theme.secondary) }
                    s.icon.font(.system(size: 11))
                    Spacer(minLength: 2)
                    if let d = history.since(of: s, on: host) { Text(Fmt.ago(d, now: now)).monospacedDigit().foregroundStyle(Theme.secondary).fixedSize() }
                }
                // A chat has no title: then what it's doing says the most.
                if let t = s.title ?? s.activity { Text(t).foregroundStyle(Theme.secondary) }
            }
            .lineLimit(1).frame(minHeight: Self.height)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine).accessibilityValue(s.stateName)
    }
}

private struct HostIcon: View {
    let host: RuntimeHost

    var body: some View {
        switch host.os {
        case .mac: SystemIcon(system: .mac, size: 13)
        case .windows: SystemIcon(system: .windows, size: 12)
        case .linux: SystemIcon(system: .linux, size: 14)
        case nil: Image(systemName: host.isCloud ? "cloud" : "desktopcomputer").imageScale(.small)
        }
    }
}

// MARK: Time

/// Where a moment of the last two hours lies on the left side, 0 to 1. The line is at 1.
private func placeOnLine(_ date: Date, now: Date) -> CGFloat {
    min(max(1 - now.timeIntervalSince(date) / AgentHistory.span, 0), 1)
}

/// An agent's turns, dim once they're over. The one that runs touches the line.
private struct TurnBars: View {
    let past: [AgentHistory.Turn]
    /// What it does now. Nil leaves that out.
    var state: RuntimeSession.State? = nil
    var since: Date? = nil
    let now: Date

    var body: some View {
        Canvas { context, size in
            var context = context
            context.clip(to: Path(CGRect(origin: .zero, size: size)))
            func bar(_ from: Date, _ to: Date, height: CGFloat = 12, atLeast: CGFloat = 3, _ color: Color) {
                let end = placeOnLine(to, now: now) * size.width
                guard end > 0 else { return }
                let start = min(placeOnLine(from, now: now) * size.width, end - atLeast)
                // One that still runs goes on behind the line, so only its start is round.
                let rect = CGRect(x: start, y: (size.height - height) / 2, width: end - start + (end < size.width ? 0 : height), height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: height / 2), with: .color(color))
            }
            for t in past { if let end = t.end { bar(t.start, end, Theme.ran) } }
            let since = since ?? now
            switch state {
            case .running: bar(since, now, atLeast: 9, Theme.running)     // one that just began must be seen too
            case .background: bar(since, now, height: 4, atLeast: 9, Theme.running)
            case .needsYou: bar(since, now, atLeast: 9, Theme.attentionMark)
            case .queued, .done, nil: break
            }
        }
        .accessibilityHidden(true)
    }
}

/// The half hours above the bars.
struct TurnTicks: View {
    var body: some View {
        TimelineView(.everyMinute) { ctx in
            NowRow {
                GeometryReader { g in
                    ForEach(Self.halfHours(before: ctx.date), id: \.self) { t in
                        Text(Self.text(t))
                            .font(.boardSmall).monospacedDigit().foregroundStyle(Theme.secondary).fixedSize()
                            .position(x: placeOnLine(t, now: ctx.date) * g.size.width, y: g.size.height / 2)
                    }
                }
            } present: { Color.clear.frame(height: 30) }
        }
        .accessibilityHidden(true)
    }

    /// As the clock next to it writes it, without AM or PM.
    static func text(_ t: Date, _ style: Date.FormatStyle = .init(date: .omitted, time: .shortened)) -> String {
        var calendar = style.calendar
        calendar.locale = style.locale
        return [calendar.amSymbol, calendar.pmSymbol].reduce(t.formatted(style)) { $0.replacingOccurrences(of: $1, with: "") }
            .trimmingCharacters(in: .whitespaces)
    }

    /// Those with room for their text on both sides.
    static func halfHours(before now: Date, in calendar: Calendar = .current) -> [Date] {
        guard let hour = calendar.dateInterval(of: .hour, for: now)?.start else { return [] }
        return (-5...1).map { hour.addingTimeInterval(Double($0) * 1800) }
            .filter { (14 * 60...106 * 60).contains(now.timeIntervalSince($0)) }
    }
}

/// Opens the window a session runs in.
private struct OpenButton: View {
    let session: RuntimeSession
    let module: RuntimesModule

    var body: some View {
        Button { Task { _ = await module.openWindow(of: session) } } label: {
            Image(systemName: "arrow.up.forward.square").font(.system(size: 17)).frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Open")
    }
}

/// What an opened session shows: what it's doing, its tool's details, and where it comes from.
private struct SessionDetails: View {
    let session: RuntimeSession
    let host: RuntimeHost
    let now: Date
    /// A card already says what it's doing.
    var isCard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !isCard, let a = session.activity { Text(a).fixedSize(horizontal: false, vertical: true) }
            if let l = session.local { AgentSessionDetails(session: l, now: now) }
            Text([host.isCurrent ? nil : host.name, session.origin, session.key].compactMap { $0 }.joined(separator: " · ")).font(.boardSmall).opacity(0.7)
        }
    }
}

/// The sessions that wait for the user, longest wait first: yellow blocks that begin when the wait did and lie across
/// the line, so they're seen from across the room. Like a notification, one opens the window its session
/// runs in and is then gone; the chevron shows the details.
struct NeedsYouCards: View {
    @ObservedObject var module: RuntimesModule
    @State private var open: Set<String> = []

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            VStack(spacing: 6) {
                ForEach(module.needYou) { card($0.session, on: $0.host, now: ctx.date) }
            }
            .padding(.bottom, 6)
        }
    }

    private func card(_ s: RuntimeSession, on host: RuntimeHost, now: Date) -> some View {
        let isOpen = open.contains(s.id)
        return Button { show(s) } label: {
            VStack(alignment: .leading, spacing: 8) {
                NowRow { headline(s, on: host, isOpen: isOpen, now: now) }
                if isOpen { SessionDetails(session: s, host: host, now: now, isCard: true).padding(.horizontal, 8) }
            }
            .foregroundStyle(Theme.attentionInk).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { block(s, on: host, isOpen: isOpen, now: now) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: isOpen ? .topTrailing : .bottomTrailing) {
            Button { open.formSymmetricDifference([s.id]) } label: {
                Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.system(size: 14, weight: .bold))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Theme.attentionInk).padding(.trailing, -4)
            .accessibilityLabel("Details").accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        }
        .opensOnFirstClick()
    }

    private func headline(_ s: RuntimeSession, on host: RuntimeHost, isOpen: Bool, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(s.agent).font(.system(size: 19, weight: .bold))
                if !host.isCurrent { HostIcon(host: host) }
                Spacer(minLength: 2)
                if let d = s.since {
                    Text(Fmt.ago(d, now: now)).font(.system(size: 15, weight: .semibold)).monospacedDigit().fixedSize()
                }
            }
            .lineLimit(1).padding(.trailing, isOpen ? 30 : 0)    // the chevron
            Text(s.activity ?? "Waiting for you").font(.system(size: 15, weight: .semibold))
                .lineLimit(isOpen ? nil : 4).fixedSize(horizontal: false, vertical: true)
            // Its system's logo tells which machine, unless there are more like it.
            if module.machines.filter({ $0.os == host.os }).count > 1, !host.isCurrent {
                Text(host.shortName).font(.boardSmall).lineLimit(1).padding(.trailing, 24)
            }
            Text(s.title ?? " ").font(.boardSmall).lineLimit(isOpen ? nil : 1).padding(.trailing, isOpen ? 0 : 24)
        }
        .multilineTextAlignment(.leading).padding(.trailing, 8)
    }

    /// Opened, it takes the whole width for the details.
    private func block(_ s: RuntimeSession, on host: RuntimeHost, isOpen: Bool, now: Date) -> some View {
        GeometryReader { g in
            let half = g.size.width / 2
            let outside: CGFloat = 8, start = isOpen ? -outside : min(placeOnLine(s.since ?? now, now: now) * half, half - 14)
            TurnBars(past: module.history.past(of: s, on: host), now: now)
                .frame(width: half - NowLine.width / 2)
            RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.attention)
                .frame(width: g.size.width + outside - start).offset(x: start)
        }
    }

    /// Without a window to go to, the details are the next best.
    private func show(_ s: RuntimeSession) {
        guard module.canOpenWindow(of: s) else { open.formSymmetricDifference([s.id]); return }
        Task { if await !module.openWindow(of: s) { open.insert(s.id) } }
    }
}

private extension View {
    /// Lets a click on the window do its work while another app is in front, instead of only activating the window.
    @ViewBuilder func opensOnFirstClick() -> some View {
        if #available(macOS 15.0, *) { allowsWindowActivationEvents(true) } else { self }
    }
}

private extension RuntimeSession {
    /// What the line doesn't show. A turn that runs is the green bar next to it.
    @ViewBuilder var icon: some View {
        switch state {
        case .needsYou: Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attentionMark)
        case .running: EmptyView()
        case .background: Image(systemName: "terminal.fill").foregroundStyle(Theme.running)
        case .queued: Image(systemName: "clock").foregroundStyle(Theme.secondary)
        case .done: Image(systemName: "checkmark").fontWeight(.bold).foregroundStyle(Theme.secondary)
        }
    }

    var stateName: String {
        switch state {
        case .needsYou: "Needs you"; case .running: "Running"; case .background: "A command is running"
        case .queued: "Queued"; case .done: "Done"
        }
    }

    /// Plain-text marker for the menu-bar dropdown, which shows only text.
    var symbolText: String {
        switch state { case .needsYou: "✋"; case .running: "●"; case .background: "⌨"; case .queued: "○"; case .done: "✓" }
    }
}

/// Menu-bar dropdown items: the active sessions, by runtime.
struct RuntimesMenuItems: View {
    @ObservedObject var module: RuntimesModule

    var body: some View {
        ForEach(module.hosts) { h in
            ForEach(h.sessions.filter { $0.state != .done }) { s in
                // A session's title says little about why it needs you; its headline does.
                let what = s.local != nil ? s.activity : s.title
                Text(AgentText.clean("\(s.symbolText) \(h.name): \(s.agent)" + (what.map { " · \($0)" } ?? ""), max: 90))
            }
        }
        if let s = module.subtitle { Text("Runtimes: \(s)") }
    }
}
