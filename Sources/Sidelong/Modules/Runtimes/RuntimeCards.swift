import SwiftUI

/// A card for each platform where agents work, in front of them what needs the user and what's done, and behind them the quiet
/// platforms and the computers they run on.
extension RuntimesModule {
    var cards: [BoardCard] {
        guard !isLoading else { return [] }
        var cards = questions.map { q in
            BoardCard(id: "\(id).\(q.id)", rank: .needsYou, since: q.sessions.compactMap { history.since(of: $0, on: q.host) }.min(),
                      count: q.sessions.count, swipe: .clear("Later", { self.clear(q.sessions) })) { isOpen, now in
                AnyView(QuestionCard(question: q, module: self, isOpen: isOpen, now: now))
            }
        }
        let results = inbox.sorted
        if !results.isEmpty {
            cards.append(BoardCard(id: "\(id).results", rank: .finished, swipe: .clear("Put Away", { self.clear(results.map(\.session)) })) { isOpen, now in
                AnyView(ResultsCard(results: results, module: self, isOpen: isOpen, now: now))
            })
        }
        // They always lie in the same order.
        let platforms = platforms(now: Date()).filter { !$0.isToldElsewhere }, quiet = platforms.filter { $0.kind == .idle }
        func lanes(_ p: PlatformStatus) -> Set<String> { Set(p.groups.flatMap { g in g.items.map { laneId($0.session, on: g.host) } }) }
        cards += platforms.filter { $0.kind != .idle || quiet.count == 1 }.map { p in
            // One that the user hid stays hidden when another one is quiet too.
            BoardCard(id: p.kind == .idle ? "\(id).quiet" : "\(id).platform.\(p.id)", rank: rank(p.kind), lanes: lanes(p), swipe: p.kind == .idle ? .hide(news: p.queue) : nil) { isOpen, now in
                AnyView(PlatformCard(status: p, module: self, isOpen: isOpen, now: now))
            }
        }
        if quiet.count > 1 {
            let queue = quiet.reduce(into: Set<String>()) { $0.formUnion($1.queue) }
            cards.append(BoardCard(id: "\(id).quiet", rank: .rare, lanes: quiet.reduce(into: []) { $0.formUnion(lanes($1)) }, swipe: .hide(news: queue)) { isOpen, now in
                AnyView(QuietCard(platforms: quiet, module: self, isOpen: isOpen, now: now))
            })
        }
        if !problems.isEmpty {
            cards.append(BoardCard(id: "\(id).problems", rank: .warning, swipe: .hide(news: Set(problems))) { _, _ in AnyView(ProblemsCard(module: self)) })
        }
        if offersClaudeProjects {
            // Right behind the agents, where it isn't overlooked. It's there only until the user answers.
            cards.append(BoardCard(id: "\(id).offer", rank: .facts, swipe: .clear("Not Now", { self.dismissOffer() })) { isOpen, _ in AnyView(OfferCard(module: self, isOpen: isOpen)) })
        }
        if machines.count > 1 {
            cards.append(BoardCard(id: "\(id).machines", rank: .rare, swipe: .hide()) { isOpen, now in AnyView(ComputersCard(module: self, isOpen: isOpen, now: now)) })
        }
        return cards
    }

