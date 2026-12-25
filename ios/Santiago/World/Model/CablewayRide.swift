import CoreLocation
import Foundation
import simd

/// One way of a ride on the rope that carries it: the timetable's way may be a straight line or only roughly the cableway's, so what counts of it is how far along it one is. That share of the rope between the two stations is where a cabin hangs.
nonisolated struct CablewayRide: Sendable {
    let rope: CablewayRope
    /// Metres along the rope's line where the way begins and ends, and of the way itself.
    let from: Double, to: Double, length: Double
    /// Which rope of the two: metres to the right of the way up. (Which way round a rope goes is in no open data: it is on the right of the way one goes, as on roads.)
    private var across: Double { to > from ? rope.half : -rope.half }

    /// - Parameter points: the way, from station to station
    init?(_ points: [CLLocationCoordinate2D], on index: CablewayIndex) {
        guard let a = points.first, let b = points.last, points.count > 1 else { return nil }
        let long = zip(points, points.dropFirst()).reduce(0) { $0 + LiveGeo.distM($1.0, $1.1) }, straight = LiveGeo.distM(a, b)
        guard straight > 20 else { return nil }
        guard let i = index.file.line(near: a, b), let rope = index.ropes[i] else { return nil }
        // (from station to station, of which a long line has more than two: a stop of the timetable is on the platform or at the door)
        func station(_ c: CLLocationCoordinate2D) -> Double? {
            let q = rope.frame.metres(c)
            return rope.spots.lazy.filter { $0.kind == .station }.min { simd_distance($0.p, q) < simd_distance($1.p, q) }?.along
        }
        guard let from = station(a), let to = station(b), abs(to - from) > 1 else { return nil }
        (self.rope, self.from, self.to, length) = (rope, from, to, long)
    }

    /// Where no rope is known: straight from station to station, over the land.
    init?(_ points: [CLLocationCoordinate2D], over land: (CLLocationCoordinate2D) -> Double?) {
        guard let a = points.first, let b = points.last, let rope = CablewayRope(taut: a, b, over: land) else { return nil }
        (self.rope, from, to, length) = (rope, 0, rope.length, zip(points, points.dropFirst()).reduce(0) { $0 + LiveGeo.distM($1.0, $1.1) })
    }

    /// Where the rope is, how high above the sea, and where the ride goes there (one metre, east and north). Before its beginning and beyond its end it goes straight on, level.
    func at(_ metres: Double) -> (place: CLLocationCoordinate2D, sea: Double, toward: SIMD2<Double>) {
        let s = from + (to - from) * min(1, max(0, metres / length)), way = to > from ? 1.0 : -1, beyond = metres < 0 ? metres : max(0, metres - length)
        // (at a stop on the way the rope goes on)
        let p = rope.at(s + way * beyond, across: across), t = rope.toward(s) * way
        return (rope.frame.place(p.xy), p.z, t)
    }
}

/// A ride on ropes, with the way it came and the one it goes on: in a station it goes over from one rope to the other.
nonisolated final class CablewayWay: Sendable {
    let now: CablewayRide, behind: CablewayRide?, next: CablewayRide?
    init(_ now: CablewayRide, behind: CablewayRide? = nil, next: CablewayRide? = nil) { (self.now, self.behind, self.next) = (now, behind, next) }

    /// Metres from a station's end of the rope in which that is done, and how far apart the two may be.
    static let joint = 12.0, apart = 200.0

    /// - Parameter metres: as `RideWay` counts them: from where `now` begins, by the timetable's way
    func at(_ metres: Double) -> (place: CLLocationCoordinate2D, sea: Double, toward: SIMD2<Double>) {
        if metres < 0, let behind { return Self.near(behind, behind.length + metres, end: behind.length, now, 0) }
        if metres > now.length, let next { return Self.near(next, metres - now.length, end: 0, now, now.length) }
        if metres < now.length / 2 { return Self.near(now, metres, end: 0, behind, behind?.length ?? 0) }
        return Self.near(now, metres, end: now.length, next, 0)
    }

    /// The two ways meet in the middle between their ends.
    private static func near(_ way: CablewayRide, _ metres: Double, end: Double, _ other: CablewayRide?, _ there: Double) -> (place: CLLocationCoordinate2D, sea: Double, toward: SIMD2<Double>) {
        let p = way.at(metres), away = abs(metres - end)
        guard let other, away < joint else { return p }
        let mine = way.at(end), its = other.at(there), d = LiveGeo.xy(its.place, from: mine.place)
        guard hypot(d.x, d.y) < apart else { return p }
        let t = 1 - away / joint, much = t * t * (3 - 2 * t) / 2
        return (LiveGeo.offset(p.place, east: d.x * much, north: d.y * much), p.sea + (its.sea - mine.sea) * much, p.toward)
    }
}

