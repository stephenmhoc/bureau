import AppKit
import SwiftUI

/// The mockups' colours (design/mockups/glass.css and build.py), with dark-mode equivalents.
enum Palette {
    private static func dynamic(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1, darkAlpha: CGFloat? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? (darkAlpha ?? alpha) : alpha)
        })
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

    // The lists' icon colours.
    static let blue = Color(nsColor: NSColor(hex: 0x007AFF))
    static let star = Color(nsColor: NSColor(hex: 0xE8A317))
    static let upcoming = Color(nsColor: NSColor(hex: 0xE5352B))
    static let anytime = Color(nsColor: NSColor(hex: 0x1E9E8E))
    static let someday = Color(nsColor: NSColor(hex: 0xA07A2C))
    static let logbook = Color(nsColor: NSColor(hex: 0x2E9E4B))
    static let syncGreen = Color(nsColor: NSColor(hex: 0x34C759))
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