    private func rank(_ kind: PlatformStatus.Kind) -> BoardCard.Rank {
        switch kind { case .working: .working; case .waiting: .later; case .idle: .rare }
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

/// What needs the user: who asks, what about, and since when. Opened, it has the question, with the command it's about or the
/// answers to choose from, and buttons, or a row for each thread of a Claude project that asks something.
private struct QuestionCard: View {
    let question: AgentQuestion
    @ObservedObject var module: RuntimesModule
    let isOpen: Bool
    let now: Date
    @EnvironmentObject private var swipes: Swipes
    @Environment(\.swipedCard) private var card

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
        .cardPadding(isOpen: isOpen)
    }

    private var head: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    PlatformLogo(platform: first.platform, size: isOpen ? 24 : 18, isNamed: true)
                    if let emoji = first.emoji { Text(emoji).font(.system(size: isOpen ? 26 : 17)) }
                    Text(first.agent).font(.system(size: isOpen ? 32 : 18, weight: isOpen ? .heavy : .semibold)).minimumScaleFactor(0.6)
                    MachineName(host: question.host, module: module)
                }
                // Closed, a question says more than the title.
                if let text = isOne ? isOpen ? (first.activity == nil ? nil : first.title) : first.activity ?? first.title
                    : isOpen ? nil : question.sessions.compactMap(\.title).joined(separator: " · ") {
                    Text(text).font(.system(size: 14, weight: isOpen ? .regular : .medium))
                }
            }
            Spacer(minLength: 4)
            if isOne { ago(first, size: isOpen ? 20 : 15) } else {
                HStack(spacing: 4) { Image(systemName: "hand.raised.fill"); Text("\(question.sessions.count)") }.font(.system(size: isOpen ? 20 : 15, weight: .bold))
                    .accessibilityElement(children: .ignore).accessibilityLabel("\(question.sessions.count) \(PlatformStatus.Mark.needsYou.name)")
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder private func ago(_ s: RuntimeSession, size: CGFloat) -> some View {
        if let d = module.history.since(of: s, on: question.host) {
            let time = Fmt.ago(d, now: now)
            Text(time).font(.system(size: size, weight: .semibold)).monospacedDigit().fixedSize().accessibilityLabel("Waiting for you, \(Fmt.spoken(time))")
        }
    }

    @ViewBuilder private var asked: some View {
        Text(first.activity ?? first.title ?? "Waiting for you").font(.system(size: 23, weight: .bold)).fixedSize(horizontal: false, vertical: true)
        if let what = first.local?.ask?.what {
            Text(what).font(.system(size: 14, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).background(tile)
        }
        if let choices = first.local?.ask?.choices, !choices.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(choices.enumerated()), id: \.offset) { i, choice in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1)").font(.system(size: 14, weight: .bold)).monospacedDigit()
                        Text(choice).font(.system(size: 16)).lineLimit(2)
                    }
                }
                if let more = first.local?.ask?.more, more > 0 {
                    HStack(spacing: 4) { Image(systemName: "questionmark.bubble.fill"); Text("+\(more)") }.font(.system(size: 14, weight: .bold))
                        .accessibilityElement(children: .ignore).accessibilityLabel(more == 1 ? "1 more question" : "\(more) more questions")
                }
            }
        }
        // What it said before it asked.
        if let reply = first.local?.lastReply { Text(reply).font(.system(size: 14)).lineLimit(5).fixedSize(horizontal: false, vertical: true) }
    }

    private var tile: some View { RoundedRectangle(cornerRadius: PlatformCard.tileRadius, style: .continuous).fill(Theme.attentionInk.opacity(0.1)) }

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
                Image(systemName: "arrow.up.right").font(.system(size: 13, weight: .bold)).accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 54)
            .background(tile).contentShape(Rectangle())
        }
        .buttonStyle(.plain).opensOnFirstClick().disabled(!module.canOpenWindow(of: s))
        .swipeable("Later", isRow: true) { module.clear([s]) }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if isOne, module.canOpenWindow(of: first) {
                Button("Open") { Task { _ = await module.openWindow(of: first) } }.buttonStyle(CardButtonStyle(isMain: true, isOnAttention: true))
            } else if let place = module.place(of: first, on: question.host) {
                Button("Go to \(place)") {
                    module.go(to: question.host)
                    // Like Later, with Undo: the monitor may not have switched.
                    swipes.clear(card)
                }
                .buttonStyle(CardButtonStyle(isMain: true, isOnAttention: true))
            }
            ClearCardButton("Later").buttonStyle(CardButtonStyle(isOnAttention: true))
        }
        .opensOnFirstClick()
    }
}

/// What agents finished since the user last looked, wherever they ran, the ones that stopped with an error first. Opened, it
/// has what each said at the end, and a tap goes there.
private struct ResultsCard: View {
    let results: [AgentResult]
    @ObservedObject var module: RuntimesModule
    let isOpen: Bool
    let now: Date
    @State private var showsAll = false
    private static let mostClosed = 4, mostOpen = 8

    var body: some View {
        let shown = results.shortened(to: !isOpen ? Self.mostClosed : showsAll ? results.count : Self.mostOpen)
        VStack(alignment: .leading, spacing: isOpen ? 6 : 4) {
            ForEach(shown) { if isOpen { row($0) } else { line($0) } }
            if shown.count < results.count {
                if isOpen { MoreButton(count: results.count - shown.count) { showsAll = true } } else { MoreCount(count: results.count - shown.count) }
            }
            if isOpen {
                ClearCardButton("Put Away")
                    .buttonStyle(CardButtonStyle()).opensOnFirstClick().padding(.top, 4)
            } else if results.count == 1, let said = results[0].session.lastWords {
                Text(said).font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, isOpen ? PlatformCard.inset : 18).padding(.top, isOpen ? PlatformCard.inset : 13).padding(.bottom, isOpen ? PlatformCard.inset : 14)
    }

    private func title(_ r: AgentResult) -> String? {
        let text = [r.session.key, r.session.title].compactMap { $0 }.joined(separator: "  ")
        return text.isEmpty ? nil : text
    }

    private func mark(_ r: AgentResult) -> some View { MarkIcon(mark: r.session.isFailed ? .failed : .finished, size: 18).frame(width: 22) }

    private func line(_ r: AgentResult) -> some View {
        HStack(spacing: 8) {
            mark(r)
            PlatformLogo(platform: r.platform, size: 16, isNamed: true)
            Text(r.session.agent).font(.system(size: 15, weight: .semibold)).layoutPriority(1)
            Text(title(r) ?? "").foregroundStyle(Theme.secondary)
            Spacer(minLength: 0)
            Text(time: Fmt.ago(r.end, now: now)).monospacedDigit().foregroundStyle(Theme.secondary).fixedSize()
        }
        .font(.system(size: 14)).lineLimit(1).frame(height: 24)
    }

    private func row(_ r: AgentResult) -> some View {
        ZStack {
            if r.isThere, module.canOpenWindow(of: r.session) {
                Button { Task { _ = await module.openWindow(of: r.session) } } label: { label(r, canOpen: true) }.buttonStyle(.plain).opensOnFirstClick()
            } else {
                label(r, canOpen: false)
            }
        }
        .swipeable("Put Away", isRow: true) { module.clear([r.session]) }
    }

    private func label(_ r: AgentResult, canOpen: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            mark(r).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    PlatformLogo(platform: r.platform, size: 16, isNamed: true)
                    Text(r.session.agent).font(.system(size: 16, weight: .semibold)).layoutPriority(1)
                    if let host = module.hosts.first(where: { $0.id == r.host }) { MachineName(host: host, module: module).foregroundStyle(Theme.secondary) }
                }
                .lineLimit(1)
                if let title = title(r) { Text(title).font(.system(size: 15)).lineLimit(2) }
                if let said = r.session.lastWords { Text(said).foregroundStyle(Theme.secondary).lineLimit(3) }
            }
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Text(time: Fmt.ago(r.end, now: now)).monospacedDigit()
                if canOpen { Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold)).accessibilityHidden(true) }
            }
            .foregroundStyle(Theme.secondary).fixedSize()
        }
        .font(.system(size: 14)).padding(.horizontal, 10).padding(.vertical, 10).frame(minHeight: 48).background(Tile()).contentShape(Rectangle())
    }
}