nonisolated extension CablewayIndex {
    /// How high the rope is that goes over a place in some direction, metres above the sea; nil: none does. A look into a table.
    /// - Parameter room: metres it may be beside the place
    func rope(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, room: Double = 12) -> Double? {
        var best: (away: Double, sea: Double)?
        let long = simd_length(toward)
        for i in cells[Self.key(LocalFrame.x(c.longitude), LocalFrame.y(c.latitude))] ?? [] {
            guard let r = ropes[Int(i)], case let p = r.project(c), p.away < r.half + room, p.away < best?.away ?? .infinity else { continue }
            guard long == 0 || abs(simd_dot(r.toward(p.along), toward)) > 0.8 * long else { continue }
            best = (p.away, r.at(p.along).z)
        }
        return best?.sea
    }
    /// A journey's way as it goes on the rope: for a line on the map in 3D. nil: it is on none.
    func way(_ points: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D]? {
        guard let r = CablewayRide(points, on: self) else { return nil }
        // (the pieces the rope is drawn in)
        let n = max(2, Int((r.length / 25).rounded(.up)))
        return (0...n).map { r.at(r.length * Double($0) / Double(n)).place }
    }
}

/// The rides on ropes that are asked for, by their ways: each is looked for once.
final class CablewayRides {
    private var known: [EncodedPath: CablewayRide?] = [:], ways: [RideWay: (heights: RideHeights?, land: Int?)] = [:], version = 0

    /// - Parameter land: for cabins that go on no rope that is known: they hang on one drawn taut over it, made anew with the land's `version`
    /// - Returns: nil: it goes on no rope that is known, and nothing can be said of the land yet
    func heights(of ride: RideWay, _ index: CablewayIndex, over land: (version: Int, height: (CLLocationCoordinate2D) -> Double?)? = nil) -> RideHeights? {
        if let hit = ways[ride], hit.land == nil || hit.land == land?.version ?? -1 { return hit.heights }
        var needsLand = false
        func some(_ path: EncodedPath) -> CablewayRide? {
            if let known = one(path) { return known }
            // (a lift stands in a shaft)
            guard ride.mode == .cableway else { return nil }
            needsLand = true
            return land.flatMap { CablewayRide(path.line.points, over: $0.height) }
        }
        func one(_ path: EncodedPath) -> CablewayRide? {
            if let hit = known[path] { return hit }
            let new = CablewayRide(path.line.points, on: index)
            known[path] = .some(new)
            return new
        }
        if ways.count > 500 { (ways, known) = ([:], [:]) }
        version += 1
        let h = some(ride.now).map { RideHeights(on: CablewayWay($0, behind: ride.behind.flatMap(some), next: ride.next.flatMap(some)), ride, version: version) }
        ways[ride] = (h, needsLand ? land?.version ?? -1 : nil)
        return h
    }
}

/// How far below its rope a cabin's floor hangs.
nonisolated enum CablewayArm {
    /// Metres from the floor of each modelled cabin to the rope in its grip or under its carriage, as `scripts/vehicles/models` has them. (A lift in a shaft hangs on none.)
    static let known: [String: Double] = [
        "neutral-gondola/cabin": 4.7, "neutral-cablecar/cabin": 6.2, "neutral-chair/chair": 3.4,
        "others-eiger/cabin": 6.0, "others-gondola/red": 4.7, "others-gondola/black": 4.7, "others-gondola/silver": 4.7, "others-gondola/blue": 4.7,
        "others-tramway/red": 6.4, "others-tramway/blue": 6.4, "others-tramway/dragon": 6.4,
        "others-entlebuch/rothorn": 8.0, "others-entlebuch/rossweid": 4.7, "others-entlebuch/marbachegg": 4.7, "others-gruetschalp/cabin": 7.9,
    ]
    /// That of a plain cabin without a model.
    static let plain = 6.4
}
