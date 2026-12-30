import CoreLocation
import Foundation

/// A position in an area's files. (Not a `CLLocationCoordinate2D`: the routers look points up by their exact value.)
nonisolated struct SportPoint: Hashable, Sendable {
    var lon: Double
    var lat: Double

    init(_ lon: Double, _ lat: Double) {
        self.lon = lon; self.lat = lat
    }
    init(_ c: CLLocationCoordinate2D) {
        lon = c.longitude; lat = c.latitude
    }

    var trailPoint: [Double] { [lon, lat] }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    var isValid: Bool { lon.isFinite && lat.isFinite && abs(lon) <= 180 && abs(lat) <= 90 }
}

/// An area's box: west, south, east, north.
nonisolated struct SportBox: Hashable, Sendable {
    var west: Double, south: Double, east: Double, north: Double

    init(_ west: Double, _ south: Double, _ east: Double, _ north: Double) {
        self.west = west; self.south = south; self.east = east; self.north = north
    }

    /// Whether p is in the box, or within `margin` (degrees of latitude) of it.
    func contains(_ p: SportPoint, margin: Double = 0) -> Bool {
        let mx = margin / SportGeo.cosLat(p.lat)
        return p.lon >= west - mx && p.lon <= east + mx && p.lat >= south - margin && p.lat <= north + margin
    }

    func intersects(_ o: SportBox) -> Bool {
        west < o.east && east > o.west && south < o.north && north > o.south
    }
    var trailBounds: [Double] { [west, south, east, north] }
    var size: Double { (east - west) * (north - south) }
}

nonisolated enum SportGeo {
    /// Metres a degree of latitude.
    static let mPerDeg = 111_195.0
    /// The longest walk at the start and the end of a route (m).
    static let reachM = 300.0
    /// `reachM` as degrees of latitude: the margin round an area's box.
    static let margin = reachM / mPerDeg

    /// Heights there are on Earth (m), with room for what a barometer is off by.
    static let heights = -500.0 ... 10_000

    static func cosLat(_ lat: Double) -> Double {
        cos(lat * .pi / 180)
    }

    static func distM(_ a: SportPoint, _ b: SportPoint) -> Double {
        hypot((a.lon - b.lon) * cosLat((a.lat + b.lat) / 2), a.lat - b.lat) * mPerDeg
    }

    static func lengthM(_ c: [SportPoint]) -> Double {
        c.count < 2 ? 0 : (1 ..< c.count).reduce(0) { $0 + distM(c[$1 - 1], c[$1]) }
    }

    /// Where p lies beside a line: metres off it, metres along it, and the segment (from point i − 1 to i) and share of it.
    struct Beside: Sendable { var d = Double.infinity, along = 0.0, i = 1, t = 0.0 }

    static func beside(_ c: [SportPoint], _ p: SportPoint) -> Beside {
        let ky = mPerDeg, kx = cosLat(p.lat) * ky
        var best = Beside(), run = 0.0
        guard c.count > 1 else { return best }
        for i in 1 ..< c.count {
            let ax = (c[i - 1].lon - p.lon) * kx, ay = (c[i - 1].lat - p.lat) * ky
            let dx = (c[i].lon - p.lon) * kx - ax, dy = (c[i].lat - p.lat) * ky - ay, len = hypot(dx, dy)
            let t = len > 0 ? max(0, min(1, -(ax * dx + ay * dy) / (len * len))) : 0
            let d = hypot(ax + t * dx, ay + t * dy)
            if d < best.d { best = Beside(d: d, along: run + t * len, i: i, t: t) }
            run += len
        }
        return best
    }

    /// The nearest of `ways` within `maxD` metres of p, and where p lies beside it.
    static func nearestWay(_ ways: [SportWay], _ p: SportPoint, within maxD: Double) -> (way: Int, at: Beside)? {
        var best: (way: Int, at: Beside)?
        for (k, w) in ways.enumerated() {
            let b = beside(w.path, p)
            if b.d < (best?.at.d ?? maxD) { best = (k, b) }
        }
        return best
    }

    /// The point a share t of the way along segment i of a line.
    static func point(_ c: [SportPoint], _ i: Int, _ t: Double) -> SportPoint {
        SportPoint(c[i - 1].lon + (c[i].lon - c[i - 1].lon) * t, c[i - 1].lat + (c[i].lat - c[i - 1].lat) * t)
    }
}
