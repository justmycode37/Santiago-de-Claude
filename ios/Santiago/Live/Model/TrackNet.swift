import CoreLocation
import Foundation
import simd

/// The surveyed tracks as a net: which line goes on into which at the points, and the way a train can take over them from one place to another.
///
/// The engine has one way for each line, over its usual tracks. On a day when the platform is another one the train is led from that platform's own track, over the points that are there, to the way the
/// engine has (`lay`). Where the net has no such way the engine's stays as it is: on another platform's track, but on a track.
nonisolated struct TrackNet: Sendable {
    let tracks: RailTracks
    /// Which lines begin or end at a place.
    private struct End: Sendable { var line: Int32, isLast: Bool }
    private var ends: [UInt64: [End]] = [:]

    private static func key(_ p: SIMD3<Int32>) -> UInt64 { UInt64(UInt32(bitPattern: p.x)) << 32 | UInt64(UInt32(bitPattern: p.y)) }

    init(_ tracks: RailTracks) {
        self.tracks = tracks
        ends.reserveCapacity(tracks.count)
        for l in 0..<Int32(tracks.count) where !tracks.kind(of: l).contains(.funicular) {
            let p = tracks.points(of: l)
            ends[Self.key(p[p.startIndex]), default: []].append(End(line: l, isLast: false))
            ends[Self.key(p[p.endIndex - 1]), default: []].append(End(line: l, isLast: true))
        }
    }

    /// Metres on a plane round a place.
    private struct Plane {
        let zero: CLLocationCoordinate2D, m: SIMD2<Double>
        init(_ zero: CLLocationCoordinate2D) { (self.zero, m) = (zero, SIMD2(LiveGeo.kx(at: zero.latitude), LiveGeo.mPerDeg)) }
        func callAsFunction(_ c: CLLocationCoordinate2D) -> SIMD2<Double> { SIMD2(c.longitude - zero.longitude, c.latitude - zero.latitude) * m }
        func callAsFunction(_ p: SIMD3<Int32>) -> SIMD2<Double> { SIMD2(Double(p.x) / 1e6 - zero.longitude, Double(p.y) / 1e6 - zero.latitude) * m }
        func back(_ p: SIMD2<Double>) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: zero.latitude + p.y / m.y, longitude: zero.longitude + p.x / m.x) }
    }

    /// A line of points with how far along each is.
    private struct Way {
        var points: [SIMD2<Double>], cum: [Double] = [0]
        var length: Double { cum[cum.count - 1] }
        init(_ p: [SIMD2<Double>]) { points = p; for (a, b) in zip(p, p.dropFirst()) { cum.append(cum[cum.count - 1] + simd_distance(a, b)) } }
        func at(_ d: Double) -> SIMD2<Double> {
            let k = LiveGeo.segAt(cum, d), l = cum[k] - cum[k - 1]
            return points[k - 1] + (points[k] - points[k - 1]) * (l > 0 ? min(1, max(0, (d - cum[k - 1]) / l)) : 0)
        }
        /// Which way it goes there, a metre long.
        func toward(_ d: Double) -> SIMD2<Double> { let v = at(min(length, d + 10)) - at(max(0, d - 10)), l = simd_length(v); return l > 0 ? v / l : .zero }
        /// How far a place is from it.
        func away(_ q: SIMD2<Double>) -> Double {
            var best = Double.infinity
            for (a, b) in zip(points, points.dropFirst()) {
                let d = b - a, l = simd_length_squared(d)
                best = min(best, simd_distance_squared(q, a + d * (l > 0 ? simd_clamp(simd_dot(q - a, d) / l, 0, 1) : 0)))
            }
            return best.squareRoot()
        }
    }

    // MARK: A way through the net

    /// A line in the way it is gone through.
    private struct Step: Hashable { var line: Int32, isBack: Bool }

    /// Two lines lead on into each other at a point where they do not turn by more than this (its cosine): no point is as sharp, even as roughly as its curve is drawn here.
    private static let bend = 0.93

    private func shape(_ s: Step, _ plane: Plane) -> [SIMD2<Double>] {
        let p = tracks.points(of: s.line).map { plane($0) }
        return s.isBack ? p.reversed() : p
    }

    /// Which lines a train can go on to at the end of one.
    private func after(_ s: Step, _ shape: [SIMD2<Double>], _ plane: Plane) -> [(Step, [SIMD2<Double>])] {
        let own = tracks.points(of: s.line), end = s.isBack ? own[own.startIndex] : own[own.endIndex - 1], n = shape.count, out = simd_normalize(shape[n - 1] - shape[n - 2])
        return (ends[Self.key(end)] ?? []).compactMap { e in
            guard e.line != s.line else { return nil }
            let next = Step(line: e.line, isBack: e.isLast), p = self.shape(next, plane)
            return simd_dot(out, simd_normalize(p[1] - p[0])) > Self.bend ? (next, p) : nil
        }
    }

    /// The way from a place on one track, setting off in the direction `off`, to a place on another one, reached in the direction `into`: over the points, never back, no longer than `most`, and by the tracks
    /// nearest to the way the engine has.
    private func route(_ a: RailTracks.Place, _ off: SIMD2<Double>, _ b: RailTracks.Place, _ into: SIMD2<Double>, along way: Way, most: Double, _ plane: Plane) -> [SIMD2<Double>]? {
        /// The place on a shape, and the first of its points after it.
        func spot(_ p: RailTracks.Place, _ s: [SIMD2<Double>], _ isBack: Bool) -> (at: SIMD2<Double>, next: Int) {
            let k = isBack ? s.count - 1 - p.point : p.point + 1, q = isBack ? s[k] : s[k - 1], r = isBack ? s[k - 1] : s[k]
            return (q + (r - q) * p.t, k)
        }
        func length(_ s: ArraySlice<SIMD2<Double>>) -> Double { zip(s, s.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) } }
        let first = Step(line: a.line, isBack: simd_dot(a.toward, off) < 0), last = Step(line: b.line, isBack: simd_dot(b.toward, into) < 0)
        let begin = shape(first, plane), from = spot(a, begin, first.isBack), end = shape(last, plane), to = spot(b, end, last.isBack)
        if first == last, from.next < to.next || from.next == to.next && simd_dot(to.at - from.at, end[to.next] - end[to.next - 1]) > 0 { return [from.at] + begin[from.next..<to.next] + [to.at] }

        struct Seen { var cost: Double, metres: Double, from: Step?, shape: [SIMD2<Double>], isDone = false }
        var seen: [Step: Seen] = [:], open: [(cost: Double, step: Step)] = []
        func put(_ s: Step, _ x: Seen) {
            if let was = seen[s], was.cost <= x.cost { return }
            seen[s] = x
            var i = open.count
            while i > 0, open[i - 1].cost < x.cost { i -= 1 }
            open.insert((x.cost, s), at: i)
        }
        let start = [from.at] + begin[from.next...]
        put(first, Seen(cost: length(start[...]), metres: length(start[...]), from: nil, shape: start))
        while let (cost, s) = open.popLast() {
            guard var x = seen[s], !x.isDone, x.cost == cost else { continue }
            x.isDone = true
            seen[s] = x
            if s == last, x.from != nil {
                var out = Array(end[..<to.next]) + [to.at], at = x.from
                while let p = at, let y = seen[p] { out = y.shape.dropLast() + out; at = y.from }
                return out
            }
            for (next, p) in after(s, x.shape, plane) where seen[next]?.isDone != true {
                let l = next == last ? length((end[..<to.next] + [to.at])[...]) : length(p[...])
                guard x.metres + l < most else { continue }
                // (beside the engine's way it counts as longer, on a tram's tracks as well)
                let far = min(1, way.away((p[(p.count - 1) / 2] + p[p.count / 2]) / 2) / 8) * 0.5 + (tracks.kind(of: next.line).contains(.tram) ? 0.5 : 0)
                put(next, Seen(cost: x.cost + l * (1 + far) + 2, metres: x.metres + l, from: s, shape: p))
            }
        }
        return nil
    }

    // MARK: A platform's track

    /// Part of a way between two stops, from the end at the stop in question on.
    struct Part: Sendable {
        var line: [CLLocationCoordinate2D]
        /// Metres of the whole way that lie between that stop and this part, and beyond this part.
        var before = 0.0, beyond = 0.0
        init(from line: [CLLocationCoordinate2D], before: Double = 0, beyond: Double = 0) { (self.line, self.before, self.beyond) = (line, before, beyond) }
        /// Of a way that ends at the stop.
        init(to line: [CLLocationCoordinate2D], after: Double = 0, beyond: Double = 0) { (self.line, before, self.beyond) = (line.reversed(), after, beyond) }
    }

    /// Metres from a stop within which its train is on the engine's way again; how far from its boarding point a platform's track may lie, and how much further than the nearest; how near the engine's way
    /// is to a track it is on; and how much nearer than the next the one of two is that is taken.
    private static let reach = 1500.0, edge = 5.0, clear = 2.0, same = 1.6, sure = 1.0

    /// The track a train stands on at a stop: the one beside its boarding point, over which it can come and go on (`ways`: the way it came and the one it goes on, as far as they are known). nil: that is the one
    /// the engine's way is on, or it is not clear which it is, or no points lead to it. Then both ways stay as they are, so that it leaves from the track it came on.
    func track(at stop: CLLocationCoordinate2D, _ ways: [Part]) -> RailTracks.Place? {
        let ways = ways.compactMap { p -> (way: Way, part: Part, plane: Plane)? in
            guard p.line.count > 1, p.before < Self.reach * 0.8 else { return nil }
            let plane = Plane(stop), way = Way(p.line.map { plane($0) })
            return Self.isLong(way) ? (way, p, plane) : nil
        }
        guard !ways.isEmpty else { return nil }
        func isAlong(_ p: RailTracks.Place) -> Bool { ways.contains { abs(simd_dot(p.toward, $0.way.toward(0))) > 0.7 } }
        let near = tracks.places(near: stop, room: Self.edge).filter { !tracks.kind(of: $0.line).contains(.funicular) && isAlong($0) }
        guard let first = near.first else { return nil }
        // (where one line ends the next one begins: that is one track)
        var all: [RailTracks.Place] = []
        for p in near where p.away < first.away + Self.clear && !all.contains(where: { LiveGeo.distM(place($0), place(p)) < 1 && abs(sea($0) - sea(p)) < 3 }) { all.append(p) }
        func isOn(_ p: RailTracks.Place, _ w: (way: Way, part: Part, plane: Plane)) -> Bool { w.part.before <= 0 && w.way.away(w.plane(place(p))) < Self.same }
        // At some stations tracks lie under others: it is one as high as the line's usual one.
        let usual = ways.filter { $0.part.before <= 0 }.flatMap { w in tracks.places(near: w.plane.back(w.way.at(0)), room: Self.same).map(sea) }
        let level = all.filter { p in usual.contains { abs($0 - sea(p)) < 4 } }
        for some in level.isEmpty || level.count == all.count ? [all] : [level, all] {
            let can = some.filter { p in ways.allSatisfy { isOn(p, $0) || begin($0.way, from: p, before: $0.part.before, room: Self.room($0.way, $0.part.before + $0.part.beyond), $0.plane) != nil } }
            guard let one = can.first else { continue }
            if can.contains(where: { p in ways.allSatisfy { isOn(p, $0) } }) { return nil }
            return can.count > 1 && can[1].away < one.away + Self.sure ? nil : one
        }
        return nil
    }

    func place(_ p: RailTracks.Place) -> CLLocationCoordinate2D {
        let l = tracks.points(of: p.line), a = l[l.startIndex + p.point], b = l[l.startIndex + p.point + 1]
        return CLLocationCoordinate2D(latitude: (Double(a.y) + Double(b.y - a.y) * p.t) / 1e6, longitude: (Double(a.x) + Double(b.x - a.x) * p.t) / 1e6)
    }
    private func sea(_ p: RailTracks.Place) -> Double { let l = tracks.points(of: p.line); return Double(l[l.startIndex + p.point].z) / 20 }

    // MARK: A train's way

    private static func isLong(_ way: Way) -> Bool { way.length > 150 && way.length < 400_000 }
    /// How far from a stop a train may be led, metres; and which share of a way, whose other end may be led as well if it is all of it.
    static let farthest = reach * 1.3
    static func share(_ isWhole: Bool) -> Double { isWhole ? 0.5 : 0.85 }
    private static func room(_ way: Way, _ rest: Double) -> Double { way.length * share(rest < 1) }

    /// The beginning of a way, from its platform's track to where it is on the engine's again: the points, and how many metres of the engine's way they stand for. `before`: metres of the way from the stop to where
    /// this part of it begins.
    private func begin(_ way: Way, from a: RailTracks.Place, before: Double, room: Double, _ plane: Plane) -> (points: [SIMD2<Double>], metres: Double)? {
        let place = plane(place(a))
        guard before > 0 || simd_distance(place, way.at(0)) < 60 else { return nil }
        for d in [1, 0.7, 1.3, 0.45].map({ min(room, $0 * Self.reach - before) }) where d > 100 {
            // (the engine's way is a metre off now and then)
            let into = way.toward(d), at = way.at(d)
            guard let b = tracks.places(near: plane.back(at), room: 3).first(where: { abs(simd_dot($0.toward, into)) > 0.97 }) else { continue }
            let whole = before + d
            guard let r = route(a, before > 0 ? simd_normalize(at - place) : way.toward(0), b, into, along: way, most: whole * 1.08 + 30, plane) else { continue }
            let p = Way(r)
            guard p.length > whole * 0.92 - 30 else { continue }
            // It comes over to the engine's line softly, which lies a little beside the track.
            let beside = at - p.points[p.points.count - 1], soft = min(80, p.length / 3)
            var q: [SIMD2<Double>] = []
            for (k, (u, v)) in zip(p.points, p.points.dropFirst()).enumerated() {
                q.append(u)
                let n = p.cum[k + 1] > p.length - soft ? Int(simd_distance(u, v) / 10) : 0
                for i in 1..<max(1, n) { q.append(u + (v - u) * Double(i) / Double(n)) }
            }
            q.append(p.points[p.points.count - 1])
            let c = Way(q).cum
            q = q.indices.map { k in let x = simd_clamp((c[k] - p.length + soft) / soft, 0, 1); return q[k] + beside * (x * x * (3 - 2 * x)) }
            guard before > 0 else { return (q, d) }
            // Only what comes after the place where this part of the way begins.
            let w = Way(q), cut = before / whole * w.length, k = LiveGeo.segAt(w.cum, cut)
            return ([w.at(cut)] + q[k...], d)
        }
        return nil
    }

    /// The engine's way with its ends on the tracks of the day's platforms (`track`). As long as the engine's, and each place of it as far along: what is a few metres longer over the points is gone over a little
    /// faster. nil: it stays as it is. - Parameters before, after: metres of the whole way that are not in this part of it, from the stop it leaves and to the one it reaches.
    func lay(_ line: [CLLocationCoordinate2D], from: RailTracks.Place?, to: RailTracks.Place?, before: Double = 0, after: Double = 0) -> LiveLine? {
        guard line.count > 1 else { return nil }
        let plane = Plane(line[0]), way = Way(line.map { plane($0) }), back = Way(way.points.reversed()), total = way.length
        guard Self.isLong(way) else { return nil }
        let room = Self.room(way, before + after)
        let a = from.flatMap { begin(way, from: $0, before: before, room: room, plane) }, b = to.flatMap { begin(back, from: $0, before: after, room: room, plane) }
        guard a != nil || b != nil else { return nil }
        var points: [SIMD2<Double>] = [], cum: [Double] = []
        func add(_ p: [SIMD2<Double>], from: Double, _ metres: Double) {
            let w = Way(p), k = w.length > 0 ? metres / w.length : 0
            for i in p.indices where cum.isEmpty || from + w.cum[i] * k > cum[cum.count - 1] + 0.05 { points.append(p[i]); cum.append(from + w.cum[i] * k) }
        }
        let low = a?.metres ?? 0, high = total - (b?.metres ?? 0)
        if let a { add(a.points, from: 0, a.metres) }
        for i in way.points.indices where (a == nil || way.cum[i] > low + 0.05) && (b == nil || way.cum[i] < high - 0.05) { points.append(way.points[i]); cum.append(way.cum[i]) }
        if let b { add(b.points.reversed(), from: high, b.metres) }
        guard points.count > 1 else { return nil }
        // (the plane is a little off over a long way: it is as long as it was measured on the globe)
        let scale = LiveGeo.lengthKm(line) / total
        return LiveLine(points.map { plane.back($0) }, cum: cum.map { $0 * scale })
    }
}
