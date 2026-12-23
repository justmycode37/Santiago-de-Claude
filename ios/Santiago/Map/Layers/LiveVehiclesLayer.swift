import CoreLocation
import SwiftUI

/// The live vehicles on the map (src/app/live-vehicles.ts): a badge in the line's colour that glides along its way, with an
/// arrow for the way it drives in; from zoom 16 the line's label. A tap opens its card in the sheet.
final class LiveVehiclesLayer: MapLayer {
    private let app: AppModel, store: LiveVehiclesStore

    init(app: AppModel, store: LiveVehiclesStore) {
        self.app = app
        self.store = store
    }

    func attach(to surface: MapSurface) {
        surface.observe { [weak self, weak surface] in
            guard let self, let surface else { return }
            let labelled = app.map.zoom >= 16, open = store.selectedKey
            surface.setMarkers(store.markers.map { v in
                var m = MapMarker(id: v.id, coordinate: v.coordinate, icon: .vehicle(v.line, labelled: labelled, ringed: v.followed || v.id == open))
                m.band = .vehicles
                m.order = v.followed || v.id == open ? 1 : 0.5
                m.alpha = v.dim ? 0.5 : 1
                m.rank = .vehicle
                m.spoken = "\(v.line.label) to \(v.headsign)"
                return m
            }, moving: LiveVehiclesStore.tickSeconds)
        }
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        store.selectedKey = id
        if case .vehicle? = app.path.last { app.path.removeLast() }
        app.open(.vehicle(id))
    }
}

extension MapIcon {
    static func vehicle(_ line: ShownLine, labelled: Bool, ringed: Bool) -> MapIcon {
        let color = LineColors.color(for: line), f = MapDraw.font(11.5, .heavy)
        let w = labelled ? max(24, MapDraw.width(line.label, f) + 12) : 20, h: CGFloat = 20
        return MapIcon(key: "vehicle|\(color.bg)|\(color.fg)|\(labelled ? line.label : line.mode.rawValue)|\(ringed)", size: CGSize(width: w, height: h), bleed: 6) { g, r, theme in
            if ringed { MapDraw.pill(g, r.insetBy(dx: -4.5, dy: -4.5), UIColor(Palette.tang)) }
            MapDraw.shadow(g) { MapDraw.pill(g, r.insetBy(dx: -1.5, dy: -1.5), theme.casing) }
            MapDraw.pill(g, r, UIColor(hex: color.bg))
            let c = CGPoint(x: r.midX, y: r.midY), ink = UIColor(hex: color.fg)
            if labelled { MapDraw.text(line.label, at: c, f, ink, centred: true) } else { MapDraw.symbol(line.mode.symbol, at: c, size: 9, weight: .bold, ink) }
        }
    }
}
