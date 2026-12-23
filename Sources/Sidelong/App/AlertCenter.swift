import Foundation
import AppKit
import Combine
import UserNotifications

/// Shows the modules' alerts as macOS notifications. One goes away by itself once it no longer needs the user, and a click
/// on it opens what it's about.
@MainActor
final class AlertCenter: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    private static let key = "app.notifications"

    /// On with the side panel, which is usually closed when something comes up, unless the user chose otherwise.
    @Published private(set) var isOn = false
    private let modules: ModuleRegistry
    private let panel: SidePanel
    private var log = AlertLog(started: Date())
    private var subscriptions: [AnyCancellable] = []

    init(_ modules: ModuleRegistry, _ panel: SidePanel) {
        self.modules = modules
        self.panel = panel
        super.init()
        NotificationCenter.default.publisher(for: NSApplication.didFinishLaunchingNotification).first().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.start() }
        }
        .store(in: &subscriptions)
    }

    func setOn(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.key)
        isOn = on
        guard on else { return }
        Task {
            // Refused before: macOS doesn't ask again, only System Settings can change it.
            if await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied {
                let settings = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
                if let url = URL(string: settings) { NSWorkspace.shared.open(url) }
                setOn(false)
            } else {
                await askPermission()
            }
        }
    }

    private func start() {
        let center = UNUserNotificationCenter.current()
        // Set before the launch ends, so a click that starts the app arrives too.
        center.delegate = self
        center.removeAllDeliveredNotifications()   // of an earlier run: nothing would remove them any more
        panel.$isEnabled.sink { [weak self] on in
            let chosen = UserDefaults.standard.object(forKey: Self.key) as? Bool
            MainActor.assumeIsolated {
                guard let self, self.isOn != chosen ?? on else { return }
                self.isOn = chosen ?? on
                if chosen == nil, on { Task { await self.askPermission() } }
            }
        }
        .store(in: &subscriptions)
        // The modules say so just before something changes.
        modules.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
            MainActor.assumeIsolated { self?.update() }
        }
        .store(in: &subscriptions)
        update()
    }

    /// macOS asks the user the first time only. The toggle never says on for someone who refused.
    private func askPermission() async {
        let center = UNUserNotificationCenter.current()
        if (try? await center.requestAuthorization(options: [.alert, .sound])) != true { setOn(false) }
    }

    private func update() {
        let (new, gone) = log.update(modules.enabled.flatMap { m in m.alerts.map { (m.id, $0) } })
        let center = UNUserNotificationCenter.current()
        if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
        guard isOn else { return }
        for entry in new {
            let content = UNMutableNotificationContent()
            content.title = entry.alert.title
            content.subtitle = entry.alert.subtitle ?? ""
            content.body = entry.alert.body
            content.sound = .default
            center.add(UNNotificationRequest(identifier: entry.id, content: content, trigger: nil))
        }
    }

    private func open(_ id: String) async {
        if let entry = log.shown[id], let module = modules.enabled.first(where: { $0.id == entry.module }),
           await module.openAlert(entry.alert.ids) { return }
        // It's over, or it has no window: show Sidelong itself.
        if panel.isEnabled { panel.open() } else { MainWindowController.show() }
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let id = response.notification.request.identifier
        Task { @MainActor in await self.open(id) }
        done()
    }

    /// Also while Sidelong is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }
}

/// Which alerts were there already, so each is announced once.
struct AlertLog {
    struct Entry: Equatable {
        /// The notification's.
        let id: String
        let module: String
        var alert: ModuleAlert
        /// Since when it needed the user when it was last announced.
        var since: Date?
    }

    /// Two sources can date the same question a little differently.
    private static let tolerance: TimeInterval = 5

    /// What needed the user before Sidelong started is on the dashboard, but isn't news.
    let started: Date
    /// By notification id.
    private(set) var shown: [String: Entry] = [:]
    /// Since when each needed the user, by the alerts' own ids. A machine that drops out for a moment takes its alerts along,
    /// and they aren't news when it's back.
    private var seen: [String: Date] = [:]

    init(started: Date) { self.started = started }

    /// What to announce, and the ids of the notifications that are over. A second question from the same session is
    /// announced under the first one's id, so it takes its place.
    mutating func update(_ alerts: [(module: String, alert: ModuleAlert)]) -> (new: [Entry], gone: [String]) {
        var current: [String: Entry] = [:], new: [Entry] = []
        for (module, alert) in alerts {
            let known = shown.values.first {
                $0.module == module && current[$0.id] == nil && !$0.alert.ids.isDisjoint(with: alert.ids)
            }
            var entry = known ?? Entry(id: "\(module):\(UUID().uuidString)", module: module, alert: alert)
            entry.alert = alert
            let before = known.map(\.since) ?? alert.ids.compactMap { seen[$0] }.max()
            let isLater = if let since = alert.since, let before { since > before + Self.tolerance } else { known == nil }
            if isLater, alert.since ?? started >= started { new.append(entry) }
            if isLater || entry.since == nil { entry.since = alert.since }
            current[entry.id] = entry
            for id in alert.ids { seen[id] = entry.since }
        }
        let gone = shown.keys.filter { current[$0] == nil }
        shown = current
        return (new, gone)
    }
}
