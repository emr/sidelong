import SwiftUI

/// "● 3": a count whose symbol and colour say what it counts. Shows nothing for zero.
struct CountBadge: View {
    let symbol: String
    let count: Int
    let color: Color
    /// What it counts, for the tooltip and VoiceOver.
    let label: String

    var body: some View {
        if count > 0 {
            HStack(spacing: 3) {
                Image(systemName: symbol).imageScale(.small)
                Text("\(count)").monospacedDigit().fontWeight(.semibold)
            }
            .font(.callout).foregroundStyle(color).fixedSize()
            .help("\(count) \(label)")
            .accessibilityElement(children: .ignore).accessibilityLabel("\(count) \(label)")
        }
    }
}

/// The "…" button in a section header, for facts and actions that are rarely needed.
struct MoreMenu<Items: View>: View {
    @ViewBuilder let items: Items

    var body: some View {
        Menu { items } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize().help("More")
    }
}
