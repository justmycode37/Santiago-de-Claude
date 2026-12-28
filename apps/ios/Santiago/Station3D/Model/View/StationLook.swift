import simd

/// The colours of the station view, light and dark: neutrals for all that stands there, and the accent for your way, your platform
/// and your coach.
nonisolated struct StationLook: Hashable, Sendable {
    typealias Colour = SIMD4<Float>
    var dark: Bool
    init(dark: Bool) {
        self.dark = dark
    }

    private func c(_ dark: UInt32, _ light: UInt32) -> Colour {
        LinearColour.hex(self.dark ? dark : light)
    }
    var sky: UInt32 { dark ? 0x151515 : 0xF6F6F6 }
    var under: UInt32 { dark ? 0x212121 : 0x444444 }
    var top: Colour { c(0x484848, 0xFFFFFF) }
    var deep: Colour { c(0x2A2A2A, 0xCFCFCF) }
    var wall: Colour { c(0x606060, 0xFFFFFF) }
    var kerb: Colour { c(0x151515, 0x8C8C8C) }
    var glass: Colour { c(0xB5B5B5, 0xA8A8A8) }
    var track: Colour { c(0x151515, 0x9C9C9C) }
    var rail: Colour { c(0x6E6E6E, 0xD2D2D2) }
    var step: Colour { c(0x7E7E7E, 0xFFFFFF) }
    var riser: Colour { c(0x444444, 0xA8A8A8) }
    var room: Colour { c(0x595959, 0xE5E5E5) }
    var outline: Colour { c(0x8A8A8A, 0x6A6A6A) }
    var truss: Colour { c(0x383838, 0xB4B4B4) }
    var handrail: Colour { c(0x0E0E0E, 0x444444) }
    var glassEdge: Colour { c(0x8C8C8C, 0x8C8C8C) }
    /// The belt of an escalator: darker than stairs, the chevrons on it say which way it runs.
    var escalator: Colour { c(0x7A7A7A, 0x8A8A8A) }
    var chevron: Colour { LinearColour.hex(0xFFFFFF) }
    /// Shops, toilets and counters.
    var pin: Colour { c(0x949494, 0x7A7A7A) }
    /// The cut face of what the cutaway opens.
    var section: Colour { c(0x080808, 0x555555) }
    // eye height
    var eyeWall: Colour { c(0x787878, 0xF4F4F4) }
    var eyeCeiling: Colour { c(0x6E6E6E, 0xF0F0F0) }
    var eyeFloor: Colour { c(0x6A6A6A, 0xE5E5E5) }
    var bed: Colour { c(0x2B2B2B, 0x545454) }
    var steel: Colour { c(0x8E8E8E, 0x9D9D9D) }

    /// The app's accent (Design/Palette.swift), and what stands on it.
    var accent: UInt32 { dark ? 0x65B5CE : 0x176B87 }
    var onAccent: UInt32 { dark ? 0x151515 : 0xFFFFFF }
    var route: Colour { LinearColour.hex(accent) }
    /// Round the way: a deeper petrol.
    var routeCase: Colour { c(0x1D4553, 0x0C4254) }
    /// The arrowheads on the way.
    var onRoute: Colour { LinearColour.hex(onAccent) }
    /// Round the step shown.
    var rim: Colour { c(0xFFFFFF, 0x93C3D3) }
    /// Round you, and in the ring where the way starts.
    var white: Colour { LinearColour.hex(0xFFFFFF) }

    /// A vehicle's outline; yours is in the accent.
    func hologram(target: Bool) -> UInt32 {
        target ? accent : dark ? 0xA3A3A3 : 0x6C6C6C
    }
}
