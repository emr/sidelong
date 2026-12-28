import SwiftUI
import IOKit.hid

/// macOS only lets Sidelong see key presses, and switch some of Logitech's devices, once the user allows it in System Settings.
enum InputMonitoring {
    static var isAllowed: Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }
    /// Shows the system prompt the first time; after a refusal only System Settings can change it.
    static func request() { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }
    @MainActor static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }
}

/// macOS only lets Sidelong do this once the user allows it in System Settings.
struct InputMonitoringProblem: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProblemLine(text: text)
            SetupButton("Open Settings", isMain: true) {
                InputMonitoring.request()       // puts Sidelong in the list there
                InputMonitoring.openSettings()
            }
        }
    }
}
