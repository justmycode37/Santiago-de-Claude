import CoreLocation
import SwiftUI

/// The stops (src/app/platforms.ts, docs/stop-positions.md): swisstopo's own signs for them on the ground are what one sees and taps, and from zoom 17 each
/// platform and bay is a dot with its number. In 3D, where the ground is drawn without signs, and for VoiceOver they are ours. A tap on a stop opens its
/// departures, on an edge that edge's.
final class StopsMapLayer: MapLayer {
    private let app: AppModel, store: StopStore
    private var surface: MapSurface?
    /// What the other layers leave of them (`MapSurface.setStops`).
    private var left = MapStops.all
    private var last = StopIndex.Last()
    private var voice: (any NSObjectProtocol)?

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
            draw()
        }
        voice = NotificationCenter.default.addObserver(forName: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.draw() }
        }
        Task { await store.load() }
    }

    func detach() {
        if let voice { NotificationCenter.default.removeObserver(voice) }
        voice = nil
        surface = nil
        last.clear()
    }
    func cameraSettled(_ viewport: MapViewport) { draw() }
    func groundChanged() { draw() }

    private func draw() {
        guard let surface, let view = surface.viewport, let index = store.index else { return }
        let z = view.zoom, box = view.bounds.padded(0.15), detail = last.detail(zoom: z, in: box)
        let signs = left == .all && (!surface.host.showsFlat || UIAccessibility.isVoiceOverRunning), edges = left != .none && detail.edges
        guard signs || edges else {
            last.clear()
            surface.setMarkers([])
            return
        }
        var out: [MapMarker] = []
        for (n, e) in index.select(in: box, zoom: z, detail: detail).enumerated() {
            let stop = index.pack.stop(at: Int(e.stop)), id = "stop:\(stop.uic)"
            if edges {
                for (k, edge) in stop.edges.enumerated() where box.contains(edge.coordinate) {
                    var m = MapMarker(id: "\(id)#\(k)", coordinate: edge.coordinate, icon: .edge(edge.ref))
                    (m.scale, m.fade) = (edge.ref.isEmpty ? Self.plain : Self.numbered, Self.comes)
                    m.band = .stops
                    m.order = 0.3
                    m.rank = .stop
                    // (which there are is chosen when the map comes to rest: zoomed out quickly, a large station's many would lie in a heap until then)
                    m.zooms = ZoomSpan(from: StopIndex.Detail.from(e, isAlone: false))
                    m.spoken = edge.ref.isEmpty ? stop.name : "\(stop.name), \(e.mode.noun) \(edge.ref)"
                    out.append(m)
                }
            }
            guard signs, !(edges && e.isCrowded) else { continue }
            let rail = e.mode == .train
            var m = MapMarker(id: id, coordinate: e.coordinate, icon: rail ? .station : .stopDot)
            m.importance = Double(n)
            m.band = .stops
            m.order = rail ? 0.25 : 0.2
            m.rank = .stop
            m.zooms = ZoomSpan(from: StopIndex.Detail.from(e, isAlone: true))
            m.spoken = stop.name
            out.append(m)
        }
        surface.setMarkers(out)
    }
    /// The dots grow from zoom 17 to 19, and fade in as they come.
    private static let numbered = ZoomCurve([(17, 7 / 11), (19, 1)]), plain = ZoomCurve([(17, 4 / 6), (19, 1)]), comes = ZoomCurve([(17, 0), (17.4, 1)])

    /// Swisstopo's sign for a stop near the finger.
    func hits(at point: CGPoint) -> [MapHit<String>] {
        guard left == .all, let index = store.index, let s = surface?.host.groundStop(at: point, within: Self.reach) else { return [] }
        guard let stop = index.pack.stop(uic: s.uic) ?? index.pack.stops(near: s.at, within: Self.near).first?.stop else { return [] }
        return [MapHit(rank: .stop, distance: s.distance, target: "stop:\(stop.uic)", centre: s.distance)]
    }
    /// Points from the finger; metres to a stop of the timetable where swisstopo's number is none of its.
    private static let reach = 16.0, near = 150.0

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        let parts = id.split(separator: "#")
        guard let uic = parts.first.flatMap({ Int($0.dropFirst("stop:".count)) }), let stop = store.index?.pack.stop(uic: uic) else { return }
        let edge = parts.count > 1 ? Int(parts[1]).flatMap { stop.edges.indices.contains($0) ? stop.edges[$0] : nil } : nil
        app.open(.departures(stop.place(edge: edge)))
    }
}
