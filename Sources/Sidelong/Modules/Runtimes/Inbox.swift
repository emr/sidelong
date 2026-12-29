import Foundation

/// Something an agent finished, or that stopped with an error, and that the user hasn't seen to yet.
struct AgentResult: Identifiable, Equatable {
    /// The session as it was then, or as its source tells of it now.
    var session: RuntimeSession
    /// Where it ran.
    let host: String
    /// It ran on this Mac, in a process that's known, so whoever ends that has seen it.
    let endsWithProcess: Bool
    let end: Date
    /// Kept apart, because a session that was read from the disk no longer knows its tool.
    let platform: AgentPlatform

    var id: String { session.id }
    /// It can be opened as long as its source still tells of it.
    var isThere = true
    /// Since which look at this account's sessions its own is missing.
    fileprivate(set) var missing: Date?

    /// What was read from the disk doesn't know which window it's in.
    fileprivate mutating func learnWindow(from s: RuntimeSession) {
        if session.local == nil { session.local = s.local }
        if session.url == nil { session.url = s.url }
    }
}

/// What every session did when Sidelong last saw it, by everything it's known by. It tells work that Sidelong didn't see, such
/// as while the Mac slept, from what took only a moment.
struct LastSeen {
    enum What {
        case atRest, asking, working
        /// Its turn is over, and a command of its own still runs.
        case background
    }
    struct Sight {
        let what: What, at: Date, end: Date?
        /// It finished something before that, which isn't told yet.
        fileprivate let owes: Bool
        /// What the user said last, if that's known.
        fileprivate let prompt: String?

        /// The user has seen it once they say something. That can be over before anyone sees the session work.
        func owes(_ s: RuntimeSession) -> Bool { owes && (prompt == nil || s.local?.lastPrompt == nil || prompt == s.local?.lastPrompt) }
    }
    private var all: [String: Sight] = [:]

    subscript(_ s: RuntimeSession) -> Sight? { s.ids.compactMap { all[$0] }.max { $0.at < $1.at } }

    /// Call it with all rows once the inboxes have seen them. `read` is when a session was read, by its id, if that wasn't now.
    mutating func update(_ hosts: [RuntimeHost], read: [String: Date] = [:], now: Date, worked: (RuntimeSession, RuntimeHost) -> TimeInterval?) {
        for h in hosts {
            for s in h.sessions + h.idle.map(\.session) {
                let what: What = switch s.state {
                case .needsYou: .asking
                case .running, .queued: .working
                case .background where !s.isOver: .background
                case .background, .done: .atRest
                }
                let owed = self[s]?.owes(s) ?? false
                let owes = switch what {
                case .background: !s.isRead && (owed || worked(s, h) ?? 0 >= Inbox.short)
                case .working: s.local?.lastEvent != .prompt && owed
                case .asking, .atRest: false
                }
                let sight = Sight(what: what, at: s.isDatedByTool ? now : read[s.id] ?? now, end: s.since, owes: owes, prompt: s.local?.lastPrompt)
                for id in s.ids { all[id] = sight }
            }
        }
        all = all.filter { now.timeIntervalSince($0.value.at) < Inbox.remembers }
    }
}

/// What the agents want from the user, and what the user did about it: which questions they have seen, what they put off, what
/// finished in the meantime, and what of it they put away. What they swiped away of it can come back. It's kept over a restart,
/// but for what comes from Claude Projects.
struct Inbox: Equatable {
    typealias Key = SeenSessions.Source

    private struct Later: Equatable, Codable {
        let since: Date
        /// How often the same question was put off in a row.
        let times: Int
        /// When the user swiped it away, or chose Later on its notification. Nil if they opened it.
        let swiped: Date?
        /// It comes back after an hour at first, then after two, four and eight.
        var due: Date { since + Double(1 << min(times - 1, 3)) * 3600 }
    }

    private struct Hidden: Equatable {
        var result: AgentResult
        /// Everything its session was known by since. One that's read from the disk no longer knows its tool's id.
        var ids: Set<String>
        /// When the user swiped it away.
        let at: Date

        init(_ result: AgentResult, at: Date, ids: Set<String>? = nil) { (self.result, self.at, self.ids) = (result, at, ids ?? result.session.ids) }

