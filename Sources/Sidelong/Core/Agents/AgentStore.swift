import Foundation
import SwiftUI

/// Live list of the AI coding sessions running in this account and what each is doing, from every source.
/// Polls every 3 s while any agent is at work or waits for the user, and every 10 s otherwise.
/// One store serves every module that needs the sessions; it runs while at least one of them does.
@MainActor
final class AgentStore: ObservableObject {
    @Published private(set) var sessions: [AgentSession] = []
    /// False until the sessions were read once.
    @Published private(set) var hasScanned = false
    /// When these were read.
    private(set) var scanned = Date.distantPast

    /// Called when a tool starts or stops being busy, so usage can refresh right away instead of on its next tick.
    var onBusyChange: (() -> Void)?

    private let sources: [any AgentSessionSource]
    private var timer: Timer?
    private var scanning = false
    private var lastScan = Date.distantPast
    private var users = 0

    init(sources: [any AgentSessionSource]) { self.sources = sources }

    /// The tools with a turn running.
    var busyTools: Set<AITool> { Set(sessions.filter { $0.status == .busy }.map(\.tool)) }

    /// Call `stop()` once for every `start()`.
    func start() {
        users += 1
        guard timer == nil else { return }
        scan()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickIfDue() }
        }
        timer?.tolerance = 0.5
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    private func tickIfDue() {
        let interval: TimeInterval = sessions.contains { $0.status == .busy || $0.status == .waiting } ? 3 : 10
        // Also when the clock was set back.
        if abs(lastScan.timeIntervalSinceNow) >= interval - 1 { scan() }
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        let start = Date(), sources = sources
        lastScan = start
        Task.detached(priority: .utility) {
            let processes = ProcessTable()
            // Without them, every session would look closed.
            guard processes.isKnown else { return await MainActor.run { self.scanning = false } }
            var found = sources.flatMap { $0.scan(processes) }
            let pids = Set(found.compactMap(\.pid))
            for i in found.indices {
                guard let pid = found[i].pid else { continue }
                let (ancestors, stopped) = processes.ancestors(of: pid, stoppingAt: pids)
                found[i].ancestors = ancestors.map(\.path)
                found[i].viewers = processes.viewers(of: ancestors).map(\.path)
                found[i].isNested = stopped
            }
            let result = found.sorted {
                if $0.status.rank != $1.status.rank { return $0.status.rank < $1.status.rank }
                return ($0.since ?? .distantPast) > ($1.since ?? .distantPast)
            }
            await MainActor.run {
                self.scanning = false
                self.scanned = start
                let before = self.busyTools
                if result != self.sessions { self.sessions = result }
                if !self.hasScanned { self.hasScanned = true }
                if self.busyTools != before { self.onBusyChange?() }
            }
        }
    }
}
