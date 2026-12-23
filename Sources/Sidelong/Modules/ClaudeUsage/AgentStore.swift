import Foundation
import SwiftUI

/// Live list of running Claude Code sessions and what each is doing. Session files are tiny, so this polls
/// every 3 s while any agent is active and every 10 s when all are idle; transcripts are only re-read when they change.
@MainActor
final class AgentStore: ObservableObject {
    @Published private(set) var sessions: [AgentSession] = []

    /// Called when "some agent is busy" flips, so usage can refresh right away instead of on its next tick.
    var onBusyChange: ((Bool) -> Void)?

    private let scanner: AgentScanner
    private var timer: Timer?
    private var scanning = false
    private var lastScan = Date.distantPast

    init(projectsDir: URL) { scanner = AgentScanner(projectsDir: projectsDir) }

    var busyCount: Int { sessions.filter { $0.status == .busy }.count }
    var waitingCount: Int { sessions.filter { $0.status == .waiting }.count }
    var activeCount: Int { sessions.filter(\.isActive).count }

    /// Active agents per project, most urgent status first.
    var activeByProject: [String: [AgentSession]] {
        Dictionary(grouping: sessions.filter(\.isActive), by: \.project)
    }

    func start() {
        guard timer == nil else { return }
        scan()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickIfDue() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tickIfDue() {
        let interval: TimeInterval = activeCount > 0 ? 3 : 10
        if Date().timeIntervalSince(lastScan) >= interval - 0.5 { scan() }
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        lastScan = Date()
        let scanner = scanner
        Task.detached(priority: .utility) {
            let result = scanner.scan()
            await MainActor.run {
                self.scanning = false
                let wasBusy = self.busyCount > 0
                if result != self.sessions { self.sessions = result }
                let isBusy = self.busyCount > 0
                if wasBusy != isBusy { self.onBusyChange?(isBusy) }
            }
        }
    }
}
