import Foundation
import AppKit
import Combine
import UserNotifications

/// Shows the modules' alerts as macOS notifications, unless the user already knows: because another app has told them, or
/// because they have it in front. One goes away by itself once it's over, and a click on it opens what it's about.
@MainActor
final class AlertCenter: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    /// What the user wants to hear from a source.
    enum Choice: String, CaseIterable {
        /// What no other app tells.
        case unlessTold
        case always, never
    }

    private static let key = "app.notifications", newsKey = "app.notifications.news", sourceKey = "app.notifications.source."
    private nonisolated static let later = "later", category = "alert"

    /// On with the side panel, which is usually closed when something comes up, unless the user chose otherwise.
    @Published private(set) var isOn = false
    /// It's on, but the user turned Sidelong's notifications off in System Settings.
    @Published private(set) var isBlocked = false
    /// Also what there's nothing to do about.
    @Published var showsNews = UserDefaults.standard.object(forKey: newsKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsNews, forKey: Self.newsKey) }
    }
    private let modules: ModuleRegistry
    private let panel: SidePanel
    private var log = AlertLog(started: Date())
    private var timer: Timer?
    /// The other apps' notifications that stand for an alert already.
    private var counted: Set<Date> = []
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

    // MARK: Settings

    func setOn(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.key)
        isOn = on
        isBlocked = false
        guard on else { return }
        Task {
            await checkPermission()
            // macOS asks only once. After that only System Settings can change it.
            if isBlocked { openSystemSettings() } else { await askPermission() }
        }
    }

    /// Everything that alerts can come from now.
    var sources: [ModuleAlert.Source] { modules.enabled.flatMap(\.alertSources) }

    func choice(for source: ModuleAlert.Source?) -> Choice {
        source.flatMap { UserDefaults.standard.string(forKey: Self.sourceKey + $0.id) }.flatMap(Choice.init)
            ?? (source?.isToldElsewhere ?? true ? .unlessTold : .always)
    }

    func choose(_ choice: Choice, for source: ModuleAlert.Source) {
        objectWillChange.send()
        UserDefaults.standard.set(choice.rawValue, forKey: Self.sourceKey + source.id)
    }

    /// The user can change it in System Settings at any time, and nobody tells.
    func checkPermission() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        let blocked = isOn && status == .denied
        if blocked != isBlocked { isBlocked = blocked }
    }

    func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") { NSWorkspace.shared.open(url) }
    }

    /// macOS asks the user the first time only. The switch isn't on for someone who refused.
    private func askPermission() async {
        let center = UNUserNotificationCenter.current()
        if (try? await center.requestAuthorization(options: [.alert, .sound])) != true { setOn(false) }
    }

    // MARK: Alerts

    private func start() {
        let center = UNUserNotificationCenter.current()
        // Set before the launch ends, so a click that starts the app arrives too.
        center.delegate = self
        center.removeAllDeliveredNotifications()   // of an earlier run: nothing would remove them any more
        let later = UNNotificationAction(identifier: Self.later, title: "Later")
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [later], intentIdentifiers: [])])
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
        // What waits because its app was in front needn't wait any longer.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { if self?.timer?.isValid == true { self?.update() } }
            }
            .store(in: &subscriptions)
        update()
        Task { await checkPermission() }
    }

    private func update() {
        let alerts = modules.enabled.flatMap { m in m.alerts.map { (module: m.id, alert: $0) } }
        let update = log.update(alerts, now: Date(), isInView: isInView)
        let center = UNUserNotificationCenter.current()
        if !update.gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: update.gone) }
        update.ask.forEach(ask)
        // One sound is enough for several at once.
        for (i, entry) in update.new.enumerated() { post(entry, hasSound: entry.alert.kind != .news && i == 0) }
        timer?.invalidate()
        timer = update.next.map { next in
            Timer.scheduledTimer(withTimeInterval: max(next.timeIntervalSinceNow, 0.1), repeats: false) { [weak self] _ in
                Task { @MainActor in self?.update() }
            }
        }
    }

    private func ask(_ entry: AlertLog.Entry) {
        let choice = choice(for: entry.alert.source)
        // An open panel has it on a card.
        guard isOn, choice != .never, showsNews || entry.alert.kind != .news, !(panel.isOpen && !panel.isPinned && isUserHere) else {
            return log.answer(entry, .yes, now: Date())
        }
        Task {
            log.answer(entry, choice == .always ? .no : await isTold(entry.alert), now: Date())
            update()
        }
    }

    /// Whether another app has shown a notification since the alert came up. One notification stands for one alert.
    private func isTold(_ alert: ModuleAlert) async -> AlertLog.Told {
        guard let tellers = alert.tellers, !tellers.apps.isEmpty else { return .no }
        let since = (alert.since ?? Date() - AlertLog.pause(alert.kind)) - tellers.headStart
        guard let shown = await ShownNotifications.times(of: tellers.apps, since: since) else { return tellers.isUsual ? .maybe : .no }
        guard let time = shown.first(where: { !counted.contains($0) }) else { return .no }
        counted.insert(time)
        return .yes
    }

    private func isInView(_ alert: ModuleAlert) -> Bool {
        alert.app != nil && alert.app == NSWorkspace.shared.frontmostApplication?.bundleIdentifier && isUserHere
    }

    /// Not if nobody has touched the Mac for a while.
    private var isUserHere: Bool {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 60
    }

    private func post(_ entry: AlertLog.Entry, hasSound: Bool) {
        guard isOn, let id = entry.notification else { return }
        let content = UNMutableNotificationContent(), alert = entry.alert
        content.title = alert.title
        content.subtitle = alert.subtitle ?? ""
        content.body = alert.body
        content.sound = hasSound ? .default : nil
        content.threadIdentifier = alert.source?.id ?? entry.module
        if alert.kind == .question { content.categoryIdentifier = Self.category }
        Task {
            do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) }
            catch { await checkPermission() }
        }
    }

    private func respond(_ notification: String, isLater: Bool) async {
        let entry = log.entries.first { $0.notification == notification }
        let module = modules.enabled.first { $0.id == entry?.module }
        if isLater {
            if let entry { module?.putOffAlert(entry.alert.ids) }
            return
        }
        if let entry, let module, await module.openAlert(entry.alert.ids) { return }
        // It's over, or it has no window: show Sidelong itself.
        if panel.isEnabled { panel.open() } else { MainWindowController.show() }
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let id = response.notification.request.identifier, isLater = response.actionIdentifier == Self.later
        Task { @MainActor in await self.respond(id, isLater: isLater) }
        done()
    }

    /// Also while Sidelong is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }
}
