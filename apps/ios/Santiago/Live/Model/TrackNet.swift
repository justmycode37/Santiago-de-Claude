import CoreLocation
import Foundation
import simd
import Synchronization

/// The surveyed tracks as a net: which line goes on into which at the points, and the way a train can take over them from one place to another.
///
/// The engine has one way for each line, over its usual tracks. On a day when the platform is another one the train is led from that platform's own track, over the points that are there, to the way the
/// engine has (`lay`). Where the net has no such way the engine's stays as it is: on another platform's track, but on a track.
nonisolated struct TrackNet: Sendable {
    let tracks: RailTracks, facts: RailFacts
    /// Which lines begin or end at a place.
    private struct End: Sendable { var line: Int32, isLast: Bool }
    private var ends: [UInt64: [End]] = [:]
    /// The same of the funiculars' lines: no train goes over to them.
    private var ropes: [UInt64: [End]] = [:]

    private static func key(_ p: SIMD3<Int32>) -> UInt64 {
        UInt64(UInt32(bitPattern: p.x)) << 32 |
            UInt64(UInt32(bitPattern: p.y))
    }

    init(_ tracks: RailTracks) {
        self.init(tracks, RailFacts())
    }
    init(_ tracks: RailTracks, _ facts: RailFacts) {
        (self.tracks, self.facts, sides) = (tracks, facts, Sides(tracks.count))
        ends.reserveCapacity(tracks.count)
        for l in 0 ..< Int32(tracks.count) {
            let p = tracks.points(of: l)
            if tracks.kind(of: l).contains(.funicular) {
                ropes[Self.key(p[p.startIndex]), default: []].append(End(line: l, isLast: false))
                ropes[Self.key(p[p.endIndex - 1]), default: []].append(End(line: l, isLast: true))
                continue
            }
            ends[Self.key(p[p.startIndex]), default: []].append(End(line: l, isLast: false))
            ends[Self.key(p[p.endIndex - 1]), default: []].append(End(line: l, isLast: true))
        }
    }

    /// Metres on a plane round a place.
    private struct Plane {
        let zero: CLLocationCoordinate2D, m: SIMD2<Double>
        init(_ zero: CLLocationCoordinate2D) {
            (self.zero, m) = (
                zero,
                SIMD2(LiveGeo.kx(at: zero.latitude), LiveGeo.mPerDeg)
            )
        }
        func callAsFunction(_ c: CLLocationCoordinate2D) -> SIMD2<Double> {
            SIMD2(
                c.longitude - zero.longitude,
                c.latitude - zero.latitude
            ) * m
        }
        func callAsFunction(_ p: SIMD3<Int32>) -> SIMD2<Double> {
            SIMD2(
                Double(p.x) / 1e6 - zero.longitude,
                Double(p.y) / 1e6 - zero.latitude
            ) * m
        }
        func back(_ p: SIMD2<Double>) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(
                latitude: zero.latitude + p.y / m.y,
                longitude: zero.longitude + p.x / m.x
            )
        }
    }

    /// A line of points with how far along each is.
    private struct Way {
        var points: [SIMD2<Double>], cum: [Double] = [0]
        var length: Double { cum[cum.count - 1] }
        init(_ p: [SIMD2<Double>]) {
            points = p; for (a, b) in zip(p, p.dropFirst()) { cum.append(cum[cum.count - 1] + simd_distance(
                a,
                b
            )) }
        }
        init(_ p: [SIMD2<Double>], cum: [Double]) {
            (points, self.cum) = (p, cum)
        }
        func at(_ d: Double) -> SIMD2<Double> {
            let k = LiveGeo.segAt(cum, d), l = cum[k] - cum[k - 1]
            return points[k - 1] + (points[k] - points[k - 1]) * (l > 0 ? min(1, max(0, (d - cum[k - 1]) / l)) : 0)
        }
        /// Which way it goes there, a metre long.
        func toward(_ d: Double) -> SIMD2<Double> {
            let v = at(min(length, d + 10)) - at(max(0, d - 10)),
                l = simd_length(v); return l > 0 ? v / l : .zero
        }
        /// How far a place is from it.
        func away(_ q: SIMD2<Double>) -> Double {
            var best = Double.infinity
            for (a, b) in zip(points, points.dropFirst()) {
                let d = b - a, l = simd_length_squared(d)
                best = min(
                    best,
                    simd_distance_squared(q, a + d * (l > 0 ? simd_clamp(simd_dot(q - a, d) / l, 0, 1) : 0))
                )
            }
            return best.squareRoot()
        }
    }

    // MARK: A way through the net

    /// How many lines are looked at for one way, at most.
    private static let most = 600

    /// A line in the way it is gone through.
    private struct Step: Hashable { var line: Int32, isBack: Bool }

    /// Two lines lead on into each other at a point where they do not turn by more than this (its cosine): no point is as sharp, even as roughly as its curve is drawn here.
    private static let bend = 0.93
    /// The same where only two lines meet, for a way that is followed (`match`).
    private static let corner = 0.7

    private func shape(_ s: Step, _ plane: Plane) -> [SIMD2<Double>] {
        let p = tracks.points(of: s.line).map { plane($0) }
        return s.isBack ? p.reversed() : p
    }

    /// Metres it counts for to leave the straighter line where four of them meet: most such places are plain crossings, some are double slips, and the survey does not say which. So a train turns off
    /// there only where the other ways are longer by that.
    private static let slip = 100.0

    /// Which lines a train can go on to at the end of one, and what that counts for.
    private func after(_ s: Step, _ plane: Plane) -> [(step: Step, shape: [SIMD2<Double>], cost: Double)] {
        // (by the line's own points: of the one it stands on there may be nothing left before it)
        let own = tracks.points(of: s.line), (end, last) = s.isBack ? (own[own.startIndex], own[own.startIndex + 1]) : (
            own[own.endIndex - 1],
            own[own.endIndex - 2]
        )
        let out = simd_normalize(plane(end) - plane(last)), all = ends[Self.key(end)] ?? []
        let on = all.compactMap { e -> (step: Step, shape: [SIMD2<Double>], turn: Double)? in
            guard e.line != s.line else { return nil }
            let next = Step(line: e.line, isBack: e.isLast), p = self.shape(next, plane), turn = simd_dot(
                out,
                simd_normalize(p[1] - p[0])
            )
            return turn > Self.bend ? (next, p, turn) : nil
        }
        let straight = all.count > 3 ? on.map(\.turn).max() ?? 1 : -1
        return on.map { ($0.step, $0.shape, $0.turn < straight ? Self.slip : 0) }
    }

    /// Of two tracks beside each other trains take the left one, all over Switzerland: the right one counts for so much more of its length.
    private static let wrong = 0.4
    /// On which side of each line another one lies beside it, looked up once and kept: 0 not looked yet, 1 none or both, 2 to its left, 3 to its right.
    private final class Sides: Sendable {
        let of: Mutex<[UInt8]>
        init(_ count: Int) {
            of = Mutex([UInt8](repeating: 0, count: count))
        }
    }
    private let sides: Sides
    /// Whether another track lies to the left of this line, going this way, and none to its right.
    private func isRight(_ s: Step) -> Bool {
        let k = Int(s.line)
        var side = sides.of.withLock { $0[k] }
        if side == 0 { side = beside(s.line); sides.of.withLock { [side] in $0[k] = side } }
        return side == (s.isBack ? 3 : 2)
    }
    private func beside(_ line: Int32) -> UInt8 {
        let own = tracks.points(of: line), k = own.startIndex + own.count / 2, plane = Plane(CLLocationCoordinate2D(
            latitude: Double(own[k].y) / 1e6,
            longitude: Double(own[k].x) / 1e6
        ))
        let a = plane(own[k - 1]), b = plane(own[k]), long = simd_distance(a, b)
        guard long > 0 else { return 1 }
        let m = (a + b) / 2, to = (b - a) / long, high = Double(own[k].z) / 20
        var left = false, right = false
        for q in tracks.places(near: plane.back(m), room: 6) where q.line != line && q.away > 2.5 && abs(simd_dot(
            q.toward,
            to
        )) > 0.98 && abs(sea(q) - high) < 4 {
            let v = plane(place(q)) - m
            if to.x * v.y - to.y * v.x > 0 { left = true } else { right = true }
        }
        return left == right ? 1 : left ? 2 : 3
    }

    /// The way from a place on one track, setting off in the direction `off`, to a place on another one, reached in the direction `into`: over the points, never back, no longer than `most`, and by the tracks
    /// nearest to the way the engine has.
    private func route(
        _ a: RailTracks.Place,
        _ off: SIMD2<Double>,
        _ b: RailTracks.Place,
        _ into: SIMD2<Double>,
        along way: Way,
        most: Double,
        _ plane: Plane
    ) -> [SIMD2<Double>]? {
        /// The place on a shape, and the first of its points after it.
        func spot(_ p: RailTracks.Place, _ s: [SIMD2<Double>], _ isBack: Bool) -> (at: SIMD2<Double>, next: Int) {
            let k = isBack ? s.count - 1 - p.point : p.point + 1, q = isBack ? s[k] : s[k - 1],
                r = isBack ? s[k - 1] : s[k]
            return (q + (r - q) * p.t, k)
        }
        func length(_ s: ArraySlice<SIMD2<Double>>) -> Double {
            zip(s, s.dropFirst()).reduce(0) { $0 + simd_distance(
                $1.0,
                $1.1
            ) }
        }
        let first = Step(line: a.line, isBack: simd_dot(a.toward, off) < 0), last = Step(
            line: b.line,
            isBack: simd_dot(b.toward, into) < 0
        )
        let begin = shape(first, plane), from = spot(a, begin, first.isBack), end = shape(last, plane), to = spot(
            b,
            end,
            last.isBack
        )
        if first == last, from.next < to.next || from.next == to.next && simd_dot(
            to.at - from.at,
            end[to.next] - end[to.next - 1]
        ) > 0 { return [from.at] + begin[from.next ..< to.next] + [to.at] }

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
        var looked = 0
        while looked < Self.most, let (cost, s) = open.popLast() {
            guard var x = seen[s], !x.isDone, x.cost == cost else { continue }
            looked += 1
            x.isDone = true
            seen[s] = x
            if s == last, x.from != nil {
                var out = Array(end[..<to.next]) + [to.at], at = x.from
                while let p = at, let y = seen[p] { out = y.shape.dropLast() + out; at = y.from }
                return out
            }
            for (next, p, turn) in after(s, plane) where seen[next]?.isDone != true {
                let l = next == last ? length((end[..<to.next] + [to.at])[...]) : length(p[...])
                guard x.metres + l < most else { continue }
                // (beside the engine's way it counts as longer, on a tram's tracks as well)
                let far = min(1, way.away((p[(p.count - 1) / 2] + p[p.count / 2]) / 2) / 8) * 0.5 +
                    (tracks.kind(of: next.line).contains(.tram) ? 0.5 : 0)
                put(
                    next,
                    Seen(
                        cost: x.cost + l * (1 + far + (isRight(next) ? Self.wrong : 0)) + turn + 2,
                        metres: x.metres + l,
                        from: s,
                        shape: p
                    )
                )
            }
        }
        return nil
    }

    /// The same for a way that is only followed (`match`): without shapes, and what a slip counts for there.
    func after(_ c: Course) -> [(next: Course, cost: Double)] {
        let own = tracks.points(of: c.line), (end, last) = c.isBack ? (own[own.startIndex], own[own.startIndex + 1]) : (
            own[own.endIndex - 1],
            own[own.endIndex - 2]
        ), all = (tracks.kind(of: c.line).contains(.funicular) ? ropes : ends)[Self.key(end)] ?? []
        let m = SIMD2(LiveGeo.kx(at: Double(end.y) / 1e6), LiveGeo.mPerDeg) / 1e6
        func way(_ a: SIMD3<Int32>, _ b: SIMD3<Int32>) -> SIMD2<Double> {
            simd_normalize(SIMD2(
                Double(b.x &- a.x),
                Double(b.y &- a.y)
            ) * m)
        }
        let out = way(last, end), on = all.compactMap { e -> (Course, Double)? in
            guard e.line != c.line else { return nil }
            let p = tracks.points(of: e.line), turn = simd_dot(
                out,
                e.isLast ? way(p[p.endIndex - 1], p[p.endIndex - 2]) : way(p[p.startIndex], p[p.startIndex + 1])
            )
            // (where only two lines meet that is one track, however roughly a tram's curve is drawn there)
            return turn > (all.count == 2 ? Self.corner : Self.bend) ? (Course(line: e.line, isBack: e.isLast), turn) :
                nil
        }
        let straight = all.count > 3 ? on.map(\.1).max() ?? 1 : -1
        return on.map { ($0.0, $0.1 < straight ? 1 : 0) }
    }

    // MARK: Beyond a way's end

    /// Metres of track found beyond a way's end: half of the longest train and a little.
    private static let half = 210.0

    /// Where the survey ends but the tracks go on: at the border in Chiasso and in Iselle. Of the 354 ends of tracks within 210 m of a railway stop's edge these are the only ones that are no end for its trains
    /// (all looked up in OpenStreetMap, December 2026).
    private static let abroad = [
        CLLocationCoordinate2D(latitude: 45.83083, longitude: 9.03452),
        CLLocationCoordinate2D(latitude: 46.20632, longitude: 8.20974)
    ]

    /// The track a way ends on. Where tracks lie under others it is the one it comes along on, further back, where there is only one level: none climbs from one to the other in so few metres.
    private func under(_ line: [CLLocationCoordinate2D]) -> RailTracks.Place? {
        let plane = Plane(line[line.count - 1])
        var last: [SIMD2<Double>] = [], metres = 0.0
        for c in line
            .reversed()
        {
            let q = plane(c); if let l = last.last { metres += simd_distance(l, q) }; last
                .append(q); if metres > 850 { break }
        }
        let way = Way(last)
        func here(_ d: Double) -> [RailTracks.Place] {
            let to = way.toward(d)
            return tracks.places(near: plane.back(way.at(d)), room: 3)
                .filter { !tracks.kind(of: $0.line).contains(.funicular) && abs(simd_dot(
                    $0.toward,
                    to
                )) > 0.97 }
        }
        let step = 40.0
        var all = [here(0)], high: Double?
        guard !all[0].isEmpty else { return nil }
        // (in between the way may lie a little further from the tracks)
        while let last = all.last, last.isEmpty || last.contains(where: { abs(sea($0) - sea(last[0])) > 4 }),
              Double(all.count) * step < min(
                  way.length,
                  800
              ) { all.append(here(Double(all.count) * step)) }
        for some in all
            .reversed() { if let p = high.flatMap({ h in
            some.min { abs(sea($0) - h) < abs(sea($1) - h) } }) ?? some.first { high = sea(p) } }
        // (of one level it is the nearest)
        return all[0].first { p in high.map { abs(sea(p) - $0) < 4 } ?? true }
    }

    /// The track a way ends on, further on from its end (`line`'s last point): what stands there with half its length beyond the stop lies on it. Straight on at points. As far as it goes: a line
    /// goes straight on from its end, at a buffer as well as where the way ends on no track. `ends`: how many metres of track there are, if it is a track that ends there.
    func beyond(_ line: [CLLocationCoordinate2D]) -> (line: [CLLocationCoordinate2D], ends: Double?) {
        // (its last metres tell which way it goes)
        var tail: [CLLocationCoordinate2D] = [], metres = 0.0
        for c in line
            .reversed()
        {
            if let last = tail.last { metres += LiveGeo.distM(last, c) }; tail.append(c); if metres > 30 { break }
        }
        guard let zero = tail.first, metres > 1 else { return (line, nil) }
        let plane = Plane(zero), into = -Way(tail.map { plane($0) }).toward(0), straight = [zero, plane.back(into * 10)]
        guard let p = under(line) else { return (straight, nil) }
        var step = Step(line: p.line, isBack: simd_dot(p.toward, into) < 0), own = shape(step, plane)
        let k = step.isBack ? own.count - 1 - p.point : p.point + 1, beside = -plane(place(p))
        var out = [plane(place(p))] + own[k...], seen: Set<Int32> = [p.line], isEnd = false
        func length() -> Double {
            zip(out, out.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
        }
        while length() < Self.half {
            // (both ways from points begin alike: which is the straight one shows further on)
            let end = own[own.count - 1], toward = simd_normalize(end - Way(own).at(max(0, Way(own).length - 20)))
            func turn(_ s: [SIMD2<Double>]) -> Double {
                simd_dot(toward, simd_normalize(Way(s).at(40) - s[0]))
            }
            guard let next = after(step, plane).filter({ !seen.contains($0.step.line) })
                .max(by: { turn($0.shape) < turn($1.shape) })
            else {
                // (at a buffer there is no other line: where there is one the survey only has a gap or a sharper corner)
                let own = tracks.points(of: step.line),
                    high = Double(own[step.isBack ? own.startIndex : own.endIndex - 1].z) / 20
                isEnd = !tracks.places(near: plane.back(end), room: 2)
                    .contains { !seen.contains($0.line) && abs(sea($0) - high) < 5 } && !Self.abroad
                    .contains { LiveGeo.distM(
                        $0,
                        plane.back(end)
                    ) < 100 }
                break
            }
            (step, own) = (next.step, next.shape)
            seen.insert(step.line)
            out += own.dropFirst()
        }
        let way = Way(out), ends = isEnd && way.length < Self.half ? way.length : nil
        guard way.length > 1 else { return (straight, ends) }
        // (from the way's own end, which may lie a little beside the track, softly over to it)
        let n = Int((min(way.length, Self.half) / 10).rounded(.up)), to = min(way.length, Self.half)
        return ((0 ... n).map { i in
            let d = to * Double(i) / Double(n), x = max(0, 1 - d / 40)
            return plane.back(way.at(d) + beside * (x * x * (3 - 2 * x)))
        }, ends)
    }

    // MARK: A platform's track

    /// Part of a way between two stops, from the end at the stop in question on.
    struct Part: Sendable {
        var line: [CLLocationCoordinate2D]
        /// Metres of the whole way that lie between that stop and this part, and beyond this part.
        var before = 0.0, beyond = 0.0
        /// It ends at the stop.
        let isInto: Bool
        /// How far along each point is, km.
        let cum: [Double]
        init(from line: [CLLocationCoordinate2D], before: Double = 0, beyond: Double = 0) {
            self.init(
                from: LiveLine(line),
                before: before,
                beyond: beyond
            )
        }
        init(from line: LiveLine, before: Double = 0, beyond: Double = 0) {
            (
                self.line,
                cum,
                self.before,
                self.beyond,
                isInto
            ) = (line.points, line.cum, before, beyond, false)
        }
        /// Of a way that ends at the stop.
        init(to line: [CLLocationCoordinate2D], after: Double = 0, beyond: Double = 0) {
            self.init(
                to: LiveLine(line),
                after: after,
                beyond: beyond
            )
        }
        init(to line: LiveLine, after: Double = 0, beyond: Double = 0) {
            let length = line.lengthKm
            (self.line, cum, before, self.beyond, isInto) = (
                line.points.reversed(),
                line.cum.reversed().map { length - $0 },
                after,
                beyond,
                true
            )
        }
    }
    /// The points of a way from a stop's track to where it is on the engine's again, and how many metres of the engine's they stand for.
    struct Lead: Sendable { var points: [CLLocationCoordinate2D], metres: Double }
    /// The track a train stands on at a stop, and how it comes there and goes on: what is not led is on it already, or not known.
    struct Track: Sendable {
        var place: RailTracks.Place, into: Lead? = nil, out: Lead? = nil
        fileprivate mutating func set(_ l: Lead?, _ p: Part) {
            if p.isInto { into = l } else { out = l }
        }
    }

    /// Metres from a stop within which its train is on the engine's way again; how far from its boarding point a platform's track may lie, and how much further than the nearest; how near the engine's way
    /// is to a track it is on; and how much nearer than the next the one of two is that is taken.
    private static let reach = 1500.0, edge = 5.0, clear = 2.0, same = 1.6, sure = 1.0
    /// A part of a way that begins further from the stop than this is not led there; how far from it a train is led at most.
    private static let nearest = reach * 0.8, farthest = reach * 1.3

    /// Metres of a part of a way that may be led, `total` long: up to the middle of the whole way if its other end is near its stop too, so that the two never meet.
    private static func room(_ total: Double, _ before: Double,
                             _ beyond: Double) -> Double
    {
        before < nearest && beyond < nearest ? (
            total + beyond - before
        ) / 2 : total *
            0.85
    }
    /// Metres from its two stops within which a part of a way, `len` metres long as a whole, may be led.
    static func led(_ start: Double, _ end: Double, of len: Double) -> (from: Double, to: Double) {
        let before = start * len, after = (1 - end) * len, total = (end - start) * len
        return (min(farthest, before + room(total, before, after)), min(farthest, after + room(total, after, before)))
    }

    /// The track a train stands on at a stop: the one beside its boarding point, over which it can come and go on (`ways`: the way it came and the one it goes on, as far as they are known). nil: that is the one
    /// the engine's way is on, or it is not clear which it is, or no points lead to it. Then both ways stay as they are, so that it leaves from the track it came on.
    /// - Parameter side: of a boarding point between two tracks, which of them
    func track(at stop: CLLocationCoordinate2D, _ parts: [Part], side: Int = 0) -> Track? {
        typealias Known = (way: Way, part: Part, room: Double)
        let plane = Plane(stop)
        let ways = parts.compactMap { p -> Known? in
            guard p.line.count > 1, p.before < Self.nearest else { return nil }
            let cum = p.cum.map { $0 * 1000 }, total = cum[cum.count - 1]
            guard total > 150, total < 400_000 else { return nil }
            // (only what a train may be led along: the rest may go through half the country)
            let n = min(cum.count, LiveGeo.segAt(cum, Self.farthest + 100) + 1)
            return (Way(p.line[..<n].map { plane($0) }, cum: Array(cum[..<n])), p, Self.room(total, p.before, p.beyond))
        }
        guard !ways.isEmpty else { return nil }
        func isAlong(_ p: RailTracks.Place) -> Bool {
            ways.contains { abs(simd_dot(p.toward, $0.way.toward(0))) > 0.7 }
        }
        let near = tracks.places(near: stop, room: Self.edge)
            .filter { !tracks.kind(of: $0.line).contains(.funicular) && isAlong($0) }
        // (what is known of the platform goes before what lies nearest)
        let told = facts.platforms?[stop] ?? [],
            own = told.isEmpty ? nil : tracks.places(near: stop, room: 30).first { $0.line == told[min(
                side,
                told.count - 1
            )] && isAlong($0) }
        guard let first = own ?? near.first else { return nil }
        // (where one line ends the next one begins: that is one track)
        var all: [RailTracks.Place] = own.map { [$0] } ?? []
        for p in near where own == nil && p.away < first.away + Self.clear && !all.contains(where: { LiveGeo.distM(
            place($0),
            place(p)
        ) < 1 && abs(sea($0) - sea(p)) < 3 }) { all.append(p) }
        func isOn(_ p: RailTracks.Place,
                  _ w: Known) -> Bool
        {
            w.part.before <= 0 && w.way.away(plane(place(p))) < Self.same
        }
        // At some stations tracks lie under others: it is one as high as the line's usual one.
        let usual = ways.filter { $0.part.before <= 0 }.flatMap { w in tracks.places(
            near: plane.back(w.way.at(0)),
            room: Self.same
        ).map(sea) }
        let level = all.filter { p in usual.contains { abs($0 - sea(p)) < 4 } }
        for some in level.isEmpty || level.count == all.count ? [all] : [level, all] {
            var can: [Track] = []
            for p in some {
                let to = ways.filter { !isOn(p, $0) }
                var t = Track(place: p), isLed = true
                for w in to {
                    guard let l = begin(w.way, from: p, before: w.part.before, room: w.room, plane)
                    else { isLed = false; break }
                    t.set(l, w.part)
                }
                guard isLed else { continue }
                if to.isEmpty { return nil }
                can.append(t)
            }
            guard var one = can.first else { continue }
            if can.count > 1, can[1].place.away < one.place.away + Self.sure { return nil }
            for w in ways where isOn(one.place, w) { one.set(
                begin(w.way, from: one.place, before: w.part.before, room: w.room, plane),
                w.part
            ) }
            return one
        }
        return nil
    }

    func place(_ p: RailTracks.Place) -> CLLocationCoordinate2D {
        let l = tracks.points(of: p.line), a = l[l.startIndex + p.point], b = l[l.startIndex + p.point + 1]
        return CLLocationCoordinate2D(
            latitude: (Double(a.y) + Double(b.y - a.y) * p.t) / 1e6,
            longitude: (Double(a.x) + Double(b.x - a.x) * p.t) / 1e6
        )
    }
    private func sea(_ p: RailTracks.Place) -> Double {
        let l = tracks.points(of: p.line), a = Double(l[l.startIndex + p.point].z),
            b = Double(l[l.startIndex + p.point + 1].z)
        return (a + (b - a) * p.t) / 20
    }

    // MARK: A train's way

    /// The beginning of a way, from its platform's track to where it is on the engine's again. - Parameter before: metres of the way from the stop to where this part of it begins.
    private func begin(_ way: Way, from a: RailTracks.Place, before: Double, room: Double, _ plane: Plane) -> Lead? {
        let place = plane(place(a)), high = sea(a)
        guard before > 0 || simd_distance(place, way.at(0)) < 60 else { return nil }
        var tried: [Double] = []
        for d in [1, 0.7, 1.3, 0.45].map({ min(room, $0 * Self.reach - before) }) where d > 100 && !tried.contains(d) {
            tried.append(d)
            // (the engine's way is a metre off now and then; and where one track lies over another it is the one as high as the platform, if points lead there)
            let into = way.toward(d), at = way.at(d), whole = before + d
            let there = tracks.places(near: plane.back(at), room: 3).filter { abs(simd_dot($0.toward, into)) > 0.97 }
            guard let first = there.first else { continue }
            let over = there.first { abs(sea($0) - sea(first)) > 4 }, aims = [first] + (over.map { [$0] } ?? [])
            guard let r = aims.sorted(by: { abs(sea($0) - high) < abs(sea($1) - high) }).lazy.compactMap({ b in
                route(
                    a,
                    before > 0 ? simd_normalize(at - place) : way.toward(0),
                    b,
                    into,
                    along: way,
                    most: whole * 1.08 + 30,
                    plane
                )
            }).first else { continue }
            let p = Way(r)
            guard p.length > whole * 0.92 - 30 else { continue }
            // It comes over to the engine's line softly, which lies a little beside the track.
            let beside = at - p.points[p.points.count - 1], soft = min(80, p.length / 3)
            var q: [SIMD2<Double>] = []
            for (k, (u, v)) in zip(p.points, p.points.dropFirst()).enumerated() {
                q.append(u)
                let n = p.cum[k + 1] > p.length - soft ? Int(simd_distance(u, v) / 10) : 0
                for i in 1 ..< max(1, n) { q.append(u + (v - u) * Double(i) / Double(n)) }
            }
            q.append(p.points[p.points.count - 1])
            let c = Way(q).cum
            q = q.indices
                .map { k in
                    let x = simd_clamp((c[k] - p.length + soft) / soft, 0, 1); return q[k] + beside *
                        (x * x * (3 - 2 * x))
                }
            guard before > 0 else { return Lead(points: q.map(plane.back), metres: d) }
            // Only what comes after the place where this part of the way begins.
            let w = Way(q), cut = before / whole * w.length, k = LiveGeo.segAt(w.cum, cut)
            return Lead(points: ([w.at(cut)] + q[k...]).map(plane.back), metres: d)
        }
        return nil
    }

    /// The engine's way with its ends on the tracks of the day's platforms (`track`). As long as the engine's, and each place of it as far along: what is a few metres longer over the points is gone over a little
    /// faster. nil: it stays as it is.
    func lay(_ line: [CLLocationCoordinate2D], from: Track?, to: Track?) -> LiveLine? {
        lay(
            LiveLine(line),
            from: from,
            to: to
        )
    }
    func lay(_ way: LiveLine, from: Track?, to: Track?) -> LiveLine? {
        let a = from?.out, b = to?.into, line = way.points
        guard line.count > 1, a != nil || b != nil else { return nil }
        let own = way.cum, low = (a?.metres ?? 0) / 1000, high = own[own.count - 1] - (b?.metres ?? 0) / 1000,
            least = 0.00005
        var points: [CLLocationCoordinate2D] = [], cum: [Double] = []
        func add(_ p: [CLLocationCoordinate2D], from: Double, _ metres: Double) {
            let c = LiveGeo.cumKm(p), length = c[c.count - 1], k = length > 0 ? metres / 1000 / length : 0
            for i in p.indices
                where cum
                .isEmpty || from + c[i] * k > cum[cum.count - 1] +
                least { points.append(p[i]); cum.append(from + c[i] * k) }
        }
        if let a { add(a.points, from: 0, a.metres) }
        for i in line.indices
            where (a == nil || own[i] > low + least) &&
            (b == nil || own[i] < high - least) { points.append(line[i]); cum.append(own[i]) }
        if let b { add(b.points.reversed(), from: high, b.metres) }
        return points.count > 1 ? LiveLine(points, cum: cum) : nil
    }
}
