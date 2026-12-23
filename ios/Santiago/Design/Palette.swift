import SwiftUI
import UIKit

/// The app's colours, few and the system's own: one accent, greys for the rest (`.primary`, `.secondary`, the system's fills),
/// and red, orange and green only where they say something. A transport line has the colour it is known by (`LineColors`).
/// Symbols are plain SF Symbols in one colour, without a coloured tile or disc behind them. docs/design.md.
enum Palette {
    /// What can be tapped or is chosen: buttons, links, the way on the map.
    static let accent = Color(.systemBlue)
    /// The accent as text or outline.
    static let accentInk = Color(.systemBlue)
    /// Late, cancelled, not possible. (Red, orange and green are the system's for text: its own ones are too light on white.)
    static let alert = Color(light: 0xD70015, dark: 0xFF6961)
    /// A tight change, a notice.
    static let warn = Color(light: 0xC93400, dark: 0xFFB340)
    /// Live, open now, works.
    static let live = Color(light: 0x248A3D, dark: 0x30DB5B)
    /// Walks, in the timeline and on the map.
    static let walk = Color(.systemGray)
    /// Where the way ends, on the map.
    static let pin = Color(.systemRed)
    /// A place's sign on the map, whatever its kind: the glyph says which.
    static let marker = Color(.systemGray)

    @available(*, deprecated, message: "accent, or a grey") static let navy = accent
    @available(*, deprecated, message: "alert where it is one, else a grey") static let rose = alert
    @available(*, deprecated, message: "walk, or a grey") static let sun = Color(.systemGray3)
    @available(*, deprecated, message: "warn where it is one, else a grey") static let tang = warn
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
