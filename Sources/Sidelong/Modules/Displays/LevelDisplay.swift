import SwiftUI
import AppKit

/// Shows for a moment how bright a screen is, on that screen, after a key changed it.
@MainActor
final class LevelDisplay {
    static let shared = LevelDisplay()
    private static let size = CGSize(width: 240, height: 64)

    @MainActor
    private final class Level: ObservableObject { @Published var value = 0 }
    private let level = Level()
    private var panels: [CGDirectDisplayID: NSPanel] = [:]
    private var hiding: Task<Void, Never>?

    func show(_ value: Int, on screens: [CGDirectDisplayID]) {
        level.value = value
        for (id, panel) in panels where !screens.contains(id) { panel.orderOut(nil) }
        for screen in NSScreen.screens {
            guard let id = screen.displayId, screens.contains(id) else { continue }
            let panel = panels[id] ?? make()
            panels[id] = panel
            let area = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: area.midX - Self.size.width / 2, y: area.minY + min(area.height * 0.1, 120)))
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { self?.hide() }
        }
    }

    private func hide() {
        let shown = panels
        panels = [:]
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.25
            shown.values.forEach { $0.animator().alphaValue = 0 }
        } completionHandler: { MainActor.assumeIsolated { shown.values.forEach { $0.orderOut(nil) } } }
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        (panel.isOpaque, panel.backgroundColor, panel.hasShadow, panel.ignoresMouseEvents, panel.hidesOnDeactivate) = (false, .clear, false, true, false)
        panel.contentView = NSHostingView(rootView: LevelPill(level: level).padding(8))
        return panel
    }

    private struct LevelPill: View {
        @ObservedObject var level: Level

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: LevelControl.brightness.symbol).font(.system(size: 18, weight: .semibold))
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.control)
                        Capsule().fill(Theme.ink).frame(width: g.size.width * CGFloat(level.value) / 100)
                    }
                }
                .frame(height: 6)
            }
            .foregroundStyle(Theme.ink).padding(.horizontal, 18).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Capsule().fill(Theme.surface).shadow(color: .black.opacity(0.25), radius: 5, y: 1))
        }
    }
}
