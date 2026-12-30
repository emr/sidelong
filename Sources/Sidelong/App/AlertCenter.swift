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

    /// macOS's notifications quit a program that isn't one, such as a test.
    private static let isApp = Bundle.main.bundleURL.pathExtension == "app"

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

    /// Whether the user has said if they want any.
    var isChosen: Bool { UserDefaults.standard.object(forKey: Self.key) != nil }

    /// The user closed the introduction. macOS asks now if they skipped that part.
    func introductionEnded() {
        if isOn, !isChosen { Task { await askPermission() } }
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
        guard Self.isApp else { return }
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
        guard Self.isApp else { return }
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
                // A new user is asked in the introduction.
                if chosen == nil, on, !Introduction.isPending { Task { await self.askPermission() } }
            }
        }
        .store(in: &subscriptions)
        // The modules say so just before something changes.
        let soon = OncePerTurn { [weak self] in self?.update() }
        modules.objectWillChange.sink { MainActor.assumeIsolated { soon() } }.store(in: &subscriptions)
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
        if !update.ask.isEmpty { ask(update.ask) }
        // One sound is enough for several at once.
        let loud = update.new.first { $0.alert.kind != .news }
        for entry in update.new { post(entry, hasSound: entry.id == loud?.id) }
        timer?.invalidate()
        timer = update.next.map { next in
            Timer.scheduledTimer(withTimeInterval: max(next.timeIntervalSinceNow, 0.1), repeats: false) { [weak self] _ in
                Task { @MainActor in self?.update() }
            }
        }
    }

    /// Whether the user wants to hear of it, and doesn't have it on a card in front of them.
    private func isWanted(_ alert: ModuleAlert) -> Bool {
        let isOnCard = panel.isOpen && !panel.isPinned || NSApp.isActive && MainWindowController.isOpen
        return isOn && choice(for: alert.source) != .never && (showsNews || alert.kind != .news) && !(isOnCard && UserPresence.isHere)
    }

    /// Finds out whether other apps have told the user, with one look at the log for all.
    private func ask(_ entries: [AlertLog.Entry]) {
        let wanted = entries.filter { isWanted($0.alert) }
        for entry in entries where !wanted.contains(entry) { log.answer(entry, .yes, now: Date()) }
        guard !wanted.isEmpty else { return }
        let asked = wanted.map { (entry: $0, since: start(of: $0.alert)) }
        Task {
            let shown: [ShownNotification]? = if let first = asked.compactMap(\.since).min() { await ShownNotification.all(since: first) } else { [] }
            for (entry, since) in asked { log.answer(entry, told(entry.alert, since, shown), now: Date()) }
            update()
        }
    }

    /// From when on another app may have told the user. Nil when none does, or when it doesn't matter.
    private func start(of alert: ModuleAlert) -> Date? {
        guard choice(for: alert.source) == .unlessTold, let tellers = alert.tellers, !tellers.apps.isEmpty else { return nil }
        return min(alert.since ?? .distantFuture, Date() - AlertLog.pause(alert)) - tellers.headStart
    }

    /// One notification of another app stands for one alert.
    private func told(_ alert: ModuleAlert, _ since: Date?, _ shown: [ShownNotification]?) -> AlertLog.Told {
        guard let since, let tellers = alert.tellers else { return .no }
        guard let shown else { return tellers.isUsual ? .maybe : .no }
        counted = counted.filter { $0 > Date() - ShownNotification.longest }
        guard let found = shown.first(where: { $0.time >= since && tellers.apps.contains($0.app) && !counted.contains($0.time) }) else { return .no }
        counted.insert(found.time)
        return .yes
    }

    private func isInView(_ alert: ModuleAlert) -> Bool {
        alert.app != nil && alert.app == NSWorkspace.shared.frontmostApplication?.bundleIdentifier && UserPresence.isHere
    }

    private func post(_ entry: AlertLog.Entry, hasSound: Bool) {
        // It may have waited for minutes.
        guard isWanted(entry.alert), let id = entry.notification else { return }
        let content = UNMutableNotificationContent(), alert = entry.alert
        content.title = alert.title
        content.subtitle = alert.subtitle ?? ""
        content.body = alert.body
        content.sound = hasSound ? .default : nil
        content.threadIdentifier = alert.source?.id ?? entry.module
        content.userInfo = ["module": entry.module, "ids": Array(alert.ids)]
        if alert.kind == .question { content.categoryIdentifier = Self.category }
        Task {
            do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) }
            catch { await checkPermission() }
        }
    }

    /// Also when the alert is no longer listed.
    private func respond(_ module: String?, _ ids: Set<String>, isLater: Bool) async {
        let module = modules.enabled.first { $0.id == module }
        if isLater { module?.putOffAlert(ids); return }
        if let module, await module.openAlert(ids) { return }
        // It has no window: show Sidelong itself.
        if panel.isEnabled { panel.open() } else { MainWindowController.show() }
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo, isLater = response.actionIdentifier == Self.later
        let module = info["module"] as? String, ids = Set(info["ids"] as? [String] ?? [])
        Task { @MainActor in await self.respond(module, ids, isLater: isLater) }
        done()
    }

    /// Also while Sidelong is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }
}
