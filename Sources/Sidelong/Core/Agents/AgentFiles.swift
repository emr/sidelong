import Foundation

/// Where coding tools keep their files, and listing them.
enum AgentFiles {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    /// A tool's folder: the one its environment variable names (rarely visible to an app that Finder starts), else `path`
    /// in the home folder.
    static func folder(_ variable: String? = nil, _ path: String) -> URL {
        if let variable, let set = ProcessInfo.processInfo.environment[variable], !set.isEmpty {
            return URL(fileURLWithPath: (set as NSString).expandingTildeInPath)
        }
        return home.appendingPathComponent(path)
    }

    /// `~/.local/share/<name>`.
    static func data(_ name: String) -> URL { folder("XDG_DATA_HOME", ".local/share").appendingPathComponent(name) }

    /// Every file below `folder` that `include` accepts. Empty when the folder doesn't exist.
    static func list(_ folder: URL, _ include: (URL) -> Bool) -> [URL] {
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])
        else { return [] }
        return all.compactMap { $0 as? URL }.filter(include)
    }

    /// What's directly in `folder`. Empty when it can't be read.
    static func inside(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Date and size: a file that keeps both hasn't changed. Files next to a database hold its newest rows.
    struct Stamp: Equatable, Sendable {
        var modified = Date.distantPast
        var size = 0

        /// URLs that were just listed know both already.
        init(_ urls: [URL], justListed: Bool = false) {
            for url in urls {
                var url = url
                if !justListed { url.removeAllCachedResourceValues() }
                guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { continue }
                modified = max(modified, v.contentModificationDate ?? .distantPast)
                size += v.fileSize ?? 0
            }
        }
    }
}
