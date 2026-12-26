import SwiftUI

/// The agents as cards, and the computers they run on.
extension RuntimesModule {
    var cards: [BoardCard] {
        guard !isLoading else { return [] }
        var cards = hosts.flatMap { h in
            h.sessions.filter { $0.state != .queued && !isPutAway($0) }.map { s in
                BoardCard(id: "\(id).\(s.id)", rank: rank(s), since: history.since(of: s, on: h), lane: laneId(s, on: h)) { isOpen, now in
                    AnyView(SessionCard(session: s, host: h, module: self, isOpen: isOpen, now: now))
                }
            }
        }
        if !problems.isEmpty {
            cards.append(BoardCard(id: "\(id).problems", rank: .warning) { _, _ in
                AnyView(VStack(alignment: .leading, spacing: 6) { ForEach(self.problems, id: \.self) { ProblemLine(text: $0) } }.padding(18))
            })
        }
        if machines.count > 1 || hosts.contains(where: { !$0.idle.isEmpty || $0.count(.queued) > 0 }) {
            cards.append(BoardCard(id: "\(id).machines", rank: .rare) { isOpen, now in AnyView(MachinesCard(module: self, isOpen: isOpen, now: now)) })
        }
        return cards
    }

    private func rank(_ s: RuntimeSession) -> BoardCard.Rank {
        switch s.state {
        case .needsYou: isSeen(s) ? .later : .needsYou
        case .running, .background, .queued: .working
        case .done: .finished
        }
    }

    var work: WorkLog {
        guard !isLoading else { return WorkLog() }
        var known: Set<String> = [], lanes: [WorkLane] = []
        for h in hosts {
            let sessions = h.sessions.filter { $0.state != .queued }
                .sorted { ($0.state.rawValue, $0.since ?? .distantPast) < ($1.state.rawValue, $1.since ?? .distantPast) }
            // An agent with several runs at once has one history, so it has one lane, with what's most urgent of them. It stays
            // the same one from run to run.
            for s in sessions where known.isDisjoint(with: s.historyIds(on: h)) {
                let agent = history.agent(of: s, on: h)
                known.formUnion(agent.ids.union(s.knownIds))
                lanes.append(WorkLane(id: laneId(s, on: h), name: s.agent, place: h.id,
                                     isHere: agent.isHere, project: s.project, isThere: true,
                                     blocks: history.all(of: s, on: h).map(WorkBlock.init),
                                     waits: history.waits(of: s, on: h).map(WorkBlock.init), icon: icon(of: h),
                                     details: AnyView(LaneDetails(session: s, host: h, module: self))))
            }
        }
        lanes += history.gone(besides: known).map { agent, turns, waits in
            WorkLane(id: "gone|\(agent.ids.min() ?? agent.name)", name: agent.name, place: agent.host, isHere: agent.isHere,
                    blocks: turns.map(WorkBlock.init), waits: waits.map(WorkBlock.init), icon: hosts.first { $0.id == agent.host }.flatMap(icon(of:)))
        }
        return WorkLog(lanes: lanes)
    }

    /// All runs of a Multica agent have the same one.
    private func laneId(_ s: RuntimeSession, on h: RuntimeHost) -> String {
        s.source == .multica ? s.historyIds(on: h).first ?? s.id : s.id
    }

    /// This Mac's agents need no logo.
    private func icon(of h: RuntimeHost) -> AnyView? { h.isCurrent ? nil : AnyView(HostIcon(host: h)) }
}

private extension WorkBlock {
    init(_ t: AgentHistory.Turn) { self.init(start: t.start, end: t.end, title: t.title, projects: t.projects ?? [], said: t.said) }
}

/// An agent's card: who, what it works on, how long, and when it worked in the last two hours. Opened, it has what the agent
/// asks or said last, and buttons.
private struct SessionCard: View {
    let session: RuntimeSession
    let host: RuntimeHost
    @ObservedObject var module: RuntimesModule
    let isOpen: Bool
    let now: Date

