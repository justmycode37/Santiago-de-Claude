import SwiftUI

extension Addon {
    /// On the tile of its colour (src/extensions/runtime.ts).
    var icon: WebIcon {
        switch self {
        case .station3D: WebIcon.Addon.station3d
        case .ar: WebIcon.Addon.ar
        case .events: WebIcon.Addon.events
        case .places: WebIcon.Addon.places
        case .fares: WebIcon.Addon.fares
        case .hiking: WebIcon.Addon.hiking
        case .ski: WebIcon.Addon.ski
        case .mtb: WebIcon.Addon.mtb
        }
    }
}

extension MapGroup {
    /// Its sign on the tile of its colour, as in the settings (src/map-layers.ts GROUPS).
    var icon: WebIcon { (WebIcon.Glyph.named[glyph] ?? WebIcon.Bar.pin).on(color) }

    var color: Color {
        switch self {
        case .events, .shops, .mobility, .culture, .stay: Palette.rose
        case .toilets, .water, .help, .access, .transit, .learn, .faith, .business: Palette.navy
        case .health, .food, .recycling: Palette.tang
        case .money, .rest, .kids, .sport: Palette.sun
        }
    }
}
