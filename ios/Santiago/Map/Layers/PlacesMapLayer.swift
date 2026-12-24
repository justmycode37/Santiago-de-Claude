import CoreLocation
import SwiftUI

/// What the Places and Community events add-ons put on the map: toilets, drinking water, help, health … as small
/// signs (the groups switched on under Settings › Events and places), and community events as cards with their photo. A tap opens the
/// place's card or the event's page. `AddonStores` chooses what is drawn for the part of the map in view.
final class PlacesMapLayer: MapLayer {
    private let app: AppModel, places: PlacesStore, events: EventsStore

    /// The events' photos, by their address; nil: it could not be had.
    private var photos: [URL: UIImage?] = [:]
    private weak var surface: MapSurface?

    init(app: AppModel, places: PlacesStore, events: EventsStore) {
        self.app = app
        self.places = places
        self.events = events
    }

    /// The place whose card is open.
    private var openID: String? {
        switch app.path.last {
        case .mapPlace(let p): return p.id
        case .event(let id): return "event:" + id
        default: return nil
        }
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.observe { [weak self] in self?.draw() }
    }

    private func draw() {
        guard let surface else { return }
        let open = openID, named = places.zoom >= PlaceLayout.labelZoom
        var out = places.shown.enumerated().map { n, p in
            var m = MapMarker(id: p.id, coordinate: p.coordinate, icon: .place(glyph: p.category.glyph, p.group))
            m.selected = open == p.id
            m.name = named || m.selected ? p.title : nil
            m.nameStyle = Self.name
            m.spoken = p.title
            m.importance = Double(n)
            m.scale = PlaceLayout.iconScale
            m.fade = PlaceLayout.fade
            m.band = .places
            m.rank = .place
            return m
        }
        for (n, v) in events.venues.enumerated() {
            let photo = v.first.imageURL.flatMap { photos[$0] ?? nil }
            var m = MapMarker(id: "event:" + v.id, coordinate: v.coordinate, icon: .event(v.first, photo: photo))
            m.selected = open == "event:" + v.first.id
            m.spoken = v.first.title
            m.order = 0.9 - Double(n) / 1000
            m.rank = .place
            out.append(m)
        }
        surface.setMarkers(out)
        fetch(events.venues.compactMap(\.first.imageURL))
    }

    /// (a card is there without its photo until that has come)
    private func fetch(_ urls: [URL]) {
        photos = photos.filter { urls.contains($0.key) }
        for url in urls where photos[url] == nil {
            photos[url] = .some(nil)
            Task { [weak self] in
                guard let photo = await PlaceImages.load(url, pixels: MapIcon.eventPhoto) else { return }
                guard let self, photos[url] != nil else { return }
                photos[url] = photo
                draw()
            }
        }
    }

    private static let name = MapNameStyle(size: 12, weight: .regular, ink: 0x1C1C1E, darkInk: 0xE5E5EA, maxWidth: 108, lines: 3, away: [13.8], rim: 1.4, darkRim: 0x1C1C1E, isSameOnPhotos: true)

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        if let p = places.shown.first(where: { $0.id == id }) {
            app.open(.mapPlace(p.appPlace(sources: places.sources)))
        } else if let v = events.venues.first(where: { "event:" + $0.id == id }) {
            app.open(.event(v.first.id))
        }
    }
}

extension MapGroup {
    /// Its colour on the map (`GROUPS` in the web's src/map-layers.ts).
    var tile: Color {
        switch self {
        case .events, .shops, .mobility, .culture, .stay: Palette.rose
        case .health, .food, .recycling: Palette.tang
        case .money, .rest, .kids, .sport: Palette.sun
        case .toilets, .water, .help, .access, .transit, .learn, .faith, .business: Palette.navy
        }
    }
}
