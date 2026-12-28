import SwiftUI

/// A card for each platform's agents, in front of them what needs the user, and behind them the computers they run on.
extension RuntimesModule {
    var cards: [BoardCard] {
        guard !isLoading else { return [] }
        var cards = questions.map { q in
            BoardCard(id: "\(id).\(q.id)", rank: .needsYou, since: q.sessions.compactMap { history.since(of: $0, on: q.host) }.min(),
                      count: q.sessions.count, lanes: Set(q.sessions.map { laneId($0, on: q.host) })) { isOpen, now in
                AnyView(QuestionCard(question: q, module: self, isOpen: isOpen, now: now))
            }
        }
        // They always lie in the same order.
        cards += platforms(now: Date()).filter { !$0.isOnlyQuestions }.map { p in
            BoardCard(id: "\(id).platform.\(p.id)", rank: rank(p.kind),
                      lanes: Set(p.groups.flatMap { g in g.items.map { laneId($0.session, on: g.host) } })) { isOpen, now in
                AnyView(PlatformCard(status: p, module: self, isOpen: isOpen, now: now))
            }
        }
        if !problems.isEmpty {
            cards.append(BoardCard(id: "\(id).problems", rank: .warning) { _, _ in
                AnyView(VStack(alignment: .leading, spacing: 6) { ForEach(self.problems, id: \.self) { ProblemLine(text: $0) } }.padding(18))
            })
        }
        if offersClaudeProjects {
            // Right behind the agents, where it isn't overlooked. It's there only until the user answers.
            cards.append(BoardCard(id: "\(id).offer", rank: .facts) { isOpen, _ in AnyView(OfferCard(module: self, isOpen: isOpen)) })
        }
        if machines.count > 1 {
            cards.append(BoardCard(id: "\(id).machines", rank: .rare) { isOpen, now in AnyView(MachinesCard(module: self, isOpen: isOpen, now: now)) })
        }
        return cards
    }

    private func rank(_ kind: PlatformStatus.Kind) -> BoardCard.Rank {
        switch kind { case .working: .working; case .finished: .finished; case .waiting: .later; case .idle: .rare }
    }

    var work: WorkLog {
        guard !isLoading else { return WorkLog() }
        var known: Set<String> = [], lanes: [WorkLane] = []
        let now = Date()
        for h in hosts {
            let sessions = h.sessions.sorted { ($0.state.rawValue, $0.since ?? .distantPast) < ($1.state.rawValue, $1.since ?? .distantPast) }
                + h.idle.map(\.session).filter { PlatformStatus.isShown($0, now: now) }
            // An agent with several runs at once has one history, so it has one lane. It stays the same one from run to run.
            for s in sessions where known.isDisjoint(with: s.historyIds(on: h)) {
                let agent = history.agent(of: s, on: h)
                known.formUnion(agent.ids.union(s.knownIds))
                lanes.append(WorkLane(id: laneId(s, on: h), name: s.agent, place: h.id,
                                     isHere: agent.isHere, project: s.project, isThere: true,
                                     blocks: history.all(of: s, on: h).map(WorkBlock.init),
                                     waits: history.waits(of: s, on: h).map(WorkBlock.init), icon: icon(of: h)))
            }
        }
        lanes += history.gone(besides: known).map { agent, turns, waits in
            WorkLane(id: "gone|\(agent.ids.min() ?? agent.name)", name: agent.name, place: agent.host, isHere: agent.isHere,
                    blocks: turns.map(WorkBlock.init), waits: waits.map(WorkBlock.init), icon: hosts.first { $0.id == agent.host }.flatMap(icon(of:)))
        }
        return WorkLog(lanes: lanes)
    }

    /// All runs of a Multica agent have the same one, and all threads of a Claude project.
    func laneId(_ s: RuntimeSession, on h: RuntimeHost) -> String {
        switch s.source {
        case .multica: s.historyIds(on: h).first ?? s.id
        case .claudeProjects: "\(h.id)|\(s.agent)"
        case .orca, .local, .copilotCloud: s.id
        }
    }

    /// This Mac's agents need no logo.
    private func icon(of h: RuntimeHost) -> AnyView? {
        h.isCurrent ? nil : h.id == ClaudeCloud.hostId ? AnyView(PlatformLogo(platform: .claudeProjects, size: 14)) : AnyView(HostIcon(host: h))
    }
}

private extension WorkBlock {
    init(_ t: AgentHistory.Turn) { self.init(start: t.start, end: t.end, title: t.title, projects: t.projects ?? [], said: t.said) }
}

/// What needs the user: who asks, what about, and since when. Opened, it has the question and buttons, or a row for each
/// thread of a Claude project that asks something.
private struct QuestionCard: View {
    let question: AgentQuestion
    @ObservedObject var module: RuntimesModule
    let isOpen: Bool
    let now: Date

