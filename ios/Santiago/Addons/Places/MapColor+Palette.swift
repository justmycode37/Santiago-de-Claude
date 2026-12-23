import SwiftUI

extension MapColor {
    var fill: Color {
        switch self {
        case .navy: return Palette.navy
        case .rose: return Palette.rose
        case .sun: return Palette.sun
        case .tang: return Palette.tang
        }
    }

    /// The glyph on the fill: navy on sun, white on the others.
    var ink: Color { self == .sun ? Color(hex: 0x344D77) : .white }
}
