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
            .font(.board).foregroundStyle(color).fixedSize()
            .help("\(count) \(label)")
            .accessibilityElement(children: .ignore).accessibilityLabel("\(count) \(label)")
        }
    }
}

/// The "…" button in a section header, for facts and actions that are rarely needed.
struct MoreMenu<Items: View>: View {
    @ViewBuilder let items: Items

    var body: some View {
        Menu { items } label: { Image(systemName: "ellipsis").font(.system(size: 14)).frame(width: 30, height: 30).contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).tint(Theme.secondary)
            .fixedSize().help("More")
    }
}