    private var first: RuntimeSession { question.sessions[0] }
    private var isOne: Bool { question.sessions.count == 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            head
            if isOpen {
                if isOne { asked } else { VStack(spacing: 8) { ForEach(question.sessions) { row($0) } } }
                buttons
            }
        }
        .padding(.horizontal, 18).padding(.top, 13).padding(.bottom, isOpen ? 18 : 12)
    }

    private var head: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    PlatformLogo(platform: first.platform, size: isOpen ? 24 : 18)
                    if let emoji = first.emoji { Text(emoji).font(.system(size: isOpen ? 26 : 17)) }
                    Text(first.agent).font(.system(size: isOpen ? 32 : 18, weight: isOpen ? .heavy : .semibold)).minimumScaleFactor(0.6)
                    MachineName(host: question.host, module: module)
                }
                // Closed, a question says more than the title.
                if let text = isOne ? isOpen ? first.title ?? first.activity : first.activity ?? first.title
                    : isOpen ? nil : question.sessions.compactMap(\.title).joined(separator: " · ") {
                    Text(text).font(.system(size: 14, weight: isOpen ? .regular : .medium))
                }
            }
            Spacer(minLength: 4)
            if !isOne { HStack(spacing: 4) { Image(systemName: "hand.raised.fill"); Text("\(question.sessions.count)") }.font(.system(size: isOpen ? 20 : 15, weight: .bold)) }
            else { ago(first, size: isOpen ? 20 : 15) }
        }
        .lineLimit(1)
    }

    @ViewBuilder private func ago(_ s: RuntimeSession, size: CGFloat) -> some View {
        if let d = module.history.since(of: s, on: question.host) {
            Text(Fmt.ago(d, now: now)).font(.system(size: size, weight: .semibold)).monospacedDigit().fixedSize()
        }
    }

    @ViewBuilder private var asked: some View {
        Text(first.activity ?? "Waiting for you").font(.system(size: 23, weight: .bold)).fixedSize(horizontal: false, vertical: true)
        // What it said before it asked.
        if let reply = first.local?.lastReply { Text(reply).font(.system(size: 14)).lineLimit(5).fixedSize(horizontal: false, vertical: true) }
    }

    private func row(_ s: RuntimeSession) -> some View {
        Button { Task { _ = await module.openWindow(of: s) } } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title ?? "Waiting for you").font(.system(size: 17, weight: .bold)).lineLimit(2)
                    if let a = s.activity { Text(a).font(.system(size: 14)).lineLimit(2) }
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                ago(s, size: 15)
                Image(systemName: "arrow.up.right").font(.system(size: 13, weight: .bold))
            }
            .padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 54)
            .background(RoundedRectangle(cornerRadius: PlatformCard.tileRadius, style: .continuous).fill(Theme.attentionInk.opacity(0.1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).opensOnFirstClick().disabled(!module.canOpenWindow(of: s))
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if isOne, module.canOpenWindow(of: first) {
                Button("Open") { Task { _ = await module.openWindow(of: first) } }.buttonStyle(CardButtonStyle(isMain: true, isOnAttention: true))
            }
            Button("Later") { question.sessions.forEach(module.putOff) }.buttonStyle(CardButtonStyle(isOnAttention: true))
        }
        .opensOnFirstClick()
    }
}

/// Claude Projects is off until the user turns it on, so it says that it's there. It says what it sends before that.
private struct OfferCard: View {
    @ObservedObject var module: RuntimesModule
    let isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                PlatformLogo(platform: .claudeProjects, size: 20)
                Text(AgentPlatform.claudeProjects.name).font(.system(size: 18, weight: .semibold))
                Spacer(minLength: 4)
                if !isOpen { Image(systemName: "plus.circle.fill").font(.system(size: 18)).foregroundStyle(Theme.data) }
            }
            if isOpen {
                Text("See what the threads of your projects are doing. Sidelong then sends your Claude login to a service of Anthropic that isn't documented. Anthropic's terms reserve that login for its own apps.")
                    .font(.system(size: 15)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Turn On") { module.setShowsClaudeProjects(true) }.buttonStyle(CardButtonStyle(isMain: true))
                    Button("Not Now") { module.dismissOffer() }.buttonStyle(CardButtonStyle())
                }
                .opensOnFirstClick()
            }
        }
        .padding(.horizontal, 18).padding(.top, 13).padding(.bottom, isOpen ? 18 : 12)
    }
}

/// The computers agents run on, and how many work there.
private struct MachinesCard: View {
    @ObservedObject var module: RuntimesModule
    let isOpen: Bool
    let now: Date

    var body: some View {
        let machines = module.machines, offline = machines.filter { !$0.isOnline }.count
        VStack(alignment: .leading, spacing: isOpen ? 14 : 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(machines.count) machines").font(.system(size: 18, weight: .semibold))
                Spacer(minLength: 4)
                if offline > 0 { Text("\(offline) offline").font(.system(size: 15)).foregroundStyle(Theme.secondary) }
            }
            if isOpen {
                ForEach(machines) { h in
                    HStack(spacing: 8) {
                        name(h)
                        Spacer(minLength: 4)
                        if !h.isOnline { Text(["Offline", h.lastSeen.map { Fmt.ago($0, now: now) }].compactMap { $0 }.joined(separator: " ")).foregroundStyle(Theme.secondary) }
                    }
                    .font(.system(size: 16))
                }
            } else {
                HStack(spacing: 16) { ForEach(machines) { h in HStack(spacing: 6) { name(h) } } }.font(.system(size: 14))
            }
        }
        .lineLimit(1).padding(.horizontal, 18).padding(.top, 13).padding(.bottom, isOpen ? 18 : 12)
    }

    private func name(_ h: RuntimeHost) -> some View {
        Group {
            HostIcon(host: h).frame(width: 18)
            Text(h.shortName).foregroundStyle(isOpen ? Theme.ink : Theme.secondary)
            CountBadge(symbol: "circle.fill", count: h.count(.running) + h.count(.background), color: Theme.running, label: "working")
        }
        .opacity(h.isOnline ? 1 : 0.5)
    }
}
