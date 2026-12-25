import CoreLocation
import Foundation
import simd

/// A ride, or a part of it, on the rope that carries it: the timetable's way may be a straight line or only roughly the cableway's, so what counts of it is how far along it one is. That share of the rope between the two stations is where a cabin hangs.
nonisolated struct CablewayRide: Sendable {
    let rope: CablewayRope
    /// Metres along the rope's line where it begins and ends, and of the timetable's way.
    let from: Double, to: Double, length: Double
    /// Which rope of the two: metres to the right of the way up. (Which way round a rope goes is in no open data: it is on the right of the way one goes, as on roads.)
    private var across: Double { to > from ? rope.half : -rope.half }

    /// The ropes a ride goes on, one after the other: where the timetable has one ride over several of them, each has its share of the way. Empty: none is known. (Milliseconds: not for the main thread.)
    /// - Parameter points: the way, from station to station
    static func all(_ points: [CLLocationCoordinate2D], on index: CablewayIndex) -> [CablewayRide] {
        guard let a = points.first, let b = points.last, points.count > 1, LiveGeo.distM(a, b) > 20 else { return [] }
        let lines = index.file.lines(near: a, b), ropes = lines.compactMap { index.ropes[$0] }
        guard !ropes.isEmpty, ropes.count == lines.count else { return [] }
        var ends = [halt(ropes[0], a)]
        for (r, s) in zip(ropes, ropes.dropFirst()) { ends += change(r, s) }
        ends.append(halt(ropes[ropes.count - 1], b))
        let long = zip(points, points.dropFirst()).reduce(0) { $0 + LiveGeo.distM($1.0, $1.1) }, parts = ropes.indices.map { abs(ends[2 * $0 + 1] - ends[2 * $0]) }, all = parts.reduce(0, +)
        guard parts.allSatisfy({ $0 > 1 }) else { return [] }
        return ropes.indices.map { CablewayRide(rope: ropes[$0], from: ends[2 * $0], to: ends[2 * $0 + 1], length: long * parts[$0] / all) }
    }
    private init(rope: CablewayRope, from: Double, to: Double, length: Double) { (self.rope, self.from, self.to, self.length) = (rope, from, to, length) }

    /// Where a stop is on the line, by the rule of `CablewayFile.line(near:_:)`: a stop is on the platform, at the door or at the next lift; at a support only where it is right beside that.
    private static func halt(_ r: CablewayRope, _ c: CLLocationCoordinate2D) -> Double {
        let q = r.frame.metres(c)
        var best = (far: Double.infinity, along: 0.0)
        for s in r.spots {
            let more = s.kind == .station ? 0 : 30.0, far = simd_distance(s.p, q) + more
            if far < min(best.far, s.kind == .station ? .infinity : CablewayFile.farthest.support + more) { best = (far, s.along) }
        }
        return best.along
    }
    /// Where one changes from a rope to the next: along both.
    private static func change(_ r: CablewayRope, _ s: CablewayRope) -> [Double] {
        var best = (far: Double.infinity, ends: [0.0, 0])
        for a in r.spots where a.kind == .station {
            let q = s.frame.metres(r.frame.place(a.p))
            for b in s.spots where b.kind == .station && simd_distance(b.p, q) < best.far { best = (simd_distance(b.p, q), [a.along, b.along]) }
        }
        return best.ends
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
    /// One after the other, and at which metre each begins: 0 is where `now` does.
    private let parts: [CablewayRide], starts: [Double]
    /// From the end of each to the beginning of the next: metres east, north and up, and metres of the way in which half of that is done.
    private let joints: [(east: Double, north: Double, up: Double, long: Double)]
    init(_ now: [CablewayRide], behind: [CablewayRide] = [], next: [CablewayRide] = []) {
        parts = behind + now + next
        var at = -behind.reduce(0) { $0 + $1.length }
        starts = parts.map { p in defer { at += p.length }; return at }
        joints = zip(parts, parts.dropFirst()).map { p, q in
            let a = p.at(p.length), b = q.at(0), d = LiveGeo.xy(b.place, from: a.place), far = hypot(d.x, d.y)
            return far < Self.apart ? (d.x, d.y, b.sea - a.sea, max(Self.joint, far)) : (0, 0, 0, Self.joint)
        }
    }

    /// Metres from a station's end of the rope in which it goes over, at least, and how far apart the two may be.
    static let joint = 12.0, apart = 200.0

    /// - Parameter metres: as `RideWay` counts them: from where `now` begins, by the timetable's way
    func at(_ metres: Double) -> (place: CLLocationCoordinate2D, sea: Double, toward: SIMD2<Double>) {
        let i = starts.lastIndex { $0 <= metres } ?? 0, part = parts[i], m = metres - starts[i], isFirst = m < part.length / 2, k = isFirst ? i - 1 : i, p = part.at(m)
        guard joints.indices.contains(k) else { return p }
        // (the two meet in the middle between their ends)
        let j = joints[k], t = 1 - abs(isFirst ? m : m - part.length) / min(j.long, part.length / 2)
        guard t > 0 else { return p }
        let much = t * t * (3 - 2 * t) / 2 * (isFirst ? -1 : 1)
        return (LiveGeo.offset(p.place, east: j.east * much, north: j.north * much), p.sea + j.up * much, p.toward)
    }

    /// As a line, in the pieces the rope is drawn in.
    static func line(_ parts: [CablewayRide]) -> [CLLocationCoordinate2D] {
        let way = CablewayWay(parts), long = parts.reduce(0) { $0 + $1.length }, n = max(2, Int((long / 25).rounded(.up)))
        return (0...n).map { way.at(long * Double($0) / Double(n)).place }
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
}

/// The rides on ropes that are asked for, by their ways: each is looked for once, away from the main thread.
final class CablewayRides {
    /// Empty: it goes on no rope that is known.
    private var known: [EncodedPath: [CablewayRide]] = [:]
    private struct Hung { var heights: RideHeights?, land: Int?, isWhole: Bool }
    private var ways: [RideWay: Hung] = [:], version = 0
    private var asked: [EncodedPath] = [], work: Task<Void, Never>?
    /// Some have been found: what stands on them is laid out again.
    var changed: () -> Void = {}

    /// - Parameter land: for cabins that go on no rope that is known: they hang on one drawn taut over it, made anew with the land's `version`
    /// - Returns: nil: it goes on no rope that is known, and nothing can be said of the land yet; or it is still being looked for
    func heights(of ride: RideWay, _ index: CablewayIndex, over land: (version: Int, height: (CLLocationCoordinate2D) -> Double?)? = nil) -> RideHeights? {
        if let hit = ways[ride], hit.land == nil || hit.land == land?.version ?? -1 { return hit.heights }
        var needsLand = false, isWhole = true
        func some(_ path: EncodedPath) -> [CablewayRide] {
            guard let all = known[path] else { ask(path, index); isWhole = false; return [] }
            // (a lift stands in a shaft)
            guard all.isEmpty, ride.mode == .cableway else { return all }
            needsLand = true
            return land.flatMap { CablewayRide(path.line.points, over: $0.height) }.map { [$0] } ?? []
        }
        if ways.count > 500 { ways = [:] }
        version += 1
        let now = some(ride.now), behind = ride.behind.map(some) ?? [], next = ride.next.map(some) ?? []
        let h = now.isEmpty ? nil : RideHeights(on: CablewayWay(now, behind: behind, next: next), ride, version: version)
        ways[ride] = Hung(heights: h, land: needsLand ? land?.version ?? -1 : nil, isWhole: isWhole)
        return h
    }

    /// A journey's way as it goes on the ropes: for a line on the map in 3D. nil: it is on none, or still being looked for.
    func way(_ path: EncodedPath, _ index: CablewayIndex) -> [CLLocationCoordinate2D]? {
        guard let all = known[path] else { ask(path, index); return nil }
        return all.isEmpty ? nil : CablewayWay.line(all)
    }

    private func ask(_ path: EncodedPath, _ index: CablewayIndex) {
        if !asked.contains(path) { asked.append(path) }
        guard work == nil else { return }
        work = Task {
            while !asked.isEmpty {
                let paths = asked, all = await Self.find(paths, index)
                for (p, r) in zip(paths, all) { known[p] = r }
                asked.removeFirst(paths.count)
                ways = ways.filter { $0.value.isWhole }
                changed()
            }
            work = nil
        }
    }
    @concurrent private nonisolated static func find(_ paths: [EncodedPath], _ index: CablewayIndex) async -> [[CablewayRide]] { paths.map { CablewayRide.all($0.line.points, on: index) } }
    /// For the tests: until all that was asked for is found.
    func settle() async { await work?.value }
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
