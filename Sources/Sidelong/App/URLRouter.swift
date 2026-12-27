import AppKit

/// Receives `sidelong://` links (declared in build.sh's Info.plist) and passes them to the modules.
/// Links go through the app delegate rather than SwiftUI's `onOpenURL`, which would bring up the window:
/// these come from scripts (e.g. Deskflow's enter/exit commands) and should act in the background.
@MainActor
enum URLRouter {
    static let scheme = "sidelong"
    /// Opens and closes with `sidelong://panel`, e.g. for a trackpad gesture made in another app.
    static weak var panel: SidePanel?
    private static weak var registry: ModuleRegistry?
    /// Links that arrived before the modules existed (the link launched the app).
    private static var pending: [URL] = []

    static func attach(_ r: ModuleRegistry) {
        registry = r
        let waiting = pending
        pending = []
        open(waiting)
    }

    static func open(_ urls: [URL]) {
        guard let registry else { pending += urls; return }
        for url in urls {
            if url.scheme == scheme, url.host() == "panel" { panel?.toggle() } else { registry.open(url) }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            Updater.shared.start()
            NewCopy.shared.start()
        }
    }

    /// SwiftUI would quit an app whose only window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { URLRouter.open(urls) }
    }
}
