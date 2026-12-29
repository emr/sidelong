import Foundation

/// Claude plan limits, from the endpoint Claude Code's `/usage` uses, with Claude Code's OAuth token from the Keychain.
struct ClaudeLimits: LimitsClient {
    let tool = AITool.claudeCode
    private static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    func fetch() async throws -> LimitsReading {
        guard let login = await Task.detached(operation: { ClaudeLogin.read() }).value else { throw LimitsError.notSignedIn }
        guard !login.isExpired else { throw LimitsError.expiredBefore }
        let json = try await PrivateRequest.get(Self.endpoint, headers: login.headers).limitsJSON()
        return LimitsReading(limits: parse(json), plan: planName(login.plan))
    }

    func parse(_ json: JSONObject) -> [UsageLimit] {
        func limit(_ kind: String, _ model: String?, _ percent: Double, _ severity: String?, _ resetsAt: Date?) -> UsageLimit {
            let length: TimeInterval? = kind == "session" ? 5 * 3600 : kind.hasPrefix("weekly") ? 7 * 86400 : nil
            return UsageLimit(id: kind + (model.map { ":\($0)" } ?? ""), tool: tool,
                              label: model ?? length.map(UsageLimit.label) ?? kind.capitalized,
                              usedPercent: percent, windowStart: length.flatMap { resetsAt?.addingTimeInterval(-$0) },
                              resetsAt: resetsAt, severity: severity.flatMap(UsageLimit.Severity.init))
        }
        let limits = json.objects("limits").compactMap { l -> UsageLimit? in
            guard let kind = l.string("kind"), let percent = l.double("percent") else { return nil }
            return limit(kind, l.object("scope")?.object("model")?.string("display_name"), percent, l.string("severity"),
                         l.date("resets_at"))
        }
        if !limits.isEmpty { return limits }
        // Older response shape.
        return [("five_hour", "session", nil), ("seven_day", "weekly_all", nil), ("seven_day_opus", "weekly_opus", "Opus"),
                ("seven_day_sonnet", "weekly_sonnet", "Sonnet")].compactMap { key, kind, model in
            guard let o = json.object(key), let percent = o.double("utilization") else { return nil }
            return limit(kind, model, percent, nil, o.date("resets_at"))
        }
    }
}

extension ClaudeLimits {
    /// The 5-hour window as the logs tell, for while the service's own numbers are missing. Nil when none is open. `times` are those
    /// of all requests, in order.
    static func estimate(from times: [Date], now: Date) -> UsageLimit? {
        guard let start = windowStart(times, now: now) else { return nil }
        return UsageLimit(id: "session", tool: .claudeCode, label: UsageLimit.label(windowLength), windowStart: start,
                          resetsAt: start.addingTimeInterval(windowLength), updatedAt: start, isEstimated: true)
    }

    private static let windowLength: TimeInterval = 5 * 3600

    /// Claude's session windows start at the hour of the first message after the last window, and last 5 hours.
    private static func windowStart(_ times: [Date], now: Date) -> Date? {
        let recent = now.addingTimeInterval(-2 * windowLength)
        var start: Date?
        for t in times.suffix(from: times.lastIndex { $0 <= recent }.map { $0 + 1 } ?? 0) {
            if let s = start, t < s.addingTimeInterval(windowLength) { continue }
            start = Calendar.current.dateInterval(of: .hour, for: t)?.start ?? t
        }
        return start.flatMap { now < $0.addingTimeInterval(windowLength) ? $0 : nil }
    }
}
