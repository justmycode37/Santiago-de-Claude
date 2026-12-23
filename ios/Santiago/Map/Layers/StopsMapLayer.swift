import CoreLocation
import SwiftUI

/// Every stop of Switzerland (src/app/platforms.ts, docs/stop-positions.md): large stations from far, all stops from zoom
/// 14, each platform and bay with its number from zoom 17. A tap on a stop opens its departures, on an edge that edge's.
final class StopsMapLayer: MapLayer {
    private let app: AppModel, store: StopStore
    private var surface: MapSurface?
    /// While a journey is shown, only the edges are: its own stops have the names.
    private var journeyShown = false
    private var openID: String?

    init(app: AppModel, store: StopStore) {
        self.app = app
        self.store = store
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.observe { [weak self] in
            guard let self else { return }
            _ = store.index?.pack.count
            journeyShown = app.path.contains { if case .journeys = $0 { true } else if case .journeyDetail = $0 { true } else if case .tracking = $0 { true } else { false } }
            openID = switch app.path.last { case .departures(let p), .place(let p): p.id; default: nil }
            draw()
        }
        Task { await store.load() }
    }

    func detach() { surface = nil }
    func cameraSettled(_ viewport: MapViewport) { draw() }

    private func draw() {
        guard let surface, let view = surface.viewport, let index = store.index else { return }
        let z = view.zoom, box = view.bounds.padded(0.15), near = z >= StopIndex.edgeZoom
        guard !journeyShown || near else { surface.setMarkers([]); return }
        let shown = index.select(in: box, zoom: z), perMetre = 1 / MapZoom.metresPerPoint(zoom: z, latitude: view.center.latitude)
        var out: [MapMarker] = []
        for (n, e) in shown.enumerated() {
            let stop = index.pack.stop(at: Int(e.stop)), id = "stop:\(stop.uic)", rail = e.mode == .train
            let sign = rail || z >= StopIndex.signZoom, middle = e.coordinate
            var named = !journeyShown && sign ? stop.name : nil
            var style = MapNameStyle(size: rail ? 13 : 11.5, weight: rail ? .bold : .semibold, ink: 0x2C4268, darkInk: 0xC9D8F5, maxWidth: 130, lines: 2,
                                     sides: [.right, .below, .left, .above])
            var signShown = true
            if near {
                // each edge with its number; the stop's own sign only where it stands clear of them
                let alpha = min(1, max(0, (z - StopIndex.edgeZoom) / StopIndex.edgeFade))
                let radius = { (ref: String) -> CGFloat in
                    let r = ZoomCurve([(17, ref.isEmpty ? 4 : 7), (19, ref.isEmpty ? 6 : 11)]).value(at: z)
                    return CGFloat((r * 2).rounded() / 2)
                }
                let away = stop.edges.map { LiveGeo.distM($0.coordinate, middle) * perMetre }
                let closest = away.indices.min { away[$0] < away[$1] }
                signShown = !journeyShown && (away.min() ?? .infinity) > 26
                for (k, edge) in stop.edges.enumerated() where box.contains(edge.coordinate) {
                    var m = MapMarker(id: "\(id)#\(k)", coordinate: edge.coordinate, icon: .edge(edge.ref, radius: radius(edge.ref)))
                    m.band = .stops
                    m.order = 0.3
                    m.alpha = max(alpha, 0.05)
                    m.rank = .stop
                    m.spoken = edge.ref.isEmpty ? stop.name : "\(stop.name), \(e.mode.noun) \(edge.ref)"
                    if !signShown, k == closest, let name = named {
                        style.sides = [.below, .right, .left, .above]
                        m.name = name
                        m.nameStyle = style
                        m.importance = Double(n)
                    }
                    out.append(m)
                }
                if !signShown { named = nil }
            }
            guard signShown else { continue }
            var m = MapMarker(id: id, coordinate: middle, icon: sign ? .stop(e.mode, large: rail) : .stopDot)
            m.name = named
            m.nameStyle = style
            m.importance = Double(n)
            m.band = .stops
            m.order = rail ? 0.25 : sign ? 0.2 : 0.1
            m.selected = openID == id
            m.rank = .stop
            m.spoken = stop.name
            out.append(m)
        }
        surface.setMarkers(out)
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        let parts = id.split(separator: "#")
        guard let uic = parts.first.flatMap({ Int($0.dropFirst("stop:".count)) }), let stop = store.index?.pack.stop(uic: uic) else { return }
        let edge = parts.count > 1 ? Int(parts[1]).flatMap { stop.edges.indices.contains($0) ? stop.edges[$0] : nil } : nil
        if case .departures? = app.path.last { app.path.removeLast() }
        app.open(.departures(stop.place(edge: edge)))
    }
}

extension MapIcon {
    /// A stop: a rounded tile in navy with the mode's glyph, as Apple Maps draws stations.
    static func stop(_ mode: PlatformStop.Mode, large: Bool) -> MapIcon {
        let side: CGFloat = large ? 21 : 17
        return MapIcon(key: "stopsign|\(mode)|\(large)", size: CGSize(width: side, height: side), bleed: 3) { g, r, theme in
            let edge = r.width * 0.3
            MapDraw.shadow(g, blur: 2, y: 0.5, alpha: 0.25) { MapDraw.pill(g, r, radius: edge, theme.dark ? UIColor(hex: 0x10151E) : .white) }
            MapDraw.pill(g, r.insetBy(dx: 1.25, dy: 1.25), radius: edge - 1, UIColor(hex: theme.dark ? 0x4A6AA3 : 0x344D77))
            MapDraw.symbol(mode.symbol, at: CGPoint(x: r.midX, y: r.midY), size: r.width * 0.5, weight: .bold, .white)
        }
    }

    /// A stop from further away.
    static let stopDot = MapIcon(key: "stopdot", size: CGSize(width: 8, height: 8), bleed: 2) { g, r, theme in
        let c = CGPoint(x: r.midX, y: r.midY)
        MapDraw.disc(g, c, 4, theme.dark ? UIColor(hex: 0x10151E) : .white)
        MapDraw.disc(g, c, 2.75, UIColor(hex: theme.dark ? 0x9DB4DD : 0x344D77))
    }

    /// A platform, bay or pier: its number on white, as on the web's map.
    static func edge(_ ref: String, radius: CGFloat) -> MapIcon {
        let f = MapDraw.font(radius * 1.35, .bold), w = max(2 * radius, ref.isEmpty ? 0 : MapDraw.width(ref, f) + radius * 0.8)
        return MapIcon(key: "edge|\(ref)|\(radius)", size: CGSize(width: w, height: 2 * radius), bleed: 3) { g, r, theme in
            MapDraw.shadow(g, blur: 2.5, y: 0.5, alpha: 0.35) { MapDraw.pill(g, r, .white) }
            if ref.isEmpty { MapDraw.disc(g, CGPoint(x: r.midX, y: r.midY), radius * 0.45, UIColor(hex: 0x344D77)) } else {
                MapDraw.text(ref, at: CGPoint(x: r.midX, y: r.midY), f, UIColor(hex: 0x1C1C1E), centred: true)
            }
        }
    }
}
