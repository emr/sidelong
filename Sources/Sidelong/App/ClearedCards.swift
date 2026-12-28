import SwiftUI
import CryptoKit

/// What the user swiped away, for as long as Undo takes it back, and the cards that are hidden since. What a module clears itself
/// isn't among those: the module knows whether that can come back.
@MainActor
final class ClearedCards: ObservableObject {
    struct Hidden: Codable, Equatable {
        /// What the card had to say. Only as digests, because it's saved, and what a service answered must not be.
        private let news: Set<String>
        let until: Date

        init(news: Set<String>, until: Date) { (self.news, self.until) = (Self.digests(news), until) }

        /// It comes back once it has something new to say, and in any case the next day.
        func hides(_ news: Set<String>, now: Date) -> Bool { now < until && Self.digests(news).isSubset(of: self.news) }

        private static func digests(_ news: Set<String>) -> Set<String> { Set(news.map { Data(SHA256.hash(data: Data($0.utf8))).base64EncodedString() }) }
    }

    @Published private(set) var hidden: [String: Hidden] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(hidden), forKey: Self.key) }
    }
    /// Takes back the last one.
    @Published private(set) var undo: Undo?
    private var forgetting: Task<Void, Never>?
    private static let key = "app.clearedCards", undoTime = Duration.seconds(8)

    init() {
        hidden = (UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Hidden].self, from: $0) } ?? [:])
            .filter { $0.value.until > Date() }
    }

    func hide(_ id: String, news: Set<String>, now: Date) -> Undo? {
        let before = hidden[id]
        if before?.hides(news, now: now) == true { return nil }
        hidden = hidden.filter { $0.value.until > now }.merging([id: Hidden(news: news, until: Self.nextDay(after: now))]) { $1 }
        return { [weak self] in self?.hidden[id] = before }
    }

    func isShown(_ card: BoardCard, now: Date) -> Bool {
        guard case .hide(let news) = card.swipe, let hidden = hidden[card.id] else { return true }
        return !hidden.hides(news, now: now)
    }

    func showAll() -> Undo? {
        guard !hidden.isEmpty else { return nil }
        let before = hidden
        hidden = [:]
        return { [weak self] in self?.hidden = before }
    }

    func canUndo(_ undo: @escaping Undo) {
        self.undo = undo
        forgetting?.cancel()
        forgetting = Task { [weak self] in
            try? await Task.sleep(for: Self.undoTime)
            if !Task.isCancelled { self?.undo = nil }
        }
    }

    func takeBack() {
        forgetting?.cancel()
        let action = undo
        undo = nil
        action?()
    }

    /// Like the days in the pile, it begins at four in the morning.
    nonisolated static func nextDay(after now: Date, in calendar: Calendar = .current) -> Date {
        let today = WorkDay.starts(now: now, in: calendar)[0]
        return calendar.date(byAdding: .day, value: 1, to: today) ?? today + 24 * 3600
    }
}