    private var needsYou: Bool { session.state == .needsYou && !module.isSeen(session) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            head
            if !needsYou { history }
            if isOpen { opened }
        }
        .padding(.horizontal, 18).padding(.top, 13).padding(.bottom, isOpen ? 18 : 12)
    }

    private var head: some View {
        let s = session, isLarge = needsYou && isOpen
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if !needsYou { mark }
                    Text(s.agent).font(.system(size: isLarge ? 32 : 18, weight: isLarge ? .heavy : .semibold)).minimumScaleFactor(0.6)
                    if !host.isCurrent { HostIcon(host: host).opacity(0.7) }
                    // Its system's logo tells which machine, unless there are more like it.
                    if needsYou, !host.isCurrent, module.machines.filter({ $0.os == host.os }).count > 1 {
                        Text(host.shortName).font(.system(size: 14))
                    }
                }
                // Closed, a question says more than the title.
                if let t = needsYou && !isOpen ? s.activity : s.title ?? s.activity {
                    Text(t).font(.system(size: 14, weight: needsYou && !isOpen ? .medium : .regular))
                        .foregroundStyle(needsYou ? Theme.attentionInk : Theme.secondary)
                }
            }
            Spacer(minLength: 4)
            if let d = module.history.since(of: s, on: host) {
                Text(Fmt.ago(d, now: now)).font(.system(size: isLarge ? 20 : 15, weight: needsYou ? .semibold : .regular)).monospacedDigit()
                    .foregroundStyle(needsYou ? Theme.attentionInk : Theme.secondary).fixedSize()
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder private var mark: some View {
        if session.state == .running {
            Circle().fill(Theme.running).frame(width: 9, height: 9).accessibilityLabel("Running")
        } else {
            session.icon.font(.system(size: 13))
        }
    }

    /// Its right end is now.
    private var history: some View {
        TurnBars(past: module.history.past(of: session, on: host), state: session.state, since: module.history.start(of: session, on: host) ?? session.since, now: now)
            .frame(height: 12).background(Capsule().fill(Theme.control)).clipShape(Capsule())
    }

    @ViewBuilder private var opened: some View {
        let s = session
        if needsYou {
            Text(s.activity ?? "Waiting for you").font(.system(size: 23, weight: .bold)).fixedSize(horizontal: false, vertical: true)
            // What it said before it asked.
            if let reply = s.local?.lastReply { Text(reply).font(.system(size: 14)).lineLimit(5).fixedSize(horizontal: false, vertical: true) }
        } else if s.state == .done {
            if let a = s.activity { Text(a).font(.system(size: 16)).lineLimit(10).fixedSize(horizontal: false, vertical: true) }
        } else {
            SessionDetails(session: s, host: host, now: now)
        }
        HStack(spacing: 10) {
            if module.canOpenWindow(of: s) {
                Button("Open") { Task { _ = await module.openWindow(of: s) } }.buttonStyle(CardButtonStyle(isMain: true, isOnAttention: needsYou))
            }
            if needsYou {
                Button("Later") { module.putOff(s) }.buttonStyle(CardButtonStyle(isOnAttention: true))
            } else if s.state == .done {
                Button("Put Away") { module.putAway(s) }.buttonStyle(CardButtonStyle())
            }
        }
        .opensOnFirstClick()
    }
}

/// What a session did last, for one that was put away.
private struct LaneDetails: View {
    let session: RuntimeSession
    let host: RuntimeHost
    @ObservedObject var module: RuntimesModule

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SessionDetails(session: session, host: host, now: Date())
            if module.canOpenWindow(of: session) {
                Button("Open") { Task { _ = await module.openWindow(of: session) } }.buttonStyle(CardButtonStyle(isMain: true)).opensOnFirstClick()
            }
        }
    }
}

/// The computers agents run on, and how many work there. Opened, what else is there: runs in the queue, and idle agents.
private struct MachinesCard: View {
    @ObservedObject var module: RuntimesModule
    let isOpen: Bool
    let now: Date

    var body: some View {
        let machines = module.machines, offline = machines.filter { !$0.isOnline }.count
        VStack(alignment: .leading, spacing: isOpen ? 16 : 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(machines.isEmpty ? "Cloud" : machines.count == 1 ? "1 machine" : "\(machines.count) machines").font(.system(size: 18, weight: .semibold))
                Spacer(minLength: 4)
                CountBadge(symbol: "clock", count: module.hosts.reduce(0) { $0 + $1.count(.queued) }, color: Theme.secondary, label: "queued")
                if offline > 0 { Text("\(offline) offline").font(.system(size: 15)).foregroundStyle(Theme.secondary) }
            }
            if isOpen { ForEach(module.hosts) { opened($0) } } else {
                HStack(spacing: 16) { ForEach(module.hosts) { h in HStack(spacing: 6) { head(h) }.opacity(h.isOnline ? 1 : 0.5) } }.font(.system(size: 14))
            }
        }
        .lineLimit(1).padding(.horizontal, 18).padding(.top, 13).padding(.bottom, isOpen ? 18 : 12)
    }

    @ViewBuilder private func head(_ h: RuntimeHost) -> some View {
        HostIcon(host: h).frame(width: 18)
        Text(h.shortName).foregroundStyle(isOpen ? Theme.ink : Theme.secondary)
        CountBadge(symbol: "circle.fill", count: h.count(.running) + h.count(.background), color: Theme.running, label: "working")
    }

    private func opened(_ h: RuntimeHost) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                head(h).fontWeight(.semibold)
                Spacer(minLength: 4)
                Text(!h.isOnline ? "Offline" + (h.lastSeen.map { " \(Fmt.ago($0, now: now))" } ?? "") : h.sessions.isEmpty ? "Idle" : "").foregroundStyle(Theme.secondary)
            }
            ForEach(h.sessions.filter { $0.state == .queued }) { agent($0.agent, $0.title, $0.since, isQueued: true) }
            ForEach(h.idle) { agent($0.name, $0.title, $0.lastActive) }
        }
        .font(.system(size: 14))
    }

    private func agent(_ name: String, _ title: String?, _ since: Date?, isQueued: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(name).layoutPriority(1)
            if isQueued { Image(systemName: "clock").accessibilityLabel("Queued") }
            if let title { Text(title).opacity(0.7) }
            Spacer(minLength: 4)
            if let since { Text(Fmt.ago(since, now: now)).monospacedDigit().fixedSize() }
        }
        .font(.boardSmall).foregroundStyle(Theme.secondary).padding(.leading, 25)
    }
}