        /// The same session, as a source tells of it now.
        mutating func learn(from s: RuntimeSession, end: Date) {
            // The ids are saved, and nothing of Claude Projects is.
            if s.source != .claudeProjects || result.session.source == .claudeProjects { ids.formUnion(s.ids) }
            if end <= result.end + Inbox.apart { result.learnWindow(from: s) }
        }
    }

    private(set) var results: [AgentResult] = []
    /// The results that the user swiped away. They're put away too, like those that they opened, but these can come back.
    private var hidden: [Hidden] = []
    private var seen = SeenSessions()
    private var later: [Key: Later] = [:]
    /// Finished sessions that the user put away, with when they finished.
    private var putAway: [Key: Date] = [:]
    /// What the user wanted to have back, with the time of that question or result. It isn't saved.
    private var broughtBack: [Key: Date] = [:]

    /// How long a result waits for the user, which is over a night.
    static let waits: TimeInterval = 14 * 3600
    /// Who starts something this short waits for it, so it's no news.
    static let short: TimeInterval = 60
    /// Two sources can date the same question or result a little differently.
    private static let apart: TimeInterval = 5
    /// What the user did, and what the sessions did, is kept for a week.
    static let remembers: TimeInterval = 7 * 24 * 3600

    /// A session can go on under another id, such as its tool's own once Orca has quit.
    private static func keys(_ s: RuntimeSession) -> [Key] { s.ids.map { Key(kind: s.source, id: $0) } }
    private func later(_ s: RuntimeSession) -> Later? { later.found(s.ids).max { $0.since < $1.since } }

    // MARK: Questions

    /// Whether the user knows what a session asks. After a while they may have forgotten, unless they have read it where it's from.
    func isSeen(_ s: RuntimeSession, projects: ClaudeCloud.Waits, now: Date) -> Bool {
        guard s.state == .needsYou else { return false }
        return s.isRead || seen.contains(s.question(projects: projects)) && !isDue(s, now)
    }

    private func isDue(_ s: RuntimeSession, _ now: Date) -> Bool { later(s).map { $0.due <= now } ?? false }

    /// The ones that were put off and are back.
    func due(now: Date) -> Set<Key> { Set(later.filter { $0.value.due <= now }.keys) }

    /// When a question that the user put off came back, which is news again. Nil for one that they have opened: they know where it is.
    func cameBack(_ s: RuntimeSession, now: Date) -> Date? { later(s).flatMap { $0.swiped != nil && $0.due <= now ? $0.due : nil } }

    /// The user has opened it, or sees to it later.
    mutating func putOff(_ s: RuntimeSession, wasOpened: Bool = false, projects: ClaudeCloud.Waits, now: Date) {
        let new = Later(since: now, times: isDue(s, now) ? later(s)!.times + 1 : 1, swiped: wasOpened ? nil : now)
        for key in Self.keys(s) { later[key] = new }
        seen.insert(s.question(projects: projects))
    }

    func hasSeen(_ question: SeenSessions.Question) -> Bool { seen.contains(question) }

    // MARK: Results

    /// Whether what a session finished is still news.
    func isNews(_ s: RuntimeSession) -> Bool { s.isOver && results.contains { $0.session.isSame(as: s) } }

    /// The user knows that it's done.
    mutating func putAway(_ s: RuntimeSession) {
        let end = results.filter { $0.session.isSame(as: s) }.map { r in
            for key in Self.keys(r.session) { putAway[key] = r.end }
            return r.end
        }.max() ?? s.since ?? .distantPast
        for key in Self.keys(s) { putAway[key] = end }
        remove(s)
    }

    /// The user knows that it's done, but may want to have it back.
    mutating func hide(_ s: RuntimeSession, now: Date) {
        let mine = results.filter { $0.session.isSame(as: s) }
        guard !mine.isEmpty else { return }
        putAway(s)
        for r in mine {
            var new = Hidden(r, at: now)
            new.learn(from: s, end: r.end)
            hidden.append(new)
        }
    }

    private mutating func remove(_ s: RuntimeSession) {
        results.removeAll { $0.session.isSame(as: s) }
        removeHidden(s)
    }

