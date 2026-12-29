import SwiftUI

/// Opens the settings window.
struct SettingsButton: View {
    @Environment(\.showSettings) private var showSettings

    var body: some View {
        Button { showSettings(nil) } label: { Image(systemName: "slider.horizontal.3").font(.system(size: 16)).roundButton() }
            .buttonStyle(.plain).accessibilityLabel("Settings")
    }
}
