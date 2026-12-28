import Foundation

/// When apps showed a notification. No app may ask macOS for that, nor whether another one is allowed to notify, but the
/// system's log has a line for each one that's shown, also when a Focus keeps it off the screen. What the notification says
/// isn't in there.
struct ShownNotification: Equatable, Sendable {
    /// The app's bundle id.
    let app: String
    let time: Date

    private static let line = "Presenting <NotificationRecord app:\""
    /// Looking back takes a second, and several when it's hours.
    static let longest: TimeInterval = 2 * 3600

    /// The first one first. Nil when the log can't be read: only an administrator's account may.
    static func all(since: Date) async -> [ShownNotification]? {
        let since = max(since, Date() - longest), start = Int(since.timeIntervalSince1970.rounded(.down))
        let command = ["show", "--start", "@\(start)", "--info", "--style", "ndjson",
                       "--predicate", "process == \"usernoted\" AND eventMessage BEGINSWITH \"Presenting <\""]
        guard let found = try? await CommandLineTool.run("/usr/bin/log", command) else { return nil }
        return all(in: found, user: getuid())
    }

    /// The log also has what other accounts were shown that are logged in at the same time.
    static func all(in log: Data, user: uid_t) -> [ShownNotification] {
        var all: [ShownNotification] = []
        JSONFile.lines(log) { o in
            guard let message = o.string("eventMessage"), message.hasPrefix(line), o["userID"] as? Int == Int(user),
                  let app = message.dropFirst(line.count).split(separator: "\"", maxSplits: 1).first,
                  !message.contains("alertStyle:\"none\""), let time = o.date("timestamp") else { return }
            all.append(ShownNotification(app: String(app), time: time))
        }
        return all.sorted { $0.time < $1.time }
    }
}
