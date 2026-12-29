import Foundation

/// What to make of a reading of Claude Projects: what to show, when to ask again, and the runtime's row.
enum ClaudeCloud {
    struct Step: Equatable {
        var threads: [ClaudeProjectsClient.Thread]
        var problem: String?
        /// Only the user can end the problem.
        var needsUser = false
        /// How long to wait before the next reading.
        var wait: TimeInterval
        /// The service asked for a break: not even the refresh button shortens the wait.
        var isBreak = false
    }

    /// When Sidelong saw each thread begin to need the user, which the service doesn't tell.
    struct Waits: Equatable {
        private(set) var since: [String: Date] = [:]
        /// How much earlier it may have been, because no reading worked in between.
        private(set) var delay: [String: TimeInterval] = [:]
        /// The last reading, and the last one of each project that couldn't be read then, by its name.
        private var last: Date?, missed: [String: Date?] = [:]
        /// What each thread was like, to tell its next question from the last one.
        private var known: [String: Known] = [:]
        private var isFirst = true
        private struct Known: Equatable { let state: ClaudeProjectsClient.Thread.State, isPrompt: Bool, reply: Date? }

        /// When a project was read last.
        func read(_ project: String) -> Date? { missed[project] ?? last }

        /// Threads that a reading left out keep their time. What needed the user at the first reading did so before.
        /// `missing`: the projects that couldn't be read.
        mutating func update(_ threads: [ClaudeProjectsClient.Thread], missing: Set<String> = [], now: Date) {
            for t in threads {
                let new = Known(state: t.state, isPrompt: t.isPrompt, reply: t.since)
                if t.state != .needsYou && t.state != .failed {
                    (since[t.id], delay[t.id]) = (nil, nil)
                } else if since[t.id] == nil || known[t.id] != new {
                    since[t.id] = isFirst ? .distantPast : now      // it asks again
                    delay[t.id] = read(t.project).map { now.timeIntervalSince($0) }
                }
                known[t.id] = new
            }
            isFirst = false
            missed = Dictionary(uniqueKeysWithValues: missing.map { ($0, read($0)) })
            last = now
        }
    }

    static let hostId = "claude-cloud"
    static let errorWait: TimeInterval = 5 * 60
    /// While a thread works, or a question just came up that the user may be reading.
    static let activeWait: TimeInterval = 20
    static let urgentFor: TimeInterval = 10 * 60
    /// More idle threads than this per project aren't worth a line.
    static let maxIdle = 5

    /// `failing`: for how long no reading has worked.
    static func next(_ threads: [ClaudeProjectsClient.Thread], _ result: Result<ClaudeProjectsClient.Reading, Error>,
                     failing: TimeInterval = 0) -> Step {
        switch result {
        case .success(let reading):
            let problem = reading.problem?.localizedDescription
            if case .rateLimited(let retryAfter) = reading.problem {
                return Step(threads: reading.threads, problem: problem, wait: pause(retryAfter), isBreak: true)
            }
            return Step(threads: reading.threads, problem: problem,
                        wait: reading.threads.contains { $0.state == .working } ? activeWait : 60)
        case .failure(let error):
            let problem = error is URLError ? "Can't be reached." : error.localizedDescription
            // After an hour, what was read is too old.
            let threads = failing > 3600 ? [] : threads
            switch error as? ClaudeProjectsClient.Failure {
            // Without a login the threads can't be followed any more, so the last ones would mislead.
            case .expiredBefore: return Step(threads: [], problem: problem, needsUser: true, wait: 30)      // nothing was sent
            case .expired, .notSignedIn, .refused: return Step(threads: [], problem: problem, needsUser: true, wait: errorWait)
            case .rateLimited(let retryAfter):
                return Step(threads: threads, problem: problem, wait: pause(retryAfter), isBreak: true)
            default: return Step(threads: threads, problem: problem, wait: error is URLError ? 60 : errorWait)
            }
        }
    }

