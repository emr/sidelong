import AppKit

/// Sidelong in /Applications serves every account of the Mac, but whoever installs a new version can only restart their own.
/// So each running Sidelong looks now and then whether another copy lies in its place, and then opens that one instead of
/// itself. Only in an Applications folder: a copy that's being worked on is restarted by hand.
@MainActor
final class NewCopy {
    static let shared = NewCopy()

    /// Which copy lies there. A new one has another file number, and one that's put back has its old one.
    struct Copy: Equatable { let file: UInt64, changed: Date }

    /// Says when to restart: once a new copy has been there for three minutes. An installer that puts a broken version back
    /// does so in less time.
    struct Watch {
        static let wait: TimeInterval = 180, tries = 3
        let own: Copy
        private var seen: (copy: Copy, since: Date)?
        private var failures = 0
        init(own: Copy) { self.own = own }

        /// `copy` is nil while there's none, halfway through an installation or after Sidelong was removed.
        mutating func sees(_ copy: Copy?, at now: Date) -> Bool {
            guard let copy, copy != own else {
                (seen, failures) = (nil, 0)
                return false
            }
            guard let seen, seen.copy == copy else {
                (self.seen, failures) = ((copy, now), 0)
                return false
            }
            return failures < Self.tries && now.timeIntervalSince(seen.since) >= Self.wait
        }

        /// It didn't open, or not for long. After a few tries only another copy counts.
        mutating func failed() { failures += 1 }
    }

    private var watch: Watch?
    private var timer: Timer?
    private var isOpening = false

    func start() {
        let app = Bundle.main.bundleURL
        guard timer == nil, app.deletingLastPathComponent().lastPathComponent == "Applications", let program = Bundle.main.executablePath,
              let own = Self.copy(at: program) else { return }
        watch = Watch(own: own)
        timer = .scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look(app, program) }
        }
        timer?.tolerance = 10
    }

    static func copy(at path: String) -> Copy? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path), let file = a[.systemFileNumber] as? UInt64,
              let changed = a[.modificationDate] as? Date else { return nil }
        return Copy(file: file, changed: changed)
    }

    private func look(_ app: URL, _ program: String) {
        guard !isOpening, watch?.sees(Self.copy(at: program), at: Date()) == true, !isInUse else { return }
        isOpening = true
        Task {
            if await opens(app) { return NSApp.terminate(nil) }
            watch?.failed()
            isOpening = false
        }
    }

    /// Opens the new one next to this one, which only goes once the new one has stayed open. If it can't, this one stays.
    private func opens(_ app: URL) async -> Bool {
        NotificationCenter.default.post(name: .willOpenNewCopy, object: nil)
        let how = NSWorkspace.OpenConfiguration()
        how.createsNewApplicationInstance = true
        how.activates = false
        how.promptsUserIfNeeded = false
        do {
            let new = try await NSWorkspace.shared.openApplication(at: app, configuration: how)
            try await Task.sleep(for: .seconds(10))
            return !new.isTerminated
        } catch {
            NSLog("Can't open the new version: %@", error.localizedDescription)
            return false
        }
    }

    /// Someone is at work in Sidelong: a restart can wait. The side panel takes the keys without making the app active.
    private var isInUse: Bool {
        (NSApp.isActive || NSApp.keyWindow != nil)
            && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 60
    }
}
