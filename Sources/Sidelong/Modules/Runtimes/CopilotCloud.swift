import Foundation

/// The tasks of GitHub's Copilot cloud agent. The GitHub CLI asks for them with its own login, which Sidelong never sees.
actor CopilotCloud {
    struct Task: Equatable, Sendable {
        enum State: String, Sendable {
            case queued, working = "in_progress", needsYou = "waiting_for_user", done = "completed", failed, timedOut = "timed_out", stopped = "cancelled", paused = "idle"
        }
        let id: String, title: String?
        /// Without its owner, as a folder on a computer is called.
        var repository: String?
        let state: State
        /// Nil when it was continued since: when that began isn't told.
        let started: Date?
        let updated: Date?
        let url: URL?
    }

    /// The tasks as they were read last, and what to make of the next reading: which problem to show, and when to ask again.
    struct Followed {
        /// Nil until they were read once: without a plan or a login they can't be, which is no problem.
        private(set) var tasks: [Task]?
        private(set) var read: Date?
        private var failsSince: Date?

        mutating func take(_ result: Result<[Task], Error>, now: Date) -> (problem: String?, wait: TimeInterval) {
            switch result {
            case .success(let new):
                (tasks, read, failsSince) = (new, now, nil)
                return (nil, CopilotCloud.wait(after: new))
            case .failure(let error):
                let since = failsSince ?? now, problem = error.localizedDescription
                failsSince = since
                // What it read is too old by now.
                if now.timeIntervalSince(since) > 3600 { tasks = nil }
                let isShown = tasks?.isEmpty == false && !problem.contains("error connecting")
                return (isShown ? problem : nil, tasks == nil && CopilotCloud.isRefused(error) ? 30 * 60 : 5 * 60)
            }
        }
    }

    static let hostId = "copilot-cloud"
    static var toolPath: String? {
        CommandLineTool.find(["/opt/homebrew/bin/gh", "/usr/local/bin/gh", AgentFiles.home.appendingPathComponent(".local/bin/gh").path])
    }

    /// Of repositories, by number; nil inside for one that can't be read.
    private var names: [Int: String?] = [:]

    /// Those of the last day.
    func tasks(now: Date = Date()) async throws -> [Task] {
        guard let gh = Self.toolPath else { throw CommandLineTool.Failure(message: "not installed") }
        let since = now.addingTimeInterval(-PlatformStatus.lately).ISO8601Format()
        let reading: [(task: Task, repository: Int?)]
        do {
            reading = try Self.tasks(try await api(gh, "/agents/tasks?per_page=50&sort=updated_at&since=\(since)"))
        } catch where Self.isRefused(error) {
            // The way of the CLI itself. If that fails too, the first reason is the one that tells something. Its ids are others,
            // so it isn't for when the service just has a problem.
            guard let data = try? await CommandLineTool.run(gh, ["agent-task", "list", "--limit", "30", "--json", Self.listed.joined(separator: ",")]),
                  let list = Self.list(data) else { throw error }
            return list.filter { $0.updated.map { now.timeIntervalSince($0) < PlatformStatus.lately } ?? true }
        }
        var tasks: [Task] = []
        for (var task, id) in reading {
            if task.repository == nil, let id {
                if names[id] == nil {
                    do { names[id] = .some(JSONFile.object(try await api(gh, "/repositories/\(id)"))?.string("name")) }
                    catch { if Self.isRefused(error) { names[id] = .some(nil) } }
                }
                task.repository = names[id] ?? nil
            }
            tasks.append(task)
        }
        return tasks
    }

    private func api(_ gh: String, _ path: String) async throws -> Data {
        try await CommandLineTool.run(gh, ["api", "--hostname", "github.com", path])
    }

    /// The user isn't signed in, or may not read it. Everything else can work the next time.
    static func isRefused(_ error: Error) -> Bool {
        let text = (error as? CommandLineTool.Failure)?.output ?? error.localizedDescription
        return !text.contains("rate limit") && ["gh auth login", "(HTTP 401)", "(HTTP 403)", "(HTTP 404)"].contains { text.contains($0) }
    }

    /// The answer of GitHub's API, with the repository's number for a task that doesn't name it.
    static func tasks(_ data: Data) throws -> [(task: Task, repository: Int?)] {
        guard let answer = JSONFile.object(data), answer["tasks"] is [Any] else { throw CommandLineTool.Failure(message: "no answer") }
        return answer.objects("tasks").compactMap { t in
            guard let id = t.string("id"), let state = t.string("state").flatMap(Task.State.init) else { return nil }
            let url = t.string("html_url").flatMap(link), path = url?.pathComponents ?? []       // "/", owner, repository, "tasks", id
            let updated = t.date("updated_at") ?? t.date("created_at")
            return (Task(id: id, title: t.string("name"), repository: path.count > 4 ? path[2] : nil, state: state,
                         started: t.count("session_count") > 1 ? nil : t.date("created_at"), updated: updated, url: url),
                    t.object("repository")?.whole("id"))
        }
    }

    private static let listed = ["id", "name", "state", "repository", "createdAt", "updatedAt", "pullRequestUrl"]

    /// What `gh agent-task list` prints, a preview.
    static func list(_ data: Data) -> [Task]? {
        guard let tasks = (try? JSONSerialization.jsonObject(with: data)) as? [JSONObject] else { return nil }
        return tasks.compactMap { t in
            guard let id = t.string("id"), let state = t.string("state").flatMap({ Task.State(rawValue: $0.lowercased()) }) else { return nil }
            return Task(id: id, title: t.string("name"), repository: t.string("repository")?.split(separator: "/").last.map(String.init), state: state,
                        started: t.date("createdAt"), updated: t.date("updatedAt") ?? t.date("createdAt"), url: t.string("pullRequestUrl").flatMap(link))
        }
    }

    private static func link(_ text: String) -> URL? { URL(string: text).flatMap { $0.scheme == "https" && $0.host() == "github.com" ? $0 : nil } }

    /// How long to wait before the next reading.
    static func wait(after tasks: [Task]) -> TimeInterval {
        if tasks.contains(where: { [.queued, .working, .needsYou].contains($0.state) }) { return 60 }
        return tasks.isEmpty ? 15 * 60 : 5 * 60
    }

    static func lineId(_ t: Task) -> String { "\(hostId):\(t.id)" }

    /// The row of the tasks, nil without any.
    static func row(_ tasks: [Task], now: Date) -> RuntimeHost? {
        guard !tasks.isEmpty else { return nil }
        var host = RuntimeHost(id: hostId, name: "GitHub", isCloud: true, isOnline: true)
        for t in tasks {
            let id = lineId(t), name = t.repository ?? "GitHub"
            let isNew = now.timeIntervalSince(t.updated ?? .distantPast) < AgentSession.recentlyDoneWindow
            let failure: String? = switch t.state { case .failed: "Stopped with an error"; case .timedOut: "Took too long"; default: nil }
            let state: RuntimeSession.State? = switch t.state {
            case .queued: .queued
            case .working: .running
            case .needsYou: .needsYou
            case .done, .failed, .timedOut: isNew ? .done : nil
            case .stopped, .paused: nil
            }
            guard let state else {
                // Who stopped it knows.
                host.idle.append(IdleAgent(id: id, name: name, title: t.title, source: .copilotCloud, lastActive: t.updated, url: t.url,
                                           isRead: t.state == .stopped, failure: failure))
                continue
            }
            host.sessions.append(RuntimeSession(
                id: id, source: .copilotCloud, agent: name, title: t.title, state: state, since: state == .running ? t.started ?? t.updated : t.updated,
                activity: failure, said: t.state == .timedOut ? failure : nil, folder: nil, url: t.url, isFailed: failure != nil))
        }
        return host
    }
}
