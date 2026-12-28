import Foundation

/// What the user is told about an agent, and who else may tell them.
extension RuntimeSession {
    /// When work took at least this long, the user has turned to something else, so they're told that it's done.
    static let longWork: TimeInterval = 5 * 60

    /// Nil when there's nothing to tell. `worked`: how long its last turn took. `isHere`: it runs on this Mac.
    func alert(since: Date?, worked: TimeInterval?, isHere: Bool, windowed: [SessionWindow.App]) -> ModuleAlert? {
        let kind: ModuleAlert.Kind, body: String
        switch state {
        case .needsYou: (kind, body) = (isFailed ? .problem : .question, activity ?? "Waiting for you")
        case .done where isFailed: (kind, body) = (.problem, "Stopped with an error")
        case .done:
            guard let worked, worked >= Self.longWork else { return nil }
            (kind, body) = (.news, "Done after \(Fmt.duration(worked))" + (lastWords.map { ": \($0)" } ?? ""))
        case .running, .background, .queued: return nil
        }
        return ModuleAlert(ids: alertIds, kind: kind, source: .init(platform), title: agent, subtitle: title, body: AgentText.clean(body),
                           since: since, app: SessionWindow.app(of: self, isHere: isHere, windowed: windowed),
                           tellers: tellers(isHere: isHere, windowed: windowed))
    }

    /// Claude's app on the iPhone, whose notifications macOS can show on the Mac too.
    private static let claudePhoneApp = "com.anthropic.claude"
    /// What shows the notifications of the scripts that people have their tools run. Copilot CLI does it like this too.
    private static let scriptApps: Set<String> = ["com.apple.ScriptEditor2", "fr.julienxx.oss.terminal-notifier"]

    private func tellers(isHere: Bool, windowed: [SessionWindow.App]) -> ModuleAlert.Tellers {
        let app = SessionWindow.app(of: self, isHere: isHere, windowed: windowed)
        var apps = Set([app].compactMap { $0 })
        switch platform {
        // The threads are asked about once a minute at most.
        case .claudeProjects: return .init(apps: apps.union([Self.claudePhoneApp]), isUsual: true, headStart: 90)
        case .multica, .orca: return .init(apps: apps, isUsual: true)
        case .tool(let tool):
            if tool == .claudeCode { apps.insert(Self.claudePhoneApp) }
            if isHere { apps.formUnion(Self.scriptApps) }
            return .init(apps: apps, isUsual: app == SessionWindow.claudeApp)
        }
    }
}

extension ModuleAlert.Source {
    init(_ platform: AgentPlatform) { self.init(id: platform.id, name: platform.name) }
}
