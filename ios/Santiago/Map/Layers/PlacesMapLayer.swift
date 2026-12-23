import CoreLocation
import SwiftUI

/// What the Places and Community events add-ons put on the map: toilets, drinking water, help, health … as small coloured
/// icons (the groups switched on under Settings › Events and places), and the venues of community events. A tap opens the
/// place's card or the event's page. `AddonStores` chooses what is drawn for the part of the map in view.
final class PlacesMapLayer: MapLayer {
    private let app: AppModel, places: PlacesStore, events: EventsStore

    init(app: AppModel, places: PlacesStore, events: EventsStore) {
        self.app = app
        self.places = places
        self.events = events
    }

    /// The place whose card is open.
    private var openID: String? {
        switch app.path.last {
        case .place(let p): return p.id
        case .event(let id): return "event:" + id
        default: return nil
        }
    }

    func attach(to surface: MapSurface) {
        surface.observe { [weak self, weak surface] in
            guard let self, let surface else { return }
            let open = openID, named = places.zoom >= PlaceLayout.labelZoom
            var out = places.shown.enumerated().map { n, p in
                let color = p.group.color
                var m = MapMarker(id: p.id, coordinate: p.coordinate,
                                  icon: .place(symbol: PlaceGlyph.symbol(p.category.glyph), fill: UIColor(color.fill), ink: UIColor(color.ink), key: color.rawValue))
                m.selected = open == p.id
                m.name = named || m.selected ? p.title : nil
                m.spoken = p.title
                m.importance = Double(n)
                m.scale = PlaceLayout.iconScale
                m.fade = PlaceLayout.fade
                m.band = .places
                m.rank = .place
                return m
            }
            for (n, v) in events.venues.enumerated() {
                let kind = v.first.cat
                var m = MapMarker(id: "event:" + v.id, coordinate: v.coordinate,
                                  icon: .pin(symbol: kind.symbol, fill: UIColor(kind.color.fill), ink: UIColor(kind.color.ink), key: kind.color.rawValue, count: v.events.count))
                m.selected = open == "event:" + v.first.id
                m.name = events.zoom >= 15 || m.selected ? v.first.title : nil
                m.nameStyle = MapNameStyle(maxWidth: 130, lines: 2)
                m.spoken = v.first.title
                m.importance = -100 + Double(n)
                m.band = .places
                m.order = 0.9
                m.rank = .place
                out.append(m)
            }
            surface.setMarkers(out)
        }
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        if let p = places.shown.first(where: { $0.id == id }) {
            app.open(.place(p.appPlace(sources: places.sources)))
        } else if let v = events.venues.first(where: { "event:" + $0.id == id }) {
            app.open(.event(v.first.id))
        }
    }
}
