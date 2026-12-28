import SwiftUI

/// A number of a `TotalsCard`, with its name.
struct Total { let title: String, value: String }

/// A card with what was used today and the days before it as bars. Opened, it has more totals, and rows.
struct TotalsCard<Rows: View>: View {
    let today: Total
    let days: [DayBar]
    let others: [Total]
    let isOpen: Bool
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 18) {
                number(today, size: 32)
                DayBars(days: days).frame(height: 64)
            }
            if isOpen {
                HStack(spacing: 28) { ForEach(others, id: \.title) { number($0, size: 18) } }
                VStack(spacing: 4) { rows }
            }
        }
        .padding(18)
    }

    private func number(_ n: Total, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(n.title).font(.board).foregroundStyle(Theme.secondary)
            Text(n.value).font(.system(size: size, weight: .bold)).monospacedDigit()
        }
        .lineLimit(1).fixedSize()
    }
}

/// A name and its number, on a bar as long as its share of the largest.
struct ShareRow: View {
    let name: String
    /// Its color in the chart above.
    var color: Color? = nil
    var icon: AnyView? = nil
    let text: String
    let value: Double
    /// What the longest bar stands for.
    let most: Double
    var height: CGFloat = 34
    var bar = Theme.dataTrack

    var body: some View {
        HStack(spacing: 8) {
            if let color { Circle().fill(color).frame(width: 8, height: 8) }
            Text(name).truncationMode(.middle)
            icon
            Spacer(minLength: 4)
            Text(text).monospacedDigit().fixedSize()
        }
        .font(.system(size: 14)).lineLimit(1).padding(.horizontal, 10).frame(minHeight: height)
        .background(alignment: .leading) {
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(bar)
                    .frame(width: max(g.size.width * value / max(most, .leastNonzeroMagnitude), 2))
            }
        }
    }
}
