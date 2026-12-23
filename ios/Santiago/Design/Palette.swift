import SwiftUI
import UIKit

/// Santiago's colours: the four of the palette (navy, rose, sun, tang) and the roles built on them, light and dark,
/// as the web app's CSS tokens (index.html :root). Neutrals stay the system's. Sun is kept for walks on the map, so
/// ride lines use navy, rose and tang only; glyphs on a sun tile are navy, never white.
enum Palette {
    static let navy = Color(light: 0x344D77, dark: 0x4A6AA3)
    static let rose = Color(hex: 0xC55A82)
    static let sun = Color(hex: 0xFFD34B)
    static let tang = Color(hex: 0xFF7241)

    /// Accent fill: buttons, switches, sliders.
    static let accent = Color(light: 0x176B87, dark: 0x65B5CE)
    /// Accent as text or outline.
    static let accentInk = accent
    /// A word or a symbol on the accent.
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x151515)
    /// Behind a page of cards, a card, and the line between two things.
    static let page = Color(light: 0xF6F6F6, dark: 0x151515)
    static let card = Color(light: 0xFFFFFF, dark: 0x212121)
    static let line = Color(light: 0xE5E5E5, dark: 0x444444)
    /// Delays and late times: rose, deepened for text on white.
    static let alert = Color(light: 0xA8456B, dark: 0xE28CAD)
    /// Tight changes: tang, deepened for text on white.
    static let warn = Color(light: 0xA64826, dark: 0xFF7241)
    /// Live data, open now: the system's green, as signs and the web app have it.
    static let live = Color(light: 0x1B7F4B, dark: 0x4CC38A)
    /// Walks, in the timeline and on the map; a place's or an event's sign there.
    static let walk = Color(light: 0x444444, dark: 0xE5E5E5)
    static let marker = walk
    /// Where the way ends, on the map.
    static let pin = accent

    /// The three ride colours, in order, for lines without a colour of their own.
    static let rideColors: [Color] = [navy, rose, tang]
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
