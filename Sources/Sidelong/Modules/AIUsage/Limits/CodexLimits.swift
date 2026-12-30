import Foundation

/// ChatGPT plan limits for Codex, from the endpoint its `/status` uses, with the login in ~/.codex/auth.json. When that
/// fails, the limits Codex last wrote to its own session log.
struct CodexLimits: LimitsClient {
    let tool = AITool.codex
    var root = CodexTranscripts().root
    private static let endpoint = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    func fetch() async throws -> LimitsReading {
        do {
            return try parse(await PrivateRequest.get(Self.endpoint, headers: headers()).limitsJSON())
        } catch let error as LimitsError {
            if case .rateLimited = error { throw error }
            guard let logged = await Task.detached(operation: { lastLogged() }).value else { throw error }
            return logged
        }
    }

    /// The login, for ChatGPT's service only.
    func headers() throws -> [String: String] {
        guard let tokens = JSONFile.object(root.appendingPathComponent("auth.json"))?.object("tokens"),
              let token = tokens.string("access_token") else { throw LimitsError.notSignedIn }
        var headers = ["Authorization": "Bearer \(token)"]
        headers["ChatGPT-Account-Id"] = tokens.string("account_id")
        return headers
    }

    func parse(_ json: JSONObject) throws -> LimitsReading {
        var limits = windows(json.object("rate_limit"), id: "", name: nil)
        for (i, extra) in json.objects("additional_rate_limits").enumerated() {
            let name = extra.string("limit_name") ?? extra.string("metered_feature")
            limits += windows(extra.object("rate_limit"), id: "\(name ?? "extra\(i)"):", name: name)
        }
        guard !limits.isEmpty else { throw LimitsError.badResponse }
        return LimitsReading(limits: limits, plan: planName(json.string("plan_type")))
    }

    private func windows(_ o: JSONObject?, id: String, name: String?) -> [UsageLimit] {
        [("primary", o?.object("primary_window")), ("secondary", o?.object("secondary_window"))].compactMap { key, w in
            guard let w, let percent = w.double("used_percent") else { return nil }
            return limit(id + key, name, percent, w.double("limit_window_seconds"), w.date("reset_at"), Date())
        }
    }

    private func limit(_ id: String, _ name: String?, _ percent: Double, _ length: TimeInterval?, _ resetsAt: Date?, _ at: Date) -> UsageLimit {
        let label = length.map(UsageLimit.label) ?? "Limit"
        return UsageLimit(id: id, tool: tool, label: name.map { "\(ModelName.display($0)) \(label)" } ?? label, usedPercent: percent,
                          windowStart: length.flatMap { resetsAt?.addingTimeInterval(-$0) }, resetsAt: resetsAt, updatedAt: at)
    }

    /// Codex notes the limits after each request: the newest note in the newest log that has one. A window that has reset
    /// since then says nothing anymore.
    func lastLogged(now: Date = Date()) -> LimitsReading? {
        let logs = CodexLog(root: root).files().map { ($0, AgentFiles.Stamp([$0], justListed: true).modified) }.sorted { $0.1 > $1.1 }.prefix(5)
        for (file, _) in logs {
            guard let tail = JSONFile.ends(file, head: 0, tail: 1 << 20)?.tail else { continue }
            var found: LimitsReading?
            JSONFile.lines(tail, containing: ["\"rate_limits\""]) { o in
                guard let rates = o.object("payload")?.object("rate_limits"), let at = o.date("timestamp") else { return }
                let limits = ["primary", "secondary"].compactMap { key -> UsageLimit? in
                    guard let w = rates.object(key), let percent = w.double("used_percent") else { return nil }
                    let resets = w.date("resets_at") ?? w.double("resets_in_seconds").map { at.addingTimeInterval($0) }
                    if let resets, resets <= now { return nil }
                    return limit(key, nil, percent, w.double("window_minutes").map { $0 * 60 }, resets, at)
                }
                if !limits.isEmpty { found = LimitsReading(limits: limits, plan: planName(rates.string("plan_type"))) }
            }
            if let found { return found }
        }
        return nil
    }
}
