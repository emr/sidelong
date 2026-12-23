import SwiftUI

/// Which agents work where, one line per session, grouped by the account and machine they run in. Runtimes with nothing
/// going on share small tiles at the end. Everything else (activity, queue, idle agents) opens with a tap.
struct RuntimesView: View {
    @ObservedObject var module: RuntimesModule
    @State private var openHosts: Set<String> = []
    @State private var openSessions: Set<String> = []

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let active = module.hosts.filter { !$0.sessions.isEmpty }
            let quiet = module.hosts.filter(\.sessions.isEmpty)
            GroupBox {
                VStack(alignment: .leading, spacing: 4) {
                    if module.hosts.isEmpty { placeholder }
                    ForEach(active) { host($0, now: now) }
                    if !quiet.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                            ForEach(quiet) { tile($0) }
                        }
                        .padding(.top, active.isEmpty ? 0 : 4)
                        ForEach(quiet.filter { openHosts.contains($0.id) }) { h in
                            hostDetails(h, titled: true, now: now).padding(.top, 4)
                        }
                    }
                    ForEach(module.problems, id: \.self) { p in
                        Label(p, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var placeholder: some View {
        if !module.isLoading {
            Text("No agents running").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func toggle(_ h: RuntimeHost) { openHosts.formSymmetricDifference([h.id]) }

    /// A runtime with sessions: its name, how many more are queued, then a line per session.
    private func host(_ h: RuntimeHost, now: Date) -> some View {
        let open = openHosts.contains(h.id)
        return VStack(alignment: .leading, spacing: 3) {
            Button { toggle(h) } label: {
                HStack(spacing: 6) {
                    icon(h).frame(width: 18)
                    Text(h.shortName).fontWeight(.semibold).lineLimit(1)
                    Spacer(minLength: 4)
                    CountBadge(symbol: "clock", count: h.count(.queued), color: .secondary, label: "queued")
                    if !h.isOnline { Image(systemName: "wifi.slash").foregroundStyle(.secondary).help("Offline") }
                }
                .font(.callout).frame(minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(h.name)
            ForEach(h.sessions.filter { open || $0.state != .queued }) { session($0, now: now) }
            if open { hostDetails(h, titled: false, now: now).padding(.leading, 24).padding(.vertical, 4) }
        }
        .opacity(h.isOnline ? 1 : 0.6)
    }

    /// A runtime with nothing going on: system, account and whether it's on.
    private func tile(_ h: RuntimeHost) -> some View {
        Button { toggle(h) } label: {
            HStack(spacing: 5) {
                icon(h)
                Text(h.shortName).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Circle().fill(h.isOnline ? Color.green : .clear)
                    .strokeBorder(h.isOnline ? .clear : Color.secondary).frame(width: 7, height: 7)
            }
            .font(.callout).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 32)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(openHosts.contains(h.id) ? 0.25 : 0.1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(h.isOnline ? 1 : 0.5)
        .help("\(h.name): \(h.isOnline ? "idle" : "offline")")
    }

    @ViewBuilder private func icon(_ h: RuntimeHost) -> some View {
        switch h.os {
        case .mac: Image(systemName: "laptopcomputer").foregroundStyle(.secondary)
        case .windows: Image(systemName: "square.grid.2x2.fill").foregroundStyle(Color(red: 0, green: 0.47, blue: 0.84))
        case .linux: Text(verbatim: "🐧")
        case nil: Image(systemName: "desktopcomputer").foregroundStyle(.secondary)
        }
    }

    private func hostDetails(_ h: RuntimeHost, titled: Bool, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if titled || !h.isOnline {
                HStack {
                    if titled { Text(h.name).fontWeight(.semibold).foregroundStyle(.primary) }
                    Spacer(minLength: 4)
                    if !h.isOnline { Text("offline" + (h.lastSeen.map { " \(Fmt.ago($0, now: now))" } ?? "")) }
                }
            }
            ForEach(h.idle) { a in
                HStack {
                    Text(a.name).lineLimit(1).layoutPriority(1)
                    if let t = a.title { Text(t).foregroundStyle(.tertiary).lineLimit(1) }
                    Spacer(minLength: 4)
                    if let d = a.lastActive { Text(Fmt.ago(d, now: now)).monospacedDigit() }
                }
                .help(a.origin)
            }
            if h.idle.isEmpty && h.sessions.isEmpty { Text("No agents") }
        }
        .font(.callout).foregroundStyle(.secondary)
    }

    private func session(_ s: RuntimeSession, now: Date) -> some View {
        let open = openSessions.contains(s.id)
        // A session that needs you says why without a tap.
        let saysWhy = s.local != nil && s.state == .needsYou
        return Button { openSessions.formSymmetricDifference([s.id]) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    s.icon.foregroundStyle(s.tint).frame(width: 16)
                    if s.source == .local, let tool = s.local?.tool {
                        Image(systemName: tool.symbol).imageScale(.small).foregroundStyle(.secondary)
                            .accessibilityLabel(tool.name)
                    }
                    Text(s.agent).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                    // A chat has no title: what it's doing says more than "Chat".
                    if let t = s.title ?? (open || saysWhy ? nil : s.activity) {
                        Text(t).foregroundStyle(.secondary).lineLimit(open ? nil : 1)
                    }
                    Spacer(minLength: 4)
                    if let d = s.since {
                        Text(Fmt.ago(d, now: now)).monospacedDigit().foregroundStyle(s.tint).fixedSize()
                    }
                }
                if open || saysWhy, let a = s.activity {
                    Text(a).lineLimit(open ? nil : 2).fixedSize(horizontal: false, vertical: true).padding(.leading, 22)
                }
                if open {
                    if let l = s.local { AgentSessionDetails(session: l, now: now).padding(.leading, 22) }
                    Text([s.origin, s.key].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary).padding(.leading, 22)
                }
            }
            .font(.callout).padding(.horizontal, 8).padding(.vertical, open || saysWhy ? 7 : 0)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(s.tint.opacity(0.13)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(s.state == .needsYou ? s.tint.opacity(0.7) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(s.folder ?? "")
    }
}

extension RuntimeSession {
    var tint: Color {
        switch state { case .needsYou: .orange; case .running: .green; case .background: .teal; case .queued: .secondary; case .done: .blue }
    }

    @ViewBuilder var icon: some View {
        switch state {
        case .needsYou: Image(systemName: "hand.raised.fill").symbolEffect(.pulse)
        // Not pulsing: a pulse redraws the window all the time, and runs here can take hours.
        case .running: Image(systemName: "circle.fill").font(.caption2)
        case .background: Image(systemName: "terminal.fill")
        case .queued: Image(systemName: "clock")
        case .done: Image(systemName: "checkmark.circle.fill")
        }
    }

    /// Plain-text marker for the menu-bar dropdown, which shows only text.
    var symbolText: String {
        switch state { case .needsYou: "✋"; case .running: "●"; case .background: "⌨"; case .queued: "○"; case .done: "✓" }
    }
}

struct RuntimesHeaderStatus: View {
    @ObservedObject var module: RuntimesModule

    var body: some View {
        HStack(spacing: 10) {
            CountBadge(symbol: "hand.raised.fill", count: module.count(.needsYou), color: .orange, label: "need you")
            CountBadge(symbol: "circle.fill", count: module.count(.running), color: .green, label: "running")
            if module.isLoading { ProgressView().controlSize(.small) }
            Button { module.refresh(.user) } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).help("Refresh")
        }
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
