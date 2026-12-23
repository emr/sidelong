import SwiftUI
import Charts
import AppKit

struct AnthropicAPIView: View {
    @ObservedObject var module: AnthropicAPIModule

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch module.hasKey {
            case nil: EmptyView()
            case false?: KeyEntry(module: module)
            case true?: content
            }
        }
    }

    @ViewBuilder private var content: some View {
        BigNumbers(items: [item("Today", module.today), item("7 days", module.week), item("Month", module.month)])
        chart
        models
        if let e = module.error { ProblemLine(text: e) }
    }

    private func color(_ model: String) -> Color { Theme.series(model, in: module.modelOrder) }

    private func item(_ title: String, _ p: AnthropicAPIModule.Period) -> BigNumbers.Item {
        .init(title: title, value: AnthropicAPIModule.usd(p.usd),
              details: "\(Fmt.compact(p.tokens)) tokens\n\(p.requests.formatted()) requests")
    }

    /// Daily cost over 31 days.
    private var chart: some View {
        // The list below names the colors, except of models that weren't used this month.
        let named = Set(module.byModel.map(\.model)).isSuperset(of: module.modelOrder)
        return Chart(module.rows.filter { $0.usd > 0 }, id: \.key) { r in
            BarMark(x: .value("Day", r.day, unit: .day), y: .value("USD", r.usd), width: .ratio(0.78))
                .foregroundStyle(by: .value("Model", r.model))
        }
        .chartForegroundStyleScale(domain: module.modelOrder, range: module.modelOrder.map(color))
        .chartXAxis { dayAxis() }
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { v in
            AxisGridLine().foregroundStyle(Theme.rule)
            AxisValueLabel {
                if let d = v.as(Double.self), d > 0 { Text(AnthropicAPIModule.usd(d)).foregroundStyle(Theme.secondary) }
            }
        } }
        .chartLegend(named ? .hidden : .visible).chartLegend(position: .bottom, spacing: 6)
        .frame(height: 146)
        .overlay {
            if module.rows.allSatisfy({ $0.usd == 0 }) {
                Text(module.lastUpdated == nil ? "Loading…" : "No API spend").foregroundStyle(Theme.secondary)
            }
        }
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(module.byModel) { m in
                BarRow(parts: [BarPart(id: m.model, value: m.period.usd, color: color(m.model))],
                       total: module.byModel.first?.period.usd ?? 0, value: AnthropicAPIModule.usd(m.period.usd),
                       nameWidth: 150) {
                    HStack(spacing: 6) {
                        Circle().fill(color(m.model)).frame(width: 7, height: 7)
                        Text(m.model).lineLimit(1).truncationMode(.middle)
                    }
                }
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
            .buttonStyle(.plain).foregroundStyle(Theme.secondary)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connect your Claude Console organization").font(.board.weight(.semibold))
            Text("Usage and cost come from Anthropic's Usage and Cost API, which needs an Admin API key (sk-ant-admin…). Create one in the Claude Console under Settings → Admin keys. An individual account must set up an organization first.")
                .font(.boardSmall).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                SecureField("sk-ant-admin…", text: $key)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button("Save", action: save).disabled(key.isEmpty)
            }
            .controlSize(.large)
            Text("Stored in your Keychain and sent only to api.anthropic.com.")
                .font(.boardSmall).foregroundStyle(Theme.secondary)
            if let e = module.error { ProblemLine(text: e) }
            Button("Open Admin keys in the Console") {
                NSWorkspace.shared.open(URL(string: "https://platform.claude.com/settings/admin-keys")!)
            }
            .buttonStyle(.link).font(.boardSmall)
        }
        .padding(14).background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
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
