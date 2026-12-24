import CoreLocation
import SwiftUI

/// The pins of the places a search or a category listed, the card's place and a pin dropped by hand (Search/). A tap opens
/// the card; the open one is larger. Also what the search needs of the map's touches: a long press drops a pin, and while
/// Home, Work or a place of the trip waits for a spot, a tap picks it.
final class SearchPinsLayer: MapLayer {
    private let store: SearchStore, map: MapModel

    init(store: SearchStore, map: MapModel) {
        self.store = store
        self.map = map
    }

    func attach(to surface: MapSurface) {
        map.onLongPress(self) { [store] in store.dropPin(at: $0) }
        surface.observe { [weak self, weak surface] in
            guard let self, let surface else { return }
            map.pickPoint = store.pickingOnMap == nil ? nil : { [store] in store.mapTapped($0) }
            let pins = store.mapPins, open = store.selectedID
            surface.setMarkers(pins.enumerated().map { n, r in
                var m = MapMarker(id: r.id, coordinate: r.coordinate, icon: .found(r.kind))
                m.name = r.title
                m.nameStyle = MapNameStyle(weight: .semibold, ink: 0x1C1C1E, lines: 3)
                m.importance = Double(n)
                m.order = 1 - Double(n) / Double(max(pins.count, 1))
                m.selected = r.id == open
                m.rank = .pin
                return m
            })
        }
    }

    func detach() { map.pickPoint = nil }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        if let r = store.pins.first(where: { $0.id == id }) { store.select(r) }
    }
}

extension SearchKind {
    /// Its colour and its glyph on the map (`KIND` in the web's src/app/search.ts), in a field of 24.
    nonisolated var pin: (tone: WebTone, paths: [String]) {
        let pin = ["M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z", "M9.7 10a2.3 2.3 0 1 0 4.6 0a2.3 2.3 0 1 0-4.6 0"]
        return switch self {
        case .address: (.tang, pin)
        case .other: (.navy, pin)
        case .postcode: (.navy, ["M4 6h16v12H4zM4 7l8 6 8-6"])
        case .bar: (.rose, ["M5 4h14l-7 8zM12 12v8M8 20h8"])
        case .mountain: (.rose, ["M2.5 19.5l6.5-12 4 7 2.5-3.5 6 8.5z"])
        case .drink: (.navy, ["M12 3s6 6.5 6 11a6 6 0 0 1-12 0c0-4.5 6-11 6-11z"])
        case .health: (.rose, ["M9.5 4h5v5.5H20v5h-5.5V20h-5v-5.5H4v-5h5.5z"])
        case .sport: (.navy, ["M6.5 7v10M17.5 7v10M3.5 10v4M20.5 10v4M6.5 12h11"])
        case .shop: (.sun, ["M5 8h14l-1 13H6zM9 8V6a3 3 0 0 1 6 0v2"])
        case .nature: (.sun, ["M12 3l6 8.5h-3.5L19 17H5l4.5-5.5H6zM12 17v4"])
        case .city: (.navy, ["M3 21h18M5 21V11l5-3v13M10 21V5l9 4v12M14 10h2M14 14h2M14 18h2"])
        case .water: (.navy, ["M3 9.5c2-2 4-2 6 0s4 2 6 0 4-2 6 0M3 15.5c2-2 4-2 6 0s4 2 6 0 4-2 6 0"])
        case .building: (.rose, ["M5 21V4h14v17M3 21h18M9 8h2M13 8h2M9 12h2M13 12h2M10 21v-4h4v4"])
        case .station: (.navy, ["M7 3h10a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3zM4 10h16M8 17l-2 4M16 17l2 4"])
        case .food: (.tang, ["M7 3v7a2 2 0 0 0 2 2v9M11 3v7a2 2 0 0 1-2 2M9 3v5M17 21V3c-2 1-3 4-3 8h3"])
        case .cafe: (.tang, ["M5 9h11v5a5 5 0 0 1-5 5h-1a5 5 0 0 1-5-5zM16 10h1.5a2.5 2.5 0 0 1 0 5H16M8 3c0 1.5 1 1.5 1 3M12 3c0 1.5 1 1.5 1 3"])
        case .money: (.navy, ["M5 6h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2z", "M9.5 12a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0", "M6.5 9.5v5M17.5 9.5v5"])
        case .toilet: (.navy, ["M5.9 5a1.6 1.6 0 1 0 3.2 0a1.6 1.6 0 1 0-3.2 0M14.9 5a1.6 1.6 0 1 0 3.2 0a1.6 1.6 0 1 0-3.2 0",
                               "M5.5 21v-6H4.5l1.5-6h3l1.5 6h-1v6M14.5 21V9h4v12M12 3v18"])
        case .bed: (.navy, ["M3 19V6M3 15h18v4M21 15v-3a3 3 0 0 0-3-3h-7v6", "M5 11a2 2 0 1 0 4 0a2 2 0 1 0-4 0"])
        }
    }
}
