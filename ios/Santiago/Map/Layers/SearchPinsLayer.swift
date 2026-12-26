import CoreLocation
import SwiftUI

/// The pins of the places a search or a category listed and of the card's place (Search/). A tap opens
/// the card; the open one is larger. Also what the search needs of the map's touches: a long press offers to start or go there, and while
/// Home, Work or a place of the trip waits for a spot, a tap picks it.
final class SearchPinsLayer: MapLayer {
    private let store: SearchStore, map: MapModel

    init(store: SearchStore, map: MapModel) {
        self.store = store
        self.map = map
    }

    func attach(to surface: MapSurface) {
        map.onLongPress(self) { [store] in store.pressed(at: $0) }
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
        guard let r = store.mapPins.first(where: { $0.id == id }) else { return }
        store.startPlaces == nil ? store.select(r) : store.pickStart(r)
    }
}

extension SearchKind {
    /// Its icon, with the colour of its disc.
    var pin: WebIcon {
        switch self {
        case .address: WebIcon.Kind.address
        case .other: WebIcon.Kind.other
        case .postcode: WebIcon.Kind.postcode
        case .bar: WebIcon.Kind.bar
        case .mountain: WebIcon.Kind.mountain
        case .drink: WebIcon.Kind.drink
        case .health: WebIcon.Kind.health
        case .sport: WebIcon.Kind.sport
        case .shop: WebIcon.Kind.shop
        case .nature: WebIcon.Kind.nature
        case .city: WebIcon.Kind.city
        case .water: WebIcon.Kind.water
        case .building: WebIcon.Kind.building
        case .station: WebIcon.Kind.station
        case .food: WebIcon.Kind.food
        case .cafe: WebIcon.Kind.cafe
        case .money: WebIcon.Kind.money
        case .toilet: WebIcon.Kind.toilet
        case .bed: WebIcon.Kind.bed
        }
    }
}