/// The platforms on which nothing goes on, a line for each once it's opened, and with another tap what there is.
private struct QuietCard: View {
    let platforms: [PlatformStatus]
    @ObservedObject var module: RuntimesModule
    let isOpen: Bool
    let now: Date
    @State private var opened: Set<String> = []

    var body: some View {
        if isOpen {
            VStack(spacing: 0) {
                ForEach(platforms) { p in
                    if p.id != platforms[0].id { Rectangle().fill(Theme.control).frame(height: 1).padding(.horizontal, 18) }
                    PlatformCard(status: p, module: module, isOpen: opened.contains(p.id), now: now) { withAnimation(.snappy) { opened.formSymmetricDifference([p.id]) } }
                }
            }
        } else {
            HStack(spacing: 12) {
                let shown = platforms.shortened(to: 7)
                ForEach(shown) { p in
                    HStack(spacing: 5) {
                        PlatformLogo(platform: p.platform, size: 22)
                        // Work that nothing takes up isn't quiet.
                        if p.count(.queued) > 0 { MarkIcon(mark: .queued, size: 15); Text("\(p.count(.queued))").font(.system(size: 15, weight: .bold)).monospacedDigit() }
                    }
                }
                if shown.count < platforms.count { Text("+\(platforms.count - shown.count)").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.secondary) }
                Spacer(minLength: 0)
                if let last = platforms.flatMap(\.groups).map(\.lastActive).max(), last != .distantPast {
                    Text(Fmt.ago(last, now: now)).font(.system(size: 15)).monospacedDigit().foregroundStyle(Theme.secondary)
                }
            }
            .frame(minHeight: 24).padding(.horizontal, 18).padding(.vertical, 13)
            .accessibilityElement(children: .ignore).accessibilityLabel("Quiet: " + platforms.map { p in
                p.platform.name + (p.count(.queued) > 0 ? ", \(p.count(.queued)) \(PlatformStatus.Mark.queued.name)" : "")
            }.joined(separator: ", "))
        }
    }
}

/// What can't be read. A cloud that never can be, such as without a plan for it, is best turned off.
private struct ProblemsCard: View {
    @ObservedObject var module: RuntimesModule

    var body: some View {
        let clouds = module.cloudTroubles.filter { module.problems.contains("\($0.key.rawValue): \($0.value)") }.map(\.key).sorted { $0.rawValue < $1.rawValue }
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) { ForEach(module.problems, id: \.self) { ProblemLine(text: $0) } }
            Spacer(minLength: 0)
            if !clouds.isEmpty {
                MoreMenu(label: "Problem options") { ForEach(clouds, id: \.self) { c in Button("Turn Off \(c.rawValue)") { module.turnOff(c) } } }.padding(.vertical, -10)
            }
        }
        .padding(18)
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
                    ClearCardButton("Not Now").buttonStyle(CardButtonStyle())
                }
                .opensOnFirstClick()
            }
        }
        .cardPadding(isOpen: isOpen)
    }
}

/// The computers agents run on, and how many work there.
private struct ComputersCard: View {
    @ObservedObject var module: RuntimesModule
    let isOpen: Bool
    let now: Date

    var body: some View {
        let machines = module.machines, offline = machines.filter { !$0.isOnline }.count
        VStack(alignment: .leading, spacing: isOpen ? 14 : 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(machines.count) computers").font(.system(size: 18, weight: .semibold))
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
        .lineLimit(1).cardPadding(isOpen: isOpen)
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
