import SwiftUI
import UIKit

/// The app's colours, few and calm: petrol blue as the one accent, whites and greys for the rest, and red and orange only where
/// something is wrong or tight. A transport line has the colour it is known by (`LineColors`). Symbols are plain SF Symbols in one
/// colour, without a coloured tile or disc behind them. docs/design.md.
enum Palette {
    /// Petrol: what can be tapped or is chosen (buttons, links, switches), the way on the map, what is live.
    static let accent = Color(light: 0x176B87, dark: 0x65B5CE)
    /// The accent as text or outline.
    static let accentInk = accent
    /// Text and symbols on the accent: the light petrol of the dark mode needs dark ones.
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x151515)

    /// Behind grouped lists: Milk, Midnight.
    static let page = Color(light: 0xF6F6F6, dark: 0x151515)
    /// A card on the page, a sheet at its full height: White, and Charcoal or Midnight.
    static let card = Color(light: 0xFFFFFF, dark: 0x212121)
    static let sheet = Color(light: 0xFFFFFF, dark: 0x151515)
    /// A card on a page that is `sheet` itself (Now): Milk, Charcoal.
    static let tile = Color(light: 0xF6F6F6, dark: 0x212121)
    /// Lines between rows: Cloud, Iron.
    static let line = Color(light: 0xE5E5E5, dark: 0x444444)
    /// Behind a field or a chip in the sheet: a breath of Cloud or Iron. (The system's fills look dirty where glass is under them.)
    static let quiet = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x444444).withAlphaComponent(0.55) : UIColor(hex: 0xE5E5E5).withAlphaComponent(0.6) })
    /// What is drawn as a shape on glass (which would show one in the primary colour as a pale fill).
    static let ink = Color(light: 0x151515, dark: 0xF6F6F6)
    /// The pill of what is chosen, on `sheet`.
    static let chosen = Color(light: 0xEBEBEB, dark: 0x383838)
    /// Walks, and a place's sign on the map, whatever its kind (the glyph says which): Iron, Cloud.
    static let walk = Color(light: 0x444444, dark: 0xE5E5E5)
    static let marker = walk

    /// Late, cancelled, not possible.
    static let alert = Color(light: 0xD70015, dark: 0xFF6961)
    /// A tight change, a notice.
    static let warn = Color(light: 0xC93400, dark: 0xFFB340)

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

    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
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
