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

struct BarPart: Identifiable, Equatable { let id: String; let value: Double; let color: Color }

/// Gray rows in place of ones that are still being read: as many as fit, or a few when nothing says how tall it should be.
/// They're right of the line, where every row has its text. They stand still, because an animation would redraw the window
/// all the time.
struct SkeletonRows: View {
    var rowHeight: CGFloat = 36
    private static let widths: [CGFloat] = [0.42, 0.58, 0.35, 0.5]

    var body: some View {
        Canvas { context, size in
            let left = size.width / 2 + NowLine.gap, width = size.width - left
            for i in 0..<max(Int((size.height - 5) / rowHeight + 0.5), 0) {   // only whole bars
                let y = (CGFloat(i) + 0.5) * rowHeight - 5
                let bars = [CGRect(x: left, y: y, width: width * Self.widths[i % Self.widths.count], height: 10),
                            CGRect(x: size.width - 30, y: y, width: 30, height: 10)]
                for bar in bars { context.fill(Path(roundedRect: bar, cornerRadius: 4), with: .color(Theme.skeleton)) }
            }
        }
        .frame(minHeight: 0, idealHeight: rowHeight * 5, maxHeight: .infinity)
        .accessibilityElement().accessibilityLabel("Loading")
    }
}

/// The skeleton of a chart by day with its numbers, and rows below them.
struct SkeletonDays: View {
    private static let days: [CGFloat] = [0.35, 0.5, 0.3, 0.62, 0.7, 0.45, 0.2, 0.55, 0.8, 0.6, 0.4, 0.66, 0.3, 0.5, 0.75]

    var body: some View {
        VStack(spacing: 8) {
            NowRow {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(Self.days.indices, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 2).fill(Theme.skeleton).frame(height: 132 * Self.days[i])
                    }
                }
                .padding(.trailing, 4).frame(height: 132, alignment: .bottom)
            } present: {
                VStack(alignment: .leading, spacing: 12) {
                    bar(width: 74, height: 10)
                    bar(width: 104, height: 26)
                    bar(width: 124, height: 26)
                }
                .frame(height: 132, alignment: .bottomLeading)
            }
            SkeletonRows()
        }
        .accessibilityElement().accessibilityLabel("Loading")
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(Theme.skeleton).frame(width: width, height: height)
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
