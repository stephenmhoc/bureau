import SwiftUI

/// The mockups' colours (design/mockups/glass.css and build.py), with dark-mode equivalents.
enum Palette {
    private static func dynamic(_ light: UInt32, _ dark: UInt32, alpha: Double = 1, darkAlpha: Double? = nil) -> Color {
        Color(light: Color(hex: light, alpha: alpha), dark: Color(hex: dark, alpha: darkAlpha ?? alpha))
    }

    /// The opaque content pane (.pane).
    static let pane = dynamic(0xFCFBF9, 0x1F1E1D)
    /// Primary text.
    static let ink = dynamic(0x1D1D1F, 0xF2F1EE)
    /// Secondary text (.muted).
    static let muted = dynamic(0x5F5B55, 0xA8A39B)
    /// Small icons in the meta line.
    static let metaIcon = dynamic(0x6E6A64, 0x9A958E)
    /// Project names in the sidebar.
    static let projectText = dynamic(0x3F3B36, 0xD9D6D0)
    /// An open checkbox's border and fill.
    static let checkBorder = dynamic(0xAEA79B, 0x7A756E)
    static let checkFill = dynamic(0xFFFFFF, 0x2A2928)
    static let needsYou = dynamic(0x3B37A8, 0xA9A6F5)
    static let due = dynamic(0xB3261E, 0xFF6B61)
    static let evening = dynamic(0x4B47C9, 0x8F8BF0)
    static let tray = dynamic(0xF1EFEB, 0x2B2A28)
    static let trayRow = dynamic(0xFFFFFF, 0x363432)
    /// An open to-do's card.
    static let card = dynamic(0xFFFFFF, 0x2B2A29)
    static let textButton = dynamic(0x0060D0, 0x4DA3FF)
    /// Grey pill buttons (.btn) and the sidebar's selection.
    static let pill = dynamic(0x000000, 0xFFFFFF, alpha: 0.07, darkAlpha: 0.12)
    static let sidebarSelection = dynamic(0x000000, 0xFFFFFF, alpha: 0.08, darkAlpha: 0.12)
    static let separator = dynamic(0xE5E2DC, 0x3A3836)
    /// The iPad's sidebar panel, a selected row, the hairline around raised things, and red counts.
    static let sidebar = dynamic(0xEDEAE6, 0x2A2928)
    static let rowSelection = dynamic(0xD5E6FB, 0x26425F)
    static let rim = dynamic(0x000000, 0xFFFFFF, alpha: 0.12, darkAlpha: 0.18)
    static let badge = Color(hex: 0xC4342B)
    static let glass = dynamic(0xFFFFFF, 0x484644, alpha: 0.7, darkAlpha: 0.7)

    // The lists' icon colours.
    static let blue = Color(hex: 0x007AFF)
    static let star = Color(hex: 0xE8A317)
    static let upcoming = Color(hex: 0xE5352B)
    static let anytime = Color(hex: 0x1E9E8E)
    static let someday = Color(hex: 0xA07A2C)
    static let logbook = Color(hex: 0x2E9E4B)
    static let note = Color(hex: 0xC98F12)
    static let journal = Color(hex: 0x4B47C9)
    static let syncGreen = Color(hex: 0x34C759)
}

/// Off the main actor: SwiftUI works dynamic colours out on its render thread while animating, and a closure that
/// belonged to the main actor would trap there.
nonisolated extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }

    /// One colour in light mode and another in dark mode. SwiftUI asks for it off the main thread while it animates, so
    /// the closures mustn't be isolated to the main actor.
    init(light: Color, dark: Color) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { @Sendable appearance in
            NSColor(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
        #else
        self.init(uiColor: UIColor { @Sendable traits in UIColor(traits.userInterfaceStyle == .dark ? dark : light) })
        #endif
    }
}
