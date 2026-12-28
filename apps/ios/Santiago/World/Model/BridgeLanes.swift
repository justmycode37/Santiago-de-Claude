import CoreLocation
import Foundation
import simd

/// Where a slip road runs into a carriageway. The survey leads its line beside that one and then, within the last few metres, square onto that one's middle, for there its lines are joined.
/// Nobody drives like that: here the lane goes on beside the carriageway from where that hook begins, and grows narrower until it is part of it. Between the two is a pointed nose.
nonisolated extension BridgeJoints {
    struct Lane {
        /// Metres from the survey's end at which it leaves the survey's line.
        var from: Double
        /// From there on, as it runs out: its middle, and how far it reaches to its left and right. (Beside the carriageway its inner side may be less than none: its middle is over that one already.)
        var points: [SIMD3<Double>], sides: [SIMD2<Double>]
        /// Which of the points its nose is at: where its parapet ends beside the carriageway's, from where on its inner side lies on that one and has no edge, and where its line meets that one's.
        var wall: Int, rim: Int, tip: Int
        /// That side is its right one, as it runs out.
        var isRight: Bool
        /// What it runs beside and into.
        var onto: Set<Int>
    }

    /// Metres on from the survey's end over which a lane runs out, at the most. (What they usually are on a motorway: 150 m with its taper, of which the first part is beside the slip road already.)
    static let runsOut = 110.0
    /// Metres between the two at which the nose begins, over which it runs out into a point, and that this lies inside the carriageway's edge: where its line is.
    static let blunt = 1.2, point = 12.0, line = 0.4
    /// Metres between two edges at which nobody falls through any more, and no parapet stands.
    static let narrow = 0.7
    /// Metres of a deck that are left between its two ends, at the least.
    private static let left = 8.0
    /// Metres a slip road is long, at the least: what is shorter is the way round a corner of a crossing. And metres it may still be beside the carriageway's middle where its hook begins.
    private static let shortest = 30.0
    static let furthest = 24.0
    /// Metres before its end within which it turns.
    private static let hook = 45.0

    /// Whether a deck's line turns away from where it was going just before its end: for the few of which that is so it is looked at closely. (Without its deck: this is asked of all the roads round a square.)
    func turns(_ i: Int, _ e: Int) -> Bool {
        let p = file.pieces[i], n = p.points.count
        guard isOn(i, e), Self.has(p.way), p.body == nil,
              p.structure == .plain || p.structure == .beam || p.structure.isBank && p.structure != .dam,
              n > 2 else { return false }
        func at(_ k: Int) -> SIMD2<Double> {
            let q = file
                .points[e == 0 ? p.points.lowerBound + k : p.points.upperBound - 1 - k]; return SIMD2(
                    Double(q.x),
                    Double(q.y)
                )
        }
        let m = SIMD2(cos(BridgeFile.place(file.points[p.points.lowerBound]).latitude * .pi / 180), 1) * (111_320 / 4e6)
        var run = 0.0, first: SIMD2<Double>?
        for k in 1 ..< n where run < Self.hook {
            let v = (at(k) - at(k - 1)) * m, l = simd_length(v)
            guard l > 0.3 else { continue }
            if let f = first { if simd_dot(f, v / l) < 0.94 { return true } } else { first = v / l }
            run += l
        }
        return false
    }

    /// How an end runs out beside the carriageway it comes to.
    func lane(_ i: Int, _ e: Int) -> Lane? {
        let key = i * 2 + e
        if let k = known.lanes[key] { return k }
        // (the index has found the few there are; or this is it, looking for them)
        var out = (isFinding ? turns(i, e) : index.led[i].map { $0.lanes[e] > 0 } ?? false) ? slip(i, e) : nil
        if e == 1, let a = out, let b = lane(i, 0), deck(i).line.length - a.from - b.from < Self.left { out = nil }
        known.lanes[key] = .some(out)
        return out
    }

    /// The carriageway from an end on: its line as high as its top, metres from that to its left and its right edge as they are drawn, and the pieces it is made of.
    private func follow(_ start: (piece: Int, end: Int), _ far: Double,
                        isBank: Bool) -> (points: [SIMD3<Double>], sides: [SIMD2<Double>], pieces: [Int])
    {
        var at = start, run = 0.0, out: (points: [SIMD3<Double>], sides: [SIMD2<Double>], pieces: [Int]) = ([], [], [])
        while run < far, !out.pieces.contains(at.piece), file.pieces[at.piece].structure.isBank == isBank {
            let d = drawn(at.piece), l = d.line, isOnward = at.end == 0
            for (k, j) in (isOnward ? Array(l.points.indices) : l.points.indices.reversed()).enumerated() {
                let p = l.points[j] - SIMD3(0, 0, d.sink), s = isOnward ? l.sides[j] : SIMD2(l.sides[j].y, l.sides[j].x)
                if k == 0,
                   !out.points
                       .isEmpty
                {
                    let n = out.points.count - 1; out.points[n] = (out.points[n] + p) / 2; out
                        .sides[n] = (out.sides[n] + s) / 2
                } else { out.points.append(p); out.sides.append(s) }
            }
            out.pieces.append(at.piece)
            run += l.length
            guard let n = partner(at.piece, 1 - at.end) else { break }
            at = n
        }
        return out
    }

    private func slip(_ i: Int, _ e: Int) -> Lane? {
        guard partner(i, e) == nil else { return nil }
        let mine = deck(i), whole = mine.line.length, tip = inward(i, e).at, sign = e == 0 ? -1.0 : 1,
            isBank = file.pieces[i].structure.isBank
        guard whole > Self.shortest else { return nil }
        /// So many metres before its end, and which way it runs out there.
        func run(_ s: Double) -> (p: SIMD3<Double>, d: SIMD2<Double>, sides: SIMD2<Double>) {
            let a = mine.line.at(e == 0 ? s : whole - s)
            return (a.p, a.d * sign, e == 0 ? SIMD2(a.sides.y, a.sides.x) : a.sides)
        }
        // The carriageway: what goes on there as this one was going before it turned, and what that comes from.
        let was = run(min(25, whole - Self.left)).d
        var ahead: (piece: Int, end: Int)?, most = 0.7
        for j in beside(i, e, 1) { for f in 0 ..< 2 where isOn(j, f) {
            let it = inward(j, f), c = simd_dot(it.d, was)
            if c > most, simd_distance(it.at, tip) < 1, partner(j, f) != nil { (ahead, most) = ((j, f), c) }
        } }
        guard let ahead, let back = partner(ahead.piece, ahead.end), back.piece != i else { return nil }
        let on = follow(ahead, Self.runsOut + 5, isBank: isBank), from = follow(back, Self.hook + 5, isBank: isBank)
        guard on.points.count > 1, from.points.count > 1 else { return nil }
        let axis = BridgeMesh.Line(
            Array(from.points.reversed()) + Array(on.points.dropFirst()),
            from.sides.reversed().map { SIMD2($0.y, $0.x) } + Array(on.sides.dropFirst())
        )
        /// Metres along that, and to its right.
        func place(_ q: SIMD2<Double>) -> (a: Double, x: Double) {
            var best = (a: 0.0, x: 0.0), least = Double.infinity
            for k in axis.points.indices.dropFirst() {
                let p = axis.points[k - 1], v = axis.points[k] - p, d = SIMD2(v.x, v.y),
                    l = axis.along[k] - axis.along[k - 1], u = q - SIMD2(
                        p.x,
                        p.y
                    ), t = min(1, max(0, simd_dot(u, d) / (l * l))), away = simd_length(u - d * t)
                if away < least { (least, best) = (away, (axis.along[k - 1] + l * t, (u.x * d.y - u.y * d.x) / l)) }
            }
            return best
        }
        // Where the hook begins: before it the two run nearly side by side.
        let turned = stride(from: 0.5, through: min(Self.hook, whole - Self.left), by: 1).map { s -> (
            s: Double,
            angle: Double
        ) in
            let r = run(s), a = place(SIMD2(r.p.x, r.p.y)).a
            return (s, acos(min(1, max(-1, simd_dot(r.d, axis.at(a).d)))))
        }
        guard let least = turned.map(\.angle).min(), least < 0.6, turned.prefix(8).map(\.angle).max()! > least + 0.35,
              let start = turned.first(where: { $0.angle < least + 0.1 }) else { return nil }
        let r = run(start.s), at = place(SIMD2(r.p.x, r.p.y))
        guard at.a > 0.5, abs(at.x) < Self.furthest else { return nil }
        let side = at.x > 0 ? 1.0 : -1, y0 = abs(at.x), d = axis.at(at.a).d
        let inner = at.x > 0 ? r.sides.x : r.sides.y, outer = at.x > 0 ? r.sides.y : r.sides.x,
            onto = Set(on.pieces + from.pieces), slim = min(
                outer,
                Double(file.pieces[i].width) / 2 + 0.6
            )
        let slope = min(0, simd_dot(r.d, SIMD2(d.y, -d.x)) * side / max(0.3, simd_dot(r.d, d))), node = place(tip).a,
            above = r.p.z - mine.sink - axis.at(at.a).p.z - Self.above
        var end = min(node + Self.runsOut, axis.length - 1)
        /// Metres to the carriageway's edge on that side.
        func edge(_ a: Double) -> Double {
            let s = axis.at(a).sides; return at.x > 0 ? s.y : s.x
        }
        // (what it would run into makes it shorter, or there is no room for one)
        for _ in 0 ..< 3 {
            // (its hard shoulder ends on the way: else its middle would come to lie past the carriageway's)
            let y1 = edge(end) - 0.15 - slim, long = end - at.a, first = max(slope, -3 * (y0 - y1) / max(1, long))
            guard y0 - y1 > 1, long > max(30, (y0 - y1) * 4) else { return nil }
            func reach(_ a: Double) -> Double {
                let t = min(1, max(0, (a - at.a) / long)); return outer +
                    (slim - outer) * t * t * (3 - 2 * t)
            }
            func off(_ a: Double) -> Double {
                let t = (a - at.a) / long,
                    u = 1 - t; return (1 + 2 * t) * u * u * y0 + t * u * u * long *
                    first +
                    t * t * (3 - 2 * t) * y1
            }
            // (not before it has come to the carriageway's height, no steeper than a deck comes to the land)
            let soonest = at.a + max(0.5, abs(above) > 0.1 ? abs(above) * 14 : 0)
            func gap(_ a: Double) -> Double {
                off(a) - inner - edge(a)
            }
            guard let nose = stride(from: soonest, to: end - 8, by: 0.5).first(where: { gap($0) <= Self.blunt })
            else { return nil }
            // From there on its edge comes nearer than its middle does, in one bend, and on to the line that is painted along the carriageway: so the walls and the lines of both end at one place.
            let tip = nose + (gap(nose) > 0.3 ? min(Self.point, end - 2 - nose) : 0)
            func left(_ a: Double) -> Double {
                let u = a >= tip ? 1 : a > nose ? (a - nose) / (tip - nose) :
                    0; return max(
                        0,
                        gap(a)
                    ) * (1 - u * u) - Self.line * u * u
            }
            func reached(_ m: Double) -> Double {
                stride(from: nose, to: tip, by: 0.1).first { left($0) <= m } ?? tip
            }
            // (the walls may come that near before the nose, where it is not yet as high as the carriageway)
            let low = min(nose, at.a + (abs(above) > 0.9 ? abs(above) * 14 : 0.5)), rim = reached(0), wall = stride(
                from: low,
                to: nose,
                by: 0.1
            ).first { gap($0) <= Self.narrow } ?? reached(Self.narrow)
            var rows: [(a: Double, isOn: Bool)] = [(tip + 0.3, true), (end, true)]
            for a in [tip, rim, wall, nose] where !rows.contains(where: { abs($0.a - a) < 0.25 }) { rows.append((
                a,
                false
            )) }
            for a in stride(from: nose + 2, to: tip - 1, by: 2)
                where !rows.contains(where: { abs($0.a - a) < 0.7 })
            { rows.append((
                a,
                false
            )) }
            for a in stride(from: at.a + 5, to: end - 2, by: 5) where a < nose - 1.5 || a > tip + 1.8 { rows.append((
                a,
                a > nose
            )) }
            rows.sort { $0.a < $1.a }
            func row(at a: Double) -> Int {
                rows.indices.min { abs(rows[$0].a - a) < abs(rows[$1].a - a) }!
            }
            var out = Lane(
                from: start.s,
                points: [],
                sides: [],
                wall: row(at: wall),
                rim: row(at: rim),
                tip: row(at: tip),
                isRight: at.x < 0,
                onto: onto
            ), stop: Double?
            for row in rows {
                let c = axis.at(row.a), y = off(row.a), right = SIMD2(c.d.y, -c.d.x) * side, t = min(
                    1,
                    (row.a - at.a) / max(0.5, nose - at.a)
                ), outer = reach(row.a), q = SIMD2(c.p.x, c.p.y) + right * y
                // (it comes to the carriageway's height up to the nose)
                let z = c.p.z + Self.above + above * (1 - t * t * (3 - 2 * t))
                for x in [0, outer] { index.each(at: self.place(on: q + right * x)) { s in
                    if s.piece != i, !onto.contains(s.piece), abs(s.height - z) < 3 { stop = min(
                        stop ?? .infinity,
                        row.a
                    ) }
                } }
                if stop != nil { break }
                let own = edge(row.a), into = y - own + (row.isOn ? Self.lip : -left(row.a))
                out.points.append(SIMD3(q.x, q.y, z + mine.sink))
                out.sides.append(out.isRight ? SIMD2(outer, into) : SIMD2(into, outer))
            }
            guard let stop else { return out }
            end = stop - 6
        }
        return nil
    }

    /// A deck as it is drawn: with its lanes in place of the survey's hooks.
    func led(_ i: Int) -> BridgeMesh.Rest {
        var rest = deck(i).rest
        for e in [1, 0] {
            guard let lane = self.lane(i, e), rest.line.cut(lane.from, atEnd: e == 1) else { continue }
            let was = rest.line
            if e == 1 { rest.line = BridgeMesh.Line(was.points + lane.points, was.sides + lane.sides) } else {
                rest.line = BridgeMesh.Line(
                    Array(lane.points.reversed()) + was.points,
                    lane.sides.reversed().map { SIMD2($0.y, $0.x) } + was.sides
                )
                rest.start = rest.line.length - was.length - lane.from
            }
            // (by its place: a line leaves out what lies within 5 cm of the point before)
            func before(_ k: Int) -> Double {
                let p = lane.points[k], n = rest.line.points.indices.min { simd_distance_squared(
                    rest.line.points[$0],
                    p
                ) < simd_distance_squared(rest.line.points[$1], p) } ?? 0
                return e == 1 ? rest.line.length - rest.line.along[n] : rest.line.along[n]
            }
            rest.lanes[e] = BridgeMesh.Rest.Lane(
                long: rest.line.length - was.length,
                wall: before(lane.wall),
                over: before(lane.rim),
                tip: before(lane.tip),
                isRight: lane.isRight == (e == 1),
                onto: lane.onto
            )
        }
        return rest
    }

    /// All slip roads that run out so, as they are drawn, for those that drive there. (On no land: what a deck comes down to that is added where it is known, as for all others.)
    static func led(_ index: BridgeIndex) -> [Int: BridgeIndex.Led] {
        let file = index.file
        var out: [Int: BridgeIndex.Led] = [:]
        func joints(round p: BridgeFile.Point) -> BridgeJoints {
            let frame = LocalFrame(BridgeFile.place(p))
            return BridgeJoints(index: index, frame: frame, isFinding: true) { i in
                let p = file.pieces[i], m = BridgeMesh.margins(p), half = Double(p.width) / 2
                let points = file.points[p.points]
                    .map { q -> SIMD3<Double> in let at = frame.metres(BridgeFile.place(q)); return SIMD3(
                        at.x,
                        at.y,
                        Double(q.z) / 100
                    ) }
                let line = BridgeMesh.Line(points, [SIMD2(half + m.x, half + m.y)])
                return Deck(
                    line: line,
                    half: half + (m.x + m.y) / 2,
                    sink: 0,
                    rest: BridgeMesh.Rest(line: line),
                    rims: m
                )
            }
        }
        guard let any = file.points.first else { return out }
        let all = joints(round: any)
        for i in file.pieces.indices {
            guard let e = (0 ..< 2).first(where: { all.turns(i, $0) }) else { continue }
            let r = file.pieces[i].points, near = joints(round: file.points[e == 0 ? r.lowerBound : r.upperBound - 1]),
                rest = near.led(i)
            guard rest.lanes.contains(where: { $0 != nil }) else { continue }
            var led = BridgeIndex.Led(
                points: [],
                sides: [],
                lanes: SIMD2(rest.lanes[0]?.long ?? 0, rest.lanes[1]?.long ?? 0),
                length: near.deck(i).line.length,
                onto: []
            )
            for (p, s) in zip(rest.line.points, rest.line.sides) {
                let at = near.place(on: SIMD2(p.x, p.y))
                led.points.append(BridgeFile.Point(
                    Int32((at.longitude * 4e6).rounded()),
                    Int32((at.latitude * 4e6).rounded()),
                    Int32((p.z * 100).rounded())
                ))
                led.sides.append(SIMD2(Int32((s.x * 100).rounded()), Int32((s.y * 100).rounded())))
            }
            for l in rest.lanes { if let l { led.onto.formUnion(l.onto) } }
            out[i] = led
        }
        return out
    }
}
