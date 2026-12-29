import CoreLocation
import SwiftUI

/// Every stop of Switzerland (apps/web/src/app/platforms.ts, docs/stop-positions.md): large stations from far, all stops from zoom
/// 14, each platform and bay with its number from zoom 17. A tap on a stop opens its departures, on an edge that edge's.
final class StopsMapLayer: MapLayer {
    private let app: AppModel, store: StopStore
    private var surface: MapSurface?
    /// What the other layers leave of them (`MapSurface.setStops`).
    private var left = MapStops.all
    private var openID: String?
    /// The stops of a station of which one level is looked at: that has its own signs (`LevelsMapLayer`).
    private var opened: Set<String> = []
    private var last = StopIndex.Last()

    init(app: AppModel, store: StopStore) {
        self.app = app
        self.store = store
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.observe { [weak self] in
            guard let self else { return }
            _ = store.index?.pack.count
            left = app.map.shownStops
            opened = app.map.levels.level == nil ? [] : app.map.levels.scene?.stops ?? []
            openID = switch app.mapPath.last { case .departures(let p), .place(let p): p.id; default: nil }
            draw()
        }
        Task { await store.load() }
    }

    func detach() {
        surface = nil
        last.clear()
    }
    func cameraSettled(_ viewport: MapViewport) {
        draw()
    }

    private func draw() {
        guard let surface, let view = surface.viewport, let index = store.index else { return }
        let z = view.zoom, box = view.bounds.padded(0.15), detail = last.detail(zoom: z, in: box), near = detail.edges
        guard left == .all || (left == .edges && near) else {
            last.clear()
            surface.setMarkers([])
            return
        }
        let shown = index.select(in: box, zoom: z, detail: detail), perMetre = 1 / MapZoom.metresPerPoint(
            zoom: z,
            latitude: view.center.latitude
        )
        var out: [MapMarker] = []
        for (n, e) in shown.enumerated() {
            let stop = index.pack.stop(at: Int(e.stop)), id = "stop:\(stop.uic)", rail = e.mode == .train
            let named = rail || detail.signs, middle = e.coordinate
            var name = left == .all && named ? stop.name : nil
            var style = MapNameStyle(
                size: rail ? 13 : 11,
                weight: rail ? .semibold : .medium,
                ink: 0x176B87,
                darkInk: 0x65B5CE,
                maxWidth: 130,
                lines: 2,
                sides: [.right, .below, .left, .above]
            )
            // (which stops there are is chosen when the map comes to rest: zoomed out quickly, those that are not there from so far away would lie in a heap until then)
            let zooms = openID == id ? ZoomSpan.all : ZoomSpan(from: StopIndex.Detail.from(e, isAlone: true))
            let isOpened = opened.contains(String(stop.uic))
            var signShown = left == .all || !isOpened
            if near, !isOpened {
                // each edge with its number; the stop's own sign only where it stands clear of them
                let radius = { (ref: String) -> CGFloat in
                    let r = ZoomCurve([(17, ref.isEmpty ? 4 : 7), (19, ref.isEmpty ? 6 : 11)]).value(at: z)
                    return CGFloat((r * 2).rounded() / 2)
                }
                let away = stop.edges.map { LiveGeo.distM($0.coordinate, middle) * perMetre }
                signShown = left == .all && !e.isCrowded && (away.min() ?? .infinity) > 26 && view.bounds
                    .contains(middle)
                // (the name goes to an edge in view: a large station's middle may be far outside)
                let closest = away.indices.filter { view.bounds.contains(stop.edges[$0].coordinate) }
                    .min { away[$0] < away[$1] }
                for (k, edge) in stop.edges.enumerated() where box.contains(edge.coordinate) {
                    var m = MapMarker(
                        id: "\(id)#\(k)",
                        coordinate: edge.coordinate,
                        icon: .edge(edge.ref, radius: radius(edge.ref))
                    )
                    m.band = .stops
                    m.order = 0.3
                    m.rank = .stop
                    // (a large station's many would lie in a heap: one is enough on the way)
                    let isAlone = !signShown && k == closest
                    m.zooms = isAlone ? zooms : ZoomSpan(from: StopIndex.Detail.from(e, isAlone: false))
                    m.spoken = edge.ref.isEmpty ? stop.name : "\(stop.name), \(e.mode.noun) \(edge.ref)"
                    if isAlone, let name {
                        style.sides = [.below, .right, .left, .above]
                        m.name = name
                        m.isStation = rail
                        m.nameStyle = style
                        m.importance = Double(n)
                    }
                    out.append(m)
                }
                if !signShown { name = nil }
            }
            guard signShown else { continue }
            var m = MapMarker(
                id: id,
                coordinate: middle,
                icon: rail ? .station(detail.from >= 14 ? 12 : 10) : .stopDot(named ? 9 : 7)
            )
            m.name = name
            m.isStation = rail && name != nil
            m.nameStyle = style
            m.importance = Double(n)
            m.band = .stops
            m.order = rail ? 0.25 : named ? 0.2 : 0.1
            m.selected = openID == id
            m.rank = .stop
            m.zooms = zooms
            m.spoken = stop.name
            out.append(m)
        }
        surface.setMarkers(out)
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        let parts = id.split(separator: "#")
        guard let uic = parts.first.flatMap({ Int($0.dropFirst("stop:".count)) }),
              let stop = store.index?.pack.stop(uic: uic) else { return }
        let edge = parts.count > 1 ? Int(parts[1])
            .flatMap { stop.edges.indices.contains($0) ? stop.edges[$0] : nil } : nil
        if case .departures? = app.path.last { app.path.removeLast() }
        app.open(.departures(stop.place(edge: edge)))
    }
}
