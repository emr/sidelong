import SwiftUI

/// The dashboard's colors, one set for light and one for dark. macOS says which, so nothing else has to ask.
///
/// Two colors have one meaning each, so they stand out from anywhere in the room. Yellow (`attention`) only ever says
/// that an agent needs you, and coral (`warning`) only that something is wrong or about to run out.
enum Theme {
    static let background = color(light: 0xF4F5F8, dark: 0x0F1114)
    static let surface = color(light: 0xFFFFFF, dark: 0x1D2025)
    static let surfaceRaised = color(light: 0xDFE3EA, dark: 0x363B44)
    /// Laid on Liquid Glass. In dark it's lighter than `surface`, so that the dock stands out.
    static let glass = color(light: 0xFFFFFF, dark: 0x363C46).opacity(0.6)
    static let rule = color(light: 0xD9DCE2, dark: 0x2B2F36, strongLight: 0x8A909B, strongDark: 0x6B7280)
    static let ink = color(light: 0x15171C, dark: 0xF3F4F6)
    static let secondary = color(light: 0x5C636F, dark: 0xA3A9B3, strongLight: 0x3A3F48, strongDark: 0xD0D4DB)

    static let attention = Color(hex: 0xFFCB1F)
    /// Text on `attention`.
    static let attentionInk = Color(hex: 0x221A00)
    /// A symbol or a thin bar in the place of a yellow block. Yellow itself is too bright for that on a light background.
    static let attentionMark = color(light: 0xB87E00, dark: 0xFFCB1F)
    static let warning = color(light: 0xD8431C, dark: 0xFF8361)
    static let running = color(light: 0x1B9A4B, dark: 0x3ECF6E)
    /// Text on `running`.
    static let runningInk = Color(hex: 0x0F1114)
    /// A mark of what's done and not seen yet.
    static let finished = color(light: 0x6B4FD0, dark: 0xB7A3FF)
    /// Work that's over. Gray on a card of any color, so that only what runs is green.
    static let ran = color(light: 0x15171C, dark: 0xF3F4F6, opacity: (0.3, 0.3), strongOpacity: 0.55)

    static let data = color(light: 0x1A68CC, dark: 0x4C9DF0)
    /// See-through, because it lies on cards of several colors.
    static let dataTrack = color(light: 0x1A68CC, dark: 0x4C9DF0, opacity: (0.2, 0.25))
    /// What was used before today.
    static let dataPast = color(light: 0x6C9FE0, dark: 0x3569A1)

    /// The button that's on, and the main one of several.
    static let selected = color(light: 0x1A68CC, dark: 0x2A6FC4)
    /// Text on `selected`.
    static let selectedInk = Color.white
    /// The other buttons. See-through, because they also lie on glass.
    static let control = ink.opacity(0.08)
    /// What's chosen in a picker, on a control.
    static let chosen = color(light: 0xFFFFFF, dark: 0x363B44)
    /// Around something in a picture, on any background.
    static let outline = secondary.opacity(0.35)
    /// What a part of a card lies on, and one that's opened.
    static let tile = color(light: 0xFFFFFF, dark: 0xF3F4F6, opacity: (0.5, 0.06))
    static let openTile = color(light: 0xFFFFFF, dark: 0xF3F4F6, opacity: (1, 0.13))

    /// The cards of the pile. What a card is about has its color, so that what's going on now is seen before anything else.
    /// Only a card that needs the user is as bright as `attention`; the others have a tint, on which every color above can be
    /// read. What's over has none: in the window its card is an outline.
    enum Card {
        static let plain = color(light: 0xFFFFFF, dark: 0x2A2E35)
        static let finished = color(light: 0xE7E1FB, dark: 0x3A3060)
        static let working = color(light: 0xDDF3E4, dark: 0x1B3527)
        static let usage = color(light: 0xE3EDFB, dark: 0x1C2C42)
        static let past = Theme.background
        /// It needs the user, who has seen it.
        static let seen = color(light: 0xFBF0CC, dark: 0x3B3318)
        static let warning = color(light: 0xFCE3DB, dark: 0x47251D)
    }

    /// Colors that tell series apart in a chart, in this order. They stay apart for color-blind readers too, which more
    /// than four wouldn't, so everything after them is gray.
    private static let seriesColors = [data, color(light: 0x00866D, dark: 0x00A888), color(light: 0x8A74EA, dark: 0x9887EF),
                                       color(light: 0xC9326F, dark: 0xE24D8B)]

    static let unnamed = color(light: 0x8E8E93, dark: 0x98989D)

    static func series(_ name: String, in order: [String]) -> Color {
        guard let i = order.firstIndex(of: name), i < seriesColors.count else { return unnamed }
        return seriesColors[i]
    }

    /// Space between the window's edge and the content.
    static let margin: CGFloat = 16

    /// Corners. What lies in another shape has its corner less the space between them, so that they run parallel.
    enum Radius {
        static let panel: CGFloat = 36
        /// `dockMargin` inside the panel.
        static let dock = panel - dockMargin
        /// `dockPadding` inside the dock.
        static let key = dock - dockPadding
    }
    static let dockMargin: CGFloat = 10, dockPadding: CGFloat = 8

    /// `strong` is for who turned on Increase Contrast.
    private static func color(light: UInt32, dark: UInt32, strongLight: UInt32? = nil, strongDark: UInt32? = nil,
                              opacity: (light: CGFloat, dark: CGFloat) = (1, 1), strongOpacity: CGFloat? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) ?? .aqua {
            case .darkAqua: NSColor(hex: dark).withAlphaComponent(opacity.dark)
            case .accessibilityHighContrastAqua: NSColor(hex: strongLight ?? light).withAlphaComponent(strongOpacity ?? opacity.light)
            case .accessibilityHighContrastDarkAqua: NSColor(hex: strongDark ?? dark).withAlphaComponent(strongOpacity ?? opacity.dark)
            default: NSColor(hex: light).withAlphaComponent(opacity.light)
            }
        })
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

private extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Font {
    /// Rows.
    static let board = Font.system(size: 13)
    /// What a row opens to, labels above numbers, legends.
    static let boardSmall = Font.system(size: 12)
}
