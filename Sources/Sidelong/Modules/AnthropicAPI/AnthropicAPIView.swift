import SwiftUI
import Charts
import AppKit

struct AnthropicAPIView: View {
    @ObservedObject var module: AnthropicAPIModule
    @State private var showTotals = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch module.hasKey {
            case nil: EmptyView()
            case false?: KeyEntry(module: module)
            case true?: content
            }
        }
    }

    @ViewBuilder private var content: some View {
        HStack(spacing: 8) {
            tile("Today", module.today)
            tile("7 days", module.week)
            tile("Month", module.month)
        }
        chart
        models
        if let e = module.error {
            Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func color(_ model: String) -> Color {
        let palette: [Color] = [.blue, .orange, .purple, .green, .pink, .teal, .yellow, .gray]
        guard let i = module.modelOrder.firstIndex(of: model) else { return .gray }
        return palette[i % palette.count]
    }

    /// "Month $12.40" on one line. Tapping any tile shows tokens and requests in all of them.
    private func tile(_ title: String, _ p: AnthropicAPIModule.Period) -> some View {
        Button { showTotals.toggle() } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(AnthropicAPIModule.usd(p.usd)).font(.body.monospacedDigit().weight(.semibold))
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                if showTotals {
                    Text("\(Fmt.compact(p.tokens)) tokens\n\(p.requests.formatted()) requests")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, showTotals ? 7 : 0)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Daily cost over 31 days.
    private var chart: some View {
        // The list below names the colors, except of models that weren't used this month.
        let named = Set(module.byModel.map(\.model)).isSuperset(of: module.modelOrder)
        return Chart(module.rows.filter { $0.usd > 0 }, id: \.key) { r in
            BarMark(x: .value("Day", r.day, unit: .day), y: .value("USD", r.usd))
                .foregroundStyle(by: .value("Model", r.model))
        }
        .chartForegroundStyleScale(domain: module.modelOrder, range: module.modelOrder.map(color))
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { v in
            AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self), d > 0 { Text(AnthropicAPIModule.usd(d)) } }
        } }
        .chartLegend(named ? .hidden : .visible).chartLegend(position: .bottom, spacing: 4)
        .frame(height: 95)
        .overlay {
            if module.rows.allSatisfy({ $0.usd == 0 }) {
                Text(module.lastUpdated == nil ? "Loading…" : "No API spend").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 2) {
            let maxUSD = max(module.byModel.first?.period.usd ?? 0, 0.000_001)
            ForEach(module.byModel) { m in
                HStack(spacing: 8) {
                    Circle().fill(color(m.model)).frame(width: 8, height: 8)
                    Text(m.model).lineLimit(1).truncationMode(.middle).frame(width: 140, alignment: .leading)
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 2).fill(color(m.model).opacity(0.8))
                            .frame(width: max(2, g.size.width * m.period.usd / maxUSD))
                    }
                    .frame(height: 8)
                    Text(AnthropicAPIModule.usd(m.period.usd)).font(.callout.monospacedDigit())
                        .frame(width: 70, alignment: .trailing)
                }
                .padding(.horizontal, 6).frame(minHeight: 26)
                .help("This month: \(m.period.requests.formatted()) requests · \(Fmt.compact(m.period.tokens)) tokens · \(Fmt.compact(m.output)) output · \(Fmt.compact(m.cacheRead)) cache reads")
            }
        }
    }
}

private extension AnalyticsClient.DayRow {
    var key: String { "\(day.timeIntervalSince1970)|\(model)" }
}

/// Shown until an Admin API key is saved.
private struct KeyEntry: View {
    @ObservedObject var module: AnthropicAPIModule
    @State private var key = ""
    @State private var isOpen = false

    var body: some View {
        if isOpen || module.error != nil { form } else {
            Button { isOpen = true } label: {
                Label("Connect…", systemImage: "key").frame(minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }

    private var form: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text("Connect your Claude Console organization").font(.subheadline.weight(.medium))
                Text("Usage and cost come from Anthropic's Usage and Cost API, which needs an Admin API key (sk-ant-admin…). Create one in the Claude Console under Settings → Admin keys. An individual account must set up an organization first.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    SecureField("sk-ant-admin…", text: $key)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(save)
                    Button("Save", action: save).disabled(key.isEmpty)
                }
                .controlSize(.large)
                Text("Stored in your Keychain and sent only to api.anthropic.com.")
                    .font(.caption2).foregroundStyle(.tertiary)
                if let e = module.error {
                    Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Button("Open Admin keys in the Console") {
                    NSWorkspace.shared.open(URL(string: "https://platform.claude.com/settings/admin-keys")!)
                }
                .buttonStyle(.link).font(.caption)
            }
        }
    }

    private func save() {
        module.saveKey(key)
        key = ""
    }
}

struct AnthropicAPIHeader: View {
    @ObservedObject var module: AnthropicAPIModule

    var body: some View {
        HStack(spacing: 8) {
            if module.isLoading { ProgressView().controlSize(.small) }
            if module.hasKey == true {
                Button { module.refresh(.user) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Refresh")
                MoreMenu {
                    if let r = module.refreshedAt {
                        Text("Data complete to \(r.formatted(date: .abbreviated, time: .shortened))")
                    } else if module.lastUpdated != nil {
                        Text("No data has landed yet")
                    }
                    if let u = module.lastUpdated { Text("Updated \(u.formatted(date: .omitted, time: .shortened))") }
                    Text("Days are UTC; recent days may still grow")
                    Text("Cost is after discounts, before credits")
                    Button("Open Console usage") { NSWorkspace.shared.open(URL(string: "https://platform.claude.com/usage")!) }
                    Button("Remove key") { module.removeKey() }
                }
            }
        }
    }
}

struct AnthropicAPIMenuItems: View {
    @ObservedObject var module: AnthropicAPIModule

    var body: some View {
        if module.hasKey == true, module.lastUpdated != nil {
            Text("API this month: \(AnthropicAPIModule.usd(module.month.usd))")
            Text("API last 7 days: \(AnthropicAPIModule.usd(module.week.usd))")
        } else if module.hasKey == false {
            Text("API: no Admin key set")
        }
    }
}
