import SwiftUI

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

/// What an opened session shows below its headline: the commands it's running, the last prompt and reply,
/// and where it runs.
private struct AgentSessionDetails: View {
    let session: AgentSession
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            commandList
            details
        }
        .font(.boardSmall)
    }

    /// Shell commands it's running. The one the headline already names is left out.
    @ViewBuilder private var commandList: some View {
        let cmds = session.otherCommands
        if !cmds.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(cmds) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "terminal")
                        Text(c.display).lineLimit(3).truncationMode(.tail)
                            .help(c.command)
                        Spacer(minLength: 4)
                        Text(Fmt.ago(c.started, now: now)).monospacedDigit().opacity(0.7).fixedSize()
                    }
                }
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let p = session.lastPrompt { detailLine("You", p) }
            if let r = session.lastReply, session.status != .idle { detailLine(session.tool.name, r) }
            if let b = session.background, session.commands.isEmpty { detailLine("Last background command", b) }
            HStack(spacing: 6) {
                Text((session.cwd as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).opacity(0.7)
                Spacer(minLength: 0)
                let facts = [session.permissionMode.map { "\($0) mode" }, session.kind == "interactive" ? nil : session.kind, session.pid.map { "pid \($0)" }].compactMap { $0 }
                if !facts.isEmpty { MoreMenu(label: "About this session") { ForEach(facts, id: \.self) { Text($0) } } }
            }
        }
    }

    private func detailLine(_ label: String, _ text: String) -> some View {
        (Text(label + ": ").fontWeight(.semibold) + Text(text))
            .fixedSize(horizontal: false, vertical: true)
    }
}
