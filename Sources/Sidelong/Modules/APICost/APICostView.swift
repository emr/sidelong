import SwiftUI
import Charts
import AppKit

/// What the connected APIs cost: totals, daily chart, models, and a line to connect each service that isn't yet.
struct APICostView: View {
    @ObservedObject var module: APICostModule

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if module.isConnected { content }
            ForEach(module.services) { s in
                if s.hasKey == false {
                    KeyEntry(module: module, state: s)
                } else if let e = s.error {
                    ProblemLine(text: "\(s.service.name): \(e)")
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        BigNumbers(items: [item("Today", module.today), item("7 days", module.week), item("Month", module.month)])
        chart
        models
    }

    private func color(_ model: String) -> Color { Theme.series(model, in: module.modelOrder) }

    private func item(_ title: String, _ p: APICostModule.Period) -> BigNumbers.Item {
        .init(title: title, value: APICostModule.usd(p.usd),
              details: "\(Fmt.compact(p.tokens)) tokens\n\(p.requests.formatted()) requests")
    }

    /// Daily cost over 31 days.
    private var chart: some View {
        // The list below names the colors, except of models that weren't used this month.
        let named = Set(module.byModel.map(\.model)).isSuperset(of: module.modelOrder)
        return Chart(module.daily.filter { $0.usd > 0 }, id: \.key) { r in
            BarMark(x: .value("Day", r.day, unit: .day), y: .value("USD", r.usd), width: .ratio(0.78))
                .foregroundStyle(by: .value("Model", r.model))
        }
        .chartForegroundStyleScale(domain: module.modelOrder, range: module.modelOrder.map(color))
        .chartXAxis { DayAxis() }
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { v in
            AxisGridLine().foregroundStyle(Theme.rule)
            AxisValueLabel {
                if let d = v.as(Double.self), d > 0 { Text(APICostModule.usd(d)).foregroundStyle(Theme.secondary) }
            }
        } }
        .chartLegend(named ? .hidden : .visible).chartLegend(position: .bottom, spacing: 6)
        .frame(height: 146)
        .overlay {
            if module.daily.allSatisfy({ $0.usd == 0 }) {
                Text(module.lastUpdated == nil ? "Loading…" : "No API spend").foregroundStyle(Theme.secondary)
            }
        }
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(module.byModel) { m in
                BarRow(parts: [BarPart(id: m.model, value: m.period.usd, color: color(m.model))],
                       total: module.byModel.first?.period.usd ?? 0, value: APICostModule.usd(m.period.usd),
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

private extension CostRow {
    var key: String { "\(day.timeIntervalSince1970)|\(model)" }
}

/// One line per service until a key is saved.
private struct KeyEntry: View {
    @ObservedObject var module: APICostModule
    let state: APICostModule.ServiceState
    @State private var key = ""
    @State private var isOpen = false

    private var service: any CostService { state.service }

    var body: some View {
        if isOpen || state.error != nil { form } else {
            Button { isOpen = true } label: {
                Label("Connect \(service.name)…", systemImage: "key").frame(minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Theme.secondary)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(service.name) \(service.keyName)").font(.board.weight(.semibold))
            HStack {
                SecureField("\(service.keyPrefix)…", text: $key).textFieldStyle(.roundedBorder).onSubmit(save)
                Button("Save", action: save).disabled(key.isEmpty)
            }
            .controlSize(.large)
            Text("Kept in your Keychain and sent only to \(service.host).").font(.boardSmall).foregroundStyle(Theme.secondary)
            if let e = state.error { ProblemLine(text: e) }
            Button("Create a key") { NSWorkspace.shared.open(service.keyPage) }.buttonStyle(.link).font(.boardSmall)
        }
        .padding(14).background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
    }

    private func save() {
        module.saveKey(key, for: service)
        key = ""
    }
}

struct APICostHeader: View {
    @ObservedObject var module: APICostModule

    var body: some View {
        HStack(spacing: 8) {
            if module.isLoading { ProgressView().controlSize(.small) }
            if module.isConnected {
                MoreMenu {
                    ForEach(module.services.filter { $0.hasKey == true }) { s in
                        Menu(s.service.name) {
                            if let r = s.refreshedAt { Text("Data complete to \(r.formatted(date: .abbreviated, time: .shortened))") }
                            if let u = s.updated { Text("Updated \(u.formatted(date: .omitted, time: .shortened))") }
                            Button("Open usage page") { NSWorkspace.shared.open(s.service.usagePage) }
                            Button("Remove key") { module.removeKey(of: s.service) }
                        }
                    }
                    Text("Days are UTC; recent days may still grow")
                }
            }
        }
    }
}

struct APICostMenuItems: View {
    @ObservedObject var module: APICostModule

    var body: some View {
        if module.isConnected, module.lastUpdated != nil {
            Text("API this month: \(APICostModule.usd(module.month.usd))")
            Text("API last 7 days: \(APICostModule.usd(module.week.usd))")
        }
    }
}
