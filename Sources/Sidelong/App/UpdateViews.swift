import SwiftUI

/// The dashboard's line for a new version. Not there when there's none.
struct UpdateRow: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if let version = updater.offer {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.data)
                    Text("Sidelong \(version)").fontWeight(.semibold).lineLimit(1)
                    Spacer(minLength: 4)
                    progress
                    MoreMenu(label: "Update options") {
                        Button("What's New") { updater.openReleaseNotes() }
                        Button("Skip This Version") { updater.skip() }.disabled(updater.flow.isBusy)
                    }
                }
                if case .failed(let message) = updater.flow.phase { ProblemLine(text: message) }
            }
            .padding(.leading, 12).padding(.trailing, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.key, style: .continuous).fill(Theme.control))
        }
    }

    @ViewBuilder private var progress: some View {
        switch updater.flow.phase {
        case .downloading(let part?): ProgressView(value: part).frame(width: 90)
        case .downloading, .checking, .installing: ProgressView().controlSize(.small)
        case .idle, .upToDate, .failed:
            Button { updater.install() } label: {
                Text("Update").fontWeight(.semibold).padding(.horizontal, 14).frame(minHeight: 34)
                    .background(Capsule().fill(Theme.selected)).contentShape(Capsule())
            }
            .buttonStyle(.plain).foregroundStyle(Theme.selectedInk)
        }
    }
}

/// The app settings' part about updates.
struct UpdateSettings: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if updater.isOn {
            Toggle("Check for updates daily", isOn: Binding { updater.checksDaily } set: { updater.checksDaily = $0 })
            HStack {
                Text("Version \(Bundle.main.version)").foregroundStyle(.secondary)
                Spacer()
                if updater.flow.isBusy {
                    ProgressView().controlSize(.small)
                } else if let version = updater.flow.available {
                    Button("Update to \(version)") { updater.install() }
                } else {
                    Button(updater.flow.phase == .upToDate ? "Up to date" : "Check now") { updater.check() }
                }
            }
            if case .failed(let message) = updater.flow.phase { ProblemLine(text: message).frame(maxWidth: 260, alignment: .leading) }
        }
    }
}

/// The menu bar's item for a new version, for when the window is closed.
struct UpdateMenuItem: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if let version = updater.offer {
            Button("Update to Sidelong \(version)") { updater.install() }.disabled(updater.flow.isBusy)
        }
    }
}
