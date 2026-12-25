import SwiftUI

/// The dashboard's colors. It's always dark: a board that's on all day next to the main screen.
///
/// Two colors have one meaning each, so they stand out from anywhere in the room. Yellow (`attention`) only ever says
/// that an agent needs you, and coral (`warning`) only that something is wrong or about to run out.
enum Theme {
    static let background = Color(hex: 0x0F1114)
    static let surface = Color(hex: 0x1D2025)
    static let surfaceRaised = Color(hex: 0x363B44)
    static let rule = Color(hex: 0x2B2F36)
    /// Stands in for something that's still loading.
    static let skeleton = Color(hex: 0x24282E)
    static let ink = Color(hex: 0xF3F4F6)
    static let secondary = Color(hex: 0xA3A9B3)

    static let attention = Color(hex: 0xFFCB1F)
    /// Text on `attention`.
    static let attentionInk = Color(hex: 0x221A00)
    static let warning = Color(hex: 0xFF8361)
    static let warningTrack = Color(hex: 0x4A2A22)
    static let running = Color(hex: 0x3ECF6E)
    /// Work that's over.
    static let ran = Color(hex: 0x1F5A37)

    static let data = Color(hex: 0x4C9DF0)
    static let dataTrack = Color(hex: 0x1B3049)
    /// What was used before today.
    static let dataPast = Color(hex: 0x2F5F92)

    /// Colors that tell series apart in a chart, in this order. They stay apart for color-blind readers too, which more
    /// than four wouldn't, so everything after them is gray.
    private static let seriesColors = [data, Color(hex: 0x00A888), Color(hex: 0x9887EF), Color(hex: 0xE24D8B)]

    static func series(_ name: String, in order: [String]) -> Color {
        guard let i = order.firstIndex(of: name), i < seriesColors.count else { return .gray }
        return seriesColors[i]
    }

    /// Space between the window's edge and the content.
    static let margin: CGFloat = 16
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension Font {
    /// Section titles.
    static let boardTitle = Font.system(size: 16, weight: .bold)
    /// Rows.
    static let board = Font.system(size: 13)
    /// What a row opens to, labels above numbers, legends.
    static let boardSmall = Font.system(size: 12)
}
