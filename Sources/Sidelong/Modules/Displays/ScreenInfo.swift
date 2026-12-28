import AppKit

/// A screen, as macOS lists it.
struct ScreenInfo: Identifiable {
    let id: CGDirectDisplayID
    /// The same whenever it's connected (its UUID), also for each of two monitors of one model.
    let key: String
    /// macOS numbers two of one model: "DELL U2723QE (1)".
    let name: String
    /// Size in points ("looks like").
    let size: CGSize
    let refreshRate: Int
    let isMain: Bool
    let isBuiltIn: Bool
    let rotation: Int

    /// Not on a cable. While the displays sleep or another account is in front, macOS lists stand-ins that look the same:
    /// " (AirPlay) (1)".
    var isAirPlay: Bool { name.contains("(AirPlay)") }

    /// Its name without that number.
    var model: String { name.replacingOccurrences(of: #" \(\d+\)$"#, with: "", options: .regularExpression) }

    static func all() -> [ScreenInfo] {
        let main = CGMainDisplayID()
        return NSScreen.screens.compactMap { s in
            guard let id = s.displayId else { return nil }
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
            return ScreenInfo(id: id, key: uuid ?? s.localizedName, name: s.localizedName, size: s.frame.size,
                              refreshRate: s.maximumFramesPerSecond, isMain: id == main,
                              isBuiltIn: CGDisplayIsBuiltin(id) != 0, rotation: Int(CGDisplayRotation(id)))
        }
        .sorted { ($0.isMain ? 0 : 1, $0.isBuiltIn ? 2 : 1) < ($1.isMain ? 0 : 1, $1.isBuiltIn ? 2 : 1) }
    }
}
