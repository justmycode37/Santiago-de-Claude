import SwiftUI
import UIKit

/// The app's colours, few and calm: petrol blue as the one accent, whites and greys for the rest, and red and orange only where
/// something is wrong or tight. A transport line has the colour it is known by (`LineColors`). Symbols are plain SF Symbols in one
/// colour, without a coloured tile or disc behind them. docs/design.md.
enum Palette {
    /// Petrol: what can be tapped or is chosen (buttons, links, switches), the way on the map, what is live.
    static let accent = Color(light: 0x176B87, dark: 0x65B5CE, strong: (0x0F4C61, 0x9AD8EB))
    /// The accent as text or outline.
    static let accentInk = accent
    /// Text and symbols on the accent: the light petrol of the dark mode needs dark ones.
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x151515)

    /// Behind grouped lists: Milk, Midnight.
    static let page = Color(light: 0xF6F6F6, dark: 0x151515, strong: (0xDEDEDE, 0x000000))
    /// A card on the page, a sheet at its full height: White, and Charcoal or Midnight.
    static let card = Color(light: 0xFFFFFF, dark: 0x212121, strong: (0xFFFFFF, 0x333333))
    static let sheet = Color(light: 0xFFFFFF, dark: 0x151515)
    /// A card on a page that is `sheet` itself (Now): Milk, Charcoal.
    static let tile = Color(light: 0xF6F6F6, dark: 0x212121, strong: (0xDEDEDE, 0x3A3A3A))
    /// Lines between rows: Cloud, Iron.
    static let line = Color(light: 0xE5E5E5, dark: 0x444444, strong: (0x767676, 0x8E8E8E))
    /// Behind a field or a chip in the sheet: a breath of Cloud or Iron. (The system's fills look dirty where glass is under them.)
    static let quiet = Color(uiColor: UIColor { traits in
        let isDark = traits.userInterfaceStyle == .dark
        if traits.accessibilityContrast == .high { return UIColor(hex: isDark ? 0x4A4A4A : 0xD6D6D6) }
        return isDark ? UIColor(hex: 0x444444).withAlphaComponent(0.55) : UIColor(hex: 0xE5E5E5).withAlphaComponent(0.6)
    })
    /// What is drawn as a shape on glass (which would show one in the primary colour as a pale fill).
    static let ink = Color(light: 0x151515, dark: 0xF6F6F6)
    /// The pill of what is chosen, on `sheet`.
    static let chosen = Color(light: 0xEBEBEB, dark: 0x383838, strong: (0x949494, 0x6B6B6B))
    /// Walks, and a place's sign on the map, whatever its kind (the glyph says which): Iron, Cloud.
    static let walk = Color(light: 0x444444, dark: 0xE5E5E5)
    static let marker = walk

    /// The round buttons over the map and what comes out of them, pressed, and what is drawn on them: the web's (`--bar-bg`, `--pressed`, `--icon`).
    static let fab = Color(light: 0xFFFFFF, dark: 0x2C2C2E)
    static let fabPressed = Color(light: 0xF2F2F7, dark: 0x3A3A3C)
    static let fabInk = Color(light: 0x000000, dark: 0xFFFFFF)

    /// Small print (sources): quieter than what it stands under, and still to be read. (`.secondary` has 3.4 : 1 by day, `.tertiary` 1.7 : 1.)
    static let small = Color(light: 0x666666, dark: 0xA0A0A0, strong: (0x444444, 0xC8C8C8))

    /// Late, cancelled, not possible.
    static let alert = Color(light: 0xD70015, dark: 0xFF6961, strong: (0x9E0010, 0xFFABA6))
    /// A tight change, a notice.
    static let warn = Color(light: 0xC93400, dark: 0xFFB340, strong: (0x8A2400, 0xFFC670))

    /// Under words the system writes in white whatever the colour: a swipe's button. (`accent` and `alert` are light at night, for dark words
    /// or as words themselves.)
    static let accentGround = Color(light: 0x176B87, dark: 0x176B87, strong: (0x0F4C61, 0x176B87))
    static let alertGround = Color(light: 0xD70015, dark: 0xD70015, strong: (0x9E0010, 0xD70015))

    /// Live, open now, works; where the way ends on the map: no colours of their own.
    static let live = accent
    static let pin = accent
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xff) / 255,
                  green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255,
                  opacity: opacity)
    }

    /// - Parameter strong: light and dark while Increase Contrast is on; nil: the same
    init(light: UInt32, dark: UInt32, strong: (light: UInt32, dark: UInt32)? = nil) {
        self.init(uiColor: UIColor { traits in
            let (light, dark) = traits.accessibilityContrast == .high ? strong ?? (light, dark) : (light, dark)
            return UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    /// "#C55A82" / "C55A82" → a colour; nil when it isn't one.
    init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255,
                  green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255,
                  alpha: 1)
    }
}
