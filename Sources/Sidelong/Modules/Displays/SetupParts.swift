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
        .padding(.vertical, 2)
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

/// A computer, with what can be done about it.
struct SetupRow<Trailing: View>: View {
    let os: String, name: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            ComputerIcon(os: os, size: 14).foregroundStyle(Theme.secondary).frame(width: 20)
            Text(name).lineLimit(1)
            Spacer(minLength: 4)
            trailing
        }
        .frame(minHeight: 34)
    }
}

struct SetupTitle: View {
    var text = "Workspace"

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "rectangle.connected.to.line.below").font(.system(size: 17)).foregroundStyle(Theme.data)
            Text(text).font(.system(size: 18, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
        }
    }
}
