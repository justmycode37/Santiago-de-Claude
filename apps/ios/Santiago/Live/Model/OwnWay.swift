import CoreLocation
import Foundation

/// The way of the vehicle someone is on, stop after stop, as one line that is measured in metres: where the phone is becomes one number on it, and so does the vehicle. It is made of the hops that the engine's answers tell
/// of (`take`), or of all of a planned ride at once, and grows as the vehicle goes on. A place on it is the middle of the vehicle: at a stop it stands at the end of a piece.
nonisolated struct OwnWay: Sendable {
    /// From one stop to the next.
    struct Piece: Sendable {
        /// The stop it leads to, by its number in the trip.
        var seq: Int
        /// As the map draws one that drives on it: without what comes before and after.
        var hop: VehicleHop
        /// Metres of all of it, and where it begins.
        var length: Double, start = 0.0
        /// Its times are known.
        var isTimed: Bool
        var end: Double { start + length }
        fileprivate var line: LiveLine
    }
    /// A part of the way without a stop where it turns round: a train that does goes back over the tracks it stands on.
    fileprivate struct Run: Sendable {
        var pieces: Range<Int>, points: [CLLocationCoordinate2D] = [], at: [Double] = []
        /// Nothing is known of the way from the point before to this one.
        var gaps: Set<Int> = []
    }
    private(set) var pieces: [Piece] = []
    private var runs: [Run] = []
    let mode: Kante_V1_Mode

    init(mode: Kante_V1_Mode) {
        self.mode = mode
    }

    var isEmpty: Bool { pieces.isEmpty }
    var start: Double { pieces.first?.start ?? 0 }
    var end: Double { pieces.last?.end ?? 0 }
    /// Metres that are looked at beyond both ends of a run: half of the longest train.
    static let beyond = 210.0
    /// So many pieces that lie behind are kept.
    private static let most = 8

    // MARK: What it is made of

    /// A place that stays the same when the way before it becomes longer or shorter.
    struct Mark: Sendable { var seq: Int, share: Double }

    /// Takes the hops an answer tells of. - Returns: false: they have nothing to do with what was known, and it begins anew with them.
    @discardableResult mutating func take(_ v: VehicleHop) -> Bool {
        take([v])
    }

    @discardableResult mutating func take(_ all: [VehicleHop], base: Int = 0) -> Bool {
        var joins = true
        for v in all {
            var new: [Piece] = []
            let seq = v.nextSeq + base
            if v.standing {
                if let w = v.behind, let p = Self.piece(v, seq, w, from: nil, to: v.from, times: nil) { new.append(p) }
            } else {
                if let w = v.behind, !pieces.contains(where: { $0.seq < seq }), let p = Self.piece(
                    v,
                    seq - 1,
                    w,
                    from: nil,
                    to: v.from,
                    times: nil
                ) { new.append(p) }
                if let p = Self
                    .piece(v, seq, v.way ?? HopWayData(), from: v.from, to: v.to, times: (v.dep, v.arr))
                {
                    new.append(p)
                }
            }
            if let o = v.onward, let p = Self.piece(
                v,
                o.nextSeq + base,
                o.way,
                from: v.standing ? v.from : v.to,
                to: o.to,
                times: (o.dep, o.arr)
            ) { new.append(p) }
            for p in new where !put(p) { (pieces, joins) = ([p], false) }
        }
        lay()
        return joins
    }

    private static func piece(
        _ v: VehicleHop,
        _ seq: Int,
        _ way: HopWayData,
        from: CLLocationCoordinate2D?,
        to: CLLocationCoordinate2D,
        times: (dep: Double, arr: Double)?
    ) -> Piece? {
        var line = way.path?.line, way = way
        if (line?.points.count ?? 0) < 2 {
            guard let from, LiveGeo.distM(from, to) > 1 else { return nil }
            (line, way.path, way.start, way.end) = (LiveLine([from, to]), nil, 0, 1)
        }
        guard let line, way.end > way.start, line.lengthKm > 0.001 else { return nil }
        let length = line.lengthKm * 1000 / (way.end - way.start)
        if way
            .motion ==
            nil { way.motion = OwnMotion.of(v.mode).hop(length, seconds: times.map { $0.arr - $0.dep } ?? 0) }
        var hop = VehicleHop(
            from: from ?? line.points[0],
            to: to,
            dep: times?.dep ?? 0,
            arr: times?.arr ?? 0,
            nextSeq: seq,
            way: way,
            mode: v.mode
        )
        (hop.lineName, hop.onRequest) = (v.lineName, v.onRequest && seq == v.nextSeq)
        return Piece(seq: seq, hop: hop, length: length, isTimed: times != nil, line: line)
    }

    /// Puts one where it belongs. false: it leads neither on from the last one nor to the first one.
    private mutating func put(_ p: Piece) -> Bool {
        guard let first = pieces.first, let last = pieces.last else { pieces = [p]; return true }
        let near = mode == .rail ? 1000.0 : 300
        if let k = pieces.firstIndex(where: { $0.seq == p.seq }) {
            var old = pieces[k]
            guard LiveGeo.distM(old.hop.to, p.hop.to) < near else { return false }
            if p.hop.onRequest { old.hop.onRequest = true }
            if p.isTimed {
                (old.hop.dep, old.hop.arr, old.isTimed) = (p.hop.dep, p.hop.arr, true)
                // (how fast it goes hangs on them: else one that has more time now would be there early and wait before the stop)
                old.hop.way!.motion = p.hop.way!.motion
            }
            // (all of it is kept as it was: of one known in part more may have come, or a train goes to another platform now)
            let a = old.hop.way!, b = p.hop.way!, isOther = !(b.path == a.path)
            // (of a long one the engine tells only the part around the vehicle, another one each time)
            if isOther, a.path != nil, let (way, line) = Self.joined(a, old.line, b, p.line, metres: old.length) {
                (old.hop.way, old.line, old.length) = (way, line, line.lengthKm * 1000 / (way.end - way.start))
            } else if isOther,
                      b.end - b.start > a.end - a.start + 0.001 || b.start <= a.start && b.end >= a.end && b
                          .path != nil && (a.path == nil || a.path?.side != b.path?.side)
            {
                (old.hop.way, old.line, old.length, old.hop.from, old.hop.to) = (
                    b,
                    p.line,
                    p.length,
                    p.isTimed ? p.hop.from : old.hop.from,
                    p.hop.to
                )
            } else if a.beyond == nil, b.beyond != nil, !isOther { old.hop.way = b }
            pieces[k] = old
            return true
        }
        if p.seq > last.seq {
            guard LiveGeo.distM(last.hop.to, p.hop.from) < near else { return false }
            pieces.append(p)
        } else if p.seq < first.seq {
            guard LiveGeo.distM(p.hop.to, first.hop.from) < near else { return false }
            pieces.insert(p, at: 0)
        }
        // (a stop it makes after all, between two that were known: the way through it is there already)
        return true
    }

    /// The two parts of the same way that are known as one: what was known, and what the newer one has before and after that. nil: neither has more than the other, or there is too much between them.
    private static func joined(_ a: HopWayData, _ la: LiveLine, _ b: HopWayData, _ lb: LiveLine,
                               metres: Double) -> (HopWayData, LiveLine)?
    {
        let least = 0.0005, room = 300 / max(1, metres)
        guard a.path?.side == b.path?.side, b.path != nil, la.loop == nil, lb.loop == nil, a.start > 0 || a.end < 1,
              b.start < a.start - least || b.end > a.end + least,
              !(b.start <= a.start && b.end >= a.end), b.start < a.end + room,
              a.start < b.end + room else { return nil }
        func points(_ l: LiveLine, _ w: HopWayData, _ from: Double, _ to: Double) -> [CLLocationCoordinate2D] {
            let n = l.lengthKm
            return l.points.indices
                .filter { k in
                    let f = w.start + (n > 0 ? l.cum[k] / n : 0) * (w.end - w.start); return f > from && f <= to
                }
                .map { l.points[$0] }
        }
        // (over the last of a part it is less sure which track it is: they change over a little before)
        func change(_ from: Double, _ to: Double) -> Double {
            max((from + to) / 2, to - 1.5 * room)
        }
        var out = points(la, a, -1, 2), way = a
        if b.end > a
            .end +
            least { let c = change(b.start, a.end); out = points(la, a, -1, c) + points(lb, b, c, 2); way.end = b.end }
        if b.start < a.start - least { let c = min((a.start + b.end) / 2, a.start + 1.5 * room), before = points(
            lb,
            b,
            -1,
            c
        ), own = way.end > a.end ? out : points(la, a, -1, 2),
        skipped = points(la, a, -1, c).count; out = before + own.dropFirst(skipped); way.start = b.start
        }
        guard out.count > 1 else { return nil }
        let line = LiveLine(out)
        way.path = EncodedPath(Polyline.encode(out, precision: Polyline.hopPrecision), side: a.path?.side, laid: line)
        way.beyond = b.beyond ?? a.beyond
        return (way, line)
    }

    /// Lets go what lies far behind `s`.
    mutating func forget(behind s: Double) {
        let k = index(at: s)
        guard k > Self.most else { return }
        pieces.removeFirst(k - Self.most)
        lay(from: pieces[0].start)
    }

    func mark(at s: Double) -> Mark? {
        guard !pieces.isEmpty, case let p = pieces[index(at: s)] else { return nil }
        return Mark(seq: p.seq, share: (s - p.start) / p.length)
    }
    func metres(of m: Mark) -> Double? {
        pieces.first { $0.seq == m.seq }.map { $0.start + m.share * $0.length }
    }

    /// Measures it, and joins the pieces to runs.
    private mutating func lay(from start: Double? = nil) {
        guard !pieces.isEmpty else { runs = []; return }
        var at = start ?? pieces[0].start
        for k in pieces.indices { pieces[k].start = at; at += pieces[k].length }
        runs = []
        var from = 0
        for k in pieces.indices.dropFirst()
            where Self.turns(pieces[k - 1], pieces[k]) { runs.append(run(from ..< k)); from = k }
        runs.append(run(from ..< pieces.count))
    }

    private static func turns(_ a: Piece, _ b: Piece) -> Bool {
        guard a.hop.way!.end >= 1, b.hop.way!.start <= 0, let p = a.line.point(atKm: a.line.lengthKm - 0.03),
              let q = b.line.point(atKm: 0.03) else { return false }
        let u = LiveGeo.xy(a.line.points.last!, from: p), v = LiveGeo.xy(q, from: b.line.points[0])
        return u.x * v.x + u.y * v.y < -0.5 * hypot(u.x, u.y) * hypot(v.x, v.y)
    }

    private func run(_ range: Range<Int>) -> Run {
        var r = Run(pieces: range)
        func add(_ c: CLLocationCoordinate2D, _ s: Double) {
            guard s > (r.at.last ?? -.infinity) + 0.001 else { return }
            r.points.append(c)
            r.at.append(s)
        }
        for k in range {
            let p = pieces[k], way = p.hop.way!, line = p.line, n = line.lengthKm
            if k > range.lowerBound,
               way.start > 0.001 || pieces[k - 1].hop.way!.end < 0.999 { r.gaps.insert(r.at.count) }
            for i in line.points.indices {
                var f = way.start + (n > 0 ? line.cum[i] / n : 0) * (way.end - way.start)
                if line.loop != nil { f = Self.offRope(f, way, line) }
                add(line.points[i], p.start + f * p.length)
            }
        }
        guard r.points.count > 1 else { return r }
        // Beyond its ends: on the tracks that are known there, else straight on.
        let a = pieces[range.lowerBound], b = pieces[range.upperBound - 1]
        if a.hop.way!.start <= 0 {
            var before: [(CLLocationCoordinate2D, Double)] = []
            if let l = a.hop.way!.beyond?.start.line,
               l.points.count > 1
            { for i in l.points.indices.reversed().dropFirst() { before.append((
                l.points[i],
                a.start - (l.lengthKm - l.cum[i]) * 1000
            )) } }
            if (before.last?.1 ?? a.start) > a.start - Self.beyond, case let (c, d) = Self.straight(
                before.dropLast().last?.0 ?? r.points[before.isEmpty ? 1 : 0],
                before.last?.0 ?? r.points[0]
            ) {
                let s = before.last?.1 ?? r.at[0], m = s - a.start + Self.beyond + 5
                before.append((LiveGeo.offset(c, east: d.x * m, north: d.y * m), s - m))
            }
            r.points = before.reversed().map(\.0) + r.points
            r.at = before.reversed().map(\.1) + r.at
            r.gaps = Set(r.gaps.map { $0 + before.count })
        }
        if b.hop.way!.end >= 1 {
            if let l = b.hop.way!.beyond?.end.line, l.points.count > 1 { for i in l.points.indices.dropFirst() { add(
                l.points[i],
                b.end + l.cum[i] * 1000
            ) } }
            if let s = r.at.last, s < b.end + Self.beyond, case let (c, d) = Self.straight(
                r.points[r.points.count - 2],
                r.points[r.points.count - 1]
            ) {
                let m = b.end + Self.beyond + 5 - s
                add(LiveGeo.offset(c, east: d.x * m, north: d.y * m), s + m)
            }
        }
        return r
    }

    private static func straight(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> (CLLocationCoordinate2D, (
        x: Double,
        y: Double
    )) {
        let v = LiveGeo.xy(b, from: a), l = max(hypot(v.x, v.y), 0.001)
        return (b, (v.x / l, v.y / l))
    }

    /// Which share of the way has its place there on the line of a funicular (`VehicleMotion.onRope` the other way round).
    private static func offRope(_ g: Double, _ way: HopWayData, _ line: LiveLine) -> Double {
        var a = 0.0, b = 1.0
        guard g > 0, g < 1 else { return g }
        for _ in 0 ..< 24 { let m = (a + b) / 2; if VehicleMotion.onRope(m, way, line) < g { a = m } else { b = m } }
        return (a + b) / 2
    }

    // MARK: Places

    /// The piece a place is on; at a stop the one that leads there.
    func index(at s: Double) -> Int {
        var lo = 0, hi = pieces.count - 1
        while lo < hi { let mid = (lo + hi) / 2; if pieces[mid].end < s { lo = mid + 1 } else { hi = mid } }
        return lo
    }
    func run(at s: Double) -> Int {
        let k = index(at: s); return runs.firstIndex { $0.pieces.contains(k) } ?? 0
    }
    /// The run that leads to a stop.
    func run(ofStop seq: Int) -> Int? {
        pieces.firstIndex { $0.seq == seq }.flatMap { k in
            runs.firstIndex { $0.pieces.contains(k) }
        }
    }
    /// The number of the last stop of a run: as more or less of the way is known the run may have another place among them.
    func stop(ofRun n: Int) -> Int {
        pieces[runs[n].pieces.upperBound - 1].seq
    }
    var runCount: Int { runs.count }
    func bounds(ofRun n: Int) -> ClosedRange<Double> {
        pieces[runs[n].pieces.lowerBound]
            .start ... pieces[runs[n].pieces.upperBound - 1].end
    }

    struct Hit: Sendable {
        /// Metres along the way, also a little beyond the run's ends; metres to the right of it; and the way's course there.
        var s: Double, right: Double, course: Double
    }
    /// The nearest place to `p` of a run, of those between two metres.
    func project(_ p: CLLocationCoordinate2D, run n: Int,
                 in range: ClosedRange<Double> = -.infinity ... .infinity) -> Hit?
    {
        guard runs.indices.contains(n), case let r = runs[n], r.points.count > 1 else { return nil }
        let kx = LiveGeo.kx(at: p.latitude), ky = LiveGeo.mPerDeg
        var best: (d: Double, hit: Hit)?
        var k = range.lowerBound.isFinite ? LiveGeo.segAt(r.at, range.lowerBound) : 1
        while k < r.points.count, r.at[k - 1] <= range.upperBound {
            defer { k += 1 }
            if r.gaps.contains(k) { continue }
            let a = r.points[k - 1], b = r.points[k]
            let ax = (a.longitude - p.longitude) * kx, ay = (a.latitude - p.latitude) * ky,
                dx = (b.longitude - a.longitude) * kx, dy = (b.latitude - a.latitude) * ky, l2 = dx * dx + dy * dy
            guard l2 > 0 else { continue }
            let t = min(1, max(0, -(ax * dx + ay * dy) / l2)), s = min(
                max(r.at[k - 1] + t * (r.at[k] - r.at[k - 1]), range.lowerBound),
                range.upperBound
            ), d = hypot(ax + dx * t, ay + dy * t)
            if d < (best?.d ?? .infinity) - 1e-9 { best = (
                d,
                Hit(s: s, right: (ax * dy - ay * dx) > 0 ? -d : d, course: LiveGeo.bearing(a, b))
            ) }
        }
        return best?.hit
    }

    /// All places near `p` that a run comes by, each time the nearest: a line that crosses itself comes by twice.
    func passes(_ p: CLLocationCoordinate2D, run n: Int, in range: ClosedRange<Double>, within d: Double) -> [Hit] {
        var out: [Hit] = [], from = max(range.lowerBound, start - Self.beyond)
        let to = min(range.upperBound, end + Self.beyond)
        // (piece by piece: what is nearest in two that follow each other is one place)
        while from < to {
            let next = min(to, from + 400)
            if let h = project(p, run: n, in: from ... next), abs(h.right) < d {
                if let was = out.last,
                   h.s - was.s < 250 { if abs(h.right) < abs(was.right) { out[out.count - 1] = h } }
                else { out.append(h) }
            }
            from = next
        }
        return out
    }

    func point(at s: Double, run n: Int? = nil) -> CLLocationCoordinate2D? {
        guard !runs.isEmpty, case let r = runs[n ?? run(at: s)], r.points.count > 1 else { return nil }
        let k = LiveGeo.segAt(r.at, s), a = r.points[k - 1], b = r.points[k], u = min(
            1,
            max(0, (s - r.at[k - 1]) / (r.at[k] - r.at[k - 1]))
        )
        return CLLocationCoordinate2D(
            latitude: a.latitude + (b.latitude - a.latitude) * u,
            longitude: a.longitude + (b.longitude - a.longitude) * u
        )
    }

    // MARK: Times

    /// Where it is by its times.
    func timed(at t: Double) -> Double? {
        guard let first = pieces.first(where: \.isTimed) else { return nil }
        if t <= first.hop.dep { return first.start }
        guard let p = pieces.last(where: { $0.isTimed && $0.hop.dep <= t }) else { return first.start }
        let span = p.hop.arr - p.hop.dep
        return p.start + p
            .length * (span > 0 ? VehicleMotion.wayShare(p.hop.way?.motion, span, (t - p.hop.dep) / span) : 1)
    }

    /// When it is at a place by its times: at a stop from when until when.
    func when(at s: Double) -> ClosedRange<Double>? {
        guard !pieces.isEmpty else { return nil }
        let k = index(at: s), p = pieces[k], room = min(3, p.length / 4)
        if s >= p.end - room, p.isTimed || pieces.indices.contains(k + 1) && pieces[k + 1].isTimed {
            let arr = p.isTimed ? p.hop.arr : -.infinity,
                dep = pieces.indices.contains(k + 1) && pieces[k + 1].isTimed ? pieces[k + 1].hop.dep : k + 1 == pieces
                .count ? .infinity : arr
            return arr <= dep ? arr ... dep : dep ... dep
        }
        if s <= p.start + room, p.isTimed { return (k > 0 && pieces[k - 1].isTimed ? min(
            pieces[k - 1].hop.arr,
            p.hop.dep
        ) : -.infinity) ... p.hop.dep }
        guard p.isTimed else { return nil }
        let want = (s - p.start) / p.length, span = p.hop.arr - p.hop.dep
        var a = 0.0, b = 1.0
        for _ in 0 ..<
            20
        {
            let m = (a + b) / 2; if VehicleMotion.wayShare(p.hop.way?.motion, span, m) < want { a = m } else { b = m }
        }
        let t = p.hop.dep + span * (a + b) / 2
        return t ... t
    }

    /// Seconds it is later at `t` than its times say, being at a place; 0 at a stop where it may stand then.
    func late(at s: Double, _ t: Double) -> Double? {
        when(at: s)
            .flatMap { w in
                w.lowerBound == -.infinity && w.upperBound == .infinity ? nil : t > w.upperBound ? t - w
                    .upperBound : t < w
                    .lowerBound ? t - w.lowerBound : 0
            }
    }

    /// The stops on it, where the vehicle stands with its middle: the end of each piece, and the start of the first.
    var stops: [Double] { pieces.first.map { [$0.start] + pieces.map(\.end) } ?? [] }
    /// The same with their numbers, and whether it halts there only where somebody wants it.
    var halts: [(seq: Int, at: Double, onRequest: Bool)] {
        pieces.first.map { [($0.seq - 1, $0.start, false)] + pieces.map { (
            $0.seq,
            $0.end,
            $0.hop.onRequest
        ) } } ?? []
    }

    // MARK: On the map

    /// The hop for the map with one that is at a place, and how far along it is.
    func hop(at s: Double) -> (hop: VehicleHop, f: Double, before: VehicleHop?)? {
        guard !pieces.isEmpty else { return nil }
        let k = index(at: s), p = pieces[k]
        var v = p.hop
        if k > 0 { v.behind = pieces[k - 1].hop.way }
        if pieces.indices.contains(k + 1), case let n = pieces[k + 1] {
            v.onward = OnwardHop(nextSeq: n.seq, to: n.hop.to, dep: n.hop.dep, arr: n.hop.arr, way: n.hop.way!)
            v.goesOn = true
        }
        return (v, min(1, max(0, (s - p.start) / p.length)), k > 0 ? pieces[k - 1].hop : nil)
    }
}

/// How the vehicles of a kind speed up, brake (m/s²) and run (m/s), and how long they stand at a stop at least (s): what the engine reckons with (docs/live.md).
nonisolated struct OwnMotion: Sendable {
    var accel: Double, brake: Double, fastest: Double, dwell: Double
    /// Harder than this none of them speeds up or brakes for some seconds (m/s²): cars do at every light.
    var hardest: Double { max(accel, brake) + 0.6 }

    static func of(_ mode: Kante_V1_Mode) -> OwnMotion {
        switch mode {
        case .rail: OwnMotion(accel: 0.7, brake: 0.7, fastest: 56, dwell: 25)
        case .tram, .metro: OwnMotion(accel: 1.2, brake: 1.2, fastest: 22, dwell: 15)
        case .bus, .onDemand: OwnMotion(accel: 1, brake: 1.1, fastest: 28, dwell: 12)
        case .boat: OwnMotion(accel: 0.2, brake: 0.3, fastest: 12, dwell: 60)
        default: OwnMotion(accel: 0.5, brake: 0.5, fastest: 14, dwell: 30)
        }
    }

    /// Over so many metres in so many seconds: as fast between the two stops as it takes.
    func hop(_ metres: Double, seconds t: Double) -> HopMotion? {
        guard metres > 1, t > 1 else { return nil }
        // metres = v·t − v²/2·(1/a + 1/b)
        let k = (1 / accel + 1 / brake) / 2, root = t * t - 4 * k * metres
        guard root > 0, case let v = (t - root.squareRoot()) / (2 * k), v > 0 else { return nil }
        return HopMotion(accel: accel, brake: brake, cruise: v, lenM: metres)
    }
}
