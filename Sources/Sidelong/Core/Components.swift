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
