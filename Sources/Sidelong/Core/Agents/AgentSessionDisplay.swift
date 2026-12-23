import SwiftUI

/// How a session looks and reads wherever it is shown.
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

    /// `waitingFor` values, as what you need to do.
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
