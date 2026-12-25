import SwiftUI
import Combine
import Sparkle

/// Updates Sidelong to its newest release: looks once a day, and after a click downloads, installs and restarts. Sparkle does
/// the work, and refuses an update that isn't signed with the project's key. This class stands in for Sparkle's own windows.
///
/// Only the builds on the Releases page update themselves (`RELEASE=1 ./build.sh`). One you built yourself is often newer
/// than the last release, so there it's off and shows nothing.
@MainActor
final class Updater: NSObject, ObservableObject {
    static let shared = Updater()
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private static let skippedKey = "app.skippedVersion"

    @Published private(set) var flow = UpdateFlow()
    @Published private var skipped = UserDefaults.standard.string(forKey: skippedKey)
    private var sparkle: SPUUpdater?
    private var sessions: AnyCancellable?

    /// Whether this build can update itself.
    var isOn: Bool { sparkle != nil }
    /// The version to offer, unless the user skipped it.
    var offer: String? { flow.available == skipped ? nil : flow.available }

    var checksDaily: Bool {
        get { sparkle?.automaticallyChecksForUpdates ?? false }
        set { objectWillChange.send(); sparkle?.automaticallyChecksForUpdates = newValue }
    }

    func start() {
        guard sparkle == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        do { try updater.start() } catch { return NSLog("Updates are off: %@", error.localizedDescription) }
        objectWillChange.send()
        sparkle = updater
        // Sparkle does nothing with a question that comes while it's busy, and it starts sessions of its own. So a click waits
        // until it's free. One step later, because it still finishes up after saying so.
        sessions = updater.publisher(for: \.sessionInProgress).filter { !$0 }.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.askSparkle() }
        }
        // What the last check found isn't kept, so look at every launch too.
        if updater.automaticallyChecksForUpdates { updater.checkForUpdatesInBackground() }
    }

    func check() { ask(.look) }
    func install() {
        setSkipped(nil)
        ask(.install)
    }

    func skip() { setSkipped(flow.available) }

    private func setSkipped(_ version: String?) {
        skipped = version
        UserDefaults.standard.set(version, forKey: Self.skippedKey)
    }

    func openReleaseNotes() {
        guard let version = flow.available,
              let releases = URL(string: "https://github.com/emr/sidelong/releases/tag") else { return }
        NSWorkspace.shared.open(releases.appending(component: "v\(version)"))
    }

    private func ask(_ goal: UpdateFlow.Goal) {
        if sparkle != nil, flow.begin(goal) { askSparkle() }
    }

    private func askSparkle() {
        guard let sparkle, flow.goal != nil, !sparkle.sessionInProgress else { return }
        sparkle.checkForUpdates()
    }
}

extension Updater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        flow.ended(daily: updateCheck != .updates)
    }
}

extension Updater: SPUUserDriver {
    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        // Our releases always have a download. A feed entry without one would only be a link to somewhere.
        guard !item.isInformationOnlyUpdate else { return reply(.dismiss) }
        reply(flow.found(item.displayVersionString) ? .install : .dismiss)
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        flow.foundNothing()
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let hint = (error as NSError).localizedRecoverySuggestion
        flow.failed([error.localizedDescription, hint].compactMap { $0 }.joined(separator: " "))
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) { flow.downloadStarted() }
    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) { flow.downloadExpects(length) }
    func showDownloadDidReceiveData(ofLength length: UInt64) { flow.downloaded(length) }
    func showDownloadDidStartExtractingUpdate() { flow.installing() }

    // The click on Update covers the restart too.
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) { reply(.install) }

    // Never asked: SUEnableAutomaticChecks in Info.plist answers it.
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }

    // Nothing to show for these.
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {}
    func dismissUpdateInstallation() {}
}

/// The dashboard's line for a new version. Not there when there's none.
struct UpdateRow: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if let version = updater.offer {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.data)
                    Text("Sidelong \(version)").fontWeight(.semibold).lineLimit(1)
                    Spacer(minLength: 4)
                    progress
                    MoreMenu(label: "Update options") {
                        Button("What's New") { updater.openReleaseNotes() }
                        Button("Skip This Version") { updater.skip() }.disabled(updater.flow.isBusy)
                    }
                }
                if case .failed(let message) = updater.flow.phase { ProblemLine(text: message) }
            }
            .padding(.leading, 12).padding(.trailing, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.key, style: .continuous).fill(Theme.control))
        }
    }

    @ViewBuilder private var progress: some View {
        switch updater.flow.phase {
        case .downloading(let part?): ProgressView(value: part).frame(width: 90)
        case .downloading, .checking, .installing: ProgressView().controlSize(.small)
        case .idle, .upToDate, .failed:
            Button { updater.install() } label: {
                Text("Update").fontWeight(.semibold).padding(.horizontal, 14).frame(minHeight: 34)
                    .background(Capsule().fill(Theme.selected)).contentShape(Capsule())
            }
            .buttonStyle(.plain).foregroundStyle(Theme.selectedInk)
        }
    }
}

/// The app settings' part about updates.
struct UpdateSettings: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if updater.isOn {
            Toggle("Check for updates daily", isOn: Binding { updater.checksDaily } set: { updater.checksDaily = $0 })
            HStack {
                Text("Version \(Updater.version)").foregroundStyle(.secondary)
                Spacer()
                if updater.flow.isBusy {
                    ProgressView().controlSize(.small)
                } else if let version = updater.flow.available {
                    Button("Update to \(version)") { updater.install() }
                } else {
                    Button(updater.flow.phase == .upToDate ? "Up to date" : "Check now") { updater.check() }
                }
            }
            if case .failed(let message) = updater.flow.phase { ProblemLine(text: message).frame(maxWidth: 260, alignment: .leading) }
        }
    }
}

/// The menu bar's item for a new version, for when the window is closed.
struct UpdateMenuItem: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if let version = updater.offer {
            Button("Update to Sidelong \(version)") { updater.install() }.disabled(updater.flow.isBusy)
        }
    }
}
