import SwiftUI

/// Header: a loading spinner, and what's rarely changed in a menu.
struct RuntimesHeader: View {
    @ObservedObject var module: RuntimesModule

    var body: some View {
        HStack(spacing: 10) {
            if module.isLoading { ProgressView().controlSize(.small) }
            MoreMenu {
                Toggle("Claude Projects (sends your Claude login to Anthropic)",
                       isOn: Binding { module.showsClaudeProjects } set: { module.setShowsClaudeProjects($0) })
            }
        }
    }
}

/// Which agents work where, one line per session, grouped by the account and machine they run in. Sessions that need you
/// aren't here until you open them: they're the cards at the top of the window (`NeedsYouCards`). Everything else (activity, queue, idle
/// agents) opens with a tap.
struct RuntimesView: View {
    @ObservedObject var module: RuntimesModule
    @State private var openHosts: Set<String> = []
    @State private var openSessions: Set<String> = []

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            VStack(alignment: .leading, spacing: 8) {
                if module.hosts.isEmpty && !module.isLoading {
                    Text("No agents running").foregroundStyle(Theme.secondary)
                }
                // Runtimes with nothing going on come last. Queued work, which is found later than the rest, doesn't move one.
                ForEach(module.hosts.filter(\.isBusy)) { host($0, now: ctx.date) }
                ForEach(module.hosts.filter { !$0.isBusy }) { host($0, now: ctx.date) }
                ForEach(module.problems, id: \.self) { ProblemLine(text: $0) }
            }
            .font(.board).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The runtime's name and what isn't listed below it, then a line per session.
    private func host(_ h: RuntimeHost, now: Date) -> some View {
        let open = openHosts.contains(h.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button { openHosts.formSymmetricDifference([h.id]) } label: {
                HStack(spacing: 7) {
                    icon(h).frame(width: 18)
                    Text(h.shortName).lineLimit(1)
                    Spacer(minLength: 4)
                    CountBadge(symbol: "hand.raised.fill", count: h.sessions.filter { $0.state == .needsYou && !module.isSeen($0) }.count, color: Theme.attention, label: "need you")
                    CountBadge(symbol: "clock", count: h.count(.queued), color: Theme.secondary, label: "queued")
                    if !h.isOnline {
                        Text("Offline" + (h.lastSeen.map { " \(Fmt.ago($0, now: now))" } ?? ""))
                    } else if h.sessions.isEmpty {
                        Text("Idle")
                    }
                }
                .foregroundStyle(Theme.secondary).frame(minHeight: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ForEach(h.sessions.filter { ($0.state != .needsYou || module.isSeen($0)) && (open || $0.state != .queued) }) {
                session($0, now: now)
            }
            if open { idleAgents(h, now: now).padding(.leading, 25).padding(.vertical, 4) }
        }
    }

    @ViewBuilder private func icon(_ h: RuntimeHost) -> some View {
        switch h.os {
        case .mac: SystemIcon(system: .mac, size: 14)
        case .windows: SystemIcon(system: .windows, size: 13)
        case .linux: SystemIcon(system: .linux, size: 15)
        case nil: Image(systemName: h.isCloud ? "cloud" : "desktopcomputer")
        }
    }

    private func idleAgents(_ h: RuntimeHost, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(h.idle) { a in
                HStack {
                    Text(a.name).lineLimit(1).layoutPriority(1)
                    if let t = a.title { Text(t).opacity(0.7).lineLimit(1) }
                    Spacer(minLength: 4)
                    if let d = a.lastActive { Text(Fmt.ago(d, now: now)).monospacedDigit() }
                }
            }
            if h.idle.isEmpty && h.sessions.isEmpty { Text("No agents") }
        }
        .font(.boardSmall).foregroundStyle(Theme.secondary)
    }

    private func session(_ s: RuntimeSession, now: Date) -> some View {
        let open = openSessions.contains(s.id)
        return Button { openSessions.formSymmetricDifference([s.id]) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    s.icon.frame(width: 18)
                    Text(s.agent).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                    // A chat has no title: what it's doing says more than "Chat".
                    if let t = s.title ?? (open ? nil : s.activity) {
                        Text(t).foregroundStyle(Theme.secondary).lineLimit(open ? nil : 1)
                    }
                    Spacer(minLength: 4)
                    if let d = s.since {
                        Text(Fmt.ago(d, now: now)).monospacedDigit().foregroundStyle(Theme.secondary).fixedSize()
                    }
                }
                if open { SessionDetails(session: s, now: now).padding(.leading, 25) }
            }
            .padding(.vertical, open ? 9 : 0)
            .frame(maxWidth: .infinity, minHeight: 37, alignment: .leading)
            .ruleAbove().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomTrailing) { if open, module.canOpenWindow(of: s) { OpenButton(session: s, module: module) } }
    }
}

