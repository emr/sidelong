import SwiftUI
import AppKit

/// What the connected APIs cost: a bar per day up to now with the totals next to it, then models, and a line to connect each
/// service that isn't yet.
struct APICostView: View {
    @ObservedObject var module: APICostModule
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if module.isConnected { content }
            ForEach(module.services) { s in
                if s.hasKey == false {
                    KeyEntry(module: module, state: s)
                } else if let e = s.error {
                    ProblemLine(text: "\(s.service.name): \(e)").hidesNowLine()
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        DaysRow(days: module.days, today: .init(title: "API cost today", value: APICostModule.usd(module.today.usd)),
                others: [.init(title: "7 days", value: APICostModule.usd(module.week.usd)),
                         .init(title: "Month", value: APICostModule.usd(module.month.usd))],
                empty: module.lastUpdated == nil ? "Loading…" : "No API spend") { isOpen.toggle() }
        if isOpen {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    details("Today", module.today)
                    details("7 days", module.week)
                    details("Month", module.month)
                }
                if let most = DayBar.most(module.days, APICostModule.usd) {
                    Text(most).font(.boardSmall).foregroundStyle(Theme.secondary)
                }
            }
            .openedCard()
        }
        VStack(spacing: 0) {
            let most = module.byModel.first?.period.usd ?? 0
            ForEach(module.byModel) { m in
                PastBarRow(value: m.period.usd, most: most, color: module.color(m.model), text: APICostModule.usd(m.period.usd)) {
                    Circle().fill(module.color(m.model)).frame(width: 7, height: 7)
                    Text(m.model).truncationMode(.middle)
                }
            }
        }
    }

    private func details(_ title: String, _ p: APICostModule.Period) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).fontWeight(.semibold)
            Text("\(Fmt.compact(p.tokens)) tokens\n\(p.requests.formatted()) requests").monospacedDigit().foregroundStyle(Theme.secondary)
        }
        .font(.boardSmall).frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension APICostModule {
    /// The last 31 days, which are UTC. The list of this month's models names the colors, so others are gray.
    var days: [DayBar] {
        let named = Set(byModel.map(\.model))
        return DayBar.last(31, in: Self.utc, daily.map { r in
            (r.day, BarPart(id: r.model, value: r.usd, color: named.contains(r.model) ? color(r.model) : .gray))
        })
    }

    func color(_ model: String) -> Color { Theme.series(model, in: modelOrder) }

    /// In the Stack and Day views, once there's something to show.
    var cards: [BoardCard] {
        guard isConnected, lastUpdated != nil else { return [] }
        return [BoardCard(id: id, rank: .facts, isInDay: true) { isOpen, _ in
            AnyView(TotalsCard(today: .init(title: "API cost today", value: Self.usd(self.today.usd)), days: self.days,
                               others: [.init(title: "7 days", value: Self.usd(self.week.usd)), .init(title: "Month", value: Self.usd(self.month.usd))],
                               isOpen: isOpen) {
                ForEach(self.byModel) { m in
                    ShareRow(name: m.model, text: Self.usd(m.period.usd), value: m.period.usd, most: self.byModel.first?.period.usd ?? 0)
                }
            })
        }]
    }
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
                NowRow { Label("Connect \(service.name)…", systemImage: "key").lineLimit(1).frame(minHeight: 36) }.contentShape(Rectangle())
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
        .padding(14).background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.surface))
    }

    private func save() {
        module.saveKey(key, for: service)
        key = ""
    }
}

/// Where the numbers come from, in the section's menu.
struct APICostMenu: View {
    @ObservedObject var module: APICostModule

    var body: some View {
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

struct APICostMenuItems: View {
    @ObservedObject var module: APICostModule

    var body: some View {
        if module.isConnected, module.lastUpdated != nil {
            Text("API this month: \(APICostModule.usd(module.month.usd))")
            Text("API last 7 days: \(APICostModule.usd(module.week.usd))")
        }
    }
}
