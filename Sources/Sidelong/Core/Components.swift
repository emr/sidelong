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
struct DayAxis: AxisContent {
    var body: some AxisContent {
        AxisMarks(values: .automatic(desiredCount: 4)) { _ in
            AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(Theme.secondary)
        }
    }
}
