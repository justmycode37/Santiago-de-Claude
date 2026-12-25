import CoreLocation
import Foundation

/// Lays a vehicle's way where it really drives. The engine's ways are the middle lines of OpenStreetMap's tracks and roads,
/// each found for a line's usual run, so three things are off:
/// - a train whose platform is another one that day is laid on the usual track, right through the train that stands there.
///   The boarding points of the two stops are the day's own, and lie less than 3 m from the track they belong to: a way
///   that ends further beside its boarding point is led over to that platform's track before the station.
/// - buses in both directions drive on the one line of the road: each keeps to its right half.
/// - both cars of a funicular go over the same track of the loop half way: each has one for itself (`FunicularTracks`).
nonisolated struct TrackSide: Hashable, Sendable {
    /// The boarding points at the way's start and end, for a train.
    var from: Spot?, to: Spot?
    /// Metres to the right of the line.
    var right = 0.0
    /// A funicular's car, which passes the other one.
    var passes = false

    struct Spot: Hashable, Sendable {
        var latitude: Double, longitude: Double
        init(_ c: CLLocationCoordinate2D) { (latitude, longitude) = (c.latitude, c.longitude) }
    }

    /// Half the way from a road's middle to its edge.
    static let lane = 1.7
    /// Of a way from one stop to the next (nil: that end is not known, or not part of what was sent).
    static func of(_ mode: Kante_V1_Mode, from: CLLocationCoordinate2D?, to: CLLocationCoordinate2D?) -> TrackSide? {
        switch mode {
        case .rail: from == nil && to == nil ? nil : TrackSide(from: from.map(Spot.init), to: to.map(Spot.init))
        case .bus, .onDemand: TrackSide(right: lane)
        case .funicular: TrackSide(passes: true)
        default: nil
        }
    }

    /// Beside its boarding point by less, it is on that point's track; by more, it is another station's.
    private static let own = 3.5, most = 45.0
    /// A platform lies between two tracks from here on (m between a track and the edge on the other).
    private static let island = 8.0, next = 18.0
    /// From a track to the platform's edge beside it.
    private static let edge = 1.7
    /// It lies on the platform's track this far from the stop (half of the longest train), and comes over to it within at least this.
    private static let along = 170.0, over = 180.0

    /// Metres to the right from a line's track to the one of the boarding point `e` metres to its right.
    static func across(_ e: Double) -> Double {
        let d = abs(e)
        guard d > own, d <= most else { return 0 }
        // (over its own platform the track lies behind the edge; the next track, or one at the next platform, before it)
        return (d >= island && d < next ? d + edge : d - edge) * (e < 0 ? -1 : 1)
    }

    func line(_ way: [CLLocationCoordinate2D]) -> LiveLine { passes ? FunicularTracks.app.line(way) : LiveLine(lay(way)) }

    func lay(_ line: [CLLocationCoordinate2D], on funiculars: @autoclosure () -> FunicularTracks = .app) -> [CLLocationCoordinate2D] {
        if passes { return funiculars().lay(line) }
        guard line.count > 1 else { return line }
        let zero = line[0]
        var p = line.map { SIMD2(LiveGeo.xy($0, from: zero)) }
        func lengths() -> [Double] {
            var out = [0.0]
            for (a, b) in zip(p, p.dropFirst()) { out.append(out[out.count - 1] + Self.length(b - a)) }
            return out
        }
        var cum = lengths()
        let total = cum[cum.count - 1]
        guard total > 1 else { return line }
        func at(_ d: Double) -> SIMD2<Double> {
            let k = LiveGeo.segAt(cum, d), l = cum[k] - cum[k - 1]
            return p[k - 1] + (p[k] - p[k - 1]) * (l > 0 ? min(1, max(0, (d - cum[k - 1]) / l)) : 0)
        }
        /// To its right, at a length along it: from a little before to a little after, as its points are a metre off.
        func aside(_ d: Double, _ reach: Double) -> SIMD2<Double> {
            let v = at(min(total, d + reach)) - at(max(0, d - reach)), l = Self.length(v)
            return l > 0 ? SIMD2(v.y, -v.x) / l : .zero
        }
        func off(_ stop: Spot?, _ d: Double) -> Double {
            guard let stop else { return 0 }
            let e = SIMD2(LiveGeo.xy(CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude), from: zero)) - at(d), n = aside(d, 12)
            return abs(e.x * -n.y + e.y * n.x) < 6 ? Self.across(e.x * n.x + e.y * n.y) : 0
        }
        let a = off(from, 0), b = off(to, total)
        guard a != 0 || b != 0 || right != 0 else { return line }
        func reach(_ s: Double) -> (Double, Double) {
            let over = max(Self.over, abs(s) * 12), k = min(1, total / 2 / (Self.along + over))
            return (Self.along * k, over * k)
        }
        let A = reach(a), B = reach(b)
        func share(_ d: Double, _ r: (Double, Double)) -> Double { d <= r.0 ? 1 : d >= r.0 + r.1 ? 0 : (1 + cos(.pi * (d - r.0) / r.1)) / 2 }
        if a != 0 || b != 0 { // points enough to come over smoothly
            var q = [p[0]]
            for k in 1..<p.count {
                let near = a != 0 && cum[k - 1] < A.0 + A.1 || b != 0 && total - cum[k] < B.0 + B.1, n = near ? max(1, Int(((cum[k] - cum[k - 1]) / 15).rounded(.up))) : 1
                for i in 1...n { q.append(p[k - 1] + (p[k] - p[k - 1]) * (Double(i) / Double(n))) }
            }
            p = q
            cum = lengths()
        }
        return p.indices.map { k in
            let d = cum[k], s = right + (a == 0 ? 0 : a * share(d, A)) + (b == 0 ? 0 : b * share(total - d, B))
            let q = s == 0 ? p[k] : p[k] + aside(d, right != 0 ? 4 : 12) * s
            return LiveGeo.offset(zero, east: q.x, north: q.y)
        }
    }

    private static func length(_ v: SIMD2<Double>) -> Double { (v.x * v.x + v.y * v.y).squareRoot() }
}

private nonisolated extension SIMD2<Double> {
    init(_ p: (x: Double, y: Double)) { self.init(p.x, p.y) }
}
