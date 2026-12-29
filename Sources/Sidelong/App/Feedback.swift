import SwiftUI
import AppKit

/// What users can tell the project: each is a form on GitHub (`.github/ISSUE_TEMPLATE`), which opens in the browser. Sidelong sends
/// nothing itself.
enum Feedback: String, CaseIterable {
    case problem, idea

    /// The form, with this in its field for the versions. Only a problem's form has one.
    func form(details: String? = nil) -> URL {
        var url = URLComponents(string: "https://github.com/emr/sidelong/issues/new")!
        url.queryItems = [.init(name: "template", value: "\(rawValue).yml")]
        if self == .problem, let details { url.queryItems?.append(.init(name: "details", value: details)) }
        return url.url!
    }

    /// What helps to find a problem. Only what every Mac of its kind has too: no names, and nothing of what the user works on.
    static func details(version: String, isRelease: Bool, macOS: OperatingSystemVersion, hasPanel: Bool, modules: [String]) -> String {
        let system = "macOS \(macOS.majorVersion).\(macOS.minorVersion)" + (macOS.patchVersion > 0 ? ".\(macOS.patchVersion)" : "")
        return ["Sidelong \(version)" + (isRelease ? "" : ", built from source"),
                "\(system), \(processor)",
                "Side panel \(hasPanel ? "on" : "off")",
                "Modules: \(modules.isEmpty ? "none" : modules.joined(separator: ", "))"].joined(separator: "\n")
    }

    private static var processor: String {
        #if arch(arm64)
        return "Apple silicon"
        #else
        return "Intel processor"
        #endif
    }
}

/// The settings' page about feedback. It shows all that a form gets filled in with, before the browser opens it.
struct FeedbackSettings: View {
    @EnvironmentObject var modules: ModuleRegistry
    @EnvironmentObject var panel: SidePanel
    @State private var hasDetails = true

    private var details: String {
        Feedback.details(version: Bundle.main.version, isRelease: Updater.shared.isOn, macOS: ProcessInfo.processInfo.operatingSystemVersion,
                         hasPanel: panel.isEnabled, modules: modules.enabled.map(\.title))
    }

    var body: some View {
        Section {
            LabeledContent {
                Button("Report…") { NSWorkspace.shared.open(Feedback.problem.form(details: hasDetails ? details : nil)) }
            } label: {
                SettingLabel("Problem", "Something doesn't work or looks wrong.")
            }
            Toggle(isOn: $hasDetails) { SettingLabel("Fill in about this Mac", details) }
        }
        Section {
            LabeledContent {
                Button("Suggest…") { NSWorkspace.shared.open(Feedback.idea.form()) }
            } label: {
                SettingLabel("Idea", "Something Sidelong could do, or do better.")
            }
        } footer: {
            Text("Your browser opens a form on GitHub, where you need an account. Everyone can read what you submit there.")
                .foregroundStyle(.secondary)
        }
    }
}
