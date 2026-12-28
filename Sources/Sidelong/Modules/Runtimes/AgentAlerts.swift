import Foundation

/// What the user is told about an agent, and who else may tell them.
extension RuntimeSession {
    /// When work took at least this long, the user has turned to something else, so they're told that it's done.
    static let longWork: TimeInterval = 5 * 60

    /// Nil when there's nothing to tell. `delay`: how much earlier than `since` it may have been. `worked`: how long the work took
    /// that it's done with, nil when that isn't known. `isHere`: it runs on this Mac.
    func alert(since: Date?, delay: TimeInterval = 0, worked: TimeInterval?, isHere: Bool, windowed: [SessionWindow.App]) -> ModuleAlert? {
        let kind: ModuleAlert.Kind, body: String
        switch state {
        case .needsYou: (kind, body) = (.question, activity ?? "Waiting for you")
        case .done where isFailed:
            let hasFailed = local?.hasFailed == true
            // Its time changes too when the user opens and closes a dialog.
            if hasFailed, worked == nil { return nil }
            (kind, body) = (.problem, hasFailed ? lastWords ?? "Stopped with an error" : "Stopped with an error")
        case .done:
            guard let worked, worked >= Self.longWork, isSurelyDone else { return nil }
            (kind, body) = (.news, "Done after \(Fmt.duration(worked))" + (lastWords.map { ": \($0)" } ?? ""))
        case .running, .background, .queued: return nil
        }
        return ModuleAlert(ids: alertIds, kind: kind, source: .init(platform), title: agent, subtitle: title, body: AgentText.clean(body),
                           since: since, until: state == .done ? self.since.map { $0 + listedFor } : nil,
                           app: SessionWindow.app(of: self, isHere: isHere, windowed: windowed),
                           tellers: tellers(isNews: kind == .news, delay: delay, isHere: isHere, windowed: windowed))
    }

    /// The logs of some tools don't say when a turn is over. Then a minute without a word counts as done, but it may only be a
    /// long build. Nor is it news what the user stopped.
    private var isSurelyDone: Bool {
        if local?.lastEvent == .interrupted { return false }
        return source != .local || local?.tool == .claudeCode || local?.lastEvent == .turnEnd
    }

    /// What shows the notifications of the scripts that people have their tools run. Copilot CLI does it like this too.
    private static let scriptApps: Set<String> = ["com.apple.ScriptEditor2", "fr.julienxx.oss.terminal-notifier"]

    private func tellers(isNews: Bool, delay: TimeInterval, isHere: Bool, windowed: [SessionWindow.App]) -> ModuleAlert.Tellers {
        let app = SessionWindow.app(of: self, isHere: isHere, windowed: windowed)
        var apps = Set([app].compactMap { $0 })
        switch platform {
        // The threads are read once a minute while something goes on there, unless the service has a problem.
        case .claudeProjects: return .init(apps: apps.union([SessionWindow.claudeApp]), isUsual: true, headStart: max(60, delay) + 30)
        case .multica, .orca: return .init(apps: apps, isUsual: true)
        case .tool:
            if isHere { apps.formUnion(Self.scriptApps) }
            // What's done on this Mac, the Claude app only adds to Notification Center, without a banner.
            if isNews { apps.remove(SessionWindow.claudeApp) }
            return .init(apps: apps, isUsual: apps.contains(SessionWindow.claudeApp))
        }
    }
}

extension ModuleAlert.Source {
    init(_ platform: AgentPlatform) { self.init(id: platform.id, name: platform.name) }
}
