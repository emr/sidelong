import AppKit

/// Brings the window where a session runs to the front. The Claude app, the ChatGPT app and Warp have links to the exact session, and Orca
/// switches to it (`OrcaClient.show`); of other apps the window used last comes up.
enum SessionWindow {
    static let multicaApp = "ai.multica.desktop", orcaApp = "com.stablyai.orca"

    /// Whether there may be something to open. What runs a session is looked up when it's opened.
    static func isKnown(for s: RuntimeSession) -> Bool {
        s.url != nil || s.local?.link != nil || s.local?.pid != nil || s.source == .orca || s.source == .multica
    }

    /// False when no window was found, e.g. for a session inside tmux. For an agent on a paired server, Orca itself comes up.
    @MainActor static func open(_ s: RuntimeSession) async -> Bool {
        if let url = s.url {
            if let link = claudeAppLink(url), NSWorkspace.shared.urlForApplication(toOpen: link) != nil,
               NSWorkspace.shared.open(link) { return true }
            return NSWorkspace.shared.open(url)
        }
        if let link = s.local?.link, NSWorkspace.shared.urlForApplication(toOpen: link) != nil { return NSWorkspace.shared.open(link) }
        if let link = s.local?.hostSessionId.flatMap(claudeLink) { return NSWorkspace.shared.open(link) }
        let origin: Origin = if let pid = s.local?.pid { await Task.detached { Origin(of: pid) }.value } else { Origin() }
        let windowed = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { app in
            app.bundleURL.map { App(path: $0.path, id: app.bundleIdentifier ?? "") }
        }
        switch target(source: s.source, entrypoint: s.local?.entrypoint, origin: origin, windowed: windowed) {
        case .link(let url): return NSWorkspace.shared.open(url)
        case .app(let path): return await activate(URL(fileURLWithPath: path))
        case .appWithId(let id):
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return false }
            return await activate(app)
        case nil: return false
        }
    }

    @MainActor private static func activate(_ app: URL) async -> Bool {
        (try? await NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())) != nil
    }

    struct App: Equatable, Sendable { let path: String, id: String }
    enum Target: Equatable { case link(URL), app(path: String), appWithId(String) }

    /// What to open for a session without a link of its own. `windowed` are the running apps that have windows.
    static func target(source: RuntimeSession.Source, entrypoint: String?, origin: Origin, windowed: [App]) -> Target? {
        // Orca's sessions run in a helper without windows.
        if source == .orca || entrypoint == "orca" || origin.apps.contains(where: { $0.hasSuffix("/Orca Agents.app") }) {
            return .appWithId(orcaApp)
        }
        guard let app = origin.apps.lazy.compactMap({ path in windowed.first { $0.path == path } }).first else {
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
            let ancestors = ProcessTable().ancestors(of: pid).found
            apps = ancestors.compactMap { SessionWindow.app(in: $0.path) }
            // The nearest process whose variables can be read has the tab's own.
            warpLink = ([pid] + ancestors.map(\.pid)).lazy.compactMap { ProcessTable.variable("WARP_FOCUS_URL", of: $0) }.first
                .flatMap(SessionWindow.warpLink)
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
