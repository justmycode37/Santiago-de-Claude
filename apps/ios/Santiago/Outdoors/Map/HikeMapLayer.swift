import CoreLocation
import UIKit

/// Hikes on the map: the network of signed routes while the list is open, the trail of the hike on its page, its start and end, and
/// the point under the finger on the height profile (apps/web/src/extensions/hiking/index.ts).
final class HikeMapLayer: MapLayer {
    private let app: AppModel, store: HikeStore
    private weak var surface: MapSurface?
    private var fitted = 0
    private var touched: CLLocationCoordinate2D?

    /// The network of all signed routes; one for as long as the app runs, its pictures are kept on the phone.
    private static let network = MapTiles.swisstopo(Wanderland.layer, deepest: Wanderland.tilesMaxZoom)

    init(app: AppModel, store: HikeStore) {
        self.app = app
        self.store = store
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        // The finger on the profile moves one point, many times a second, and nothing else.
        surface.observe { [weak self, weak surface] in
            guard let self else { return }
            touched = store.touched?.at.coordinate
            if let touched { surface?.moveMarkers(["touched": touched]) }
        }
        surface.observe { [weak self] in self?.draw() }
    }

    func detach() {
        surface = nil
    }

    private func draw() {
        guard let surface else { return }
        let hike = store.shown,
            showsNetwork = app.mapPath.contains(.outdoor(.hikes)) && hike == nil && store.showsNetwork
        surface.setStops(hike != nil ? .edges : nil)
        var shapes: [MapShape] = []
        if showsNetwork { shapes.append(MapShape(
            id: "network",
            geometry: .tiles(Self.network),
            alpha: Wanderland.tilesOpacity,
            band: .base,
            zooms: ZoomSpan(from: 8)
        )) }
        guard let hike else {
            surface.setShapes(shapes)
            surface.setMarkers([])
            return
        }
        // (the gaps between its parts are not drawn: nobody walked there)
        let line = hike.coordinates, parts = hike.parts.map { $0.map(\.at.coordinate) }.filter { $0.count > 1 }
        shapes.append(MapShape(
            id: "casing",
            geometry: .lines(parts),
            stroke: UIColor(Palette.onAccent),
            width: .init([(9, 5), (16, 10)]),
            band: .journey,
            order: 1
        ))
        shapes.append(MapShape(
            id: "trail",
            geometry: .lines(parts),
            stroke: UIColor(Palette.accent),
            width: .init([(9, 3), (16, 6)]),
            band: .journey,
            order: 2
        ))
        surface.setShapes(shapes)
        var markers: [MapMarker] = []
        for (id, name, at) in [("end", "End point", line[line.count - 1]), ("start", "Starting point", line[0])] {
            var m = MapMarker(id: id, coordinate: at, icon: .hikeEnd(start: id == "start"))
            m.name = String(localized: String.LocalizationValue(name))
            m.nameStyle = MapNameStyle(size: 12, weight: .bold, sides: [.above, .below, .right, .left])
            m.importance = id == "start" ? -1000 : -999
            m.band = .pins
            m.order = id == "start" ? 0.6 : 0.5
            markers.append(m)
        }
        if store.isTouched {
            var m = MapMarker(id: "touched", coordinate: touched ?? line[0], icon: .hikePoint)
            m.band = .pins
            m.order = 1
            markers.append(m)
        }
        surface.setMarkers(markers)
        if fitted != store.fit {
            fitted = store.fit
            app.map.fit(line, maxZoom: 15, padding: Outdoors.mapPadding)
        }
    }
}
