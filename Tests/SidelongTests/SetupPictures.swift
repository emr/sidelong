import Combine
import SwiftUI
import XCTest
@testable import Sidelong

/// Draws the settings and the introduction into PNG files, in light and dark and with made-up data, for a look at a change:
///
///     SIDELONG_PICTURES=/tmp/pictures swift test --filter SetupPictures
@MainActor
final class SetupPictures: XCTestCase {
    /// A module that isn't started, because it would show what this Mac has.
    private final class Still: MonitorModule {
        let module: any MonitorModule
        init(_ module: any MonitorModule) { self.module = module }
        var id: String { module.id }
        var title: String { module.title }
        var symbol: String { module.symbol }
        var changes: AnyPublisher<Void, Never> { module.changes }
        var settings: [SettingsPage] { module.settings }
        var introduction: IntroStep? { module.introduction }
        var alertSources: [ModuleAlert.Source] {
            module is RuntimesModule ? [.init(id: "a", name: "Claude Code"), .init(id: "b", name: "Codex"), .init(id: "c", name: "Limits", isToldElsewhere: false)] : []
        }
    }

    /// It looks as if the user is in it, and stays where it's put.
    private final class Window: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
    }

    private var output = URL(fileURLWithPath: "/")
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func testDraw() async throws {
        guard let path = ProcessInfo.processInfo.environment["SIDELONG_PICTURES"] else { throw XCTSkip("only on request") }
        output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let agents = AgentStore(sources: [])
        let store = WorkspaceStore(folder: folder, port: UInt16.random(in: 20_000...40_000), browses: false)
        let displays = DisplaysModule(workspace: store, agents: agents), usage = AIUsageModule(agents: agents, workspace: store)
        let costs = APICostModule(CostServices.all.enumerated().map { APICostModule.ServiceState($1, hasKey: $0 == 0) })
        costs.enterKey(for: CostServices.all[1])
        let modules = ModuleRegistry([RuntimesModule(agents: agents, workspace: store), usage, costs, displays].map(Still.init))
        let settings = UserDefaults.standard, changed = ["usage.hiddenTools", SidePanel.enabledKey, "app.notifications"]
        let before = changed.map { settings.object(forKey: $0) }
        defer { for (key, value) in zip(changed, before) { settings.set(value, forKey: key) } }
        // Neither panel is started, so nothing opens it. The app decides at launch which one a new user gets.
        settings.set(false, forKey: SidePanel.enabledKey)
        let noPanel = SidePanel(modules)
        settings.set(true, forKey: SidePanel.enabledKey)
        let hasPanel = SidePanel(modules), alerts = AlertCenter(modules, hasPanel)
        // A tool that's off is listed also if this Mac doesn't have it. It then stays on the list.
        for tool in [AITool.claudeCode, .codex, .gemini] { usage.store.setHidden(true, tool) }
        settings.set(AITool.gemini.id, forKey: "usage.hiddenTools")
        func draw(_ name: String, _ width: CGFloat, _ height: CGFloat, panel: SidePanel? = nil, _ view: some View) async throws {
            try await save(name, NSSize(width: width, height: height), view.environmentObject(modules).environmentObject(panel ?? hasPanel).environmentObject(alerts))
        }

        alerts.setOn(true)
        for page in SettingsPage.all(modules) {
            let place = SettingsPlace()
            place.open(page)
            try await draw("settings \(page.id)", 760, 680, SettingsView(place: place))
        }
        settings.removeObject(forKey: "app.notifications")
        func drawStep(_ i: Int, _ name: String = "", edge: CGSize? = nil, panel: SidePanel? = nil) async throws {
            let introduction = Introduction()
            introduction.edge = { edge }
            introduction.go(i - 1)
            try await draw("introduction \(i)\(name)", 640, 640, panel: panel, IntroductionView(introduction: introduction) {})
        }
        for i in 1...6 { try await drawStep(i) }
        try await drawStep(2, " window", panel: noPanel)
        try await drawStep(2, " edge", edge: CGSize(width: 540, height: 1920), panel: noPanel)
        try await drawStep(2, " edge lying", edge: CGSize(width: 1920, height: 540), panel: noPanel)

        let pc = ComputerID("pc"), laptop = ComputerID("laptop")
        func drawWorkspace(_ name: String, _ width: CGFloat) async throws {
            try await draw("workspace \(name)", width, 860, Form { displays.settings[0].content() }.formStyle(.grouped).tint(Theme.data))
        }
        store.config.computers = [.init(id: pc, name: "desk-pc", os: "windows", user: "", home: "", key: Data())]
        store.config.monitors = [.init(identity: .init(maker: "DEL", product: 1, serial: 7, name: "U2723QE"), keys: [pc: "a"], inputs: [.mac: .init(write: 17)])]
        store.config.devices = [
            .init(device: .init(id: "1", kind: .mouse, name: "MX Master 3S", bus: "bluetooth", vendor: 1, product: 2, hosts: 3), place: .mac, channels: [.mac: 0, pc: 1]),
            .init(device: .init(id: "2", kind: .keyboard, name: "Keychron K2", bus: "bluetooth", vendor: 1, product: 3), place: .mac),
        ]
        try await drawWorkspace("unfinished", 560)
        store.config.monitors[0].inputs[pc] = .init(write: 15)
        try await drawWorkspace("finished", 560)
        store.config.computers.append(.init(id: laptop, name: "atlas", os: "linux", user: "", home: "", key: Data()))
        store.config.monitors[0].keys[laptop] = "b"
        store.config.monitors[0].inputs[laptop] = .init(write: 27)
        try await drawWorkspace("narrow", 340)
    }

    private func save(_ name: String, _ size: NSSize, _ view: some View) async throws {
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            let w = Window(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: look)
            // It has to be on screen, or nothing in it begins. Nobody sees it behind the desktop.
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            w.ignoresMouseEvents = true
            let content = NSHostingController(rootView: view)
            content.sizingOptions = []
            content.sceneBridgingOptions = .all
            w.contentViewController = content
            w.setContentSize(size)
            w.orderFrontRegardless()
            try await Task.sleep(for: .seconds(3))
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(picture(of: w)))
            try XCTUnwrap(image.representation(using: .png, properties: [:]))
                .write(to: output.appendingPathComponent("\(name) \(look == .aqua ? "light" : "dark").png"))
            w.close()
        }
    }

    /// The window as macOS puts it on screen, with its glass. macOS has replaced this function, but the new one needs a permission, also for
    /// windows of one's own.
    private func picture(of window: NSWindow) -> CGImage? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let capture = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let onlyThisWindow: UInt32 = 1 << 3, withoutShadow: UInt32 = 1 << 0, atFullSize: UInt32 = 1 << 3
        return unsafeBitCast(capture, to: Capture.self)(.null, onlyThisWindow, UInt32(window.windowNumber), withoutShadow | atFullSize)?.takeRetainedValue()
    }
}
