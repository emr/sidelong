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

/// A "…" button for facts and actions that are rarely needed. The dots are at its right edge, where the row ends.
struct MoreMenu<Items: View>: View {
    /// What it's for, for VoiceOver: "Displays options".
    let label: String
    @ViewBuilder let items: Items

    var body: some View {
        Menu { items } label: { Image(systemName: "ellipsis").font(.system(size: 14))
            .frame(width: 44, height: 36, alignment: .trailing).contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).tint(Theme.secondary)
            .fixedSize().accessibilityLabel(label)
    }
}
