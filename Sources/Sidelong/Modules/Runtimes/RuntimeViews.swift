import SwiftUI

struct HostIcon: View {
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

/// An agent's turns in the last two hours, dim once they're over. The right end is now.
struct TurnBars: View {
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

/// What an opened session shows: what it's doing, its tool's details, and where it runs with which tool.
struct SessionDetails: View {
    let session: RuntimeSession
    let host: RuntimeHost
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let a = session.activity { Text(a).lineLimit(10).fixedSize(horizontal: false, vertical: true) }
            if let l = session.local { AgentSessionDetails(session: l, now: now) }
            let place = [host.isCurrent ? nil : host.name, session.source == .local && session.launcher == nil ? nil : session.local?.tool.name].compactMap { $0 }
            if !place.isEmpty { Text(place.joined(separator: " · ")).font(.boardSmall).opacity(0.7) }
        }
    }
}

/// Which clouds are read. Claude Projects are off until the user turns them on.
struct RuntimesSettings: View {
    @ObservedObject var module: RuntimesModule

    var body: some View {
        Toggle("Claude Projects (sends your Claude login to Anthropic)",
               isOn: Binding { module.showsClaudeProjects } set: { module.setShowsClaudeProjects($0) })
            .fixedSize(horizontal: false, vertical: true)
        if CopilotCloud.toolPath != nil {
            Toggle("Copilot's cloud agent (the GitHub CLI asks GitHub)",
                   isOn: Binding { module.showsCopilotCloud } set: { module.setShowsCopilotCloud($0) })
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Menu-bar dropdown items: the agents at work or waiting, by platform. It shows only text.
struct RuntimesMenuItems: View {
    @ObservedObject var module: RuntimesModule

    var body: some View {
        ForEach(module.platforms(now: Date())) { p in
            ForEach(p.groups.filter { $0.mark != .idle && $0.mark != .finished }) { g in
                Text(AgentText.clean(line(g, p.platform), max: 90))
            }
        }
        let machines = module.machines
        if !machines.isEmpty { Text("Computers: \(machines.filter(\.isOnline).count) of \(machines.count) online") }
    }

    private func line(_ g: PlatformStatus.Group, _ platform: AgentPlatform) -> String {
        guard g.items.count == 1 else {
            let marks = PlatformStatus.Mark.allCases.filter { $0 != .idle && g.count($0) > 0 }.map { "\($0.text)\(g.count($0))" }
            return "\(marks.joined(separator: " ")) \(platform.name): \(g.name)"
        }
        let s = g.items[0].session
        // A session's title says little about why it needs you; its headline does.
        return "\(g.mark.text) \(platform.name): \(g.name)" + ((s.local != nil ? s.activity : s.title).map { " · \($0)" } ?? "")
    }
}
