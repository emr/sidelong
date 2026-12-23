import Foundation

/// The login Claude Code keeps in the Keychain. Send it only to api.anthropic.com, through `PrivateRequest`, and never
/// refresh, store or log it: refreshing would sign Claude Code out.
struct ClaudeLogin: Sendable {
    let token: String
    let plan: String?
    let expires: Date?

    var isExpired: Bool { expires.map { $0 < Date() } ?? false }
    var headers: [String: String] { ["Authorization": "Bearer \(token)", "anthropic-beta": "oauth-2025-04-20"] }

    /// Runs a short process: call it off the main actor. Nil when Claude Code isn't signed in with a Claude account.
    static func read() -> ClaudeLogin? {
        guard let text = Keychain.read(service: "Claude Code-credentials"),
              let oauth = JSONFile.object(text)?.object("claudeAiOauth"), let token = oauth.string("accessToken")
        else { return nil }
        return ClaudeLogin(token: token, plan: oauth.string("subscriptionType"), expires: oauth.date("expiresAt"))
    }
}
