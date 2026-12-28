import SwiftUI
import AppKit

extension APICostModule {
    /// What the connected APIs cost, once there's something to tell.
    var cards: [BoardCard] {
        let problems = services.filter { $0.hasKey == true }.compactMap { s in s.error.map { "\(s.service.name): \($0)" } }
        guard isConnected, lastUpdated != nil || !problems.isEmpty else { return [] }
        return [BoardCard(id: id, rank: .facts, swipe: .hide(news: Set(problems))) { isOpen, _ in AnyView(APICostCard(module: self, problems: problems, isOpen: isOpen)) }]
    }

    /// The last 31 days, which are UTC. The list of this month's models names the colors, so others are gray.
    fileprivate var days: [DayBar] {
        let named = Set(byModel.map(\.model))
        return DayBar.last(31, in: Self.utc, daily.map { r in
            (r.day, BarPart(value: r.usd, color: named.contains(r.model) ? color(r.model) : .gray))
        })
    }

    fileprivate func color(_ model: String) -> Color { Theme.series(model, in: modelOrder) }
}

/// Cost by day, and what went wrong. Opened, the models it was for.
private struct APICostCard: View {
    @ObservedObject var module: APICostModule
    let problems: [String]
    let isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if module.lastUpdated != nil {
                TotalsCard(today: .init(title: "API cost today", value: APICostModule.usd(module.today.usd)), days: module.days,
                           others: [.init(title: "7 days", value: APICostModule.usd(module.week.usd)), .init(title: "Month", value: APICostModule.usd(module.month.usd))],
                           isOpen: isOpen) {
                    ForEach(module.byModel) { m in
                        ShareRow(name: m.model, color: module.color(m.model), text: APICostModule.usd(m.period.usd), value: m.period.usd,
                                 most: module.byModel.first?.period.usd ?? 0)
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
            if s.hasKey == true { connected(s) } else if s.hasKey == false { KeyEntry(module: module, state: s) }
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
                    Button("Remove Key") { module.removeKey(of: s.service) }
                }
            }
            if let e = s.error { ProblemLine(text: e) }
        }
    }
}

/// One line until the user wants to connect the service.
private struct KeyEntry: View {
    @ObservedObject var module: APICostModule
    let state: APICostModule.ServiceState
    @State private var key = ""
    @State private var isOpen = false

    private var service: any CostService { state.service }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(service.name)
                Spacer()
                Button(isOpen ? "Cancel" : "Connect…") { isOpen.toggle(); key = "" }
            }
            if isOpen {
                HStack {
                    SecureField("\(service.keyName), \(service.keyPrefix)…", text: $key).textFieldStyle(.roundedBorder).onSubmit(save)
                    Button("Save", action: save).disabled(key.isEmpty)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text("Kept in your Keychain and sent only to \(service.host).").foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Create a Key") { NSWorkspace.shared.open(service.keyPage) }.buttonStyle(.link)
                }
                .font(.boardSmall)
                if let e = state.error { ProblemLine(text: e) }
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
        if module.isConnected, module.lastUpdated != nil {
            Text("API this month: \(APICostModule.usd(module.month.usd))")
            Text("API last 7 days: \(APICostModule.usd(module.week.usd))")
        }
    }
}
