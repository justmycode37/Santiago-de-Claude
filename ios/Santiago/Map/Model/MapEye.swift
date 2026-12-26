import CoreLocation
import Foundation

/// The map's camera over the flat world, reckoned as the web app's MapLibre GL JS does it: what lies under a point of the screen, and where the camera
/// is when a place is to lie there. Points across and down the screen; places on Mercator's square, 0…1 to the east and to the south.
nonisolated struct MapEye: Equatable, Sendable {
    /// Of the whole map.
    private(set) var size: SIMD2<Double>
    /// What something covers: top, left, bottom, right. The camera looks at the middle of the rest.
    private(set) var edges: SIMD4<Double>
    private(set) var place: SIMD2<Double>
    private(set) var zoom: Double
    /// −180…180.
    private(set) var heading: Double
    private(set) var pitch: Double
    /// Where the map ends.
    private(set) var land: GeoBox

    init(_ shot: MapShot, size: SIMD2<Double>, edges: SIMD4<Double> = .zero, land: GeoBox = home) {
        self.land = land
        (self.size, self.edges, place, zoom, heading, pitch) = (size, edges, Self.square(shot.center), shot.zoom, Self.turned(shot.heading), min(max(shot.pitch, 0), MapZoom.pitch))
        hold()
    }

    var shot: MapShot { MapShot(center: Self.coordinate(place), zoom: zoom, heading: heading < 0 ? heading + 360 : heading, pitch: pitch) }

    static func square(_ c: CLLocationCoordinate2D) -> SIMD2<Double> { SIMD2((c.longitude + 180) / 360, MapFit.mercatorY(c.latitude)) }
    static func coordinate(_ p: SIMD2<Double>) -> CLLocationCoordinate2D { .init(latitude: MapFit.latitude(mercatorY: p.y), longitude: p.x * 360 - 180) }
    /// Degrees as −180…180.
    static func turned(_ d: Double) -> Double { let r = (d + 180).truncatingRemainder(dividingBy: 360); return r < 0 ? r + 180 : r - 180 }

    // MARK: The screen and the ground

    /// Points across the whole world.
    var world: Double { MapZoom.tile * exp2(zoom) }
    /// The point the camera looks at.
    var middle: SIMD2<Double> { SIMD2(edges[1] + size.x - edges[3], edges[0] + size.y - edges[2]) / 2 }
    /// Points from the lens to the middle.
    var focal: Double { size.y / 2 / tan(Self.lens / 2) }
    /// How high the lens sees, radians.
    static let lens = 0.6435011087932844

    /// From the camera's place to what is under a point.
    private func way(to p: SIMD2<Double>) -> SIMD2<Double> {
        let s = p - middle, d = focal, t = pitch * .pi / 180, h = heading * .pi / 180
        let down = s.y * d / (cos(t) * d + s.y * sin(t)), right = s.x * (d - down * sin(t)) / d
        return SIMD2(right * cos(h) - down * sin(h), right * sin(h) + down * cos(h)) / world
    }

    func place(at p: SIMD2<Double>) -> SIMD2<Double> { place + way(to: p) }

    func point(of there: SIMD2<Double>) -> SIMD2<Double> {
        let w = (there - place) * world, d = focal, t = pitch * .pi / 180, h = heading * .pi / 180
        let right = w.x * cos(h) + w.y * sin(h), down = w.y * cos(h) - w.x * sin(h), near = d / (d - down * sin(t))
        return middle + SIMD2(right * near, down * cos(t) * near)
    }

    /// Points from the middle up to the horizon, or as far as it is wise to look.
    var horizon: Double { focal * min(tan((90 - pitch) * .pi / 180) * 0.85, tan((89.25 - pitch) * .pi / 180)) }

    // MARK: Moving it

    mutating func turn(to degrees: Double) { heading = Self.turned(degrees) }
    mutating func tilt(to degrees: Double) { pitch = min(max(degrees, 0), MapZoom.pitch) }

    mutating func zoom(to z: Double) {
        let held = held(place, z).zoom
        guard held != zoom else { return }
        zoom = held
        hold()
    }

    /// The place lies under the point then, as far as the map goes.
    mutating func put(_ there: SIMD2<Double>, at p: SIMD2<Double>) { (place, zoom) = held(there - way(to: p), zoom) }

    mutating func set(edges e: SIMD4<Double>) {
        guard e != edges else { return }
        edges = e
        hold()
    }

    mutating func set(size s: SIMD2<Double>) { size = s; hold() }
    mutating func set(land l: GeoBox) { land = l; hold() }

    /// The same is seen, as far as one can tell.
    func sees(as o: MapEye) -> Bool { let d = point(of: o.place) - middle; return abs(zoom - o.zoom) < 0.01 && d.x * d.x + d.y * d.y < 1 }

    // MARK: Its limits

    /// Where the map ends (the web's `maxBounds`), and where while a journey is shown, which may be one abroad: what is free never shows more.
    static let home = GeoBox(west: 4.5, south: 44.9, east: 12.2, north: 48.6), abroad = GeoBox(west: 0, south: 40, east: 17, north: 53)

    private mutating func hold() {
        guard size.x > 0, size.y > 0 else { return }
        (place, zoom) = held(place, zoom)
    }

    /// The nearest a camera may be to a place and a zoom.
    func held(_ p: SIMD2<Double>, _ z: Double) -> (place: SIMD2<Double>, zoom: Double) {
        let from = Self.square(.init(latitude: land.north, longitude: land.west)), to = Self.square(.init(latitude: land.south, longitude: land.east))
        let zoom = min(max(z, MapZoom.min), MapZoom.max)
        let half = SIMD2(size.x - edges[1] - edges[3], size.y - edges[0] - edges[2]) / 2 / (MapZoom.tile * exp2(zoom))
        // (less land than screen: nearer, over the middle of it)
        let scale = 2 * half / (to - from)
        if scale.max() > 1 {
            let mid = (from + to) / 2
            return (SIMD2(scale.x > 1 ? mid.x : p.x, scale.y > 1 ? mid.y : p.y), zoom + log2(scale.max()))
        }
        return (SIMD2(min(max(p.x, from.x + half.x), to.x - half.x), min(max(p.y, from.y + half.y), to.y - half.y)), zoom)
    }
}
