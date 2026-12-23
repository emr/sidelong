import AppKit

/// Receives `sidelong://` links (declared in build.sh's Info.plist) and passes them to the modules.
/// Links go through the app delegate rather than SwiftUI's `onOpenURL`, which would bring up the window:
/// these come from scripts (e.g. Deskflow's enter/exit commands) and should act in the background.
@MainActor
enum URLRouter {
    static let scheme = "sidelong"
    private static weak var registry: ModuleRegistry?
    /// Links that arrived before the modules existed (the link launched the app).
    private static var pending: [URL] = []

    static func attach(_ r: ModuleRegistry) {
        registry = r
        let waiting = pending
        pending = []
        for url in waiting { r.open(url) }
    }

    static func open(_ urls: [URL]) {
        guard let registry else { pending += urls; return }
        for url in urls { registry.open(url) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { Updater.shared.start() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { URLRouter.open(urls) }
    }
}