    private mutating func removeHidden(_ s: RuntimeSession) { hidden.removeAll { !$0.ids.isDisjoint(with: s.ids) } }

    // MARK: What was swiped away

    /// When the user swiped something away that can still come back, of `sessions` the questions they put off. What went with one
    /// swipe has one time.
    func swipes(_ sessions: [RuntimeSession], projects: ClaudeCloud.Waits, now: Date) -> Set<Date> {
        Set(hidden.map(\.at) + sessions.compactMap { swiped($0, projects: projects, now: now) })
    }

    /// When the user put off what it asks. Nil if they have opened or read it, or if it's back.
    private func swiped(_ s: RuntimeSession, projects: ClaudeCloud.Waits, now: Date) -> Date? {
        !s.isRead && isSeen(s, projects: projects, now: now) ? later(s)?.swiped : nil
    }

    /// The user wants to have all of it back.
    mutating func bringBack(_ sessions: [RuntimeSession], projects: ClaudeCloud.Waits, now: Date) {
        for s in sessions.filter({ swiped($0, projects: projects, now: now) != nil }) {
            for key in Self.keys(s) { broughtBack[key] = s.needsYouSince(projects: projects) ?? .distantPast }
            later.forget(s.ids)
            seen.remove(s.ids)
        }
        for h in hidden {
            for id in h.ids { broughtBack[Key(kind: h.result.session.source, id: id)] = h.result.end }
            putAway.forget(h.ids)
        }
        results += hidden.map(\.result)
        hidden = []
    }

    /// Whether the user has just wanted to have this back, so it's no news to them. What the same session asks or finishes
    /// after that is.
    func wasBroughtBack(_ ids: Set<String>, since: Date?) -> Bool {
        broughtBack.contains { ids.contains($0.key.id) && since ?? .distantPast <= $0.value + Self.apart }
    }

    // MARK: Rows

    /// Call it with all rows whenever they're made. `isComplete`: every source has been read, so what isn't there is gone.
    /// `looked` is when this account's sessions were read, if not now. `last` is what they were like before, and `worked` how long a
    /// session took for what it finished, if that's known.
    mutating func update(_ hosts: [RuntimeHost], last: LastSeen, projects: ClaudeCloud.Waits, isComplete: Bool, looked: Date? = nil, now: Date,
                         worked: (RuntimeSession, RuntimeHost) -> TimeInterval?) {
        let looked = looked ?? now
        for h in hosts {
            for s in h.sessions {
                seen.update(s, projects: projects)
                if s.state != .needsYou { later.forget(s.ids) }
                if s.state == .running || s.state == .queued { broughtBack.forget(s.ids) }
                if s.isOver {
                    finish(s, h, isIdle: false, last: last[s], now: now, worked: worked(s, h))
                } else {
                    goOn(s, h)
                }
            }
            // Multica's are agents, not runs.
            for s in h.idle.map(\.session) where s.source != .multica { finish(s, h, isIdle: true, last: last[s], now: now, worked: worked(s, h)) }
        }
        let there = Set(hosts.flatMap { h in h.sessions.flatMap(\.ids) + h.idle.flatMap(\.session.ids) })
        func kept(_ r: AgentResult) -> AgentResult? {
            var r = r
            let isListed = !r.session.ids.isDisjoint(with: there), source = r.session.source
            // Multica and Orca show what's over too.
            r.isThere = isListed || source == .multica || source == .orca
            // A terminal that was closed, a thread that's resolved, or a task that was archived: whoever did that knows.
            let isMissing = isComplete && !isListed && hosts.contains { h in
                switch source {
                case .claudeProjects: h.id == ClaudeCloud.hostId
                case .copilotCloud: h.id == CopilotCloud.hostId
                case .local: r.endsWithProcess && h.isCurrent
                case .multica, .orca: false
                }
            }
            r.missing = isMissing ? r.missing ?? looked : nil
            let isGone = isMissing && (source != .local || Self.isGone(r, looked))
            return isGone || now.timeIntervalSince(r.end) >= Self.waits ? nil : r
        }
        results = results.compactMap(kept)
        hidden = hidden.compactMap { h in kept(h.result).map { Hidden($0, at: h.at, ids: h.ids) } }
        putAway = putAway.filter { now.timeIntervalSince($0.value) < Self.remembers }
    }

