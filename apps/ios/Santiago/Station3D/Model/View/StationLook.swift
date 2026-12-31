import simd

/// The colours of the station view, light and dark: neutrals for all that stands there, and the accent for your way, your platform
/// and your coach.
nonisolated struct StationLook: Hashable, Sendable {
    typealias Colour = SIMD4<Float>
    var dark: Bool
    init(dark: Bool) {
        self.dark = dark
    }

    private func c(_ dark: UInt32, _ light: UInt32) -> UInt32 {
        self.dark ? dark : light
    }
    var sky: UInt32 { c(0x151515, 0xF6F6F6) }
    var under: UInt32 { c(0x212121, 0x444444) }
    /// What the station is made of, by the names the shared viewer has for it.
    var station: [String: UInt32] {
        // shops, toilets and counters; the belt of an escalator is darker than stairs, the marks on it say which way it runs
        let pin = c(0x949494, 0x7A7A7A), belt = c(0x7A7A7A, 0x8A8A8A)
        return [
            "top": c(0x484848, 0xFFFFFF), "deep": c(0x2A2A2A, 0xCFCFCF),
            "wall": c(0x606060, 0xFFFFFF), "kerb": c(0x151515, 0x8C8C8C),
            "glass": c(0xB5B5B5, 0xA8A8A8), "glassEdge": 0x8C8C8C,
            "track": c(0x151515, 0x9C9C9C), "rail": c(0x6E6E6E, 0xD2D2D2),
            "step": c(0x7E7E7E, 0xFFFFFF), "riser": c(0x444444, 0xA8A8A8),
            "up": belt, "down": belt, "both": belt,
            "truss": c(0x383838, 0xB4B4B4), "handrail": c(0x0E0E0E, 0x444444),
            "room": c(0x595959, 0xE5E5E5), "outline": c(0x8A8A8A, 0x6A6A6A),
            "shop": pin, "food": pin, "service": pin, "toilets": pin,
            "eyeWall": c(0x787878, 0xF4F4F4), "ceil": c(0x6E6E6E, 0xF0F0F0), "floor": c(0x6A6A6A, 0xE5E5E5),
            "bed": c(0x2B2B2B, 0x545454), "steel": c(0x8E8E8E, 0x9D9D9D),
            "route": accent
        ]
    }
    /// And the way: its case is a deeper petrol, the step shown has a rim round it.
    var way: [String: UInt32] {
        [
            "line": accent, "active": accent, "end": accent, "start": 0xFFFFFF, "mark": onAccent,
            "case": c(0x1D4553, 0x0C4254), "rim": c(0xFFFFFF, 0x93C3D3)
        ]
    }
    /// The cut face of what the cutaway opens.
    var section: Colour { LinearColour.hex(c(0x080808, 0x555555)) }

    /// The app's accent (Design/Palette.swift), and what stands on it.
    var accent: UInt32 { c(0x65B5CE, 0x176B87) }
    var onAccent: UInt32 { c(0x151515, 0xFFFFFF) }
    var route: Colour { LinearColour.hex(accent) }
    /// Round the walker.
    var routeCase: Colour { LinearColour.hex(way["case"]!) }
    /// Round you.
    var white: Colour { LinearColour.hex(0xFFFFFF) }

    /// A vehicle's outline; yours is in the accent.
    func hologram(target: Bool) -> UInt32 {
        target ? accent : c(0xA3A3A3, 0x6C6C6C)
    }
}
