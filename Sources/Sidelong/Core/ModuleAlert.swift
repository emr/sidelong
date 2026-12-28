import Foundation

/// Something the user should know. The shell shows it as a notification, once, until the module no longer lists it, unless
/// the user has heard of it from another app.
struct ModuleAlert: Equatable {
    enum Kind: Equatable {
        /// It waits for the user.
        case question
        /// It stopped with an error, or soon will.
        case problem
        /// Good to know, with nothing to do about it.
        case news
    }

    /// Where it comes from, which the user can turn off by itself.
    struct Source: Hashable, Identifiable {
        let id: String, name: String
        /// Other apps may tell the user about it.
        var isToldElsewhere = true
    }

    /// The other apps that may tell the user about it.
    struct Tellers: Equatable {
        /// Their bundle ids.
        var apps: Set<String>
        /// One of them does, unless the user has turned that off.
        var isUsual = false
        /// How much earlier than `since` they may have done it: a tool's own scripts run before it says that it's done, and
        /// Sidelong may hear of it later.
        var headStart: TimeInterval = 10
    }

    /// Everything it's known by. It stays the same alert as long as one of them does.
    let ids: Set<String>
    var kind = Kind.question
    var source: Source? = nil
    let title: String
    var subtitle: String? = nil
    let body: String
    /// When it came up. A later time means that it came up again.
    var since: Date? = nil
    /// When the module stops listing it, although the user may not know of it yet. Nil when it's only gone once it's over.
    var until: Date? = nil
    /// The bundle id of the app where the user sees it too, such as the terminal it runs in.
    var app: String? = nil
    var tellers: Tellers? = nil
    /// It stops others of the same source too, which all say the same: it's told once.
    var isShared = false
}
