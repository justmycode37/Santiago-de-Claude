import simd

/// The colours of the station view, light and dark. Neutrals are its own (stone, glass, steel); everything with a meaning
/// takes Santiago's palette (Design/Palette.swift): sun is the way, navy and tang the escalators up and down.
nonisolated struct StationLook: Hashable, Sendable {
    typealias Colour = SIMD4<Float>
    var dark: Bool
    init(dark: Bool) { self.dark = dark }

    private func c(_ dark: UInt32, _ light: UInt32) -> Colour { LinearColour.hex(self.dark ? dark : light) }
    var sky: UInt32 { dark ? 0x101317 : 0xEEF1F4 }
    var under: UInt32 { dark ? 0x1D1C1A : 0x3B3934 }
    var top: Colour { c(0x5F5A51, 0xEDE7DA) }
    var deep: Colour { c(0x2D3A4D, 0x93A1B8) }
    var wall: Colour { c(0x6D7480, 0xFAF8F4) }
    var kerb: Colour { c(0x1B2027, 0x77808F) }
    var glass: Colour { c(0x9FC2E6, 0x7FB2E5) }
    var track: Colour { c(0x1A1D22, 0x565B63) }
    var rail: Colour { c(0x7C838D, 0xB4BAC2) }
    var step: Colour { c(0xB9B2A5, 0xF4EFE4) }
    var riser: Colour { c(0x55524C, 0xA39A8B) }
    var room: Colour { c(0x6B6F86, 0xDDE0F0) }
    var outline: Colour { c(0x8A94A3, 0x56606E) }
    var truss: Colour { c(0x3D434C, 0xAEB5BF) }
    var handrail: Colour { c(0x0D0F12, 0x2A2F37) }
    var glassEdge: Colour { c(0x7F9FC4, 0x5D8FC4) }
    /// The cut face of what the cutaway opens.
    var section: Colour { c(0x07080A, 0x4A5160) }
    // eye height
    var eyeWall: Colour { c(0x5C616A, 0xE8E5DE) }
    var eyeCeiling: Colour { c(0x4A4D53, 0xE2E2DF) }
    var eyeFloor: Colour { c(0x67635B, 0xDCD8D0) }
    var bed: Colour { c(0x2B2A27, 0x55534D) }
    var steel: Colour { c(0x8D939B, 0x9AA1AA) }

    static let navy: UInt32 = 0x344D77, navyDark: UInt32 = 0x4A6AA3, navyInk: UInt32 = 0x9DB4DD
    static let sun: UInt32 = 0xFFD34B, tang: UInt32 = 0xFF7241, rose: UInt32 = 0xC55A82, green: UInt32 = 0x1B7F4B, greenDark: UInt32 = 0x4CC38A, ink: UInt32 = 0x14161A
    var route: Colour { LinearColour.hex(Self.sun) }
    var routeCase: Colour { LinearColour.hex(Self.ink) }
    var up: Colour { c(Self.navyDark, 0x4A6AA3) }
    var down: Colour { LinearColour.hex(Self.tang) }
    var bothWays: Colour { LinearColour.hex(0x8A929C) }
    var chevron: Colour { LinearColour.hex(0xFFFFFF) }

    func pin(_ kind: String) -> UInt32 {
        switch kind {
        case "food": Self.tang
        case "service": dark ? Self.greenDark : Self.green
        case "toilets": Self.rose
        default: dark ? 0x7F9AD0 : Self.navyDark
        }
    }
    /// A vehicle's outline, and the part of it that is yours: sun where you get on, green where you get off.
    func hologram(target: Bool, alight: Bool) -> UInt32 {
        if !target { return dark ? 0x6FB7E8 : 0x2D6FA6 }
        return alight ? (dark ? Self.greenDark : Self.green) : (dark ? Self.sun : 0xC98A00)
    }
}
