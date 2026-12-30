import Foundation

/// The CLI inside Multica.app, which is signed in as the app's user. Its server knows every machine and account that runs a
/// Multica daemon, so this one sign-in covers them all. The CLI keeps the token, this never sees it.
enum MulticaCLI {
    static var toolPath: String? {
        let inApp = "/Applications/Multica.app/Contents/Resources/app.asar.unpacked/resources/bin/multica"
        return CommandLineTool.find([inApp, NSHomeDirectory() + inApp, "/opt/homebrew/bin/multica", "/usr/local/bin/multica"])
    }

    /// This account's own daemon.
    static var localDaemonId: String? { text(NSHomeDirectory() + "/.multica/daemon.id") }

    /// The user that the desktop app is signed in as.
    static var userId: String? { profile.flatMap { text("\(profiles)/\($0)/\(userFile)") } }

    static func list<T: Decodable>(_ arguments: [String], workspace: String? = nil) async throws -> [T] {
        try list(await call(arguments, workspace: workspace))
    }

    static func list<T: Decodable>(_ data: Data) throws -> [T] { (try decode(data) as Lossy<T>).entries }

    static func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        // What's wrong with it says nothing to the user.
        do { return try decoder.decode(T.self, from: data) } catch { throw CommandLineTool.Failure(message: "unexpected answer") }
    }

    static func call(_ arguments: [String], workspace: String?) async throws -> Data {
        guard let tool = toolPath else { throw CommandLineTool.Failure(message: "not installed") }
        let profile = profile.map { ["--profile", $0] } ?? []
        let scope = workspace.map { ["--workspace-id", $0] } ?? []
        return try await CommandLineTool.run(tool, profile + scope + arguments + ["--output", "json"])
    }

    private static var profiles: String { NSHomeDirectory() + "/.multica/profiles" }
    private static let userFile = ".desktop-user-id"

    /// The desktop app signs its CLI in under a profile of its own.
    private static var profile: String? {
        let dir = profiles, fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted()
            .filter { fm.fileExists(atPath: "\(dir)/\($0)/config.json") }
        return names.first { fm.fileExists(atPath: "\(dir)/\($0)/\(userFile)") } ?? names.first
    }

    private static func text(_ path: String) -> String? {
        (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
