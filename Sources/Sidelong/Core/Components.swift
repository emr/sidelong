import SwiftUI

/// The app's mark: two eyes looking sideways.
struct Logo: View {
    var size: CGFloat = 30

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225).fill(Theme.attention)
            .overlay {
                HStack(spacing: size * 0.047) { eye; eye }
            }
            .frame(width: size, height: size)
            .accessibilityElement().accessibilityLabel("Sidelong")
    }

    private var eye: some View {
        Capsule().fill(.white).frame(width: size * 0.258, height: size * 0.625)
            .overlay { Circle().fill(Theme.attentionInk).frame(width: size * 0.164).offset(x: size * 0.035) }
    }
}

/// A segmented control with touch-sized segments.
struct TabPicker<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var height: CGFloat = 28

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let o = options[i]
                let selected = o.value == selection
                Button { selection = o.value } label: {
                    Text(o.title).font(.boardSmall.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.ink : Theme.secondary)
                        .padding(.horizontal, 10).frame(minHeight: height)
                        .background(Capsule().fill(selected ? Theme.surfaceRaised : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2).background(Capsule().fill(Theme.control)).fixedSize()
    }
}

extension View {
    /// Lets a click on the window do its work while another app is in front, instead of only activating the window.
    @ViewBuilder func opensOnFirstClick() -> some View {
        if #available(macOS 15.0, *) { allowsWindowActivationEvents(true) } else { self }
    }
}

extension Text {
    /// A time of `Fmt`, which VoiceOver says in words.
    init(time: String) { self = Text(time).accessibilityLabel(Fmt.spoken(time)) }
}

/// A problem that needs a line of its own.
struct ProblemLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.boardSmall)
    }
}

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

/// Shows the rest of a list.
struct MoreButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button { withAnimation(.snappy, action) } label: {
            Label("\(count)", systemImage: "chevron.down").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).opensOnFirstClick().accessibilityLabel("\(count) more")
    }
}

/// A small button in a line of text or of a setup.
struct PillButton: View {
    let title: String
    let isMain: Bool
    let action: () -> Void

    init(_ title: String, isMain: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.isMain = isMain
        self.action = action
    }

    var body: some View {
        Button(action: action) { PillLabel(title: title, isMain: isMain) }.buttonStyle(.plain)
    }
}

struct PillLabel: View {
    let title: String
    let isMain: Bool

    var body: some View {
        Text(title).fontWeight(.semibold).lineLimit(1).foregroundStyle(isMain ? Theme.selectedInk : Theme.ink)
            .padding(.horizontal, 14).frame(minHeight: 34)
            .background(Capsule().fill(isMain ? Theme.selected : Theme.control))
            // 44 pt for a finger, more than it shows.
            .padding(.vertical, 5).contentShape(Rectangle()).padding(.vertical, -5)
    }
}
