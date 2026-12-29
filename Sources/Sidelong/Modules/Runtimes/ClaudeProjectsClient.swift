import Foundation

/// Reads the threads of the user's Claude Projects, which run in Claude's cloud, with Claude Code's login. Off by default:
/// the service isn't documented, so it can change or stop at any time. Read-only. Its answers also hold what was written
/// in the threads: only titles, icons, states, times and how far a checklist is are kept.
actor ClaudeProjectsClient {
    struct Project: Equatable, Sendable {
        let id: String, name: String
        /// Its icon, when that's an emoji.
        var emoji: String? = nil
        let lastActivity: Date?
    }
    struct Thread: Equatable, Sendable {
        /// `ready` is done and waits for the user to look at it.
        enum State: Sendable { case needsYou, failed, working, ready, quiet }
        let id: String, project: String
        var emoji: String? = nil
        let title: String?
        let state: State
        let since: Date?
        let url: URL?
        /// The Claude Code sessions behind it, without the kind of id in front.
        var sessions: Set<String> = []
        /// It waits for a permission, which isn't a message in the thread.
        var isPrompt = false
        /// It asks a question with choices.
        var hasDecision = false
        /// The user has read all its messages. Not while it asks a question with choices: whether that counts as unread isn't known,
        /// and a card too many is better than a question nobody saw.
        var isRead = false
        var steps: RuntimeSession.Steps? = nil
    }
    struct Reading: Sendable {
        let threads: [Thread]
        /// Why some projects show what was read before, or nothing.
        var problem: Failure? = nil
        /// The names of those projects.
        var missing: Set<String> = []
    }

    enum Failure: LocalizedError, Equatable {
        case notSignedIn
        /// The login says itself that it's over, so nothing was sent.
        case expiredBefore
        case expired, refused, rateLimited(TimeInterval?), http(Int), badResponse, noAnswer

        var errorDescription: String? {
            switch self {
            case .notSignedIn: "Sign in to Claude Code first."
            case .expired, .expiredBefore: "Login expired. Use Claude Code once to renew it."
            case .refused: "Not available for this account."
            case .rateLimited: "Asked too often."
            case .http(let code): "Couldn't read every thread (HTTP \(code))."
            case .badResponse: "Couldn't read every thread: unexpected answer."
            case .noAnswer: "Couldn't read every thread: no answer."
            }
        }
    }

    typealias Fetch = @Sendable (URL, [String: String]) async throws -> PrivateRequest.Response
    private struct Cached { let activity: Date?; let read: Date; let threads: [Thread] }

    private static let base = "https://api.anthropic.com/v1/code/channels"
    private static let maxProjects = 20
    /// How long a project isn't read again: a quiet one, in case its own date doesn't tell about every change; one that
    /// waits for the user; one with a question that just came up, which they may be reading; and one that couldn't be read.
    private static let quietAge: TimeInterval = 5 * 60, waitingAge: TimeInterval = 60, failedAge: TimeInterval = 5 * 60,
                       urgentAge: TimeInterval = 20

    private let login: @Sendable () -> ClaudeLogin?
    private let organization: @Sendable () -> String?
    private let fetch: Fetch
    private var cache: [String: Cached] = [:]                               // by project id
    private var failed: [String: (failure: Failure, at: Date)] = [:]        // by project id

    init(login: @escaping @Sendable () -> ClaudeLogin? = { ClaudeLogin.read() },
         organization: @escaping @Sendable () -> String? = { ClaudeProjectsClient.signedInOrganization() },
         fetch: @escaping Fetch = { try await PrivateRequest.get($0, headers: $1) }) {
        self.login = login
        self.organization = organization
        self.fetch = fetch
    }

    /// The threads of every project that aren't over. Reads one list, then only the projects that may have changed. Cancel
    /// the task to stop it before its next request. `isUrgent`: a question just came up.
    func read(now: Date = Date(), isUrgent: Bool = false) async throws -> Reading {
        guard let login = self.login() else { throw Failure.notSignedIn }
        guard login.expires.map({ $0 > now }) ?? true else { throw Failure.expiredBefore }
        var headers = login.headers
        headers["anthropic-version"] = "2023-06-01"         // without it, the service answers 400
        headers["x-organization-uuid"] = organization()
        guard let all = Self.projects(try await get("?scope=all", headers)) else { throw Failure.badResponse }
        let projects = Array(all.prefix(Self.maxProjects))
        let ids = Set(projects.map(\.id))
        cache = cache.filter { ids.contains($0.key) }
        failed = failed.filter { ids.contains($0.key) }

        // Those read longest ago go first, so every project gets its turn even when the service asks for breaks.
        let due = projects.enumerated().filter { isDue($0.element, now, isUrgent) }.sorted {
            let a = cache[$0.element.id]?.read ?? .distantPast, b = cache[$1.element.id]?.read ?? .distantPast
            return a != b ? a < b : $0.offset < $1.offset
        }
        var unread = Set(due.map(\.element.id)), limited: Failure?, silent = 0
        for (_, p) in due {
            do {
                guard let threads = Self.threads(try await get("/\(p.id)/threads", headers), of: p) else {
                    throw Failure.badResponse
                }
                cache[p.id] = Cached(activity: p.lastActivity, read: now, threads: threads)
                failed[p.id] = nil
                unread.remove(p.id)
            } catch let failure as Failure {
                if case .rateLimited = failure { limited = failure; break }
                if failure == .expired { throw failure }
                // The others can still be read. The list could be too, so the account may use the service.
                failed[p.id] = (failure: failure == .refused ? .http(403) : failure, at: now)
            } catch let error as URLError where [.timedOut, .networkConnectionLost, .badServerResponse].contains(error.code) {
                failed[p.id] = (failure: .noAnswer, at: now)
                silent += 1
                if silent == 2 { break }        // it isn't the project, and each takes half a minute
            }
        }
        return Reading(threads: projects.flatMap { cache[$0.id]?.threads ?? [] },
                       problem: limited ?? projects.compactMap { failed[$0.id]?.failure }.first,
                       missing: Set(projects.filter { failed[$0.id] != nil || unread.contains($0.id) }.map(\.name)))
    }

    func forget() {
        cache = [:]
        failed = [:]
    }

    private func isDue(_ p: Project, _ now: Date, _ isUrgent: Bool) -> Bool {
        if let f = failed[p.id] { return now.timeIntervalSince(f.at) >= Self.failedAge }
        guard let c = cache[p.id], c.activity == p.lastActivity else { return true }
        // One that's done waits for nobody once it was read, or not that much after a while.
        let states = Set(c.threads.map {
            $0.state == .ready && ($0.isRead || now.timeIntervalSince($0.since ?? .distantPast) > AgentSession.recentlyDoneWindow) ? .quiet : $0.state
        }), age = now.timeIntervalSince(c.read)
        if states.contains(.working) { return true }
        if isUrgent, states.contains(.needsYou) { return age >= Self.urgentAge }
        return age >= (states.isSubset(of: [.quiet]) ? Self.quietAge : Self.waitingAge)
    }

    private func get(_ path: String, _ headers: [String: String]) async throws -> JSONObject {
        try Task.checkCancellation()
        let answer = try await fetch(URL(string: Self.base + path)!, headers)
        try Task.checkCancellation()
        switch answer.status {
        case 200..<300: break
        case 401: throw Failure.expired
        case 403: throw Failure.refused
        case 429: throw Failure.rateLimited(answer.retryAfter)
        default: throw Failure.http(answer.status)
        }
        guard let json = answer.json else { throw Failure.badResponse }
        return json
    }

    /// The organization Claude Code is signed in to.
    static func signedInOrganization() -> String? {
        JSONFile.object(AgentFiles.home.appendingPathComponent(".claude.json"))?.object("oauthAccount")?.string("organizationUuid")
    }

    /// Session ids have a kind in front ("cse_", "session_") that differs from place to place.
    static func bareId(_ id: String) -> String { id.split(separator: "_").last.map(String.init) ?? id }

    // MARK: Answers

    /// The user's own projects, the latest active first. Nil when the answer isn't a list of projects.
    static func projects(_ json: JSONObject) -> [Project]? {
        guard json["data"] is [Any] else { return nil }
        return json.objects("data").compactMap { p in
            // The id becomes part of an address.
            guard let id = p.string("id"), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
                  p.object("membership") != nil, p.string("archived_at") == nil else { return nil }
            return Project(id: id, name: p.string("name") ?? "Claude project", emoji: p.string("icon").flatMap(emoji),
                           lastActivity: p.date("last_activity_at"))
        }
        .sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
    }

    /// Threads come in sections by status. Nil when the answer has none.
    static func threads(_ json: JSONObject, of project: Project) -> [Thread]? {
        guard json["sections"] is [Any] else { return nil }
        var seen = Set<String>()
        return json.objects("sections").flatMap { section in
            section.objects("data").compactMap { t -> Thread? in
                guard let id = t.string("id"), let state = threadState(t, section: section.string("status")),
                      seen.insert(id).inserted else { return nil }
                let sessions = t.objects("bound_sessions")
                return Thread(id: id, project: project.name, emoji: project.emoji,
                              title: sessions.lazy.compactMap { $0.string("title") }.first,
                              state: state, since: t.date("last_reply_at") ?? t.date("created_at"),
                              url: t.string("thread_url").flatMap(link),
                              sessions: Set(sessions.compactMap { $0.string("id").map(bareId) }),
                              isPrompt: t.bool("thread_waits_on_live_prompt") == true, hasDecision: !t.objects("open_decisions").isEmpty,
                              isRead: [.needsYou, .ready, .quiet].contains(state) && t.bool("has_unread") == false
                                  && t.bool("thread_waits_on_live_prompt") == false && t.objects("open_decisions").isEmpty,
                              steps: sessions.lazy.compactMap(steps).first)
            }
        }
    }

    private static func steps(_ session: JSONObject) -> RuntimeSession.Steps? {
        let total = session.count("steps_total")
        return total > 0 ? .init(done: min(session.count("steps_completed"), total), total: total) : nil
    }

    /// An icon can also be the name of a drawing that only the Claude app has.
    static func emoji(_ icon: String) -> String? {
        guard icon.count == 1, let first = icon.unicodeScalars.first?.properties else { return nil }
        return first.isEmojiPresentation || first.isEmoji && icon.unicodeScalars.count > 1 ? icon : nil
    }

    /// Nil for a thread that's over.
    private static func threadState(_ t: JSONObject, section: String?) -> Thread.State? {
        let status = t.string("thread_status") ?? section
        if status == "needs_input" || t.bool("thread_waits_on_live_prompt") == true { return .needsYou }
        if status == "working" || t.bool("thread_any_session_working") == true { return .working }
        switch status {
        case "failed": return .failed
        case "resolved", "archived": return nil
        case "review_ready": return .ready
        case _ where t.objects("bound_sessions").contains { $0.string("status_bucket") == "review_ready" }: return .ready
        default: return .quiet
        }
    }

    /// Only addresses on claude.ai are opened.
    private static func link(_ text: String) -> URL? {
        guard let url = URL(string: text, relativeTo: URL(string: "https://claude.ai"))?.absoluteURL,
              url.scheme == "https", url.host() == "claude.ai" else { return nil }
        return url
    }
}
