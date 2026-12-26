import SwiftUI
import UIKit

/// The web app's colours, by the names its CSS has for them (`--bar-secondary` is `barSecondary`). Inside a sheet (the web's `.kj`) words
/// are `ink`, `ink2` and `ink3` on `surface`; over the map `barText` on `barBg`; in the settings `barText` on `spCard` and `spBg`.
/// `strong` is what Increase Contrast makes of them, which the web does not have. docs/design.md.
enum Palette {
    // web:begin (scripts/build-web-look.mjs writes this part)
    static let barBg = Color(light: 0xFFFFFF, dark: 0x2C2C2E)
    static let barText = Color(light: 0x141B26, dark: 0xF4F6FA)
    static let barSecondary = Color(light: 0x6C6C70, dark: 0xAEAEB2, strong: (0x3A3A3E, 0xD8D8DC))
    static let icon = Color(light: 0x000000, dark: 0xFFFFFF)
    static let pressed = Color(light: 0xEFF2F5, dark: 0x2A303A)
    static let clearBg = Color(light: 0xC7C7CC, dark: 0x636366)
    static let pageBg = Color(light: 0xFCFCFC, dark: 0x1C1F24)
    static let sheetBg = Color(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let rowBg = Color(light: 0xF2F2F7, dark: 0x3A3A3C)
    static let done = Color(light: 0x344D77, dark: 0x4A6AA3)
    static let glass = Color(light: 0xF6F6F8, dark: 0x1C1C1E, opacity: (0.82, 0.78))
    static let hair = Color(light: 0x3C3C43, dark: 0xFFFFFF, opacity: (0.12, 0.1), strong: (0x767676, 0x8E8E8E))
    static let navy = Color(light: 0x344D77, dark: 0x4A6AA3)
    static let rose = Color(light: 0xC55A82, dark: 0xC55A82)
    static let sun = Color(light: 0xFFD34B, dark: 0xFFD34B)
    static let tang = Color(light: 0xFF7241, dark: 0xFF7241)
    static let userBlue = Color(light: 0x344D77, dark: 0x4A6AA3)
    static let you = Color(light: 0x0A84FF, dark: 0x0A84FF)
    static let accentInk = Color(light: 0x344D77, dark: 0x9DB4DD, strong: (0x22334F, 0xC6D4F0))
    static let alert = Color(light: 0xA8456B, dark: 0xE28CAD, strong: (0x7D2549, 0xF3B9CE))
    static let warn = Color(light: 0xA64826, dark: 0xFF7241, strong: (0x7A2F13, 0xFFB08C))
    static let pinRed = Color(light: 0xFF7241, dark: 0xFF7241)
    static let surface = Color(light: 0xFFFFFF, dark: 0x16191E)
    static let card = Color(light: 0xF3F4F6, dark: 0x1F2329)
    static let tonal = Color(light: 0xECEEF1, dark: 0x262A31)
    static let tonal2 = Color(light: 0xDFE2E7, dark: 0x333842)
    static let ink = Color(light: 0x14161A, dark: 0xF2F3F5)
    static let ink2 = Color(light: 0x4A515C, dark: 0xBCC2CC, strong: (0x2C313A, 0xE2E5EA))
    static let ink3 = Color(light: 0x68707D, dark: 0x9299A5, strong: (0x3C434D, 0xC9CED6))
    static let line = Color(light: 0xE3E5E9, dark: 0x2C3139, strong: (0x767676, 0x8E8E8E))
    static let handle = Color(light: 0xADB5C0, dark: 0x666D78, strong: (0x5F6672, 0xA3A9B4))
    static let dot = Color(light: 0xA3A9B4, dark: 0x5F6672)
    static let brand = Color(light: 0xFFD34B, dark: 0xFFD34B)
    static let onBrand = Color(light: 0x344D77, dark: 0x344D77)
    static let brandTint = Color(light: 0xFFF2C9, dark: 0x4E4629)
    static let alarm = Color(light: 0xA8456B, dark: 0xE28CAD, strong: (0x7D2549, 0xF3B9CE))
    static let alarmBg = Color(light: 0xF7EAEF, dark: 0x402936)
    static let warnBg = Color(light: 0xFFEAE3, dark: 0x452B25)
    static let ok = Color(light: 0x344D77, dark: 0x9DB4DD, strong: (0x22334F, 0xC6D4F0))
    static let okBg = Color(light: 0xE9EBF0, dark: 0x2A3851)
    static let out = Color(light: 0x86A9D6, dark: 0x6F8FC0)
    static let outInk = Color(light: 0x344D77, dark: 0x9DB4DD, strong: (0x22334F, 0xC6D4F0))
    static let spBg = Color(light: 0xF2F2F7, dark: 0x000000)
    static let spCard = Color(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let spFill = Color(light: 0x787880, dark: 0x787880, opacity: (0.16, 0.24))
    static let spOff = Color(light: 0x787880, dark: 0x787880, opacity: (0.16, 0.32))
    static let spRail = Color(light: 0xD1D1D6, dark: 0x3A3A3C)
    static let obRail = Color(light: 0x8E8E93, dark: 0x8E8E93)
    static let obDim = Color(light: 0x636366, dark: 0xAEAEB2)
    static let obArt = Color(light: 0xE6EAF2, dark: 0x1C1C1E)
    static let obArt2 = Color(light: 0xD5DBE8, dark: 0x2C2C2E)
    // web:end

    /// The blue behind a chosen button, and what is written on it.
    static let accent = userBlue
    static let onAccent = Color.white
    /// The light that goes over the map while the satellite's pictures are on their way (`satellite-sweep`): its flank and its middle.
    static let sweep = Color(hex: 0x6EAAE7, opacity: 0.13), sweepLight = Color(hex: 0xABD9FF, opacity: 0.23)
    /// `warn` on its own tint (a platform that has changed): lighter at night, to be read there.
    static let warnOnTint = Color(light: 0xA64826, dark: 0xFF8E67, strong: (0x7A2F13, 0xFFB08C))
    /// "Open" (`.ps-open`)
    static let open = Color(light: 0x188038, dark: 0x81C995)

    // The names of before, on their way out: a screen that is made anew takes the web's.
    static let page = spBg
    static let sheet = surface
    static let tile = card
    static let quiet = tonal
    static let chosen = tonal2
    static let walk = ink2
    static let marker = ink2
    static let small = ink3
    static let accentGround = userBlue
    static let alertGround = Color(light: 0xA8456B, dark: 0xA8456B)
    static let live = accentInk
    static let pin = pinRed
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
    init(light: UInt32, dark: UInt32, opacity: (light: Double, dark: Double) = (1, 1), strong: (light: UInt32, dark: UInt32)? = nil) {
        self.init(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            if traits.accessibilityContrast == .high, let strong { return UIColor(hex: isDark ? strong.dark : strong.light) }
            return UIColor(hex: isDark ? dark : light).withAlphaComponent(isDark ? opacity.dark : opacity.light)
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
