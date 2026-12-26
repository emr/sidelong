import SwiftUI
import AppKit

extension EnvironmentValues {
    /// On the side panel everything lies on one sheet of Liquid Glass (`GlassSheet`). Glass on glass doesn't work, so what's
    /// on it is see-through instead.
    @Entry var isOnGlass = false
}

private struct GlassShape<S: InsettableShape>: ViewModifier {
    let shape: S
    let isButton: Bool
    @Environment(\.isOnGlass) private var isOnGlass

    func body(content: Content) -> some View {
        if isOnGlass {
            content.background {
                shape.fill(Theme.onGlass)
                shape.strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1)
            }
        } else {
            #if compiler(>=6.2)   // Xcode 26, the first that knows it
            if #available(macOS 26.0, *) {
                // Glass turns gray while another app is in front, which is nearly always, and a tint makes that worse.
                content.background { shape.fill(Theme.glass) }
                    .glassEffect(isButton ? .regular.interactive() : .regular, in: shape)
            } else {
                solid(content)
            }
            #else
            solid(content)
            #endif
        }
    }

    private func solid(_ content: Content) -> some View {
        content.background {
            shape.fill(Theme.surface).shadow(color: .black.opacity(0.12), radius: 10, y: 3)
            shape.strokeBorder(Theme.rule, lineWidth: 1)
        }
    }
}

extension View {
    /// Liquid Glass, for the few things that float over the dashboard and are pressed: the dock and the round buttons. Not for
    /// content, which has to be readable from across the desk. Before macOS 26 it's a solid shape.
    func glass(in shape: some InsettableShape, isButton: Bool = false) -> some View { modifier(GlassShape(shape: shape, isButton: isButton)) }

    /// The label of a round button at the top.
    func roundButton() -> some View {
        frame(width: 40, height: 40).glass(in: Circle(), isButton: true).contentShape(Circle())
    }

    /// The label of a large button in the dock, for a finger. One of them is on.
    func dockKey(isOn: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.key, style: .continuous)
        return foregroundStyle(isOn ? Theme.selectedInk : Theme.ink)
            .frame(maxWidth: .infinity, minHeight: 68)
            .background(shape.fill(isOn ? Theme.selected : Theme.control))
            .contentShape(shape)
    }

    /// What's under those buttons starts where their round corners end.
    func besideDockKeys() -> some View { padding(.horizontal, 8) }
}

/// The side panel's background: a sheet of Liquid Glass, through which the desktop and the other apps show. Before macOS 26
/// it's frosted. macOS makes both solid for who turned on Reduce Transparency.
struct GlassSheet: View {
    let radius: CGFloat

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            // The regular one is nearly white or black over other windows.
            Color.clear.glassEffect(.clear, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            frosted
        }
        #else
        frosted
        #endif
    }

    private var frosted: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return ZStack {
            Frost(radius: radius)
            shape.fill(Theme.background.opacity(0.25))
            shape.strokeBorder(Theme.ink.opacity(0.12), lineWidth: 1)
        }
    }

    private struct Frost: NSViewRepresentable {
        let radius: CGFloat

        func makeNSView(context: Context) -> NSVisualEffectView {
            let v = NSVisualEffectView()
            v.material = .popover
            v.blendingMode = .behindWindow
            v.state = .active   // the panel is rarely the window in front
            return v
        }

        func updateNSView(_ v: NSVisualEffectView, context: Context) {
            let radius = radius
            guard v.maskImage?.capInsets.top != radius else { return }
            // Clipping the view isn't enough: macOS draws what's behind the window, and the window's shadow, by this shape.
            let side = radius * 2 + 1
            let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
                return true
            }
            mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
            mask.resizingMode = .stretch
            v.maskImage = mask
        }
    }
}