/// Opens the window a session runs in. It lies over the session's own button, because a button can't hold another.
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
    let now: Date
    /// A card already says what it's doing.
    var isCard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !isCard, let a = session.activity { Text(a).fixedSize(horizontal: false, vertical: true) }
            if let l = session.local { AgentSessionDetails(session: l, now: now) }
            Text([session.origin, session.key].compactMap { $0 }.joined(separator: " · ")).font(.boardSmall).opacity(0.7)
        }
    }
}

/// The sessions that wait for the user, longest wait first: large and yellow, so they're seen from across the room. Like a
/// notification, a card opens the window its session runs in and is then gone; the chevron shows the details.
struct NeedsYouCards: View {
    @ObservedObject var module: RuntimesModule
    @State private var open: Set<String> = []

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            VStack(spacing: 8) {
                ForEach(module.needYou) { card($0.session, on: $0.host, now: ctx.date) }
            }
        }
    }

    private func card(_ s: RuntimeSession, on host: RuntimeHost, now: Date) -> some View {
        let isOpen = open.contains(s.id)
        return Button { show(s) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(s.agent).font(.system(size: 19, weight: .bold)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let d = s.since {
                        Text(Fmt.ago(d, now: now)).font(.system(size: 15, weight: .semibold)).monospacedDigit().fixedSize()
                    }
                }
                Text(s.activity ?? "Waiting for you").font(.system(size: 15, weight: .semibold))
                    .lineLimit(isOpen ? nil : 2).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let t = s.title { Text(t).lineLimit(isOpen ? nil : 1) }
                    Spacer(minLength: 4)
                    // This Mac's need no name: you're sitting at it.
                    Text(host.isCurrent ? s.origin : host.name).lineLimit(1).layoutPriority(1)
                }
                .font(.boardSmall).opacity(0.75)
                if isOpen { SessionDetails(session: s, now: now, isCard: true).padding(.top, 6) }
            }
            .foregroundStyle(Theme.attentionInk)
            .padding(.leading, 15).padding(.trailing, 44).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.attention)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            Button { open.formSymmetricDifference([s.id]) } label: {
                Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.system(size: 14, weight: .bold))
                    .frame(width: 44).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Theme.attentionInk).accessibilityLabel("Details")
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        }
        .opensOnFirstClick()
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

extension RuntimeSession {
    @ViewBuilder var icon: some View {
        switch state {
        case .needsYou: Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention)
        case .running: Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(Theme.running)
            .offset(y: -1.5)   // centers it on the text
        case .background: Image(systemName: "terminal.fill").font(.system(size: 10)).foregroundStyle(Theme.running)
        case .queued: Image(systemName: "clock").foregroundStyle(Theme.secondary)
        case .done: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.secondary)
        }
    }

    /// Plain-text marker for the menu-bar dropdown, which shows only text.
    var symbolText: String {
        switch state { case .needsYou: "✋"; case .running: "●"; case .background: "⌨"; case .queued: "○"; case .done: "✓" }
    }
}

/// The top bar's count of agents.
struct RuntimesStatus: View {
    @ObservedObject var module: RuntimesModule

    var body: some View {
        let waiting = module.needYou.count, running = module.count(.running)
        HStack(spacing: 10) {
            if waiting > 0 { Text("\(waiting) need\(waiting == 1 ? "s" : "") you").fontWeight(.bold) }
            if running > 0 || waiting == 0 && !module.isStarting {
                Text(running > 0 ? "\(running) running" : "Nothing running").foregroundStyle(Theme.secondary)
            }
        }
        .font(.system(size: 15)).lineLimit(1)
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
