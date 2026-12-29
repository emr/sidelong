import SwiftUI
import AppKit

extension APICostModule {
    /// What the connected APIs cost, once there's something to tell.
    var cards: [BoardCard] {
        let problems = services.filter { $0.hasKey == true }.compactMap { s in s.error.map { "\(s.service.name): \($0)" } }
        guard isConnected, lastUpdated != nil || !problems.isEmpty else { return [] }
        return [BoardCard(id: id, rank: .facts, swipe: .hide(news: Set(problems))) { isOpen, _ in AnyView(APICostCard(module: self, problems: problems, isOpen: isOpen)) }]
    }

    /// The last 31 days, which are UTC. Opened, there's a list of this month's models that names their colors; others are gray. Closed,
    /// the month that the number is about stands out.
    fileprivate func days(isOpen: Bool) -> [DayBar] {
        let named = Set(totals.byModel.map(\.model)), month = Calendar.utc.dateInterval(of: .month, for: Date())?.start ?? .distantPast
        return DayBar.last(31, in: .utc, totals.daily.map { r in
            let inList = named.contains(r.model) ? color(r.model) : Theme.unnamed
            return (r.day, BarPart(value: r.usd, color: isOpen ? inList : r.day >= month ? Theme.data : Theme.dataPast))
        })
    }

    fileprivate func color(_ model: String) -> Color { Theme.series(model, in: totals.modelOrder) }
}

/// Cost by day, and what went wrong. Opened, the models it was for.
private struct APICostCard: View {
    @ObservedObject var module: APICostModule
    let problems: [String]
    let isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if module.lastUpdated != nil {
                // Today's comes hours later, or tomorrow, so it isn't the number that stands out.
                let totals = module.totals, today = Total(title: "Today", value: APICostModule.usd(totals.today.usd))
                TotalsCard(main: .init(title: "API cost this month", value: APICostModule.usd(totals.month.usd)), days: module.days(isOpen: isOpen),
                           others: [.init(title: "7 days", value: APICostModule.usd(totals.week.usd))] + (module.knowsToday ? [today] : []),
                           isOpen: isOpen) {
                    ForEach(totals.byModel) { m in
                        ShareRow(name: m.model, color: module.color(m.model), text: APICostModule.usd(m.period.usd), value: m.period.usd,
                                 most: totals.byModel.first?.period.usd ?? 0)
                    }
                }
            }
            if !problems.isEmpty {
                VStack(alignment: .leading, spacing: 6) { ForEach(problems, id: \.self) { ProblemLine(text: $0) } }
                    .padding([.horizontal, .bottom], 18).padding(.top, module.lastUpdated == nil ? 18 : 0)
            }
        }
    }
}

/// The services: a key to paste in, or what there is to know and do about one that's connected.
struct APICostSettings: View {
    @ObservedObject var module: APICostModule

    var body: some View {
        ForEach(module.services) { s in
            Section { if s.hasKey == true, module.entry?.service != s.id { connected(s) } else if s.hasKey != nil { KeyEntry(module: module, service: s.service) } }
        }
    }

    private func connected(_ s: APICostModule.ServiceState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(s.service.name)
                Spacer()
                MoreMenu(label: "\(s.service.name) options") {
                    if let r = s.refreshedAt { Text("Data complete to \(r.formatted(date: .abbreviated, time: .shortened))") }
                    if let u = s.updated { Text("Updated \(u.formatted(date: .omitted, time: .shortened))") }
                    Text("Days are UTC; recent days may still grow")
                    Button("Open Usage Page") { NSWorkspace.shared.open(s.service.usagePage) }
                    Button("Replace Key…") { module.enterKey(for: s.service) }
                    Button("Remove Key") { module.removeKey(of: s.service) }
                }
            }
            if let e = s.error { ProblemLine(text: e) }
            if s.isRefused { Button("Replace Key…") { module.enterKey(for: s.service) } }
        }
    }
}

/// One line until the user wants to connect the service.
private struct KeyEntry: View {
    @ObservedObject var module: APICostModule
    let service: any CostService
    @State private var key = ""

    var body: some View {
        let entry = module.entry.flatMap { $0.service == service.id ? $0 : nil }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(service.name)
                Spacer()
                Button(entry == nil ? "Connect…" : "Cancel") { module.enterKey(for: entry == nil ? service : nil); key = "" }
            }
            if let entry {
                HStack {
                    SecureField("Key", text: $key, prompt: Text("\(service.keyName), \(service.keyPrefix)…")).labelsHidden()
                        .textFieldStyle(.roundedBorder).onSubmit(save)
                    Button("Save", action: save).disabled(key.isEmpty)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text("Kept in your Keychain and sent only to \(service.host).").foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Create a Key") { NSWorkspace.shared.open(service.keyPage) }.buttonStyle(.link)
                }
                .font(.boardSmall)
                if let problem = entry.problem { ProblemLine(text: problem) }
            }
        }
    }

    private func save() {
        module.saveKey(key, for: service)
        key = ""
    }
}

struct APICostMenuItems: View {
    @ObservedObject var module: APICostModule

    var body: some View {
        Text("This month: \(APICostModule.usd(module.totals.month.usd))")
        Text("Last 7 days: \(APICostModule.usd(module.totals.week.usd))")
    }
}
