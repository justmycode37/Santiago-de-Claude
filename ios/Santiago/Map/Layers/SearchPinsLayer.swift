import CoreLocation
import SwiftUI

/// The pins of the places a search or a category listed, the card's place and a pin dropped by hand (Search/). A tap opens
/// the card; the open one is larger. Also what the search needs of the map's touches: a long press drops a pin, and while
/// Home or Work waits for a spot, a tap picks it.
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
                var m = MapMarker(id: r.id, coordinate: r.coordinate,
                                  icon: .pin(symbol: r.icon.symbol, fill: UIColor(r.icon.tint.color), ink: UIColor(r.icon.tint.ink), key: r.icon.tint.rawValue))
                m.name = r.title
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