    private static func pause(_ retryAfter: TimeInterval?) -> TimeInterval { max(retryAfter ?? 0, errorWait) }

    /// The row of the threads, nil without any. A thread can run on this Mac: then its line has that session's details,
    /// and `merged` holds the session's id, because it needs no line of its own. `others` are the idle threads without a line.
    static func row(_ threads: [ClaudeProjectsClient.Thread], sessions: [AgentSession],
                    now: Date) -> (host: RuntimeHost?, merged: Set<String>, others: [IdleAgent]) {
        guard !threads.isEmpty else { return (nil, [], []) }
        var host = RuntimeHost(id: hostId, name: "Claude cloud", isCloud: true, isOnline: true)
        var merged = Set<String>(), idle: [String: Int] = [:], others: [IdleAgent] = []
        for t in threads.sorted(by: { ($0.since ?? .distantPast) > ($1.since ?? .distantPast) }) {
            let local = sessions.first { s in s.bridgeSessionId.map { t.sessions.contains(ClaudeProjectsClient.bareId($0)) } ?? false }
            if let local { merged.insert(local.id) }
            var state: RuntimeSession.State? = switch t.state {
            case .needsYou, .failed: .needsYou
            case .working: .running
            case .ready: now.timeIntervalSince(t.since ?? .distantPast) < PlatformStatus.lately ? .done : nil
            case .quiet: now.timeIntervalSince(t.since ?? .distantPast) < AgentSession.recentlyDoneWindow ? .done : nil
            }
            var since = t.since
            var activity: String? = switch t.state {
            case .failed: "Stopped with an error"
            // What about isn't known, so of one that only waits for a reply the title says more.
            case .needsYou: t.isPrompt ? "Asks for your permission" : t.hasDecision ? "Asks you to choose" : nil
            case .working, .ready, .quiet: nil
            }
            // A prompt on this Mac isn't in the thread.
            var isRead = t.isRead && local?.status != .waiting
            // It went on in the terminal after the thread's last reply. Usually a turn ends seconds after that.
            let wentOn = local.map { ($0.lastActivity ?? $0.since ?? .distantPast).timeIntervalSince(t.since ?? .distantPast) > 120 } ?? false
            if let local, wentOn, state == nil || state == .done {
                since = local.since
                // What the user read in the thread is from before that.
                if state == nil || t.isRead { (state, isRead) = (nil, false) }
            }
            // The more urgent of the two counts.
            if let local, let own = RuntimeSession.State(local, now: now) {
                let isLater = wentOn && own == .done && state ?? .done == .done
                if isLater || wentOn && own == .background && state != .needsYou { isRead = false }
                if own.rawValue < state?.rawValue ?? Int.max || isLater {
                    state = own
                    since = local.since
                    activity = local.headline
                } else if own == .needsYou {
                    activity = local.headline       // it says what for
                }
            }
            // An error on this Mac, unless the thread went on since then.
            let hasFailed = (state == .done || state == .background) && local.map { l in
                l.hasFailed && (t.since ?? .distantPast).timeIntervalSince(l.lastActivity ?? l.since ?? .distantPast) < 120
            } ?? false
            if let state {
                host.sessions.append(RuntimeSession(id: t.id, source: .claudeProjects, agent: t.project, title: t.title,
                                                    state: state, since: since, activity: activity, folder: nil,
                                                    local: local, url: t.url,
                                                    isRead: isRead, isFailed: t.state == .failed || hasFailed,
                                                    steps: t.steps, emoji: t.emoji))
            } else {
                let agent = IdleAgent(id: t.id, name: t.project, title: t.title, source: .claudeProjects, lastActive: since, url: t.url,
                                      emoji: t.emoji, isRead: isRead)
                idle[t.project, default: 0] += 1
                if idle[t.project]! <= maxIdle { host.idle.append(agent) } else { others.append(agent) }
            }
        }
        return (host, merged, others)
    }
}
