import SwiftUI

/// The settings' page about notifications.
struct NotificationSettings: View {
    @EnvironmentObject var alerts: AlertCenter

    var body: some View {
        Section {
            Toggle("Notify when something needs you", isOn: Binding { alerts.isOn } set: { alerts.setOn($0) })
                .task { await alerts.checkPermission() }
                // The user may come back from macOS's settings.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await alerts.checkPermission() } }
            if alerts.isOn {
                if alerts.isBlocked {
                    HStack {
                        ProblemLine(text: "Turned off in macOS")
                        Spacer(minLength: 8)
                        Button("Open Settings") { alerts.openSystemSettings() }
                    }
                }
                Toggle("Also when long work is done", isOn: $alerts.showsNews)
            }
        }
        if alerts.isOn, !alerts.sources.isEmpty {
            Section("Notify About") {
                ForEach(alerts.sources) { source in
                    Picker(source.name, selection: Binding { alerts.choice(for: source) } set: { alerts.choose($0, for: source) }) {
                        ForEach(AlertCenter.Choice.allCases.filter { source.isToldElsewhere || $0 != .unlessTold }, id: \.self) { Text($0.name).tag($0) }
                    }
                }
            }
        }
    }
}

private extension AlertCenter.Choice {
    var name: String {
        switch self {
        case .unlessTold: "Unless its app does"
        case .always: "Always"
        case .never: "Never"
        }
    }
}
