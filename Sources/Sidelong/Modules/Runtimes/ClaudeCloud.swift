import Foundation

/// What to make of a reading of Claude Projects: what to show, when to ask again, and the runtime's row.
enum ClaudeCloud {
    struct Step: Equatable {
        var threads: [ClaudeProjectsClient.Thread]
        var problem: String?
        /// How long to wait before the next reading.
        var wait: TimeInterval
        /// The service asked for a break: not even the refresh button shortens the wait.
        var isBreak = false
    }

    /// When Sidelong saw each thread begin to need the user, which the service doesn't tell.
    struct Alerts: Equatable {
        private(set) var since: [String: Date] = [:]
        private var replies: [String: Date?] = [:]
        private var isFirst = true

        /// Threads that a reading left out keep their time. What needed the user at the first reading did so before.
        mutating func update(_ threads: [ClaudeProjectsClient.Thread], now: Date) {
            for t in threads {
                if t.state != .needsYou && t.state != .failed {
                    since[t.id] = nil
                } else if since[t.id] == nil || replies[t.id] != .some(t.since) {
                    since[t.id] = isFirst ? .distantPast : now      // with a new reply it asks again
                }
                replies[t.id] = .some(t.since)
            }
            isFirst = false
        }
    }

    static let errorWait: TimeInterval = 5 * 60
    /// While a thread works or needs the user, who may be reading or answering it.
    static let activeWait: TimeInterval = 20
    /// More idle threads than this per project aren't worth a line.
    static let maxIdle = 5

    static func next(_ threads: [ClaudeProjectsClient.Thread],
                     _ result: Result<ClaudeProjectsClient.Reading, Error>) -> Step {
        switch result {
        case .success(let reading):
            let problem = reading.problem?.localizedDescription
            if case .rateLimited(let retryAfter) = reading.problem {
                return Step(threads: reading.threads, problem: problem, wait: pause(retryAfter), isBreak: true)
            }
            return Step(threads: reading.threads, problem: problem,
                        wait: reading.threads.contains { $0.state == .working || $0.state == .needsYou } ? activeWait : 60)
        case .failure(is URLError):
            return Step(threads: threads, problem: nil, wait: 60)      // offline
        case .failure(let error):
            let problem = error.localizedDescription
            switch error as? ClaudeProjectsClient.Failure {
            // Without a login the threads can't be followed any more, so the last ones would mislead.
            case .expiredBefore: return Step(threads: [], problem: problem, wait: 30)      // nothing was sent
            case .expired, .notSignedIn, .refused: return Step(threads: [], problem: problem, wait: errorWait)
            case .rateLimited(let retryAfter):
                return Step(threads: threads, problem: problem, wait: pause(retryAfter), isBreak: true)
            default: return Step(threads: threads, problem: problem, wait: errorWait)
            }
        }
    }

    private static func pause(_ retryAfter: TimeInterval?) -> TimeInterval { max(retryAfter ?? 0, errorWait) }

    /// The row of the threads, nil without any. A thread can run on this Mac: then its line has that session's details,
    /// and `merged` holds the session's id, because it needs no line of its own.
    static func row(_ threads: [ClaudeProjectsClient.Thread], sessions: [AgentSession],
                    now: Date) -> (host: RuntimeHost?, merged: Set<String>) {
        guard !threads.isEmpty else { return (nil, []) }
        var host = RuntimeHost(id: "claude-cloud", name: "Claude cloud", isCloud: true, isOnline: true)
        var merged = Set<String>(), idle: [String: Int] = [:]
        for t in threads.sorted(by: { ($0.since ?? .distantPast) > ($1.since ?? .distantPast) }) {
            let local = sessions.first { s in s.bridgeSessionId.map { t.sessions.contains(ClaudeProjectsClient.bareId($0)) } ?? false }
            if let local { merged.insert(local.id) }
            var state: RuntimeSession.State? = switch t.state {
            case .needsYou, .failed: .needsYou
            case .working: .running
            case .quiet: now.timeIntervalSince(t.since ?? .distantPast) < AgentSession.recentlyDoneWindow ? .done : nil
            }
            var since = t.since, activity = t.state == .failed ? "Stopped with an error" : nil
            // The more urgent of the two counts.
            if let local, let own = RuntimeSession.State(local, now: now) {
                if own.rawValue < state?.rawValue ?? Int.max {
                    state = own
                    since = local.since
                    activity = local.headline
                } else if own == .needsYou {
                    activity = local.headline       // it says what for
                }
            }
            if let state {
                host.sessions.append(RuntimeSession(id: t.id, source: .claudeProjects, agent: t.project, title: t.title,
                                                    state: state, since: since, activity: activity, folder: nil,
                                                    local: local, url: t.url))
            } else if idle[t.project, default: 0] < maxIdle {
                idle[t.project, default: 0] += 1
                host.idle.append(IdleAgent(id: t.id, name: t.project, title: t.title,
                                           origin: RuntimeSession.Source.claudeProjects.rawValue, lastActive: t.since))
            }
        }
        return (host, merged)
    }
}
