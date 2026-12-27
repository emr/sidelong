import AppKit

/// Sidelong in /Applications serves every account of the Mac, but whoever installs a new version can only restart their own.
/// So each running Sidelong looks now and then whether another copy lies in its place, and then opens that one instead of
/// itself. Only in an Applications folder: a copy that's being worked on is restarted by hand.
@MainActor
final class NewCopy {
    static let shared = NewCopy()

    /// Which copy lies there. A new one has another file number, and one that's put back has its old one.
    struct Copy: Equatable { let file: UInt64, changed: Date }

    /// Says when to restart: once a new copy has been there for two looks in a row. An installer that puts a broken version
    /// back does so in less time.
    struct Watch {
        let own: Copy
        private var last: Copy?
        init(own: Copy) { self.own = own }

        /// `now` is nil while there's none, halfway through an installation or after Sidelong was removed.
        mutating func sees(_ now: Copy?) -> Bool {
            defer { last = now }
            return now != nil && now != own && now == last
        }
    }

    private var watch: Watch?
    private var timer: Timer?
    private var isOpening = false

    func start() {
        let app = Bundle.main.bundleURL
        guard timer == nil, app.deletingLastPathComponent().lastPathComponent == "Applications", let program = Bundle.main.executablePath,
              let own = Self.copy(at: program) else { return }
        watch = Watch(own: own)
        timer = .scheduledTimer(withTimeInterval: 150, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look(app, program) }
        }
        timer?.tolerance = 15
    }

    static func copy(at path: String) -> Copy? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path), let file = a[.systemFileNumber] as? UInt64,
              let changed = a[.modificationDate] as? Date else { return nil }
        return Copy(file: file, changed: changed)
    }

    private func look(_ app: URL, _ program: String) {
        guard watch?.sees(Self.copy(at: program)) == true, !isOpening, !isInUse else { return }
        isOpening = true
        let how = NSWorkspace.OpenConfiguration()
        how.createsNewApplicationInstance = true
        how.activates = false
        // The new one opens first. If it can't, this one stays and tries again at the next look.
        NSWorkspace.shared.openApplication(at: app, configuration: how) { _, error in
            if let error { NSLog("Can't open the new version: %@", error.localizedDescription) }
            let opened = error == nil
            Task { @MainActor in
                if opened { NSApp.terminate(nil) } else { NewCopy.shared.isOpening = false }
            }
        }
    }

    /// Someone is at work in Sidelong: a restart can wait.
    private var isInUse: Bool {
        NSApp.isActive && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 60
    }
}
