import Foundation
import simd

/// Where a bridge begins and ends: how its road goes over into the ground's own, its abutments, the bank behind one whose way lies on none; and its parapets and railings.
nonisolated extension BridgeMesh {
    // MARK: On the land

    /// The part of a deck that is drawn over the land because that is higher there (`apron`): a place every metre from its end inwards, and how far it reaches to both sides.
    struct Cover {
        private var rows: [(p: SIMD3<Double>, d: SIMD2<Double>, sides: SIMD2<Double>)], reach: Double
        init(_ line: Line, _ e: Int, _ long: Double) {
            rows = stride(from: 0, through: long, by: 1).map { line.at(e == 0 ? $0 : line.length - $0) }
            reach = long + line.widest
        }
        func isNear(_ p: SIMD3<Double>, _ far: Double) -> Bool {
            simd_distance_squared(
                SIMD2(p.x, p.y),
                SIMD2(rows[0].p.x, rows[0].p.y)
            ) < (reach + far) * (reach + far)
        }
        func holds(_ p: SIMD3<Double>) -> Bool {
            rows.contains { r in
                let v = SIMD2(p.x - r.p.x, p.y - r.p.y), x = v.x * r.d.y - v.y * r.d.x
                return abs(simd_dot(v, r.d)) < 0.6 && x > -r.sides.x && x < r.sides.y && abs(p.z - r.p.z) < 1
            }
        }
    }
    /// Metres before an end from which on the land is higher than the deck: a bank covers the last ones, or the land's model has a hump there.
    private func sunk(_ line: Line, _ e: Int) -> Double {
        var from = 0.0
        for s in stride(from: 1.0, through: min(20, line.length / 2), by: 1) {
            if clear(line.at(e == 0 ? s : line.length - s).p) < -0.06 { from = s } else if s > from + 6 { break }
        }
        return from
    }
    /// Metres before an end from which on something else is drawn over the land and would lie on this one, too: the slab it is on, which is lower and goes under the land sooner; under rails their road.
    private func covered(_ line: Line, _ e: Int) -> Double {
        let end = e == 0 ? line.points.first! : line.points.last!, near = covers.filter { $0.isNear(end, 6) }
        guard !near.isEmpty else { return 0 }
        var from = 0.0
        for s in stride(from: 0.0, through: line.length, by: 0.5) {
            let p = line.at(e == 0 ? s : line.length - s).p; if near
                .contains(where: { $0.holds(p) }) { from = s + 0.5 } else if s > from + 6 { break }
        }
        return min(from, line.length)
    }

    /// Metres that lies on the deck's own end, and above it: the two only side by side would each be rounded to the mesh's step (2.7 cm), and the end's wall would show between them as a fine line across the road.
    static let laps = 0.3, clears = 0.01
    /// Metres beside a road from which on that is a pavement, not only the deck's rim.
    static let paved = 0.9
    /// What runs on the deck goes on a little on the land and fades there into the ground's own picture of it: so one becomes the other without a cut, whichever is a little wider, whiter or further to the side.
    /// - Parameters:
    ///   - fades: false: another deck goes on there; then it is only drawn over what covers it before that
    ///   - over: metres it lies on the deck's own end
    mutating func apron(
        _ d: Drawn,
        _ e: Int,
        tone: UInt8,
        width: Double,
        margins: SIMD2<Double>,
        painted: Double,
        fades: Bool = true,
        over: Double = Self.laps
    ) {
        guard isWhole else { return }
        // Where the land is higher than the deck before its end already, it is on that from there on.
        let from = max(fades ? sunk(d.line, e) : 0, covered(d.line, e))
        guard fades || from > 0 else { return }
        let whole = d.line.length, begin = max(from, min(over, whole / 2))
        if begin > 0 { covers.append(Cover(d.line, e, begin)) }
        let at = d.line.at(e == 0 ? 0 : whole), back = min(8, whole), before = d.line.at(e == 0 ? back : whole - back),
            sign = e == 0 ? -1.0 : 1
        let isShort = tone == BridgeFile.Way.path.rawValue || tone == BridgeFile.Way.stairs.rawValue || tone == Self
            .body
        // (it goes on in the bend it comes in)
        let out = at.d * sign, was = before.d * sign, turn = max(
            -0.02,
            min(0.02, atan2(was.x * out.y - was.y * out.x, simd_dot(was, out)) / max(4, back))
        )
        let rims = e == 0 ? SIMD2(margins.y, margins.x) : margins
        /// How far it reaches to both sides, the middle of what is painted on it and how far that reaches, so many metres before the deck's end: as that has it there.
        func wide(_ s: Double, _ a: SIMD2<Double>) -> (sides: SIMD2<Double>, middle: Double, paint: Double) {
            let sides = e == 0 ? SIMD2(a.y, a.x) : a, w = sides - rims, half = max(0.1, (w.x + w.y) / 2), t = min(
                1,
                s / min(Self.widens, whole / 3)
            )
            return (
                sides,
                (w.x - w.y) / 2,
                painted > 0 && painted < width - 0.1 ? half + (min(half, painted / 2) - half) *
                    (1 - t * t * (3 - 2 * t)) : half
            )
        }
        let (sides, middle, paint) = wide(0, at.sides)
        // Up to 3 m behind the end it goes straight to the land, over what has fallen away there (`bank`).
        let reach = 3.0,
            columns = stride(from: -begin, to: 0, by: 1.25).map { ($0, 1.0) } + (!fades ? [(0.0, 1.0)] : isShort ? [
                (0, 1),
                (1, 1),
                (2, 0.6),
                (3, 0)
            ] : [(0, 1), (1, 1), (2, 1), (3, 1), (4.6, 0.75), (6.6, 0.3), (9, 0)])
        func on(_ s: Double) -> (p: SIMD2<Double>, side: SIMD2<Double>) {
            let a = turn * s, r = a / 2, go = SIMD2(out.x * cos(r) - out.y * sin(r), out.x * sin(r) + out.y * cos(r)),
                way = SIMD2(
                    out.x * cos(a) - out.y * sin(a),
                    out.x * sin(a) + out.y * cos(a)
                )
            return (SIMD2(at.p.x, at.p.y) + go * s, SIMD2(way.y, -way.x))
        }
        /// A place of it so many metres behind the deck's end (before it: less than none), to its left (up to -1: its edge there) or its right (up to 1): how far that is from the middle, how high the deck is there, and what is painted on it there.
        func spot(_ s: Double,
                  _ t: Double) -> (q: SIMD2<Double>, x: Double, deck: Double, middle: Double, paint: Double)
        {
            guard s < 0 else { let (p, side) = on(s), x = t * (t < 0 ? sides.x : sides.y); return (
                p + side * x,
                x,
                at.p.z,
                middle,
                paint
            ) }
            let a = d.line.at(e == 0 ? -s : whole + s), w = wide(-s, a.sides), x = t * (t < 0 ? w.sides.x : w.sides.y)
            return (SIMD2(a.p.x, a.p.y) + SIMD2(a.d.y, -a.d.x) * sign * x, x, a.p.z, w.middle, w.paint)
        }
        // (on the deck's own end nobody asks for the land)
        let asked = from > 0 ? -begin : 0
        var across = sides.x + sides.y > 4.5 ? [-1.0, 0, 1] : [-1, 1], stops: [Double] = [], isMouth = false
        // (a wide pavement beside the road ends sooner than that, softly from its outer edge on: the ground's picture has none, and its corners would lie on that as a white sheet)
        let paved = SIMD2(
            rims.x > Self.paved ? (sides.x - rims.x + 0.3) / sides.x : 1,
            rims.y > Self.paved ? (sides.y - rims.y + 0.3) / sides.y : 1
        )
        across = (across + (paved.x < 1 ? [-paved.x] : []) + (paved.y < 1 ? [paved.y] : [])).sorted()
        func isThere(_ t: Double, _ s: Double, over: Double) -> Double {
            let edge = t < 0 ? paved.x : paved.y
            guard edge < 1, s > 0, abs(t) > edge else { return 1 }
            // (what is held by a wall over fallen land stays, or one would look in behind that)
            return 1 - (abs(t) - edge) / (1 - edge) * min(1, s / 3) * min(1, max(0, 1 - (over - 0.1) / 0.3))
        }
        let known: [[Double?]] = columns.map { c in c.0 < asked ? [] : across.map { ground(spot(c.0, $0).q) } }
        if let wall = front(
            columns.map(\.0),
            known,
            across,
            asked,
            BridgeFile.Way(rawValue: tone),
            wide: sides.x + sides.y,
            { let a = spot($0, $1); return (a.q, a.x, a.deck) }
        ) { (across, stops, isMouth) = wall }
        let goal = on(reach), middling = ground(goal.p) ?? at.p.z,
            goals = across.map { (ground(goal.p + goal.side * ($0 * ($0 < 0 ? sides.x : sides.y))) ?? at.p.z) + 0.05 }
        // (a road is as high at its edges as in its middle, also where the land beside it has fallen away: the walls hold it there, `abutment`)
        let lifts = goals.map { max(0, middling + 0.05 - $0) }
        // The lines along its edges end soon, for the ground has its own from there on, and at a crossroads none; and so does the rim of its slab. Only where a wall holds the road they go on as far as that.
        let isLined = tone >= BridgeFile.Way.motorway.rawValue && tone <= BridgeFile.Way.lane.rawValue, n = across.count
        var held = SIMD2(0.0, 0), last: [Int?] = []
        layer = .laid
        defer { layer = .solid }
        for (k, (s, there)) in columns.enumerated() {
            /// A place of this row, or where it stops before that; nil: there is none of it at all.
            func place(_ c: Int) -> (p: SIMD3<Double>, s: Double, land: Double, beside: Double, paint: Double)? {
                if !stops.isEmpty, stops[c] < asked { return nil }
                let s = stops.isEmpty ? s : min(s, stops[c]), a = spot(s, across[c]), beside = (a.x + a.middle) * sign
                guard s >= asked else { return (SIMD3(a.q.x, a.q.y, a.deck + Self.clears), s, a.deck, beside, a.paint) }
                // (right at a front the land may be the hill's already)
                let steady = stops
                    .isEmpty || s < stops[c] ? .infinity : (ground(spot(s - 0.5, across[c]).q) ?? a.deck) + 0.3
                // (before a tunnel it goes into the hill, not up on that: on coarse land the wall round the mouth begins some metres before its front)
                let most = isMouth ? a.deck + Self.hump(s) : .infinity
                let land = min(steady, most, (stops.isEmpty ? known[k][c] : ground(a.q)) ?? a.deck) + 0.05
                guard s >= 0 else { return (
                    SIMD3(a.q.x, a.q.y, max(a.deck + Self.clears, land)),
                    s,
                    land,
                    beside,
                    a.paint
                ) }
                // (what is held by a short wall comes down behind that)
                let goal = goals[c] + lifts[c] * min(
                    1,
                    max(0, isShort ? 1 - (s - Self.shortly) : 1 - (s - Self.beyond) / 5)
                )
                // (the deck's own end is level, and then it is as the land is)
                return (
                    SIMD3(a.q.x, a.q.y, s == 0 && from == 0 ? a.deck + (begin > 0 ? Self.clears : 0) : max(
                        a.deck + (min(a.deck, goal) - a.deck) * min(1, s / reach),
                        land
                    )),
                    s,
                    land,
                    beside,
                    a.paint
                )
            }
            let row = (0 ..< n).map { place($0) }
            if s >= 0, s <= Self.beyond {
                if held.x >= s - 1, let l = row[0], l.p.z - l.land > 0.25 { held.x = s }
                if held.y >= s - 1, let r = row[n - 1], r.p.z - r.land > 0.25 { held.y = s }
            }
            var now: [Int?] = []
            for c in 0 ..< n {
                guard let r = row[c] else { now.append(nil); continue }
                // (where it stops before this row it may have done so before the last one, too)
                if k > 0, !stops.isEmpty, stops[c] <= columns[k - 1].0 { now.append(last[c]); continue }
                func lined(_ held: Double) -> Double {
                    r.s >= 0 && (isLined || tone == Self.body) ? max(
                        0,
                        1 - (r.s - held) / 1.5
                    ) : 1
                }
                let left = lined(held.x), right = lined(held.y),
                    line = (left + right) / 2 + (right - left) / 2 * across[c]
                let share = r.s < s && k > 0 ? columns[k - 1]
                    .1 + (there - columns[k - 1].1) * (r.s - columns[k - 1].0) / (s - columns[k - 1].0) : there
                now.append(corners.count)
                let much = share * isThere(across[c], r.s, over: r.p.z - r.land)
                corners.append(Corner(
                    p: r.p,
                    n: SIMD3(isLined ? 1 - line : 0, 0, 1),
                    tone: tone | Self.laid,
                    beside: r.beside,
                    edge: r.paint,
                    high: isLined ? much : much * line
                ))
            }
            if k >
                0
            {
                for c in 0 ..< n -
                    1
                { if let a = last[c], let b = last[c + 1], let d = now[c], let f = now[c + 1],
                     a != d || b != f
                    { quad(
                        a,
                        b,
                        d,
                        f
                    ) }
                }
            }
            last = now
        }
    }

    /// Whether the land goes up there as no road does, so many metres behind a deck's end: it is over the deck, by more than a hump or a bank right behind it is, and steep. A tunnel begins there, or a rock face or a wall stands there.
    /// - Parameters:
    ///   - over: metres the land is higher than the deck's end
    ///   - rise: metres it goes up from a place `run` metres before; nil: there is none, the deck ends there
    static func isFront(_ over: Double, _ s: Double, rise: Double?,
                        run: Double) -> Bool
    {
        over > Self.hump(s) && (rise.map { $0 > 1.2 * run } ?? true)
    }
    /// Metres the land may be higher than a deck's end so many metres behind that, for a hump or a bank right behind it.
    private static func hump(_ s: Double) -> Double {
        1 + 0.15 * max(0, s)
    }
    /// Where what goes on behind a deck's end stops, since a tunnel begins there or a rock face or a wall is in its way (`isFront`): right before that, however askew it stands; beside a slope or a wall along the way, before those.
    /// - Parameters:
    ///   - rows: metres behind the deck's end; `known`: the land there at the places `across`
    ///   - asked: from which row on
    ///   - way: its kind; nil: a slab, on which several may run
    ///   - spot: the place so many metres behind the end, from its left edge (-1) to its right one (1); metres to the right of the middle; the deck's height
    /// - Returns: places across it, close to each other, and metres behind the end at which it stops there (less than `asked`: there is none of it at all), and whether that is a tunnel's own front; nil: it goes on
    private func front(
        _ rows: [Double],
        _ known: [[Double?]],
        _ across: [Double],
        _ asked: Double,
        _ way: BridgeFile.Way?,
        wide: Double,
        _ spot: (Double, Double) -> (q: SIMD2<Double>, x: Double, deck: Double)
    ) -> (across: [Double], stops: [Double], isMouth: Bool)? {
        /// (nil: nobody knows the land there)
        func over(_ s: Double, _ t: Double) -> Double? {
            let a = spot(s, t); return ground(a.q).map { $0 - a.deck }
        }
        let first = rows.firstIndex { $0 >= asked } ?? 0, parts = max(4, Int((wide / 1.2).rounded(.up))) / 2 * 2,
            last = rows.last!, z = spot(
                0,
                0
            ).deck
        // A tunnel's own front, on land of any level, as askew as it stands: asked for at the way's middle and 1.5 m to both sides of it.
        var portal: (s: Double, slope: Double)?
        if let s = mouth(way, z: z, upTo: last, { spot($0, 0).q }) {
            let t = min(0.8, 3 / wide),
                sides = [-t, t].compactMap { t in mouth(way, z: z, upTo: last + 4) { spot($0, t).q }.map { (
                    x: spot(max(0, $0), t).x,
                    s: $0
                ) } }
            portal = (s, sides.count == 2 ? (sides[1].s - sides[0].s) / (sides[1].x - sides[0].x) : 0)
        }
        func isUpTo(_ t: Double) -> Double {
            portal.map { $0.s + $0.slope * spot(max(0, $0.s), t).x } ?? .infinity
        }
        // (on land that may be off by a metre a wall is no steeper than a bank, and a slope beside the way is not where it seems)
        func isRough(_ s: Double, _ t: Double, _ run: Double = 0) -> Bool {
            max(
                off(spot(s, t).q),
                run > 0 ? off(spot(s - run, t).q) : 0
            ) >= Self.telling
        }
        if let portal, isRough(0, 0) || isRough(portal.s, 0) {
            let few = Self.bends([-1.0, 0, 1].map { ($0, isUpTo($0)) }, with: across, from: asked)
            return (few.map(\.t), few.map(\.stop), true)
        }
        /// … Not before the deck's end: there a bank covers it, whose land is only so high as it is over that end.
        func isUnclear(_ s: Double, _ t: Double, _ run: Double) -> Bool {
            s > 0 && isRough(s, t, run)
        }
        guard portal != nil || (first ..< rows.count).contains(where: { k in
            let s = rows[k], up = across.indices.map { c in known[k][c].map { $0 - spot(s, across[c]).deck } ?? 0 }
            return across.indices.contains { c in
                guard Self.isFront(up[c], s, rise: nil, run: 0) else { return false }
                // (at one edge only: that is a slope beside the way)
                if k == first || up.min()! < up[c] / 2 { return true }
                let run = s - rows[k - 1]
                return Self
                    .isFront(up[c], s, rise: known[k][c]! - (known[k - 1][c] ?? known[k][c]!), run: run) || isUnclear(
                        s,
                        across[c],
                        run
                    )
            }
        }) else { return nil }
        var places: [(t: Double, stop: Double)] = []
        /// Where it stops there; nil: right where it begins.
        func stop(_ t: Double) -> Double? {
            guard let here = over(asked, t) else { return .infinity }
            guard here <= 1 else { return nil }
            var s = asked, was = [here]
            while s < last {
                s += 0.25
                guard let now = over(s, t) else { return .infinity }
                let back = min(4, was.count), low = was[was.count - back], run = Double(back) / 4
                if Self.isFront(now, s, rise: nil, run: 0),
                   Self.isFront(now, s, rise: now - low, run: run) || (t == 0 ? now : over(
                       s,
                       0
                   ) ?? now) < now / 2 || isUnclear(s, t, run)
                {
                    // (its foot)
                    var (a, b) = (s - run, s)
                    for _ in 0 ..<
                        6 { let m = (a + b) / 2; if (over(m, t) ?? now) < low + 0.3 { a = m } else { b = m } }
                    return max(asked, a - 0.3)
                }
                was.append(now)
            }
            return .infinity
        }
        for k in 0 ... parts {
            let t = Double(k) / Double(parts) * 2 - 1, s = stop(t)
            // (between a place where it stops at once and one where it does not, it begins at the front itself)
            if k > 0, let l = places.last, (l.stop < asked) != (s == nil) {
                var (free, gone) = s == nil ? (l.t, t) : (t, l.t)
                for _ in 0 ..<
                    6 { let m = (free + gone) / 2; if (over(asked, m) ?? 0) <= 1 { free = m } else { gone = m } }
                if free != t, free != l.t, let s = stop(free) { places.append((free, s)) }
            }
            places.append((t, s ?? -.infinity))
        }
        if portal != nil {
            // (right up to it; a slope or a wall beside the way may end a part of it before that)
            for i in places
                .indices { let most = isUpTo(places[i].t); if places[i].stop > most - 1.5 { places[i].stop = most } }
            let few = Self.bends(places, with: across, from: asked)
            return (few.map(\.t), few.map(\.stop), true)
        }
        // Beside a front it goes no further than that: on a slope or another road there it went on past the tunnel.
        let stood = places.filter { $0.stop.isFinite }.map { (x: spot(max(0, $0.stop), $0.t).x, s: $0.stop) }
        if places.contains(where: { abs($0.t) < 1e-9 && $0.stop < .infinity }), !stood.isEmpty {
            let slopes = stood.indices
                .flatMap { i in
                    stood[..<i].filter { abs($0.x - stood[i].x) > 1 }.map { (stood[i].s - $0.s) / (stood[i].x - $0.x) }
                }
                .sorted(), slope = slopes.isEmpty ? 0 : slopes[slopes.count / 2]
            let begins = stood.map { $0.s - slope * $0.x }.sorted()[stood.count / 2]
            for i in places.indices where places[i].stop > asked { places[i].stop = min(
                places[i].stop,
                max(asked, begins + slope * spot(0, places[i].t).x + 0.3)
            ) }
        }
        let few = Self.bends(places, with: across, from: asked)
        return (few.map(\.t), few.map(\.stop), false)
    }
    /// Of places across a way only those at which the line of its stops bends by more than 5 cm, these, and where that line comes past the row from which on there is any of it: each is a column of the mesh.
    private static func bends(_ all: [(t: Double, stop: Double)], with across: [Double], from asked: Double) -> [(
        t: Double,
        stop: Double
    )] {
        /// Where it would stop there, on a straight line between two others.
        func between(_ a: (t: Double, stop: Double), _ b: (t: Double, stop: Double),
                     _ t: Double) -> Double
        {
            a.stop == b.stop ? a.stop : a.stop + (b.stop - a.stop) * (t - a.t) / (
                b.t - a.t
            )
        }
        var out = Array(all.prefix(1)), i = 0
        while i < all.count - 1 {
            var j = i + 1
            while j + 1 < all.count,
                  all[i ... j]
                      .allSatisfy({
                          let s = between(all[i], all[j + 1], $0.t); return $0.stop == s || abs($0.stop - s) < 0.05 })
            { j += 1
            }
            out.append(all[j])
            i = j
        }
        for t in across {
            guard let k = out.firstIndex(where: { $0.t > t - 1e-6 }), k > 0, out[k].t > t + 1e-6 else { continue }
            let s = between(out[k - 1], out[k], t)
            if out[k - 1].stop == out[k].stop || s.isFinite { out.insert((t, s), at: k) }
        }
        for k in out.indices.dropFirst().reversed() {
            let (a, b) = (out[k - 1], out[k])
            guard a.stop.isFinite, b.stop.isFinite, min(a.stop, b.stop) < asked,
                  max(a.stop, b.stop) > asked + 0.05 else { continue }
            out.insert((a.t + (b.t - a.t) * (asked - a.stop) / (b.stop - a.stop), asked), at: k)
        }
        return out
    }

    /// Metres a parapet goes on beyond the deck's end, on the walls beside its road; and beside a path, which fades into the land sooner.
    static let beyond = 4.0, shortly = 2.0
    /// How far the walls behind a slab's ends go on: beside a road or a track that runs there within 2 m of its edge as far as beside any.
    func walls(_ line: Line, _ pieces: [Int]) -> [SIMD2<Double>] {
        (0 ..< 2).map { e in
            let a = line.at(e == 0 ? 0 : line.length), right = SIMD2(a.d.y, -a.d.x)
            var out = SIMD2(repeating: Self.shortly)
            for i in pieces where ![.path, .stairs].contains(index.file.pieces[i].way) {
                let p = index.file.pieces[i], half = Double(p.width) / 2
                for k in [p.points.lowerBound, p.points.upperBound - 1] {
                    let q = point(index.file.points[k]), v = SIMD2(q.x - a.p.x, q.y - a.p.y), x = simd_dot(v, right)
                    guard abs(simd_dot(v, a.d)) < 6 else { continue }
                    if half - x > a.sides.x - 2 { out.x = Self.beyond }
                    if half + x > a.sides.y - 2 { out.y = Self.beyond }
                }
            }
            return out
        }
    }
    /// The deck's end rests on a block with a wall to what is below, and two that hold the ground at its sides, as far as that falls away there: as high as the road under the parapets, then down to the land.
    /// - Parameters:
    ///   - line: as the deck was drawn
    ///   - level: metres its walls stay that high to its left and its right (`Rest.walls`)
    ///   - isBlock: false: only the walls beside its road, for it has others below
    mutating func abutment(_ line: Line, _ e: Int, _ stand: Stand, level: SIMD2<Double>, isBlock: Bool) {
        let whole = line.length, sign = e == 0 ? 1.0 : -1
        func at(_ s: Double) -> (p: SIMD3<Double>, d: SIMD2<Double>, sides: SIMD2<Double>) {
            line
                .at(e == 0 ? s : whole - s)
        }
        /// A place under its left or its right edge, and how far below its top the land is there.
        func edge(_ s: Double, _ isRight: Bool) -> (p: SIMD3<Double>, floor: Double, out: SIMD3<Double>) {
            let a = at(max(0, s)), side = SIMD2(a.d.y, -a.d.x) * (isRight ? 1 : -1),
                q = SIMD2(a.p.x, a.p.y) + a.d * min(
                    0,
                    s
                ) * sign + side * ((isRight ? a.sides.y : a.sides.x) - 0.12)
            let p = SIMD3(q.x, q.y, a.p.z)
            return (p, min(ground(q) ?? p.z, p.z), SIMD3(side.x, side.y, 0))
        }
        let reach = min(12, whole * 0.3), deep = stand.thick
        var front = 0.0
        for s in stride(from: 0.75, through: reach, by: 0.75) where isBlock && max(
            edge(s, false).p.z - edge(s, false).floor,
            edge(s, true).p.z - edge(s, true).floor
        ) > deep + 1.2 { front = s; break }
        guard front > 0 || !isBlock else { return }
        let l = edge(front, false), r = edge(front, true), a = at(front), look = SIMD3(a.d.x, a.d.y, 0) * sign,
            up = SIMD3(
                0.0,
                0,
                1
            )
        func down(_ x: (p: SIMD3<Double>, floor: Double, out: SIMD3<Double>)) -> SIMD3<Double> {
            SIMD3(
                x.p.x,
                x.p.y,
                x.floor - 1.5
            )
        }
        let lid = up * 0.3
        if isBlock { face(
            l.p - lid,
            r.p - lid,
            down(l),
            down(r),
            look,
            high: (l.p.z - l.floor, r.p.z - r.floor, -1.5, -1.5)
        ) }
        for isRight in [false, true] {
            let near = edge(front, isRight), end = edge(0, isRight)
            if isBlock { face(
                end.p - lid,
                near.p - lid,
                down(end),
                down(near),
                near.out,
                high: (end.p.z - end.floor, near.p.z - near.floor, -1.5, -1.5)
            ) }
            // Further on it holds the bank beside the road. (That is too little to be seen from afar.)
            guard isWhole, end.p.z - end.floor > 0.5 else { continue }
            var far = 1.0
            while far < 6, case let o = edge(-far, isRight), o.p.z - o.floor > 0.25 { far += 1 }
            let thick = near.out * 0.35, level = isRight ? level.y : level.x
            // (it ends where it has come down to the land: on to `far` in one slope it stood free on the way)
            func comesTo(_ s: Double) -> Double {
                end.p.z - max(0, s - level) * 0.9
            }
            if far > level, let s = stride(from: level + 0.25, to: far, by: 0.25).first(where: { comesTo($0) <= edge(
                -$0,
                isRight
            ).floor + 0.15 }) { far = s }
            var a = end, high = end.p
            for s in far > level ? [level, far] : [far] {
                let o = edge(-s, isRight), top = SIMD3(o.p.x, o.p.y, min(o.p.z, max(o.floor + 0.15, comesTo(s))))
                face(high, top, down(a), down(o), end.out, high: (high.z - a.floor, top.z - o.floor, -1.5, -1.5))
                face(
                    high - thick,
                    top - thick,
                    down(a) - thick,
                    down(o) - thick,
                    -end.out,
                    high: (high.z - a.floor, top.z - o.floor, -1.5, -1.5)
                )
                face(high, top, high - thick, top - thick, up, high: (2, 2, 2, 2))
                (a, high) = (o, top)
            }
            face(
                high,
                high - thick,
                down(a),
                down(a) - thick,
                -look,
                high: (high.z - a.floor, high.z - a.floor, -1.5, -1.5)
            )
        }
    }

    /// Steepest that ground lies by itself: so many metres out for each down.
    private static let slope = 1.5
    /// Where the foot of a bank is that begins here and goes down this way; nil: there is no room for it.
    private func foot(_ p: SIMD3<Double>, _ out: SIMD2<Double>, own: ((Int) -> Bool)? = nil) -> SIMD3<Double>? {
        var x = 0.0, z = p.z
        for k in 0 ..< 4 { guard let l = ground(SIMD2(p.x, p.y) + out * x) else { return nil }; z = min(
            l,
            p.z
        ); let far = (p.z - z) * Self.slope; x = min(30, k == 0 ? far : (x + far) / 2) }
        var isFree = true
        if let own, x > 1 { for t in stride(from: 1.0, through: x + 1, by: 2.5) where isFree { index.each(
            at: frame.place(SIMD2(p.x, p.y) + out * t),
            room: 0.5
        ) { s in if !own(s.piece), s.height < p.z - 0.5, s.height > z - 2 { isFree = false } } } }
        guard isFree else { return nil }
        let q = SIMD2(p.x, p.y) + out * (x + 0.4)
        return SIMD3(q.x, q.y, p.z - (x + 0.4) / Self.slope)
    }
    /// The slope of a bank under a row of places, or a wall where there is no room for one.
    private mutating func bank(_ top: [Edge], own: ((Int) -> Bool)? = nil) {
        var last: Int?
        for e in top {
            let f = foot(e.p, e.out, own: own), low = f ?? SIMD3(
                e.p.x,
                e.p.y,
                (ground(SIMD2(e.p.x, e.p.y)) ?? e.p.z) - 1.5
            ), k = corners.count
            let n = f == nil ? SIMD3(e.out.x, e.out.y, 0) : simd_normalize(SIMD3(e.out.x, e.out.y, Self.slope)),
                tone = f == nil ? Self.body : Self.earth
            corners.append(Corner(p: e.p, n: n, tone: tone, high: e.p.z - low.z))
            corners.append(Corner(p: low, n: n, tone: tone, high: f == nil ? -1.5 : 0))
            if let last { quad(last, last + 1, k, k + 1) }
            last = k
        }
    }

    /// A deck that ends high above the land, and nothing the survey has goes on: it lies on a bank there, not cut off in the air.
    mutating func cone(_ line: Line, _ e: Int, thick: Double) {
        let at = line.at(e == 0 ? 0 : line.length), out = at.d * (e == 0 ? -1 : 1), right = SIMD2(out.y, -out.x),
            sides = e == 0 ? SIMD2(
                at.sides.y,
                at.sides.x
            ) : at.sides, high = clear(at.p)
        guard high > 0.3, high < 14 else { return }
        let l = at.p - SIMD3(right.x, right.y, 0) * sides.x, r = at.p + SIMD3(right.x, right.y, 0) * sides.y,
            down = SIMD3(
                0,
                0,
                0.12
            )
        var top: [Edge] = []
        let n = isWhole ? 8 : 4
        for k in 0 ... n { let t = Double(k) / Double(n), a = (t - 0.5) * .pi; top.append(Edge(
            p: l + (r - l) * t - down,
            out: out * cos(a) + right * sin(a)
        )) }
        bank(top)
    }

    /// The way behind an abutment, up on a bank: a road on top, closed, its sides sloping to the land, or upright where something is in the way.
    mutating func ramp(
        _ rest: Rest,
        _ goesOn: BridgeFile.Ends,
        tone: UInt8,
        width: Double,
        margins: SIMD2<Double>,
        painted: Double,
        sink: Double,
        ends: [BridgeJoints.End?]
    ) {
        var r = rest
        thin(&r.line)
        let one = isWhole ? 4.0 : 12
        r.line.add(stride(from: one, to: r.line.length, by: one).map { $0 })
        let d = deck(
            r,
            goesOn,
            tone: tone,
            width: width,
            margins: margins,
            painted: painted,
            under: nil,
            thick: 0.4,
            sink: sink,
            ends: ends,
            isClosed: false,
            isDense: true
        )
        for e in 0 ..< 2 where r.lands[e] { apron(d, e, tone: tone, width: width, margins: margins, painted: painted) }
        let own = Set([d.line.at(0).p, d.line.at(d.line.length).p].flatMap { p in var i: [Int] = []; index.each(
            at: frame.place(SIMD2(p.x, p.y)),
            room: 2
        ) { i.append($0.piece) }; return i })
        for edge in [d.left, d.right] {
            bank(edge.map { Edge(p: $0.p - SIMD3(0, 0, 0.12), out: $0.out) }) { own.contains($0) }
        }
        for e in 0 ..< 2 where r.hangs[e] { cone(d.line, e, thick: 0.4) }
    }

    // MARK: Parapets

    /// Metres of height, and of thickness; of a railing: 0.
    private struct Fence { var high: Double, thick: Double }

    /// - Parameters:
    ///   - after: the decks that go on straight from its first and from its last end (`BridgeJoints.followers`): the parapets of both are one there
    ///   - isSlab: its own pieces are roads that lie on it, and may leave it over its edge
    ///   - over: metres beside its road, to its left and its right, and whether a piece comes over that to the road at this end of it; nil: none does
    mutating func fences(
        _ d: Drawn,
        _ rest: Rest,
        _ kind: Kind,
        _ structure: BridgeFile.Structure,
        after: [[Int]],
        isSlab: Bool,
        over: BridgeJoints.Rims?,
        own: (Int) -> Bool
    ) {
        // (a short one that comes to a road is all mouth but for its last metres on the land: its parapets are those of its mouth)
        let isMouth = d.line.length < rest.line
            .length / 2 && (d.mouths[0] && rest.lands[1] || d.mouths[1] && rest.lands[0]),
            long = isMouth ? rest.line.length : d.line.length
        guard isWhole, long > 3, d.left.count > 1 else { return }
        let onto = rest.lanes.reduce(into: Set<Int>()) { $0.formUnion($1?.onto ?? []) }
        let fence = kind.isWalled || structure == .arch && kind.isRail ? Fence(high: 0.95, thick: 0.28) : Fence(
            high: 1.05,
            thick: 0
        )
        var edges: [(line: [Edge], ends: [Bool], corner: Double)] = []
        for (sign, edge) in [(-1, d.left), (1, d.right)] {
            var line = edge, ends = rest.lands
            // (between a lane and its carriageway up to the nose, where that one's ends, too)
            for (e, lane) in rest.lanes.enumerated() {
                guard let lane, lane.isRight == (sign == 1) else { continue }
                let n = d.line.points.count
                func away(_ k: Int) -> Double {
                    e == 0 ? d.line.along[k] : d.line.length - d.line.along[n - 1 - k]
                }
                guard let k = (1 ..< n).first(where: { away($0) >= lane.wall }),
                      k < line.count else { line = []; break }
                let a = line[e == 0 ? k - 1 : line.count - k], b = line[e == 0 ? k : line.count - 1 - k],
                    t = (lane.wall - away(k - 1)) / max(
                        0.01,
                        away(k) - away(k - 1)
                    )
                if e == 0 { line.removeFirst(k) } else { line.removeLast(k) }
                line.insert(Edge(p: a.p + (b.p - a.p) * t, out: b.out), at: e == 0 ? 0 : line.count)
                ends[e] = true
            }
            guard line.count > 1 else { continue }
            // (on over the walls beside the road)
            for e in 0 ..< 2 where rest.lands[e] {
                let at = d.line.at(e == 0 ? 0 : d.line.length),
                    out = at.d * (e == 0 ? -1 : 1) * (sign == 1 ? rest.walls[e].y : rest.walls[e].x),
                    a = e == 0 ? line.first! : line.last!, new = Edge(
                        p: a.p + SIMD3(out.x, out.y, 0),
                        out: a.out
                    )
                if e == 0 { line.insert(new, at: 0) } else { line.append(new) }
            }
            edges.append((line, ends, over.map { BridgeJoints.corner(beyond: sign == 1 ? $0.wide.y : $0.wide.x) } ?? 0))
        }
        // (what lies beside it is looked up once for both)
        var (low, high) = (SIMD3(repeating: Double.infinity), SIMD3(repeating: -Double.infinity))
        for l in edges { for e in l.line { (low, high) = (simd_min(low, e.p), simd_max(high, e.p)) } }
        guard low.x <= high.x else { return }
        let near = beside(
            low,
            high,
            own: { own($0) || after[0].contains($0) || after[1].contains($0) },
            over: { isSlab && own($0) },
            onto: onto,
            crosses: over?.crosses
        )
        for l in edges { for run in runs(
            l.line,
            near,
            corner: l.corner,
            least: isMouth ? min(5, long * 0.2) : 5,
            ends: l.ends,
            goesOn: after.map { !$0.isEmpty }
        ) { raise(fence, run) } }
    }

    /// Metres down to the land or a slab from which on a parapet stands at an edge.
    private static let fall = 0.6
    /// Metres beyond an edge at which another one's slab has to lie for no parapet to stand there. With a gap between somebody falls; and where it ends soon after the edge neither of the two had one, for its own has none so near to a deck.
    private static let slabAt = [0.1, 0.5, 1]
    /// Another deck near an edge, in metres round the square's middle.
    struct Beside {
        /// Its middle line with its height, and the box round that as far as it matters.
        var line: [SIMD3<Double>] = [], low = SIMD3(repeating: Double.infinity),
            high = SIMD3(repeating: -Double.infinity)
        /// Half its width at each of these, the widest of them, and how far beside that nobody falls between the two.
        var wide: [Double] = [], half = 0.0, room: Double
        /// Its left and its right edge at each of these, if it is a slab and not the deck on it.
        var rims: [(left: SIMD2<Double>, right: SIMD2<Double>)] = []
        /// Its ends that may open into another one, wider there, and the way it comes from.
        var mouths: [(end: Int, at: SIMD2<Double>, from: SIMD2<Double>)] = []

        init(_ l: Line, room: Double, isSlab: Bool = false) {
            self.room = room
            for k in l.points.indices {
                let s = l.sides[k], m = (s.y - s.x) / 2
                var p = l.points[k]
                if m != 0 { let d = l.at(l.along[k]).d; p += SIMD3(d.y, -d.x, 0) * m }
                line.append(p)
                wide.append((s.x + s.y) / 2)
                if isSlab { let d = l.at(l.along[k]).d, side = SIMD2(d.y, -d.x), q = SIMD2(
                    l.points[k].x,
                    l.points[k].y
                ); rims.append((q - side * s.x, q + side * s.y)) }
                (low, high, half) = (simd_min(low, p), simd_max(high, p), max(half, wide[k]))
            }
        }
        /// This end may open into another one.
        mutating func open(_ e: Int) {
            guard line.count > 1 else { return }
            let a = e == 0 ? line[0] : line[line.count - 1], b = e == 0 ? line[1] : line[line.count - 2]
            mouths.append((e, SIMD2(a.x, a.y), SIMD2(b.x - a.x, b.y - a.y)))
        }
    }
    /// A part of such a line that may matter for a part of an edge.
    private struct Stretch {
        var a: SIMD3<Double>, d: SIMD3<Double>, half: Double, more: Double, room: Double
        /// Of a slab its four corners.
        var isSlab = false, x = SIMD4<Double>.zero, y = SIMD4<Double>.zero
        /// It lies on the slab whose edge that is: it closes it only where it runs across it, not where it runs along inside.
        var isOver = false
        /// The box in which it may close an edge.
        var low = SIMD3<Double>.zero, high = SIMD3<Double>.zero
        /// An end of it that opens into another one, or not a number.
        var mouth = SIMD2(repeating: Double.nan), from = SIMD2<Double>.zero
        /// … over the rim beside that one's road: its sides are led round at the road, not at the edge.
        var isCrossing = false

        /// The sine of the angle from which on a road runs across an edge (17 degrees).
        static let across = 0.3

        func meets(_ l: SIMD3<Double>,
                   _ h: SIMD3<Double>) -> Bool
        {
            low.x < h.x && low.y < h.y && low.z < h.z && high.x > l.x && high.y > l
                .y && high.z > l.z
        }

        /// Whether it closes the edge at this place of it, where that runs along `way`.
        /// - Parameter corner: metres that the sides of one that crosses the rim are apart from it there already
        func closes(_ p: SIMD3<Double>, _ way: SIMD2<Double>, corner: Double) -> Bool {
            guard !isSlab, p.x > low.x, p.x < high.x, p.y > low.y, p.y < high.y else { return false }
            let v = SIMD2(p.x - a.x, p.y - a.y), f = SIMD2(d.x, d.y), l2 = simd_length_squared(f), t = l2 > 0 ? min(
                1,
                max(0, simd_dot(v, f) / l2)
            ) : 0, away = simd_length_squared(v - f * t), half = half + more * t
            guard away < (half + 4.2) * (half + 4.2), abs(a.z + d.z * t - p.z) < 0.9 else { return false }
            if isOver {
                return away < half * half && abs(way.x * f.y - way.y * f.x) > Self.across * l2
                    .squareRoot() * simd_length(way)
            }
            if away < (half + room) * (half + room) { return true }
            // (on the side it comes from)
            let m = SIMD2(p.x, p.y) - mouth
            guard simd_dot(m, from) > 0 else { return false }
            return isCrossing ? away < (half + corner) * (half + corner) : simd_length(m) < half + 6
        }
        /// Whether a slab lies there as it is drawn, no lower than nobody falls. (Its width can change by metres within two: round its middle line it would reach too far there.)
        func carries(_ p: SIMD3<Double>) -> Bool {
            guard isSlab, p.x > low.x, p.x < high.x, p.y > low.y, p.y < high.y else { return false }
            var isOn = false
            for i in 0 ..<
                4
            { let j = (i + 3) % 4; if (y[i] > p.y) != (y[j] > p.y),
                                      p.x < x[i] + (x[j] - x[i]) * (p.y - y[i]) / (y[j] - y[i]) { isOn.toggle() }
            }
            let f = SIMD2(d.x, d.y), l2 = simd_length_squared(f), t = l2 > 0 ? min(
                1,
                max(0, simd_dot(SIMD2(p.x - a.x, p.y - a.y), f) / l2)
            ) : 0, down = p.z - a.z - d.z * t
            return isOn && down < BridgeMesh.fall && down > -0.9
        }
    }
    /// The other decks near a box: most have none.
    /// - Parameters:
    ///   - over: its own, if it is a slab: the roads on it
    ///   - onto: the pieces of a carriageway this one runs into: there the edge ends right at that one's, and at that of the slab under it.
    ///   - crosses: whether a piece comes over a rim to the road at this end of it
    private mutating func beside(
        _ a: SIMD3<Double>,
        _ b: SIMD3<Double>,
        own: (Int) -> Bool,
        over: (Int) -> Bool,
        onto: Set<Int>,
        crosses: ((Int, Int) -> Bool)?
    ) -> [Stretch] {
        var out: [Stretch] = []
        func add(_ o: Beside, _ i: Int? = nil, isOnto: Bool, isOver: Bool = false) {
            // (all round it, and as high)
            let far = SIMD3(o.half + 4.2, o.half + 4.2, 0.9)
            guard o.low.x - far.x < b.x, o.low.y - far.y < b.y, o.low.z - far.z < b.z, o.high.x + far.x > a.x,
                  o.high.y + far.y > a.y, o.high.z + far.z > a.z else { return }
            let isCrossing = o.mouths.map { m in i.flatMap { crosses?($0, m.end) } ?? false }
            for k in 1 ..< max(1, o.line.count) {
                let (p, q) = (o.line[k - 1], o.line[k])
                var s = Stretch(
                    a: p,
                    d: q - p,
                    half: o.wide[k - 1],
                    more: o.wide[k] - o.wide[k - 1],
                    room: isOnto ? 0 : o.room,
                    isOver: isOver,
                    low: simd_min(p, q) - far,
                    high: simd_max(p, q) + far
                )
                guard s.meets(a, b) else { continue }
                if !o.rims.isEmpty { let (m, n) = (o.rims[k - 1], o.rims[k]); (s.isSlab, s.x, s.y) = (
                    true,
                    SIMD4(m.left.x, m.right.x, n.right.x, n.left.x),
                    SIMD4(m.left.y, m.right.y, n.right.y, n.left.y)
                ) }
                out.append(s)
                if !isOnto, !isOver { for (m, isCrossing) in zip(o.mouths, isCrossing) { var s = s; (
                    s.mouth,
                    s.from,
                    s.isCrossing
                ) = (m.at, m.from, isCrossing); out.append(s) } }
            }
        }
        var slabs: Set<Int> = [], ours: Set<Int> = []
        index.pieces(from: frame.place(SIMD2(a.x - 5, a.y - 5)), to: frame.place(SIMD2(b.x + 5, b.y + 5))) { i in
            let isOver = over(i)
            if let b = index.file.pieces[i].body { if own(i) { ours.insert(b) } else { slabs.insert(b) } }
            guard isOver || !own(i), !laned.contains(where: { $0.piece == i }) else { return }
            if others[i] == nil { others[i] = other(i) }
            add(others[i]!, i, isOnto: onto.contains(i), isOver: isOver)
        }
        for l in laned where !own(l.piece) { add(l.deck, l.piece, isOnto: false) }
        // (another one's slab, too, though no road on it comes near: nobody falls onto that)
        for b in slabs.union(onto.compactMap { index.file.pieces[$0].body }).subtracting(ours) {
            // (after the pieces' own numbers)
            let key = index.file.pieces.count + b
            if others[key] == nil {
                // (its top is drawn lower than its line; from there on as for the land)
                let r = index.file.bodies[b].points
                others[key] = Beside(
                    Line(r.map { point(index.file.spines[$0]) - SIMD3(0, 0, Self.lower) }, r.map { SIMD2(
                        Double(index.file.sides[$0].x),
                        Double(index.file.sides[$0].y)
                    ) / 100 }),
                    room: 0,
                    isSlab: true
                )
            }
            add(others[key]!, isOnto: true)
        }
        return out
    }
    private func other(_ i: Int) -> Beside {
        let p = index.file.pieces[i], m = Self.margins(p), half = Double(p.width) / 2
        var out = Beside(
            Line(p.points.map { point(index.file.points[$0]) }, [SIMD2(half + m.x, half + m.y)]),
            room: p.body == nil ? BridgeJoints.narrow : 1.3
        )
        if BridgeJoints
            .has(p.way) { for (e, isOn) in [p.goesOn.first, p.goesOn.last].enumerated() where isOn { out.open(e) } }
        return out
    }

    /// The parts of an edge at which one would fall: not where another deck lies beside it or opens into it, nor where the land is as high.
    /// - Parameters:
    ///   - least: metres a parapet is long
    ///   - ends: whether its first and its last end is one, and nothing goes on there
    ///   - goesOn: whether the next deck's begins there
    private func runs(
        _ edge: [Edge],
        _ all: [Stretch],
        corner: Double,
        least: Double,
        ends isCut: [Bool],
        goesOn: [Bool]
    ) -> [[(e: Edge, isEnd: Bool)]] {
        var along = [0.0]
        for i in edge.indices.dropFirst() { along.append(along[i - 1] + simd_distance(
            SIMD2(edge[i].p.x, edge[i].p.y),
            SIMD2(edge[i - 1].p.x, edge[i - 1].p.y)
        )) }
        let whole = along.last!
        guard whole > 2 else { return [] }
        var i = 0
        /// The edge there, and which way it runs. (Asked for from the first to the last.)
        func at(_ s: Double) -> (e: Edge, way: SIMD2<Double>) {
            while i < edge.count - 2, along[i + 1] < s { i += 1 }
            let l = along[i + 1] - along[i], t = l > 1e-6 ? min(1, max(0, (s - along[i]) / l)) : 0, a = edge[i],
                b = edge[i + 1], out = a.out + (b.out - a.out) * t, v = simd_length(out)
            return (Edge(p: a.p + (b.p - a.p) * t, out: v > 0.1 ? out / v : b.out), SIMD2(b.p.x - a.p.x, b.p.y - a.p.y))
        }
        let n = max(1, Int((whole / 2.5).rounded(.up))), one = whole / Double(n),
            places = (0 ... n).map { at(one * Double($0)) }
        var out: [[(e: Edge, isEnd: Bool)]] = [], from: Double?, isRest = false,
            ends: [(Double, Double, isRest: Bool)] = [], near: [Stretch] = []
        func isBesideSlab(_ e: Edge) -> Bool {
            near.contains { $0.isSlab } && Self.slabAt.allSatisfy { m in
                near.contains { $0.carries(e.p + SIMD3(
                    e.out.x,
                    e.out.y,
                    0
                ) * m) }
            }
        }
        func isOpen(_ q: (e: Edge, way: SIMD2<Double>), slabs: Bool = true) -> Bool {
            !near.contains { $0.closes(
                q.e.p,
                q.way,
                corner: corner
            ) } && !(slabs && isBesideSlab(q.e)) && ground(SIMD2(q.e.p.x, q.e.p.y) + q.e.out * 0.5)
                .map { $0 < q.e.p.z - Self.fall } ?? true
        }
        /// Where one begins between a place at which there is none and one at which there is, to 15 cm.
        func border(_ none: Double, _ some: Double) -> Double {
            var (a, b) = (none, some)
            for _ in 0 ..< 4 { let m = (a + b) / 2; i = 0; if isOpen(at(m)) { b = m } else { a = m } }
            return b
        }
        /// Whether only another one's slab ends it there.
        func isCutBySlab(_ s: Double) -> Bool {
            i = 0; return isOpen(at(s), slabs: false)
        }
        for k in 0 ... n {
            // (of what lies beside the whole of it only what does so within 40 m)
            if k % 16 == 0, !all.isEmpty {
                var (low, high) = (places[max(0, k - 1)].e.p, places[max(0, k - 1)].e.p)
                for j in k ...
                    min(n, k + 15) { low = simd_min(low, places[j].e.p); high = simd_max(high, places[j].e.p) }
                near = all.filter { $0.meets(low, high) }
            }
            let s = one * Double(k)
            if isOpen(places[k]) {
                guard from == nil else { continue }
                let f = k == 0 ? 0 : border(s - one, s)
                (from, isRest) = (f, k > 0 && isCutBySlab(f - 0.2))
            } else if let f = from {
                let e = border(s, s - one)
                ends.append((f, max(f, e), isRest || isCutBySlab(e + 0.2)))
                from = nil
            }
        }
        if let f = from { ends.append((f, whole, isRest)) }
        // (what is short is no parapet, unless the bridge is, or it is the last bit of the next one's, or what a slab leaves of a longer one)
        for (a, b, isRest) in ends
            where b - a > (isRest || a < 0.01 && goesOn[0] || b > whole - 0.01 && goesOn[1] ? 1 : min(
                least,
                whole * 0.4
            ))
        {
            i = 0
            var run = [(e: at(a).e, isEnd: isCut[0] || a > 0.01)]
            for k in edge.indices where along[k] > a + 0.05 && along[k] < b - 0.05 { run.append((edge[k], false)) }
            run.append((at(b).e, isCut[1] || b < whole - 0.01))
            out.append(run)
        }
        return out
    }

    /// Without the places that lie on the line between two others, to 2 cm to a side and 1 cm up: the deck needs those for its beam, or for its other edge. (They were three fifths of all that parapets were made of in Zürich.)
    private static func slim(_ run: [(e: Edge, isEnd: Bool)]) -> [(e: Edge, isEnd: Bool)] {
        guard run.count > 2 else { return run }
        var keep = [Bool](repeating: false, count: run.count), parts = [(0, run.count - 1)]
        (keep[0], keep[run.count - 1]) = (true, true)
        while let (a, b) = parts.popLast() {
            guard b - a > 1 else { continue }
            let p = run[a].e.p, d = run[b].e.p - p, l2 = max(1e-9, d.x * d.x + d.y * d.y)
            var worst = 1.0, at = 0
            for k in a + 1 ..< b {
                let q = run[k].e.p - p, t = min(1, max(0, (q.x * d.x + q.y * d.y) / l2)), v = q - d * t, off = max(
                    simd_length(SIMD2(v.x, v.y)) / 0.02,
                    abs(v.z) / 0.01
                )
                if off > worst { (worst, at) = (off, k) }
            }
            if at > 0 { keep[at] = true; parts.append((a, at)); parts.append((at, b)) }
        }
        return run.indices.filter { keep[$0] }.map { run[$0] }
    }

    private mutating func raise(_ f: Fence, _ all: [(e: Edge, isEnd: Bool)]) {
        let up = SIMD3(0.0, 0, 1), run = Self.slim(all)
        guard f.thick > 0 else {
            // A railing is a veil with a slim handrail.
            let first = corners.count
            for r in run {
                let n = SIMD3(r.e.out.x, r.e.out.y, 0), p = r.e.p - n * 0.06
                corners.append(Corner(p: p, n: n, tone: Self.railing, high: 3))
                corners.append(Corner(p: p + up * f.high, n: n, tone: Self.railing, edge: f.high, high: 3))
            }
            layer = .veil
            for k in 1 ..< run.count { quad(first + k * 2 - 2, first + k * 2 - 1, first + k * 2, first + k * 2 + 1) }
            layer = .near
            for k in 1 ..< run.count { rope(
                corners[first + k * 2 - 1].p,
                corners[first + k * 2 + 1].p,
                0.045,
                grows: f.high
            ) }
            layer = .solid
            return
        }
        layer = .near
        defer { layer = .solid }
        // (it rises at its ends, within a metre)
        var line: [(p: SIMD3<Double>, out: SIMD3<Double>, high: Double)] = run.map { (
            $0.e.p,
            SIMD3($0.e.out.x, $0.e.out.y, 0),
            f.high
        ) }
        for e in 0 ..< 2 where e == 0 ? run.first!.isEnd : run.last!.isEnd {
            let a = e == 0 ? 0 : line.count - 1, b = e == 0 ? 1 : line.count - 2, v = line[b].p - line[a].p,
                l = simd_length(v), t = min(
                    0.45,
                    1 / max(l, 0.1)
                )
            let new = (p: line[a].p + v * t, out: line[a].out, high: f.high)
            line[a].high = 0.3
            line.insert(new, at: e == 0 ? 1 : line.count - 1)
        }
        let first = corners.count
        for r in line {
            func add(_ inside: Double, _ z: Double, _ n: SIMD3<Double>) {
                corners.append(Corner(
                    p: r.p - r.out * inside + up * z,
                    n: n,
                    tone: Self.fence,
                    edge: z,
                    high: 3 + z
                ))
            }
            add(0, 0, r.out); add(0, r.high, r.out); add(0, r.high, up); add(f.thick, r.high, up); add(
                f.thick,
                r.high,
                -r.out
            ); add(f.thick, 0, -r.out)
        }
        for k in 1 ..< line.count { for c in [0, 2, 4] { quad(
            first + (k - 1) * 6 + c,
            first + (k - 1) * 6 + c + 1,
            first + k * 6 + c,
            first + k * 6 + c + 1
        ) } }
        for e in 0 ..< 2 {
            let k = first + (e == 0 ? 0 : (line.count - 1) * 6), a = line[e == 0 ? 0 : line.count - 1].p,
                b = line[e == 0 ? 1 : line.count - 2].p, v = SIMD2(
                    a.x - b.x,
                    a.y - b.y
                ), n = simd_length(v) > 0.01 ? simd_normalize(v) : SIMD2(1, 0)
            for c in [0, 1, 5, 4] { corners.append(Corner(
                p: corners[k + c].p,
                n: SIMD3(n.x, n.y, 0),
                tone: Self.fence,
                edge: Double(corners[k + c].edge),
                high: 3
            )) }
            let m = corners.count
            quad(m - 4, m - 3, m - 2, m - 1)
        }
    }

    /// A rope, a cable or a handrail from here to there: it is turned to the eye, and never thinner than one can see it.
    mutating func rope(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ radius: Double, grows: Double = 0) {
        let l = simd_distance(a, b), k = corners.count
        guard l > 0.05 else { return }
        for p in [a, b] { for s in [1.0, -1] { corners.append(Corner(
            p: p,
            n: (b - a) / l,
            tone: Self.rope,
            beside: radius * s,
            edge: grows,
            high: 5
        )) } }
        quad(k, k + 1, k + 2, k + 3)
    }
}
