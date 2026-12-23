import SwiftUI
import AppKit

/// Running Claude Code sessions, a line each: who needs you, what's running, what just finished. Only a session that
/// needs you says why; for the others, tap for what they're doing.
struct AgentsCard: View {
    @EnvironmentObject var agents: AgentStore
    @AppStorage("claude.showIdleAgents") private var showIdle = false
    @State private var expanded: Set<Int32> = []

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            // Active agents, plus idle ones that finished recently (your turn); older idle sessions fold away.
            let isMain = { (a: AgentSession) in
                a.isActive || now.timeIntervalSince(a.since ?? .distantPast) < AgentSession.recentlyDoneWindow
            }
            let main = agents.sessions.filter(isMain)
            let rest = agents.sessions.filter { !isMain($0) }
            GroupBox {
                VStack(alignment: .leading, spacing: 3) {
                    if agents.sessions.isEmpty {
                        Text("No sessions").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(main) { row($0, now: now) }
                    if showIdle { ForEach(rest) { row($0, now: now) } }
                    if !rest.isEmpty {
                        Button { showIdle.toggle() } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "moon.zzz").frame(width: 16)
                                Text("\(rest.count) idle")
                                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                                    .rotationEffect(.degrees(showIdle ? -90 : 90))
                                Spacer()
                            }
                            .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8)
                            .frame(minHeight: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func row(_ a: AgentSession, now: Date) -> some View {
        let open = expanded.contains(a.pid)
        let tint = a.tint(now: now)
        return Button {
            if open { expanded.remove(a.pid) } else { expanded.insert(a.pid) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    a.icon(now: now).foregroundStyle(tint).frame(width: 16)
                    Text(a.project).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                    if let t = a.title ?? a.name {
                        Text(t).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    if let s = a.since {
                        Text(Fmt.ago(s, now: now)).monospacedDigit().foregroundStyle(tint).fixedSize()
                    }
                }
                .font(.callout)
                if open || a.status == .waiting {
                    Text(a.headline).font(.callout).lineLimit(open ? nil : 2).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 22)
                }
                if open { commandList(a, now: now).padding(.leading, 22) }
                if open { details(a, now: now).padding(.leading, 22).padding(.top, 2) }
            }
            .padding(.vertical, open || a.status == .waiting ? 7 : 0).padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(a.isActive ? tint.opacity(0.13) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(a.status == .waiting ? tint.opacity(0.7) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Shell commands it's running. The one the headline already names is left out.
    @ViewBuilder private func commandList(_ a: AgentSession, now: Date) -> some View {
        let cmds = a.otherCommands
        if !cmds.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(cmds) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "terminal").foregroundStyle(.teal)
                        Text(c.display).lineLimit(3).truncationMode(.tail)
                            .help(c.command)
                        Spacer(minLength: 4)
                        Text(Fmt.ago(c.started, now: now)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    }
                }
            }
            .font(.caption)
        }
    }

    @ViewBuilder private func details(_ a: AgentSession, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let p = a.lastPrompt { detailLine("You", p) }
            if let r = a.lastReply, a.status != .idle { detailLine("Claude", r) }
            if let b = a.background, a.commands.isEmpty { detailLine("Last background command", b) }
            if let t = a.lastActivity { detailLine("Last activity", Fmt.ago(t, now: now) + " ago") }
            HStack(spacing: 6) {
                Text((a.cwd as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(([a.permissionMode.map { "\($0) mode" }, a.kind == "interactive" ? nil : a.kind, "pid \(a.pid)"]
                    .compactMap { $0 }).joined(separator: " · "))
                    .fixedSize()
            }
            .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func detailLine(_ label: String, _ text: String) -> some View {
        (Text(label + ": ").foregroundStyle(.secondary) + Text(text))
            .font(.caption).fixedSize(horizontal: false, vertical: true)
    }
}

extension AgentSession {
    /// Short status for the row's right side.
    func label(now: Date) -> String {
        switch status {
        case .waiting: "Needs you"
        case .busy: "Running"
        case .shell: "Shell running"
        case .idle: recentlyDone(now: now) ? "Done" : "Idle"
        }
    }

    func recentlyDone(now: Date) -> Bool {
        status == .idle && now.timeIntervalSince(since ?? .distantPast) < AgentSession.recentlyDoneWindow
    }

    var tint: Color { tint(now: Date()) }

    func tint(now: Date) -> Color {
        switch status {
        case .waiting: .orange
        case .busy: .green
        case .shell: .teal
        case .idle: recentlyDone(now: now) ? .blue : .secondary
        }
    }

    @ViewBuilder func icon(now: Date) -> some View {
        switch status {
        case .waiting: Image(systemName: "hand.raised.fill").symbolEffect(.pulse)
        case .busy: Image(systemName: "circle.fill").font(.caption2)
        case .shell: Image(systemName: "terminal.fill")
        case .idle: Image(systemName: recentlyDone(now: now) ? "checkmark.circle.fill" : "moon.zzz")
        }
    }

    /// Plain-text marker for the menu-bar dropdown, which shows only text.
    var symbolText: String {
        switch status { case .waiting: "✋"; case .busy: "●"; case .shell: "⌨"; case .idle: "○" }
    }

    /// What it's doing or what it needs, in one line.
    var headline: String {
        switch status {
        case .waiting:
            if let waitingFor {
                let what = Self.waitingLabel(waitingFor)
                return pendingTool.map { "\(what) — \($0)" } ?? what
            }
            return needs ?? pendingTool.map { "Waiting for you — \($0)" } ?? "Waiting for you"
        case .busy:
            if let pendingTool { return pendingTool }
            switch lastEvent {
            case .thinking: return "Thinking…"
            case .text: return "Writing…"
            case .prompt, .tool, .toolResult: return "Working…"
            case .turnEnd, nil:
                // The turn is over but it delegated work (subagents, background tasks) that's still going.
                return commands.isEmpty ? "Subagents or background tasks running" : "Background work running"
            }
        case .shell:
            return commands.isEmpty ? (background.map { "Background: \($0)" } ?? "A background command is running")
                : "Turn finished · \(commands.count == 1 ? "a command is" : "\(commands.count) commands are") still running"
        case .idle:
            return lastReply ?? lastPrompt.map { "Last prompt: \($0)" } ?? "Waiting for a prompt"
        }
    }

    /// Running commands other than the one the headline shows (the pending Bash call).
    var otherCommands: [Command] {
        guard let pendingTool, pendingTool.hasPrefix("Bash: ") else { return commands }
        let shown = String(pendingTool.dropFirst("Bash: ".count))
        var skipped = false
        return commands.filter { c in
            if !skipped, c.description == shown || c.command == shown { skipped = true; return false }
            return true
        }
    }

    /// Claude Code's `waitingFor` values, as what you need to do.
    static func waitingLabel(_ w: String) -> String {
        switch w {
        case "permission prompt": "Approve"
        case "input needed": "Answer a question"
        case "sandbox request": "Allow network access"
        case "worker request": "Approve a worker's request"
        case "goal proposal": "Review a proposed goal"
        case "dialog open": "A dialog is open"
        default: w.prefix(1).uppercased() + w.dropFirst()
        }
    }
}
