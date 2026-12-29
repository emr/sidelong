import SwiftUI

/// A page of the settings window.
struct SettingsPage: Identifiable {
    /// A module's begin with its id.
    let id: String
    let title: String
    /// SF Symbol name.
    let symbol: String
    /// It came on screen, or left it, also because the window closed.
    var opened: @MainActor () -> Void = {}
    var closed: @MainActor () -> Void = {}
    /// The rows or sections of a `Form`.
    let content: @MainActor () -> AnyView
}

/// A step of the introduction: a picture, or something to do, over a title and a line of text.
struct IntroStep: Identifiable {
    /// A question that the buttons answer, instead of going on.
    struct Choice {
        let yes: String, no: String
        /// After a yes there's more to do in this step.
        var staysOnYes = false
        let answer: @MainActor (Bool) -> Void
    }

    let id: String
    let title: String
    let text: String
    /// Nil when there's nothing to answer, or not any more.
    var choice: Choice? = nil
    /// It needs the room of the text too.
    var isLarge = false
    var opened: @MainActor () -> Void = {}
    var closed: @MainActor () -> Void = {}
    let content: @MainActor () -> AnyView
}

extension EnvironmentValues {
    /// Opens the settings window, at the page with this id if there's one.
    @Entry var showSettings: @MainActor (_ page: String?) -> Void = { _ in }
}

/// The name of a switch, with what it does under it.
struct SettingLabel: View {
    let title: String
    let text: String

    init(_ title: String, _ text: String) { (self.title, self.text) = (title, text) }

    var body: some View {
        // A form shows the second one smaller and paler.
        Text(title)
        Text(text)
    }
}
