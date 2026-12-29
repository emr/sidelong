import AppKit

/// Brings the window where a session runs to the front. The Claude app, the ChatGPT app and Warp have links to the exact session, and Orca
/// switches to it (`OrcaClient.show`); of other apps the window used last comes up.
enum SessionWindow {
    static let multicaApp = "ai.multica.desktop", orcaApp = "com.stablyai.orca", claudeApp = "com.anthropic.claudefordesktop"
    static let chatGPTApp = "com.openai.codex"
    /// The apps that run the sessions of a tool, by `AgentSession.entrypoint`. Cursor kept its id as Grok Build.
    private static let toolApps = [CursorTranscripts.app: "com.todesktop.230313mzl4w4u92"]

    /// Whether there's something to open, as far as the last look at the processes tells. `windowed` are the running apps with windows.
    static func isKnown(for s: RuntimeSession, windowed: [App]) -> Bool {
        if s.url != nil || s.source == .orca || s.source == .multica { return true }
        guard let l = s.local else { return false }
        if l.link != nil || l.hostSessionId.flatMap(claudeLink) != nil || toolApp(of: l) != nil { return true }
        // Of one that another session started, only the way up to that one is known.
        return l.pid != nil && (l.isNested || target(source: s.source, entrypoint: l.entrypoint, origin: Origin(apps: apps(around: l)), windowed: windowed) != nil)
    }

    /// False when no window was found, e.g. for a session that runs detached. For an agent on a paired server, Orca itself comes up.
    @MainActor static func open(_ s: RuntimeSession) async -> Bool {
        if let url = s.url {
            if let link = claudeAppLink(url), NSWorkspace.shared.urlForApplication(toOpen: link) != nil,
               NSWorkspace.shared.open(link) { return true }
            return NSWorkspace.shared.open(url)
        }
        if let link = s.local?.link, NSWorkspace.shared.urlForApplication(toOpen: link) != nil { return NSWorkspace.shared.open(link) }
        if let link = s.local?.hostSessionId.flatMap(claudeLink) { return NSWorkspace.shared.open(link) }
        let origin: Origin = if let pid = s.local?.pid { await Task.detached { Origin(of: pid) }.value } else { Origin() }
        switch target(source: s.source, entrypoint: s.local?.entrypoint, origin: origin, windowed: windowedApps) {
        case .link(let url): return NSWorkspace.shared.open(url)
        case .app(let path): return await activate(URL(fileURLWithPath: path))
        case .appWithId(let id):
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return false }
            return await activate(app)
        case nil: return false
        }
    }

    /// The running apps that have windows.
    @MainActor static var windowedApps: [App] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { app in
            app.bundleURL.map { App(path: $0.path, id: app.bundleIdentifier ?? "") }
        }
    }

    @MainActor private static func activate(_ app: URL) async -> Bool {
        (try? await NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())) != nil
    }

    struct App: Equatable, Sendable { let path: String, id: String }
    enum Target: Equatable { case link(URL), app(path: String), appWithId(String) }

    /// The nearest app with windows that a session runs in. `windowed` are the running ones.
    static func app(around apps: [String], windowed: [App]) -> App? {
        apps.lazy.compactMap { path in windowed.first { $0.path == path } }.first
    }

    /// The app where the user sees a session, by bundle id. `isHere`: it runs on this Mac.
    static func app(of s: RuntimeSession, isHere: Bool, windowed: [App]) -> String? {
        switch s.platform {
        // It can go on in a terminal of this Mac, and what it asks there isn't in the Claude app.
        case .claudeProjects: s.isAtLocal ? app(around: s.local, windowed: windowed) ?? claudeApp : claudeApp
        case .multica: multicaApp
        case .orca: orcaApp
        case .chatGPT: isHere ? chatGPTApp : nil
        case .tool: isHere ? toolApp(of: s.local) ?? app(around: s.local, windowed: windowed) : nil
        }
    }

    private static func toolApp(of s: AgentSession?) -> String? { s?.isElsewhere == true ? nil : s?.entrypoint.flatMap { toolApps[$0] } }

    private static func app(around s: AgentSession?, windowed: [App]) -> String? {
        app(around: s.map(apps(around:)) ?? [], windowed: windowed)?.id
    }

    private static func apps(around s: AgentSession) -> [String] { (s.ancestors + s.viewers).compactMap(app(in:)) }

    /// What to open for a session without a link of its own.
    static func target(source: RuntimeSession.Source, entrypoint: String?, origin: Origin, windowed: [App]) -> Target? {
        // Orca's sessions run in a helper without windows.
        if source == .orca || entrypoint == "orca" || origin.apps.contains(where: { $0.hasSuffix("/Orca Agents.app") }) {
            return .appWithId(orcaApp)
        }
        if let app = entrypoint.flatMap({ toolApps[$0] }) { return .appWithId(app) }
        guard let app = app(around: origin.apps, windowed: windowed) else {
            return source == .multica ? .appWithId(multicaApp) : nil
        }
        // Whatever is started from a Warp tab inherits its link, also another app: it only counts when Warp is the nearest.
        if let link = origin.warpLink, app.id.hasPrefix("dev.warp.") { return .link(link) }
        return .app(path: app.path)
    }

    /// What started a session: the apps among its ancestors, nearest first, and the link to a Warp tab it inherited.
    struct Origin: Sendable {
        var apps: [String] = []
        var warpLink: URL?

        init(apps: [String] = [], warpLink: URL? = nil) { self.apps = apps; self.warpLink = warpLink }

        init(of pid: Int32) {
            let processes = ProcessTable(), ancestors = processes.ancestors(of: pid).found, viewers = processes.viewers(of: ancestors)
            apps = (ancestors + viewers).compactMap { SessionWindow.app(in: $0.path) }
            // The nearest process whose variables can be read has the tab's own. What runs in tmux has those of the tab it was started in.
            warpLink = (viewers.isEmpty ? [pid] + ancestors.map(\.pid) : viewers.map(\.pid)).lazy.compactMap { ProcessTable.variable("WARP_FOCUS_URL", of: $0) }
                .first.flatMap(SessionWindow.warpLink)
        }
    }

    /// The app an executable belongs to. Helpers are apps inside the app.
    static func app(in path: String) -> String? {
        path.range(of: ".app/").map { path[..<$0.lowerBound] + ".app" }
    }

    /// Opens a page of claude.ai in the Claude app: macOS gives its web address to the browser.
    static func claudeAppLink(_ url: URL) -> URL? {
        guard url.scheme == "https", url.host() == "claude.ai",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        parts.scheme = "claude"
        return parts.url
    }

    /// Opens a session of the Claude app, in its own window if it has one.
    static func claudeLink(_ id: String) -> URL? {
        guard id.wholeMatch(of: #/local_[A-Za-z0-9-]{1,64}/#) != nil else { return nil }
        return URL(string: "claude://code/continue?session=\(id)")
    }

    /// Warp gives each tab a link. A session can be started with any value, so only one that looks like Warp's is opened.
    static func warpLink(_ text: String) -> URL? {
        text.wholeMatch(of: #/warp(preview|dev|oss)?://session/[0-9a-f]{32}/#) == nil ? nil : URL(string: text)
    }
}

private extension RuntimeSession {
    /// What it's at is what the coding tool's session behind it does.
    var isAtLocal: Bool { local.map { $0.status == .waiting || $0.since != nil && $0.since == since } ?? false }
}
