import Foundation

/// One plan limit (5-hour session, weekly, weekly per-model) as reported by Claude.
struct PlanLimit: Identifiable, Codable {
    let kind: String
    let label: String
    let percent: Double
    let severity: String
    let resetsAt: Date?
    let isActive: Bool
    var id: String { kind + label }
}

enum PlanLimitsError: LocalizedError {
    case noCredentials, tokenExpired, http(Int), badResponse
    case rateLimited(retryAfter: TimeInterval?)
    var errorDescription: String? {
        switch self {
        case .noCredentials: "No Claude Code login found in Keychain. Run `claude` and log in."
        case .tokenExpired: "Claude Code login token expired. Open Claude Code to refresh it."
        case .http(let c): "Claude usage endpoint returned HTTP \(c)."
        case .badResponse: "Unexpected response from Claude usage endpoint."
        case .rateLimited: "Rate limited by Claude usage endpoint."
        }
    }
}

/// Reads plan-limit utilization from the (undocumented) endpoint Claude Code's `/usage` uses,
/// authenticating with Claude Code's OAuth token from the macOS Keychain.
/// The token is only ever sent to api.anthropic.com. It's never refreshed here: refreshing would
/// rotate Claude Code's tokens, so we rely on Claude Code to keep it fresh.
enum PlanLimitsClient {
    private static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    static func fetch() async throws -> (limits: [PlanLimit], plan: String?) {
        let (token, plan) = try readToken()
        var req = URLRequest(url: endpoint, timeoutInterval: 20)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("sidelong/1.0", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw PlanLimitsError.tokenExpired }
        if code == 429 {
            let ra = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw PlanLimitsError.rateLimited(retryAfter: ra)
        }
        guard code == 200 else { throw PlanLimitsError.http(code) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlanLimitsError.badResponse
        }
        return (parse(json), plan)
    }

    private static func readToken() throws -> (String, String?) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let creds = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = creds["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String
        else { throw PlanLimitsError.noCredentials }
        if let exp = (oauth["expiresAt"] as? NSNumber)?.doubleValue,
           Date(timeIntervalSince1970: exp / 1000) < Date() {
            throw PlanLimitsError.tokenExpired
        }
        return (token, oauth["subscriptionType"] as? String)
    }

    private static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s))
            ?? (try? Date.ISO8601FormatStyle().parse(s))
            ?? ISO8601DateFormatter().date(from: s)
    }

    static func parse(_ json: [String: Any]) -> [PlanLimit] {
        if let limits = json["limits"] as? [[String: Any]], !limits.isEmpty {
            return limits.compactMap { l in
                guard let kind = l["kind"] as? String,
                      let pct = (l["percent"] as? NSNumber)?.doubleValue else { return nil }
                let model = ((l["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
                let label: String
                switch kind {
                case "session": label = "Session (5h)"
                case "weekly_all": label = "Weekly · all models"
                default:
                    let group = (l["group"] as? String)?.capitalized ?? kind
                    label = model.map { "\(group) · \($0)" } ?? group
                }
                return PlanLimit(kind: kind, label: label, percent: pct,
                                 severity: l["severity"] as? String ?? "normal",
                                 resetsAt: date(l["resets_at"]),
                                 isActive: l["is_active"] as? Bool ?? false)
            }
        }
        // Older response shape.
        let legacy: [(String, String, String)] = [
            ("five_hour", "session", "Session (5h)"),
            ("seven_day", "weekly_all", "Weekly · all models"),
            ("seven_day_opus", "weekly_opus", "Weekly · Opus"),
            ("seven_day_sonnet", "weekly_sonnet", "Weekly · Sonnet"),
        ]
        return legacy.compactMap { key, kind, label in
            guard let o = json[key] as? [String: Any],
                  let u = (o["utilization"] as? NSNumber)?.doubleValue else { return nil }
            return PlanLimit(kind: kind, label: label, percent: u,
                             severity: u >= 90 ? "critical" : u >= 75 ? "warning" : "normal",
                             resetsAt: date(o["resets_at"]), isActive: false)
        }
    }
}
