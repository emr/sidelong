import SwiftUI

/// Which clouds are read. Claude Projects are off until the user turns them on.
struct RuntimesSettings: View {
    @ObservedObject var module: RuntimesModule

    var body: some View {
        Section {
            Toggle(isOn: Binding { module.showsClaudeProjects } set: { module.setShowsClaudeProjects($0) }) {
                SettingLabel("Claude Projects", "Sends your Claude login to a service of Anthropic that isn't documented. Anthropic's terms reserve that login for its own apps.")
            }
            trouble(with: .claudeProjects)
        }
        if CopilotCloud.toolPath != nil {
            Section {
                Toggle(isOn: Binding { module.showsCopilotCloud } set: { module.setShowsCopilotCloud($0) }) {
                    SettingLabel("Copilot's cloud agent", "The GitHub CLI asks GitHub for its tasks.")
                }
                trouble(with: .copilotCloud)
            }
        }
    }

    @ViewBuilder private func trouble(with cloud: RuntimeSession.Source) -> some View {
        if let text = module.cloudTroubles[cloud] { ProblemLine(text: text) }
    }
}

/// Menu-bar dropdown items: the agents at work or waiting, by platform. A click opens the window of one that has one.
struct RuntimesMenuItems: View {
    @ObservedObject var module: RuntimesModule

    var body: some View {
        ForEach(module.platforms(now: Date())) { p in
            ForEach(p.groups.filter { $0.mark != .idle && $0.mark != .finished }) { g in
                let text = AgentText.clean(line(g, p.platform), max: 90), s = g.items[0].session
                if module.canOpenWindow(of: s) { Button(text) { Task { _ = await module.openWindow(of: s) } } } else { Text(text) }
            }
        }
        let machines = module.machines
        if machines.count > 1 { Text("Computers: \(machines.filter(\.isOnline).count) of \(machines.count) online") }
    }

    private func line(_ g: PlatformStatus.Group, _ platform: AgentPlatform) -> String {
        guard g.items.count == 1 else {
            let marks = PlatformStatus.Mark.allCases.filter { $0 != .idle && g.count($0) > 0 }.map { "\($0.text)\(g.count($0))" }
            return "\(marks.joined(separator: " ")) \(platform.name): \(g.name)"
        }
        let s = g.items[0].session
        // A session's title says little about why it needs you; its headline does.
        return "\(g.mark.text) \(platform.name): \(g.name)" + ((s.local != nil ? s.activity : s.title).map { " · \($0)" } ?? "")
    }
}
