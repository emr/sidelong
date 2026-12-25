import SwiftUI
import Charts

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

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let o = options[i]
                let selected = o.value == selection
                Button { selection = o.value } label: {
                    Text(o.title).font(.boardSmall.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.ink : Theme.secondary)
                        .padding(.horizontal, 10).frame(minHeight: 28)
                        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Theme.surfaceRaised : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2).background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface)).fixedSize()
    }
}

/// Large numbers side by side, e.g. today, week and month. Tapping any of them opens the details of all.
struct BigNumbers: View {
    struct Item { let title: String, value: String, details: String }
    let items: [Item]
    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(alignment: .top, spacing: 12) {
                ForEach(items, id: \.title) { i in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(i.title).font(.boardSmall).foregroundStyle(Theme.secondary)
                        Text(i.value).font(.system(size: 25, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                        if isOpen {
                            Text(i.details).font(.boardSmall.monospacedDigit()).foregroundStyle(Theme.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct BarPart: Identifiable { let id: String; let value: Double; let color: Color }

/// A name, a bar and a value. The bar can be split into parts; `total` is the value a full-width bar stands for.
struct BarRow<Name: View>: View {
    let parts: [BarPart]
    let total: Double
    let value: String
    var nameWidth: CGFloat = 120
    @ViewBuilder let name: Name

    var body: some View {
        HStack(spacing: 8) {
            name.frame(width: nameWidth, alignment: .leading)
            GeometryReader { g in
                let gaps = CGFloat(max(parts.count - 1, 0))
                let width = max(g.size.width - gaps, 0)
                HStack(spacing: 1) {
                    ForEach(parts) { p in
                        RoundedRectangle(cornerRadius: 1.5).fill(p.color)
                            .frame(width: max(width * p.value / max(total, .leastNonzeroMagnitude), 1))
                    }
                }
            }
            .frame(height: 7)
            Text(value).fontWeight(.semibold).monospacedDigit().lineLimit(1).fixedSize()
                .frame(width: 52, alignment: .trailing)
        }
        .font(.board).frame(minHeight: 30)
    }
}

/// A small spinner that keeps its space while there's nothing to load, so what's next to it doesn't move.
struct Spinner: View {
    let isOn: Bool

    var body: some View {
        Color.clear.frame(width: 16, height: 16).overlay { if isOn { ProgressView().controlSize(.small) } }
    }
}

/// Gray rows in place of ones that are still being read: as many as fit, or a few when nothing says how tall it should be.
/// They stand still, because an animation would redraw the window all the time.
struct SkeletonRows: View {
    var rowHeight: CGFloat = 30
    private static let widths: [CGFloat] = [0.42, 0.58, 0.35, 0.5]

    var body: some View {
        Canvas { context, size in
            for i in 0..<max(Int((size.height - 5) / rowHeight + 0.5), 0) {   // only whole bars
                let y = (CGFloat(i) + 0.5) * rowHeight - 5
                let bars = [CGRect(x: 0, y: y, width: size.width * Self.widths[i % Self.widths.count], height: 10),
                            CGRect(x: size.width - 34, y: y, width: 34, height: 10)]
                for bar in bars { context.fill(Path(roundedRect: bar, cornerRadius: 4), with: .color(Theme.skeleton)) }
            }
        }
        .frame(minHeight: 0, idealHeight: rowHeight * 5, maxHeight: .infinity)
        .accessibilityElement().accessibilityLabel("Loading")
    }
}

/// The skeleton of large numbers with a chart and rows below them.
struct SkeletonChart: View {
    private static let days: [CGFloat] = [0.35, 0.5, 0.3, 0.62, 0.7, 0.45, 0.2, 0.55, 0.8, 0.6, 0.4, 0.66, 0.3, 0.5, 0.75]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ForEach(0..<3, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 9) {
                        bar(width: 44, height: 10)
                        bar(width: 84, height: 22)
                    }
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                }
            }
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(Self.days.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(Theme.skeleton).frame(height: 146 * Self.days[i])
                }
            }
            .frame(height: 146, alignment: .bottom)
            bar(width: 160, height: 32)
            SkeletonRows()
        }
        .accessibilityElement().accessibilityLabel("Loading")
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(Theme.skeleton).frame(width: width, height: height)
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

extension View {
    /// A hairline above a row, to separate it from the one before.
    func ruleAbove() -> some View {
        overlay(alignment: .top) { Rectangle().fill(Theme.rule).frame(height: 1) }
    }
}

/// A few dates under a chart by day, so its bars can be dated.
@AxisContentBuilder
func dayAxis() -> some AxisContent {
    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
        AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(Theme.secondary)
    }
}