    /// A single look can miss a session, such as when its tool is just writing its file.
    private static func isGone(_ r: AgentResult, _ looked: Date) -> Bool { r.missing.map { looked.timeIntervalSince($0) >= 2 } ?? false }

    /// Whether a result was missing at an earlier look too, so an update would take it away.
    func hasGone(looked: Date) -> Bool { results.contains { Self.isGone($0, looked) } }

    /// It works or asks, so whatever it finished before is no longer what matters.
    private mutating func goOn(_ s: RuntimeSession, _ h: RuntimeHost) {
        putAway.forget(s.ids)
        remove(s)
        removeRuns(before: s, h, .distantFuture)
    }

    /// Each run of a Multica agent is a session of its own. A new one on the same issue, or in the same chat, takes the place of the last.
    private mutating func removeRuns(before s: RuntimeSession, _ h: RuntimeHost, _ end: Date) {
        // What a run without both is about couldn't be read.
        guard s.source == .multica, s.key != nil || s.title != nil else { return }
        func isBefore(_ r: AgentResult) -> Bool {
            r.session.source == .multica && r.id != s.id && r.host == h.id && r.session.agent == s.agent && r.session.key == s.key
                && (r.session.key != nil || r.session.title != nil) && r.end <= end
        }
        results.removeAll(where: isBefore)
        hidden.removeAll { isBefore($0.result) }
    }

    /// It's at rest. `isIdle`: for a while, so its source no longer tells what it finished as news.
    private mutating func finish(_ s: RuntimeSession, _ h: RuntimeHost, isIdle: Bool, last: LastSeen.Sight?, now: Date, worked: TimeInterval?) {
        if let end = s.since { removeRuns(before: s, h, end) }
        let mine = results.indices.filter { results[$0].session.isSame(as: s) }
        let end = s.since ?? mine.first.map { results[$0].end } ?? now
        guard !s.isRead, now.timeIntervalSince(end) < Self.waits else { return remove(s) }
        for i in hidden.indices where !hidden[i].ids.isDisjoint(with: s.ids) { hidden[i].learn(from: s, end: end) }
        // The time of a thread that went on in the terminal goes back once that's closed, which is no news.
        if putAway.found(s.ids).contains(where: { end <= $0 + Self.apart }) { return results.removeAll { $0.session.isSame(as: s) } }
        if isIdle, let i = mine.first, end <= results[i].end { return results[i].learnWindow(from: s) }
        // The user stopped it, or answered or closed what it asked and it did nothing more: they were there.
        let wasThere = last?.what == .asking && worked == nil && end.timeIntervalSince(last!.at) < Self.short
        if s.local?.lastEvent == .interrupted || wasThere {
            remove(s)
            for key in Self.keys(s) { putAway[key] = end }
            return
        }
        guard !mine.isEmpty || Self.isNews(s, end: end, isIdle: isIdle, last: last, worked: worked) else {
            // It stays no news after a restart, when nobody knows any more what it was like before.
            if last?.what == .atRest || last?.what == .background { for key in Self.keys(s) { putAway[key] = end } }
            return
        }
        var session = s
        session.state = .done
        let result = AgentResult(session: session, host: h.id, endsWithProcess: h.isCurrent && s.local?.pid != nil && s.local?.isShared == false, end: end, platform: s.platform)
        if let i = mine.first { results[i] = result } else { results.append(result) }
        // Until Orca had been read, its session looked like one of its own.
        for i in mine.dropFirst().reversed() { results.remove(at: i) }
        // What it did before that no longer comes back.
        removeHidden(s)
    }

