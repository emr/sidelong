import SwiftUI

/// Something that only the user knows, with the answers to choose from under it.
struct SetupQuestion<Answers: View>: View {
    let text: String
    let answers: Answers

    init(_ text: String, @ViewBuilder answers: () -> Answers) {
        self.text = text
        self.answers = answers()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { answers }
        }
    }
}

/// How the agent gets on the other computers (agent/install.sh and install.ps1).
enum AgentInstall {
    private static let folder = "https://github.com/emr/sidelong/raw/main/agent/"

    /// With this Mac's address, the agent doesn't have to look for it.
    static func command(_ os: String, mac: String?) -> String {
        os == "windows" ? (mac.map { "$env:SIDELONG_MAC='\($0)'; " } ?? "") + "irm \(folder)install.ps1 | iex"
            : "curl -fL \(folder)install.sh | sh" + (mac.map { " -s -- \($0)" } ?? "")
    }
}

extension InputDevice.Kind {
    var symbol: String { self == .mouse ? "computermouse" : "keyboard" }
}

struct ComputerIcon: View {
    /// Nil for this Mac, "" when it isn't known, "+" for one to add.
    let os: String?
    let size: CGFloat

    var body: some View {
        switch os {
        case "linux": SystemIcon(system: .linux, size: size)
        case "windows": SystemIcon(system: .windows, size: size)
        case "mac": SystemIcon(system: .mac, size: size)
        case "+": Image(systemName: "plus").font(.system(size: size)).accessibilityHidden(true)
        case nil: SystemIcon(system: .mac, size: size).accessibilityHidden(true)
        default: Image(systemName: "desktopcomputer").font(.system(size: size)).accessibilityHidden(true)
        }
    }
}

struct SetupCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(.horizontal, 18).padding(.top, 13).padding(.bottom, 14).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SetupTitle: View {
    var text = "Workspace"
    var isBusy = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "rectangle.connected.to.line.below").font(.system(size: 17)).foregroundStyle(Theme.data)
            Text(text).font(.system(size: 18, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            if isBusy { ProgressView().controlSize(.small).accessibilityLabel("Looking for computers") }
        }
    }
}

/// At the bottom, like the buttons of every card.
struct DoneButton: View {
    let store: WorkspaceStore
    var isMain = true

    var body: some View {
        Button("Done") { withAnimation(.snappy) { store.endSetup() } }.buttonStyle(CardButtonStyle(isMain: isMain)).opensOnFirstClick().padding(.top, 6)
    }
}

struct SetupButton: View {
    let title: String
    let isMain: Bool
    let action: () -> Void

    init(_ title: String, isMain: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.isMain = isMain
        self.action = action
    }

    var body: some View {
        Button(action: action) { SetupLabel(title: title, isMain: isMain) }.buttonStyle(.plain)
    }
}

struct SetupLabel: View {
    let title: String
    let isMain: Bool

    var body: some View {
        Text(title).fontWeight(.semibold).lineLimit(1).foregroundStyle(isMain ? Theme.selectedInk : Theme.ink)
            .padding(.horizontal, 14).frame(minHeight: 34)
            .background(Capsule().fill(isMain ? Theme.selected : Theme.control)).contentShape(Capsule())
    }
}
