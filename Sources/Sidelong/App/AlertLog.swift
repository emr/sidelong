import Foundation

/// Which alerts there were already, so each is announced once, and when to announce a new one: after a moment, in which it
/// may be over again, unless the user knows about it already.
struct AlertLog {
    struct Entry: Equatable {
        let id: String
        let module: String
        var alert: ModuleAlert
        /// The time of the alert that this is about.
        var since: Date?
        /// What it waits for. Nil once it's announced, or won't be.
        var step: Step?
        /// The id of its notification, while there is one.
        var notification: String?
    }

    enum Step: Equatable {
        /// It just came up.
        case new(until: Date)
        /// Someone is finding out whether another app told the user.
        case asked
        /// The user may have been told, or not.
        case unsure(until: Date)
        /// The user has the app in front where it is.
        case inView(until: Date)
    }

    /// Whether another app told the user.
    enum Told: Equatable { case no, maybe, yes }

    struct Update: Equatable {
        /// To announce now.
        var new: [Entry] = []
        /// To find out whether another app told the user. Give the answer to `answer`.
        var ask: [Entry] = []
        /// The notifications that are over.
        var gone: [String] = []
        /// When to look again, even if nothing changes until then.
        var next: Date?
    }

    /// Two sources can date the same question a little differently.
    private static let tolerance: TimeInterval = 5
    /// Many questions are answered within seconds, and an agent often goes on right after it was done. Other apps take a
    /// moment too: in a terminal, Claude Code waits 6 seconds with a question, and a minute when it's done.
    static func pause(_ alert: ModuleAlert) -> TimeInterval {
        // To a terminal, stopping with an error is the same as being done.
        let isInTerminal = alert.tellers.map { !$0.isUsual && !$0.apps.isEmpty } ?? false
        return alert.kind == .news || alert.kind == .problem && isInTerminal ? longPause : shortPause
    }
    static let shortPause: TimeInterval = 10, longPause: TimeInterval = 75
    /// Who does nothing for this long may not have been told after all, or has another part of the app in front.
    static let patience: TimeInterval = 120

    /// What came up before Sidelong started is on the dashboard, but isn't news.
    let started: Date
    private(set) var entries: [Entry] = []
    /// The time of each alert, by the alerts' own ids. A machine that drops out for a moment takes its alerts along, and they
    /// aren't news when it's back.
    private var seen: [String: Date] = [:]
    /// Whose alert was announced of those that several have in common, and when, by their source and text.
    private var shared: [String: (ids: Set<String>, time: Date)] = [:]
    /// An agent only notices that a limit is used up when it goes on after a command, which can take long.
    private static let sharedAge: TimeInterval = 3600

    init(started: Date) { self.started = started }

    /// Call it whenever an alert may have changed, when another app comes to the front, and at the time the last update said.
    /// `isInView`: the user has the app in front that shows the alert.
    mutating func update(_ alerts: [(module: String, alert: ModuleAlert)], now: Date, isInView: (ModuleAlert) -> Bool = { _ in false }) -> Update {
        var update = Update(), current: [Entry] = []
        for (module, alert) in alerts {
            let known = entries.first { e in
                e.module == module && !e.alert.ids.isDisjoint(with: alert.ids) && !current.contains { $0.id == e.id }
            }
            var entry = known ?? Entry(id: UUID().uuidString, module: module, alert: alert)
            entry.alert = alert
            let before = known.map(\.since) ?? alert.ids.compactMap { seen[$0] }.max()
            let isLater = if let since = alert.since, let before { since > before + Self.tolerance } else { known == nil }
            if isLater, alert.since ?? started >= started {
                // A second question takes the place of the first.
                if let old = entry.notification { update.gone.append(old) }
                entry.notification = nil
                // The clock of another computer can be ahead.
                entry.step = isToldOfAnother(alert, now: now) ? nil : .new(until: min(alert.since ?? now, now) + Self.pause(alert))
            }
            if isLater || entry.since == nil { entry.since = alert.since }
            advance(&entry, now: now, isInView: isInView, &update)
            current.append(entry)
            for id in alert.ids { seen[id] = entry.since }
        }
        for old in entries where !current.contains(where: { $0.id == old.id }) {
            // It's new again if it comes back, because nobody heard of it.
            if old.step != nil { for id in old.alert.ids { seen[id] = nil } }
            // It may only be too old for the module, and the user hasn't looked yet.
            if let id = old.notification, old.alert.until.map({ now < $0 }) ?? true { update.gone.append(id) }
        }
        entries = current
        return update
    }

    /// Does nothing for an alert that's over, or that came up again meanwhile.
    mutating func answer(_ entry: Entry, _ told: Told, now: Date) {
        guard let i = entries.firstIndex(where: { $0.id == entry.id }), entries[i].step == .asked, entries[i].since == entry.since else { return }
        entries[i].step = switch told {
        case .yes: nil
        case .maybe: .unsure(until: now + Self.patience)
        case .no: .inView(until: now + Self.patience)
        }
    }

    /// Whether another one said the same lately, of those that several have in common.
    private mutating func isToldOfAnother(_ alert: ModuleAlert, now: Date) -> Bool {
        guard alert.isShared else { return false }
        let text = "\(alert.source?.id ?? "")|\(alert.body)"
        if let first = shared[text], now.timeIntervalSince(first.time) < Self.sharedAge, first.ids.isDisjoint(with: alert.ids) { return true }
        shared[text] = (alert.ids, now)
        return false
    }

    private func advance(_ entry: inout Entry, now: Date, isInView: (ModuleAlert) -> Bool, _ update: inout Update) {
        func wait(_ until: Date) { update.next = min(update.next ?? until, until) }
        // They saw that it's done, whatever they do next.
        if entry.step != nil, entry.alert.kind == .news, isInView(entry.alert) { entry.step = nil }
        switch entry.step {
        case .new(let until):
            guard now >= until else { return wait(until) }
            entry.step = .asked
            update.ask.append(entry)
        case .unsure(let until):
            guard now >= until else { return wait(until) }
            entry.step = .inView(until: now + Self.patience)
            advance(&entry, now: now, isInView: isInView, &update)
        case .inView(let until):
            if now < until, isInView(entry.alert) { return wait(until) }
            entry.step = nil
            entry.notification = UUID().uuidString
            update.new.append(entry)
        case .asked, nil: break
        }
    }
}
