import Foundation

/// When other apps showed a notification. No app may ask macOS for that, nor whether another one is allowed to notify, but
/// the system's log has a line for each one that's shown, also when a Focus keeps it off the screen. What the notification
/// says isn't in there.
enum ShownNotifications {
    private static let line = "Presenting <NotificationRecord app:\""

    /// Those of any of these apps, given by bundle id, the first one first. Nil when the log can't be read: only an
    /// administrator's account may. Takes about a second, and the log keeps these lines only for some hours, so ask soon.
    static func times(of apps: Set<String>, since: Date) async -> [Date]? {
        guard !apps.isEmpty else { return [] }
        let start = Int(since.timeIntervalSince1970.rounded(.down))
        let command = ["show", "--start", "@\(start)", "--info", "--style", "ndjson",
                       "--predicate", "process == \"usernoted\" AND eventMessage BEGINSWITH \"Presenting <\""]
        guard let found = try? await CommandLineTool.run("/usr/bin/log", command) else { return nil }
        return times(of: apps, since: since, in: found, user: getuid())
    }

    /// The log also has what other accounts were shown that are logged in at the same time.
    static func times(of apps: Set<String>, since: Date, in log: Data, user: uid_t) -> [Date] {
        var times: [Date] = []
        JSONFile.lines(log) { o in
            guard let message = o.string("eventMessage"), message.hasPrefix(line), o["userID"] as? Int == Int(user),
                  let app = message.dropFirst(line.count).split(separator: "\"", maxSplits: 1).first, apps.contains(String(app)),
                  !message.contains("alertStyle:\"none\""),
                  let time = o.date("timestamp"), time >= since else { return }
            times.append(time)
        }
        return times.sorted()
    }
}
