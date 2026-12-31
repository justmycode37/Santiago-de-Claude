import CoreLocation
import Foundation

/// Plane geometry on the map for following a trip (apps/web/src/geo.ts): distances, bearings and a line measured along its length.
/// One Earth, a sphere of 6371 km: everything flat measures a degree of latitude as `mPerDeg` and a degree of longitude
/// as that times cos(lat). Over the few kilometres this is used for, that is within 0.3 % of the ellipsoid.
nonisolated enum LiveGeo {
    static let earthM = 6_371_000.0
    static let rad = Double.pi / 180
    /// Metres a degree of latitude (and of longitude at the equator).
    static let mPerDeg = earthM * rad

    /// Metres a degree of longitude at a latitude.
    static func kx(at lat: Double) -> Double {
        mPerDeg * cos(lat * rad)
    }

    /// Great-circle km between two points.
    static func distKm(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dLat = (b.latitude - a.latitude) * rad, dLon = (b.longitude - a.longitude) * rad
        let h = pow(sin(dLat / 2), 2) + cos(a.latitude * rad) * cos(b.latitude * rad) * pow(sin(dLon / 2), 2)
        return 2 * (earthM / 1000) * asin(min(1, h.squareRoot()))
    }

    /// Metres between two points near each other (flat, at their mean latitude).
    static func distM(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        hypot((b.longitude - a.longitude) * kx(at: (a.latitude + b.latitude) / 2), (b.latitude - a.latitude) * mPerDeg)
    }

    /// Which way b lies from a: degrees clockwise from north, 0 ≤ deg < 360 (flat; 0 for the same point).
    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let deg = atan2(
            (b.longitude - a.longitude) * cos((a.latitude + b.latitude) / 2 * rad),
            b.latitude - a.latitude
        ) / rad
        return norm(deg)
    }

    /// The point `east` and `north` metres from p (flat).
    static func offset(_ p: CLLocationCoordinate2D, east: Double, north: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: p.latitude + north / mPerDeg,
            longitude: p.longitude + east / kx(at: p.latitude)
        )
    }

    /// Metres east and north of `origin` (flat).
    static func xy(_ p: CLLocationCoordinate2D, from origin: CLLocationCoordinate2D) -> (x: Double, y: Double) {
        ((p.longitude - origin.longitude) * kx(at: origin.latitude), (p.latitude - origin.latitude) * mPerDeg)
    }

    /// A direction normalised to 0 ≤ deg < 360.
    static func norm(_ deg: Double) -> Double {
        let d = deg.truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }

    /// The signed difference a − b between two directions, −180 < d ≤ 180.
    static func angDiff(_ a: Double, _ b: Double) -> Double {
        var d = norm(a - b)
        if d > 180 { d -= 360 }
        return d
    }

    /// The angle between two directions, 0…180.
    static func turn(_ a: Double, _ b: Double) -> Double {
        abs(angDiff(a, b))
    }

    // MARK: A line measured along its length (km)

    /// A line's cumulative lengths (km): cum[k] from its start to point k; the last entry is the length.
    static func cumKm(_ pts: [CLLocationCoordinate2D]) -> [Double] {
        var out = [0.0]
        if pts.count < 2 { return out }
        for k in 1 ..< pts.count { out.append(out[k - 1] + distKm(pts[k - 1], pts[k])) }
        return out
    }

    static func lengthKm(_ pts: [CLLocationCoordinate2D]) -> Double {
        cumKm(pts).last ?? 0
    }

    /// The segment (from point k − 1 to k, 1 ≤ k ≤ n − 1) holding km along a line measured as `cum`: the first that
    /// reaches it (binary search; the first or last segment where km lies before or past the line).
    static func segAt(_ cum: [Double], _ km: Double) -> Int {
        var lo = 1, hi = max(1, cum.count - 1)
        while lo < hi {
            let mid = (lo + hi) >> 1
            if cum[mid] < km { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The point km along a line measured as `cum` (clamped to the line). The line must have a point.
    static func pointAt(_ pts: [CLLocationCoordinate2D], _ cum: [Double], km: Double) -> CLLocationCoordinate2D {
        guard pts.count >= 2 else { return pts[0] }
        let k = segAt(cum, km), a = pts[k - 1], b = pts[k], l = cum[k] - cum[k - 1]
        let t = l > 0 && km > cum[k - 1] ? min(1, (km - cum[k - 1]) / l) : 0
        return CLLocationCoordinate2D(
            latitude: a.latitude + (b.latitude - a.latitude) * t,
            longitude: a.longitude + (b.longitude - a.longitude) * t
        )
    }

    /// Where p lies off the segment a→b: metres from it, and how far along it (0…1) its nearest point is.
    static func project(_ p: CLLocationCoordinate2D, onSegment a: CLLocationCoordinate2D,
                        _ b: CLLocationCoordinate2D) -> (d: Double, t: Double)
    {
        let kx = kx(at: p.latitude), ky = mPerDeg
        let ax = (a.longitude - p.longitude) * kx, ay = (a.latitude - p.latitude) * ky
        let dx = (b.longitude - a.longitude) * kx, dy = (b.latitude - a.latitude) * ky
        let l2 = dx * dx + dy * dy
        let t = l2 > 0 ? min(1, max(0, -(ax * dx + ay * dy) / l2)) : 0
        return (hypot(ax + dx * t, ay + dy * t), t)
    }

    /// Where p lies along a line measured as `cum`: km along it and metres off it, at its nearest point; `i`: that
    /// point's segment. Only from km `from` on, when given (a line that passes the same place twice). nil for a line
    /// with no points.
    static func project(
        _ p: CLLocationCoordinate2D,
        onto pts: [CLLocationCoordinate2D],
        _ cum: [Double],
        from: Double = -.infinity
    ) -> (km: Double, d: Double, i: Int)? {
        if pts.isEmpty { return nil }
        if pts.count == 1 { return from <= 0 ? (0, distM(p, pts[0]), 0) : nil }
        var best: (km: Double, d: Double, i: Int)?
        let kx = kx(at: p.latitude), ky = mPerDeg
        for j in 0 ..< (pts.count - 1) {
            if cum[j + 1] < from { continue }
            let a = pts[j], b = pts[j + 1]
            let ax = (a.longitude - p.longitude) * kx, ay = (a.latitude - p.latitude) * ky
            let dx = (b.longitude - a.longitude) * kx, dy = (b.latitude - a.latitude) * ky
            let l2 = dx * dx + dy * dy
            var t = l2 > 0 ? min(1, max(0, -(ax * dx + ay * dy) / l2)) : 0
            var km = cum[j] + t * (cum[j + 1] - cum[j])
            if km < from { km = from; t = cum[j + 1] > cum[j] ? (from - cum[j]) / (cum[j + 1] - cum[j]) : 0 }
            let d = hypot(ax + dx * t, ay + dy * t)
            if best == nil || d < best!.d - 1e-9 { best = (km, d, j) }
        }
        return best
    }
}

/// A line laid along its length: its points and their cumulative km, measured once.
nonisolated struct LiveLine: Sendable {
    var points: [CLLocationCoordinate2D]
    var cum: [Double]
    /// Of a funicular's: where it begins and ends on its track, and where the middle of the loop is, metres along that track of `length`.
    struct Loop: Sendable { var from: Double, to: Double, middle: Double, length: Double }
    var loop: Loop?
    /// Of one laid on the survey, for each point whether what leads to it is in a tunnel (1), on a bridge (2) or neither (0). nil: not known.
    var levels: [Int]?

    init(_ points: [CLLocationCoordinate2D]) {
        self.points = points
        self.cum = LiveGeo.cumKm(points)
    }
    /// One that is measured otherwise than by its own length: `cum` as another way's, which it stands for.
    init(_ points: [CLLocationCoordinate2D], cum: [Double], levels: [Int]? = nil) {
        (self.points, self.cum, self.levels) = (points, cum, levels)
    }
    init(_ points: [CLLocationCoordinate2D], levels: [Int]?) {
        self.init(points)
        self.levels = levels
    }

    var lengthKm: Double { cum.last ?? 0 }
    var isEmpty: Bool { points.isEmpty }
    func point(atKm km: Double) -> CLLocationCoordinate2D? {
        points.isEmpty ? nil : LiveGeo
            .pointAt(points, cum, km: km)
    }
    /// From one place on it to another, km along it.
    func part(_ a: Double, _ b: Double) -> LiveLine {
        guard points.count > 1 else { return self }
        let inside = points.indices.filter { cum[$0] > a && cum[$0] < b }
        return LiveLine(
            [LiveGeo.pointAt(points, cum, km: a)] + inside.map { points[$0] } + [LiveGeo.pointAt(points, cum, km: b)],
            cum: [0] + inside.map { cum[$0] - a } + [max(0, b - a)]
        )
    }
    func project(_ p: CLLocationCoordinate2D, from: Double = -.infinity) -> (km: Double, d: Double, i: Int)? {
        LiveGeo.project(p, onto: points, cum, from: from)
    }
    /// The point at a share (0…1) of the line's length.
    func point(atShare f: Double) -> CLLocationCoordinate2D? {
        point(atKm: min(1, max(0, f)) * lengthKm)
    }
}
