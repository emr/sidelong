import Foundation

/// The service behind the user's Claude Projects, which run in Claude's cloud, asked with Claude Code's login. Off until the user
/// turns it on: it isn't documented, so it can change or stop at any time. Read-only. Cancel the task to stop before its next request.
struct ClaudeProjectsService: Sendable {
    struct Project: Equatable, Sendable {
        let id: String, name: String
        /// Its icon, when that's an emoji.
        var emoji: String? = nil
        let lastActivity: Date?
        var isArchived = false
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

    /// The user's answer.
    static var isAllowed: Bool {
        get { UserDefaults.standard.bool(forKey: "runtimes.claudeProjects") }
        set {
            UserDefaults.standard.set(newValue, forKey: "runtimes.claudeProjects")
            NotificationCenter.default.post(name: hasChanged, object: nil)
        }
    }
    static let hasChanged = Notification.Name("claudeProjectsHasChanged")

    /// Whether other modules may ask it too. Not while Agents is turned off, because the switch for this is there.
    static var isOn: Bool { isAllowed && !(UserDefaults.standard.stringArray(forKey: "app.disabledModules") ?? []).contains("runtimes") }

    private static let base = "https://api.anthropic.com/v1/code/channels"
    private let login: @Sendable () -> ClaudeLogin?
    private let organization: @Sendable () -> String?
    private let fetch: Fetch

    init(login: @escaping @Sendable () -> ClaudeLogin? = { ClaudeLogin.read() },
         organization: @escaping @Sendable () -> String? = { ClaudeProjectsService.signedInOrganization() },
         fetch: @escaping Fetch = { try await PrivateRequest.get($0, headers: $1) }) {
        self.login = login
        self.organization = organization
        self.fetch = fetch
    }

    /// What each request needs. Off the main actor, because it reads the login.
    func headers(now: Date) throws -> [String: String] {
        guard let login = self.login() else { throw Failure.notSignedIn }
        guard login.expires.map({ $0 > now }) ?? true else { throw Failure.expiredBefore }
        var headers = login.headers
        headers["anthropic-version"] = "2023-06-01"         // without it, the service answers 400
        headers["x-organization-uuid"] = organization()
        return headers
    }

    /// The user's own projects, the latest active first.
    func projects(_ headers: [String: String]) async throws -> [Project] {
        guard let all = Self.projects(try await get("?scope=all", headers)) else { throw Failure.badResponse }
        return all
    }

    /// "/threads" of a project, for example.
    func get(_ path: String, of project: Project, _ headers: [String: String]) async throws -> JSONObject { try await get("/\(project.id)\(path)", headers) }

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

    /// Nil when the answer isn't a list of projects.
    static func projects(_ json: JSONObject) -> [Project]? {
        guard json["data"] is [Any] else { return nil }
        return json.objects("data").compactMap { p in
            // The id becomes part of an address.
            guard let id = p.string("id"), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
                  p.object("membership") != nil else { return nil }
            return Project(id: id, name: p.string("name") ?? "Claude project", emoji: p.string("icon").flatMap(emoji),
                           lastActivity: p.date("last_activity_at"), isArchived: p.string("archived_at") != nil)
        }
        .sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
    }

    /// An icon can also be the name of a drawing that only the Claude app has.
    static func emoji(_ icon: String) -> String? {
        guard icon.count == 1, let first = icon.unicodeScalars.first?.properties else { return nil }
        return first.isEmojiPresentation || first.isEmoji && icon.unicodeScalars.count > 1 ? icon : nil
    }
}
