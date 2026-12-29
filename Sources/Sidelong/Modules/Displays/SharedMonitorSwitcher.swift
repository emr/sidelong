import Combine
import CoreGraphics
import Foundation

/// The older way to share a monitor with a PC, from the user's setup file (DisplaysSetup), until a computer is added to the
/// workspace: buttons and links switch it, it follows the keyboards, and the mouse follows it.
@MainActor
final class SharedMonitorSwitcher: ObservableObject {
    private let workspace: WorkspaceSwitcher

    /// What the shared monitor last reported; nil when unknown.
    @Published private(set) var current: MonitorInput?
    /// A switch whose result hasn't been confirmed yet. `current` already shows its target.
    @Published private(set) var switching: MonitorInput?
    @Published private(set) var message: String?
    /// The message goes as soon as the monitor answers.
    private var messageIsAboutReading = false
    /// Status reads run here; a switch runs right away on its own and cancels any read in progress.
    private let readQueue = DispatchQueue(label: "displays.read", qos: .utility)
    private let switchQueue = DispatchQueue(label: "displays.switch", qos: .userInteractive)
    private var readCancellation: DDC.ReadCancellation?
    private var lastRead = Date.distantPast

    /// The monitor follows the keyboards, and the mouse follows the monitor (see "Following the keyboards").
    @Published var followKeyboard = UserDefaults.standard.object(forKey: "displays.followKeyboard") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(followKeyboard, forKey: "displays.followKeyboard")
            if followKeyboard { startFollowing() } else { stopFollowing() }
        }
    }
    /// What following last did, for the dashboard.
    @Published private(set) var followStatus: String?
    @Published private(set) var keyboardPermission = KeyboardWatcher.hasPermission
    private let keyboards = KeyboardWatcher()
    /// Instant notices to and from the PC's watcher; monitor reads are the fallback when it's down.
    private let pcLink = PCLink()
    @Published private(set) var pcLinked = false
    private var following = false
    /// Reads the monitor's input often while the mouse is here, so the mouse can follow it to the PC.
    private var mouseWatchTimer: Timer?
    private var sendingMouse = false
    private var mouseSentAt = Date.distantPast
    /// The mouse left because this Mac sent it to the PC, so its next connect here means it came back, not that it
    /// woke up. Saved, so it survives the app restarting while the mouse is away.
    private var mouseOnPC = UserDefaults.standard.bool(forKey: "displays.mouseOnPC") {
        didSet { if mouseOnPC != oldValue { UserDefaults.standard.set(mouseOnPC, forKey: "displays.mouseOnPC") } }
    }
    /// The last time the monitor or the mouse was on its way to the PC.
    private var lastHandOff = Date.distantPast
    /// The mouse came back while the monitor was thought to be on the Mac: if the next answered read finds it on the
    /// PC, bring it here rather than send the mouse away again.
    private var mouseCameBack = false
    /// A key press on the Mac's keyboard while the monitor was thought to be on the Mac: read it, and switch if it's the PC.
    private var macIfPCAfterRead = false
    private var lastStayingCheck = Date.distantPast
    private let mouseQueue = DispatchQueue(label: "displays.mouse", qos: .userInteractive)
    /// What the dual-boot PC is running (nil until first checked); decides the mouse's channel there.
    @Published private(set) var pcSystem: PCSystem?
    private var pcTimer: Timer?
    private let pcQueue = DispatchQueue(label: "displays.pc", qos: .utility)

    init(workspace: WorkspaceSwitcher) { self.workspace = workspace }

    /// The shared monitor of the older setup file is in use.
    var usesSetupFile: Bool { SharedMonitor.isConfigured && !workspace.isActive && !isMember }

    private var isMember: Bool { workspace.store.member.main != nil }

    /// Devices to follow are set up.
    var canFollow: Bool { usesSetupFile && DisplaysSetup.current?.follows ?? false }

    /// It shows the PC, so it doesn't answer this Mac.
    func isAway(_ s: ScreenInfo) -> Bool { usesSetupFile && current == SharedMonitor.pc && DDC.isLoosely(SharedMonitor.name, s.name) }

    func start() {
        message = DisplaysSetup.problem
        if followKeyboard { startFollowing() }
        checkPC()
        pcTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkPC() }
        }
    }

    func stop() {
        pcTimer?.invalidate(); pcTimer = nil
        stopFollowing()
    }

    func refresh(_ reason: RefreshReason) {
        if keyboardPermission != KeyboardWatcher.hasPermission { keyboardPermission = KeyboardWatcher.hasPermission }
        // Tapping the window to bring it forward shouldn't start a read that the tap's switch then interrupts.
        if reason == .user || Date().timeIntervalSince(lastRead) > 10 { readInput() }
    }

    /// The workspace takes over, or there's none anymore.
    func workspaceTurned() {
        if workspace.isActive || isMember {
            stopFollowing()
            readCancellation?.cancel()
            readCancellation = nil
        } else if followKeyboard {
            startFollowing()
        }
    }

    /// `sidelong://displays/switch/<pc|mac>`.
    func handle(_ name: String) -> Bool {
        guard usesSetupFile, let input = SharedMonitor.inputs.first(where: { $0.id == name }) else { return false }
        requestSwitch(input)
        return true
    }

    /// Like `switchTo`, but one asked for during another switch runs after it instead of being dropped.
    private func requestSwitch(_ input: MonitorInput) {
        if switching != nil { queuedSwitch = input } else { switchTo(input) }
    }

    // MARK: Following the keyboards

    /// The rules: the dashboard buttons, a key on the keyboard that stays with this Mac, and the travelling keyboard
    /// connecting over Bluetooth to this Mac switch the monitor here; the dashboard's PC button, and on the PC a key on
    /// the travelling keyboard while it's wired there or that keyboard connecting there, switch it to the PC.
    /// Each computer only moves the monitor. The mouse (a channel per computer) follows the monitor: only the
    /// computer it's connected to can send it away, so whichever has it watches the monitor's input and sends it on.
    /// It also leads once: coming back from the PC (the button under it) brings the monitor here, which needs nothing
    /// running on the PC. Just waking up here doesn't; then it follows the monitor as usual.
    /// The PC's half is companions/linux/kvm-follow.py. The keyboard itself can't be switched by software.
    private func startFollowing() {
        guard !following, canFollow else { return }
        following = true
        keyboards.onTravellingConnected = { [weak self] in self?.travellingKeyboardConnected() }
        keyboards.onStayingKey = { [weak self] in self?.stayingKeyPressed() }
        keyboards.onMouseChange = { [weak self] in self?.mouseChanged(connected: $0, initial: $1) }
        keyboards.start()
        pcLink.onSystem = { [weak self] in self?.pcDetected($0) }
        pcLink.onPCTakesMonitor = { [weak self] in self?.pcTookMonitor() }
        pcLink.onConnectedChange = { [weak self] in self?.pcLinked = $0 }
        pcLink.start()
        if !KeyboardWatcher.hasPermission { InputMonitoring.request() }
        keyboardPermission = KeyboardWatcher.hasPermission
    }

    private func stopFollowing() {
        guard following else { return }
        following = false
        keyboards.stop()
        pcLink.stop()
        mouseChanged(connected: false, initial: false)
    }

    private func bringHere(_ why: String) {
        followStatus = "\(why): switching to this Mac"
        requestSwitch(SharedMonitor.mac)
    }

    private var keyUsed: String { "\(KeyboardWatcher.stayingName ?? "Keyboard") used" }
    private var mouseBack: String { "\(KeyboardWatcher.mouseName ?? "Mouse") came back" }

    private func travellingKeyboardConnected() {
        guard switching != SharedMonitor.mac, switching != nil || current != SharedMonitor.mac else { return }
        bringHere("\(KeyboardWatcher.travellingName ?? "Keyboard") connected here")
    }

    private func stayingKeyPressed() {
        guard switching != SharedMonitor.mac else { return }
        if switching != nil || current != SharedMonitor.mac {
            bringHere(keyUsed)
        } else if !keyboards.mouseConnected, Date().timeIntervalSince(lastStayingCheck) > 5 {
            // The mouse is on the PC, so the PC may have taken the monitor since the last read: check first.
            lastStayingCheck = Date()
            macIfPCAfterRead = true
            readInput()
        }
    }

    /// While the mouse is here, keep reading the monitor's input, back to back, in case the PC took it without the link
    /// telling us.
    private func mouseChanged(connected: Bool, initial: Bool) {
        mouseWatchTimer?.invalidate()
        mouseWatchTimer = nil
        mouseCameBack = false
        guard following else { return }
        guard connected else {
            mouseOnPC = sendingMouse || Date().timeIntervalSince(mouseSentAt) < 5
            return
        }
        let cameBack = mouseOnPC && !initial
        mouseOnPC = false
        mouseWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.readInput() }
        }
        if cameBack { mouseReturned() }
    }

    /// The mouse is back from the PC: the monitor comes too. Not while the monitor is only just going to the PC:
    /// then it's the PC's watcher returning the mouse because it still saw the Mac's picture, or the mouse not
    /// getting through to the PC, and it's sent there again once the monitor reads as the PC.
    private func mouseReturned() {
        guard switching == nil, Date().timeIntervalSince(lastHandOff) > 5 else { return }
        if current != SharedMonitor.mac {
            bringHere(mouseBack)
        } else {
            mouseCameBack = true
        }
    }

    /// The PC said it's taking the monitor: the mouse goes now, while the monitor is still switching.
    private func pcTookMonitor() {
        guard switching == nil else { return }
        current = SharedMonitor.pc
        lastHandOff = Date()
        mouseCameBack = false
        sendMouseToPC(why: "PC took the monitor")
    }

    /// Sends the mouse, if it's here, to the PC's channel for the system it's running (as the link or the last
    /// check said; checked now only if neither is known).
    private func sendMouseToPC(why: String) {
        guard following, keyboards.mouseConnected, !sendingMouse else { return }
        sendingMouse = true
        lastHandOff = Date()
        let known = pcSystem, mouse = KeyboardWatcher.mouseName
        mouseQueue.async {
            let system = known ?? PCSystem.detect()
            let result = Result { () -> Void in
                guard let host = system.mouseHost else { throw LogiHost.Failure.unsupported }
                guard let mouse else { throw LogiHost.Failure.notConnected }
                try LogiHost.send(mouse, to: host)
            }
            DispatchQueue.main.async {
                self.sendingMouse = false
                if PCSystem.host != nil { self.pcDetected(system) }
                switch result {
                case .success:
                    self.mouseSentAt = Date()
                    self.followStatus = "\(why) (\(system.name)): sent the mouse there"
                case .failure where system == .off:
                    self.mouseOnPC = false
                    self.followStatus = "\(why), but the PC doesn't answer: mouse left here"
                case .failure(let e):
                    self.mouseOnPC = false
                    self.followStatus = "\(why) (\(system.name)). Mouse: \(e.localizedDescription)"
                }
            }
        }
    }

    // MARK: The PC's system

    private func checkPC() {
        // The link tells it already.
        guard usesSetupFile, PCSystem.host != nil, !pcLinked else { return }
        pcQueue.async {
            let system = PCSystem.detect()
            DispatchQueue.main.async { self.pcDetected(system) }
        }
    }

    private func pcDetected(_ system: PCSystem) {
        if pcSystem != system { pcSystem = system }
    }

    /// A link's switch that arrived while another was running: the latest one runs when that ends.
    private var queuedSwitch: MonitorInput?

    /// Shows the target at once and writes right away; confirmation happens in the background.
    func switchTo(_ input: MonitorInput) {
        guard usesSetupFile, switching == nil else { return }
        let previous = current
        readCancellation?.cancel()
        readCancellation = nil
        switching = input
        current = input
        (message, messageIsAboutReading) = (nil, false)
        mouseCameBack = false
        if input == SharedMonitor.pc { lastHandOff = Date() }
        // Hand the mouse over now rather than after the ~1.5 s confirmation; if the switch fails, the side that
        // ends up with the mouse sees the monitor elsewhere and sends it back.
        if input == SharedMonitor.mac { pcLink.macTakesMonitor() } else { sendMouseToPC(why: "Switched to the PC") }
        switchQueue.async {
            let result = Result { try DDC.switchInput(SharedMonitor.name, to: input) }
            DispatchQueue.main.async {
                self.switching = nil
                if input == SharedMonitor.pc { self.lastHandOff = Date() }
                switch result {
                case .success(true):
                    break
                case .success(false):
                    self.current = previous
                    self.message = "The monitor didn't switch to \(input.name). Try again."
                case .failure(let e):
                    self.current = previous
                    self.message = e.localizedDescription
                }
                if let next = self.queuedSwitch {
                    self.queuedSwitch = nil
                    if next != input || self.current != input { self.switchTo(next) }
                }
            }
        }
    }

    func readInput() {
        // While the displays sleep, every read would fail.
        guard usesSetupFile, switching == nil, readCancellation == nil, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        let cancellation = DDC.ReadCancellation()
        readCancellation = cancellation
        lastRead = Date()
        readQueue.async {
            let result = Result { try DDC.readInput(SharedMonitor.name, cancellation: cancellation) }
            DispatchQueue.main.async {
                guard self.readCancellation === cancellation else { return }   // cancelled by a switch: its result wins
                self.readCancellation = nil
                let macIfPC = self.macIfPCAfterRead
                self.macIfPCAfterRead = false
                switch result {
                case .success(let code?):
                    if self.messageIsAboutReading { (self.message, self.messageIsAboutReading) = (nil, false) }
                    // It's read four times a second: only news is told.
                    let shown = SharedMonitor.inputs.first { $0.readCode == code }
                    if self.current != shown { self.current = shown }
                    let mouseCameBack = self.mouseCameBack
                    self.mouseCameBack = false
                    if macIfPC || mouseCameBack, self.current == SharedMonitor.pc {
                        self.bringHere(macIfPC ? self.keyUsed : self.mouseBack)
                    } else if self.current == SharedMonitor.pc {
                        // The fallback for when the link didn't say so: the mouse goes there too.
                        self.sendMouseToPC(why: "Monitor is on the PC")
                    }
                case .success(nil):
                    break   // no reply this time: keep the last known input
                case .failure(let e):
                    if self.message == nil { (self.message, self.messageIsAboutReading) = (e.localizedDescription, true) }
                }
            }
        }
    }
}