    /// Whether something was finished that the user may not know of.
    private static func isNews(_ s: RuntimeSession, end: Date, isIdle: Bool, last: LastSeen.Sight?, worked: TimeInterval?) -> Bool {
        // It was only opened, or picked up again.
        if let local = s.local, let started = local.started, local.lastActivity ?? .distantPast < started { return false }
        // Another computer doesn't tell when it started. A turn ends seconds after its last word.
        if last == nil, s.isDatedByTool, let local = s.local, end.timeIntervalSince(local.lastActivity ?? .distantPast) >= short { return false }
        // A thread that waits for the user to read it tells so itself, and its turns are seen too late to know how long they took.
        let isCloud = s.source == .claudeProjects && !s.isDatedByTool
        // Nobody waits in front of a cloud, and Copilot's tasks are read only once a minute.
        let isShort = !s.isFailed && !isCloud && s.source != .copilotCloud && worked.map { $0 < short } ?? false
        switch last?.what {
        case nil: return !isIdle && !isShort
        case .atRest: return isCloud ? end > last!.end ?? .distantPast : end.timeIntervalSince(last!.at) >= short
        case .background:
            // Unless it said something since, only its command has stopped.
            return isCloud || s.isFailed || last!.owes(s) || s.local?.lastActivity.map { $0.timeIntervalSince(last!.at) >= short } ?? false
        case .asking, .working: return !isShort || last!.owes(s)
        }
    }

    /// Those that failed first, then the latest.
    var sorted: [AgentResult] { results.sorted { ($0.session.isFailed ? 1 : 0, $0.end, $0.id) > ($1.session.isFailed ? 1 : 0, $1.end, $1.id) } }

    /// The user turned this cloud off.
    mutating func forget(_ source: RuntimeSession.Source) { self = without(source) }

    /// After a restart: without the questions of long ago, which nobody asks anymore.
    func pruned(now: Date) -> Inbox {
        var inbox = self
        let start = now - Self.remembers
        inbox.seen = seen.since(start)
        inbox.later = later.filter { $0.value.since > start }
        return inbox
    }

    /// Without what comes from Claude Projects, which never leaves the memory.
    var kept: Inbox { without(.claudeProjects) }

    private func without(_ source: RuntimeSession.Source) -> Inbox {
        var inbox = self
        inbox.seen = seen.without(source)
        inbox.later = later.filter { $0.key.kind != source }
        inbox.putAway = putAway.filter { $0.key.kind != source }
        inbox.results = results.filter { $0.session.source != source }
        inbox.hidden = hidden.filter { $0.result.session.source != source }
        inbox.broughtBack = broughtBack.filter { $0.key.kind != source }
        return inbox
    }
}

/// What's saved of a result is what its line shows.
extension Inbox: Codable {
    private enum CodingKeys: CodingKey { case results, seen, later, putAway }

    private struct Saved: Codable {
        let id: String, source: RuntimeSession.Source, agent: String, launcher: RuntimeSession.Source?, key: String?, title: String?, said: String?
        let isFailed: Bool, isBot: Bool, host: String, endsWithProcess: Bool, end: Date, platform: String
        /// When it was swiped away, and by which ids it's known.
        let hidden: Date?, ids: Set<String>?

        init(_ r: AgentResult, hidden: Hidden? = nil) {
            let s = r.session
            (id, source, agent, launcher, key, title, said) = (s.id, s.source, s.agent, s.launcher, s.key, s.title, s.lastWords)
            (isFailed, isBot, host, endsWithProcess, end, platform) = (s.isFailed, s.isBot, r.host, r.endsWithProcess, r.end, r.platform.id)
            (self.hidden, ids) = (hidden?.at, hidden?.ids)
        }

        var result: AgentResult? {
            guard let platform = AgentPlatform.all.first(where: { $0.id == platform }) else { return nil }
            let session = RuntimeSession(id: id, source: source, agent: agent, launcher: launcher, key: key, title: title,
                                         state: .done, since: end, said: said, folder: nil, isFailed: isFailed, isBot: isBot)
            return AgentResult(session: session, host: host, endsWithProcess: endsWithProcess, end: end, platform: platform)
        }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        seen = try values.decode(SeenSessions.self, forKey: .seen)
        later = try values.decode([Key: Later].self, forKey: .later)
        putAway = try values.decode([Key: Date].self, forKey: .putAway)
        for r in try values.decode([Saved].self, forKey: .results) {
            guard let result = r.result else { continue }
            if let at = r.hidden { hidden.append(Hidden(result, at: at, ids: r.ids)) } else { results.append(result) }
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(seen, forKey: .seen)
        try values.encode(later, forKey: .later)
        try values.encode(putAway, forKey: .putAway)
        try values.encode(results.map { Saved($0) } + hidden.map { Saved($0.result, hidden: $0) }, forKey: .results)
    }
}
