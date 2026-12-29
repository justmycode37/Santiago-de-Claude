import Foundation
import simd

/// What holds a bridge: piers, arches, trusses, pylons with their ropes, and the shade it lays on the land. Where the survey or a source knows them they are as it has them; else at the distances and of the size that is usual.
nonisolated extension BridgeMesh {
    struct Post {
        /// As `BridgeFile.Support`; 0: the usual size.
        var at: Double, beside = 0.0, long = 0.0, wide = 0.0, turn = 0.0, isRound = false,
            kind = BridgeFile.Support.Kind.pier, high = 0.0
        /// How many of them stand side by side here, of which this is one; 0: as many as such a deck needs.
        var count = 0
    }
    struct Stand {
        var structure: BridgeFile.Structure, thick: Double
        var posts: [Post] = []
        /// Metres down to the land, at the most.
        var most = 0.0
        /// Metres from the top to the bottom of its beam, between two piers and over one; of a truss: how high it is.
        var middle = 0.0, root = 0.0
        /// Its deck is a plate on a beam.
        var isDeep = false
        /// The truss or the arch is over the deck.
        var isAbove = false
        /// Where it is held: both ends, and in between.
        fileprivate var held: [Double] = []

        func depth(_ s: Double, _ whole: Double) -> Double {
            guard isDeep else { return thick }
            guard root > middle + 0.05, let k = held.firstIndex(where: { $0 > s }), k > 0 else { return middle }
            let a = held[k - 1], b = held[k], t = (s - a) / max(0.1, b - a), isFirst = t < 0.5, u = abs(2 * t - 1),
                end = isFirst ? k - 1 : k
            // (to a wall at the end it needs no more than in the middle)
            guard end > 0, end < held.count - 1,
                  b - a > 50 || isFirst && k > 1 && a - held[k - 2] > 50 || !isFirst && k + 1 < held
                      .count && held[k + 1] - b > 50 else { return middle }
            return middle + (root - middle) * u * u
        }
        /// Where the deck needs corners for that: so many parts from one pier to the next.
        func places(in whole: Double, parts: Int) -> [Double] {
            guard root > middle + 0.05 else { return [] }
            var out: [Double] = []
            for k in held.indices.dropFirst() {
                let a = held[k - 1], long = held[k] - a, n = long > 20 ? parts : 1
                for i in 0 ... n { let s = a + long * Double(i) / Double(n); if s < whole { out.append(s) } }
            }
            return out
        }
    }

    // MARK: Which

    func plan(
        _ rest: Rest,
        _ given: BridgeFile.Structure,
        _ build: Int?,
        _ kind: Kind,
        thick: Double,
        own: (Int) -> Bool
    ) -> Stand {
        // (nearly every truss under a road or a path that nothing is measured of is in the walls of a covered bridge of wood, and that is there with the houses)
        let structure = given == .truss && !kind.isRail && build
            .map({ index.file.builds[$0].depth <= 0 }) ?? true ? .beam : given
        var out = Stand(structure: structure, thick: thick)
        let line = rest.line, l = line.length
        guard line.points.count > 1, !structure.isBank else { return out }
        for i in 1 ..< max(2, Int(l / 8)) { out.most = max(out.most, clear(line.at(min(l, Double(i) * 8)).p) - thick) }
        let wide = line.widest, given = build.map { index.file.builds[$0] }
        if let given {
            out.isAbove = given.isAbove
            for i in given.supports {
                let s = index.file.supports[i],
                    n = given.supports.count { abs(index.file.supports[$0].at - s.at) < 0.6 }
                out.posts.append(Post(
                    at: Double(s.at) + rest.start,
                    beside: Double(s.beside),
                    long: Double(s.long),
                    wide: Double(s.wide),
                    turn: Double(s.turn),
                    isRound: s.isRound,
                    kind: s.kind,
                    high: Double(s.high),
                    count: s.wide == 0 && s.beside == 0 ? 0 : n
                ))
            }
        } else if structure == .arch, l >= 9, out.most > 3 {
            // The usual viaduct of stone: 20 m from pier to pier; one that is short is a single arch, and a wide road's have more room.
            let span = kind.isRail ? 20.0 : wide > 9 && out.most > 20 && l > 90 ? 42 : min(
                24,
                max(10, 8 + out.most * 0.6)
            ), n = l < 34 ? 1 : max(2, Int((l / span).rounded())), one = l / Double(n)
            out.posts = (1 ..< max(1, n)).map { Post(at: one * Double($0)) }
        } else if l >= 22, out.most > 3 {
            var span = min(45, max(16, 14 + 0.7 * out.most))
            switch structure {
            // (a footbridge on ropes hangs from its ends)
            case .suspension: span = kind.isPath ? .infinity : 140
            case .cable: span = 120
            case .truss: span = 50
            default: if kind.isPath { span = max(18, span * 0.7) }
            }
            let n = Int((l / span).rounded())
            if n > 1 { out.posts = (1 ..< n).map { Post(at: l * Double($0) / Double(n)) } }
        }
        if rest.lanes
            .contains(where: { $0 != nil }) { let free = rest.free; out.posts.removeAll { !free.contains($0.at) } }
        out.held = [0]
        // (those side by side hold it at one place)
        for p in out.posts where p.at > out.held.last! + 0.5 && p.at < l - 0.5 { out.held.append(p.at) }
        out.held.append(l)
        var span = 0.0
        for k in out.held.indices.dropFirst() { span = max(span, out.held[k] - out.held[k - 1]) }
        let known = Double(given?.depth ?? 0)
        switch structure {
        case .plain, .beam, .cable:
            guard l >= Self.long, wide >= 4.5, out.most > 4, span > 18 else { break }
            let room = out.most * 0.4
            out.isDeep = true
            out.middle = min(room, max(1.3, known > 0 ? min(known, span / 24) : min(3.2, span / 24)))
            // (one over a wide span is deeper over its piers)
            out.root = structure != .cable && span > 65 && out.most > 14 ? min(
                room,
                max(out.middle, known > 0 ? known : min(8, span / 17))
            ) : out.middle
            if out.middle < 0.9 { out.isDeep = false }
        case .truss:
            out.middle = known > 0 ? known : min(7, max(1.4, min(span, 90) / 9))
            out.isAbove = out.isAbove || out.most < out.middle + 2.5
        default: break
        }
        return out
    }

    // MARK: As triangles

    mutating func hold(_ s: Stand, _ line: Line, _ kind: Kind, sink: Double, own: (Int) -> Bool) {
        guard line.points.count > 1 else { return }
        switch s.structure {
        case .arch where s.most > 3 && (!kind.isPath || line.widest > 2): return arches(
                s,
                line,
                kind,
                sink: sink,
                own: own
            )
        case .truss: truss(s, line, sink: sink)
        case .suspension, .cable: ropes(s, line, sink: sink)
        default: break
        }
        // (those side by side come one after the other)
        var k = 0
        while k < s.posts.count {
            var n = k + 1
            while n < s.posts.count, abs(s.posts[n].at - s.posts[k].at) < 0.6 { n += 1 }
            piers(Array(s.posts[k ..< n]), s, line, kind, sink: sink, own: own)
            k = n
        }
    }

    /// Whether another deck lies there between these two heights.
    private func isTaken(_ q: SIMD2<Double>, _ low: Double, _ top: Double, own: (Int) -> Bool) -> Bool {
        var out = false
        index
            .each(at: frame.place(q), room: 1.5) { s in
                if !own(s.piece), s.height < top, s.height > low { out = true }
            }
        return out
    }

    /// The piers at one place, side by side, and the beam on their heads.
    private mutating func piers(
        _ all: [Post],
        _ s: Stand,
        _ line: Line,
        _ kind: Kind,
        sink: Double,
        own: (Int) -> Bool
    ) {
        let at = line.at(all[0].at), side = SIMD2(at.d.y, -at.d.x), wide = at.sides.x + at.sides.y,
            down = sink + (s.structure == .truss && !s.isAbove ? s.thick + s.middle : s.depth(
                all[0].at,
                line.length
            )), top = at.p.z - down
        let isKnown = all[0].count > 0, middle = (at.sides.y - at.sides.x) / 2
        let row: [Post]
        if isKnown { row = all } else {
            let n = s.isDeep ? max(1, Int((wide / 16).rounded(.up))) : max(1, Int((wide / 11).rounded(.up)))
            row = (0 ..< n)
                .map { k in
                    var p = all[0]; p
                        .beside = middle + (Double(k) + 0.5 - Double(n) / 2) * wide / Double(n) *
                        (s.isDeep ? 0.6 : 1); return p
                }
        }
        var heads: [(x: Double, half: Double, long: Double, high: Double)] = []
        for p in row {
            let q = SIMD2(at.p.x, at.p.y) + side * p.beside
            guard let floor = ground(q), !isTaken(q, floor + 1, at.p.z - 1, own: own) else { continue }
            let high = top - floor, n = Double(row.count)
            var long = p.long, across = p.wide
            if long <= 0 { long = 2 * min(1.4, 0.35 + max(0, high) * 0.03) * (kind.isPath ? 0.55 : 1) }
            // (a mast may stand where the land is as high as the deck: its ropes hang there all the same)
            if p.kind == .pylon { pylon(at, p, row.count, s, line, long: long) }
            guard high > (isKnown ? 0.8 : 2.5) else { continue }
            if across <= 0 { across = max(
                long,
                kind.isPath ? 0 : s.isDeep || kind.isRail ? min(wide / n * 0.42, 6) : 2 * min(wide / n * 0.3, 2.6)
            ) }
            // (never wider than what lies on it)
            across = min(across, max(0.5, wide - 0.3))
            let isRound = isKnown ? p.isRound : !(s.isDeep || kind.isRail), c = cos(p.turn), t = sin(p.turn), d = SIMD2(
                at.d.x * c - at.d.y * t,
                at.d.x * t + at.d.y * c
            )
            column(q, d, long: long, wide: across, isRound: isRound, from: floor, to: top + 0.2)
            if abs(p.turn) < 0.35 { heads.append((p.beside, across / 2, long, high)) }
        }
        // A plate needs a beam to lie on, unless its piers are as wide as it is.
        guard !heads.isEmpty, !s.isDeep, !kind.isPath, s.structure != .truss, wide > 5,
              heads.allSatisfy({ $0.high > 3 }) else { return }
        let from = heads.map { $0.x - $0.half }.min()!, to = heads.map { $0.x + $0.half }.max()!, high = min(
            1.3,
            heads[0].high * 0.22
        ), long = heads.map(\.long).max()!
        guard to - from < wide * 0.8, long < 4 else { return }
        let end = (low: max(from - (wide * 0.5), middle - wide * 0.42), up: min(to + wide * 0.5, middle + wide * 0.42))
        cap(
            at.p,
            at.d,
            long: long + 0.1,
            foot: (from, to),
            head: (min(from, end.low), max(to, end.up)),
            from: top - high,
            to: top + 0.1,
            floor: at.p.z - clear(at.p)
        )
    }

    /// Upright, down into the land.
    private mutating func column(
        _ q: SIMD2<Double>,
        _ d: SIMD2<Double>,
        long: Double,
        wide: Double,
        isRound: Bool,
        from floor: Double,
        to top: Double
    ) {
        let side = SIMD2(d.y, -d.x), low = floor - 2.5
        func corner(_ p: SIMD2<Double>, _ n: SIMD2<Double>) {
            corners.append(Corner(p: SIMD3(p.x, p.y, top), n: SIMD3(n.x, n.y, 0), tone: Self.body, high: top - floor))
            corners.append(Corner(p: SIMD3(p.x, p.y, low), n: SIMD3(n.x, n.y, 0), tone: Self.body, high: -2.5))
        }
        let first = corners.count
        if isRound {
            let n = isWhole ? 10 : 6
            for i in 0 ..<
                n
            { let a = Double(i) * 2 * .pi / Double(n), c = cos(a), s = sin(a), o = simd_normalize(SIMD2(
                c / wide,
                s / long
            )); corner(q + side * (c * wide / 2) + d * (s * long / 2), side * o.x + d * o.y) }
            for i in 0 ..< n { let j = (i + 1) % n; quad(
                first + i * 2,
                first + i * 2 + 1,
                first + j * 2,
                first + j * 2 + 1
            ) }
            return
        }
        for (n, u, half, far) in [
            (side, d, long / 2, wide / 2),
            (-side, d, long / 2, wide / 2),
            (d, side, wide / 2, long / 2),
            (-d, side, wide / 2, long / 2)
        ] {
            corner(q + n * far - u * half, n)
            corner(q + n * far + u * half, n)
        }
        for i in 0 ..< 4 { quad(first + i * 4, first + i * 4 + 1, first + i * 4 + 2, first + i * 4 + 3) }
    }

    /// A beam across, wider above than below: so many metres to the right of the line, from and to.
    private mutating func cap(
        _ p: SIMD3<Double>,
        _ d: SIMD2<Double>,
        long: Double,
        foot: (Double, Double),
        head: (Double, Double),
        from low: Double,
        to top: Double,
        floor: Double
    ) {
        let side = SIMD3(d.y, -d.x, 0), go = SIMD3(d.x, d.y, 0) * (long / 2), base = SIMD3(p.x, p.y, 0), up = SIMD3(
            0.0,
            0,
            1
        ), h = (top - floor, top - floor, low - floor, low - floor)
        func at(_ x: Double, _ z: Double) -> SIMD3<Double> {
            base + side * x + up * z
        }
        guard isWhole else {
            for s in [1.0, -1] { let o = go * s; face(
                at(head.0, top) + o,
                at(head.1, top) + o,
                at(foot.0, low) + o,
                at(foot.1, low) + o,
                simd_normalize(o),
                high: h
            ) }
            return
        }
        // (it is as deep at its ends as a hand is, not a knife)
        let rim = top - (top - low) * 0.45, a = [
            at(head.0, top),
            at(head.1, top),
            at(head.0, rim),
            at(head.1, rim),
            at(foot.0, low),
            at(foot.1, low)
        ]
        for s in [1.0, -1] {
            let o = go * s, n = simd_normalize(o)
            face(a[0] + o, a[1] + o, a[2] + o, a[3] + o, n, high: h)
            face(a[2] + o, a[3] + o, a[4] + o, a[5] + o, n, high: h)
        }
        face(a[0] + go, a[0] - go, a[2] + go, a[2] - go, -side, high: h)
        face(a[1] + go, a[1] - go, a[3] + go, a[3] - go, side, high: h)
        for (x, y) in [(2, 4), (3, 5)] { let v = a[y] - a[x], n = simd_normalize(simd_cross(v, go)); face(
            a[x] + go,
            a[x] - go,
            a[y] + go,
            a[y] - go,
            n.z > 0 ? -n : n,
            high: h
        ) }
        face(a[4] + go, a[4] - go, a[5] + go, a[5] - go, -up, high: h)
    }

    // MARK: Arches

    /// Metres an opening in a wall is wide, at the least.
    private static let least = 0.5

    private mutating func arches(_ s: Stand, _ line: Line, _ kind: Kind, sink: Double, own: (Int) -> Bool) {
        let l = line.length, thick = s.thick + sink, feet = s.posts.filter { $0.kind == .foot }
        // One great arch from foot to foot, with the piers of the deck on it.
        if feet.count >= 2 {
            for k in stride(from: 0, to: feet.count - 1, by: 2) { rib(
                line,
                feet[k].at,
                feet[k + 1].at,
                springs: (feet[k].high, feet[k + 1].high),
                thick: thick,
                isAbove: s.isAbove
            ) }
            let spans = stride(from: 0, to: feet.count - 1, by: 2).map { feet[$0].at ... feet[$0 + 1].at }
            for p in s.posts where p.kind != .foot && !spans.contains(where: { $0.contains(p.at) }) { piers(
                [p],
                s,
                line,
                kind,
                sink: sink,
                own: own
            ) }
            return
        }
        let one = l / Double(s.posts.count + 1), usual = s.posts.isEmpty ? 0.6 : max(1.2, one * 0.14)
        // (several side by side are one wall here)
        var walls: [(at: Double, half: Double)] = [(0, 0.3)]
        for p in s.posts where p.at > walls.last!.at + walls.last!.half + 1.5 && p.at < l - 1.8 { walls.append((
            p.at,
            (p.long > 0 ? max(0.8, p.long) : usual) / 2
        )) }
        walls.append((l, 0.3))
        for (x, y) in zip(walls, walls.dropFirst()) {
            let a = x.at + x.half, b = y.at - y.half
            if b - a > 36, s.most > 8 {
                for (v, w) in [(x.at, a), (b, y.at)] {
                    sides(line, v, w, thick: thick); for q in [v, w] where w - v > 0.1 { across(
                        line,
                        q,
                        thick: thick,
                        look: q == w ? 1 : -1
                    ) }
                }
                rib(line, a, b, springs: (0, 0), thick: thick, isAbove: s.isAbove)
            } else if b - a > Self.least { opening(line, x.at, a, b, y.at, most: s.most, thick: thick) } else {
                // (two that touch, or one that reaches as far as the end: the wall is closed there)
                sides(line, x.at, y.at, thick: thick)
            }
        }
    }
    /// The two outer faces of a wall under the deck, from here to there, down into the land.
    private mutating func sides(_ line: Line, _ from: Double, _ to: Double, thick: Double) {
        guard to - from > 0.01 else { return }
        // (a long one goes round the bend its deck goes)
        let n = max(1, Int(((to - from) / (isWhole ? 6 : 12)).rounded(.up)))
        for isRight in [false, true] {
            let first = corners.count
            for i in 0 ... n {
                let e = under(line, from + (to - from) * Double(i) / Double(n), isRight, thick: thick)
                corners.append(Corner(p: e.top, n: e.out, tone: Self.body, high: e.top.z - e.floor))
                corners.append(Corner(p: SIMD3(e.top.x, e.top.y, e.floor - 2.5), n: e.out, tone: Self.body, high: -2.5))
            }
            for i in 0 ..< n { let k = first + i * 2; quad(k, k + 1, k + 2, k + 3) }
        }
    }
    /// A wall across under the deck, that looks along the line (1) or back (-1).
    private mutating func across(_ line: Line, _ at: Double, thick: Double, look: Double) {
        let l = under(line, at, false, thick: thick), r = under(line, at, true, thick: thick), d = line.at(at).d * look
        face(
            l.top,
            r.top,
            SIMD3(l.top.x, l.top.y, l.floor - 2.5),
            SIMD3(r.top.x, r.top.y, r.floor - 2.5),
            SIMD3(d.x, d.y, 0),
            high: (l.top.z - l.floor, r.top.z - r.floor, -2.5, -2.5)
        )
    }
    /// A place under the deck's edge, 30 cm in, a little into the deck, and how high the land is there.
    private func under(_ line: Line, _ s: Double, _ isRight: Bool,
                       thick: Double) -> (top: SIMD3<Double>, floor: Double, out: SIMD3<Double>)
    {
        let at = line.at(s), side = SIMD2(at.d.y, -at.d.x) * (isRight ? 1 : -1),
            q = SIMD2(at.p.x, at.p.y) + side * ((isRight ? at.sides.y : at.sides.x) - 0.3)
        return (
            SIMD3(q.x, q.y, at.p.z - thick + 0.2),
            ground(SIMD2(at.p.x, at.p.y)) ?? at.p.z - 3,
            SIMD3(side.x, side.y, 0)
        )
    }

    /// A round opening in a wall under the deck: the wall goes from one place to the other, the opening from `a` to `b`.
    private mutating func opening(
        _ line: Line,
        _ from: Double,
        _ a: Double,
        _ b: Double,
        _ to: Double,
        most: Double,
        thick: Double
    ) {
        let crown = 0.7 + (to - from) * 0.012, tall = min((b - a) / 2, max(1, most * 0.9))
        // Along the opening: up at one post, round and down at the other.
        let steps = arcs ?? (!isWhole ? 6 : b - a > 24 ? 14 : 10)
        var s: [Double] = [a], up: [Double] = [-.infinity]
        for k in 0 ...
            steps
        {
            let t = Double(k) / Double(steps) * .pi; s.append((a + b) / 2 - (b - a) / 2 * cos(t)); up.append(sin(t))
        }
        s.append(b)
        up.append(-.infinity)
        var ring: [(left: SIMD3<Double>, right: SIMD3<Double>, top: Double, floor: Double, d: SIMD2<Double>)] = []
        for k in s.indices {
            let at = line.at(s[k]), side = SIMD2(at.d.y, -at.d.x), q = SIMD2(at.p.x, at.p.y),
                floor = ground(q) ?? at.p.z - 3, top = at.p.z - thick
            let z = up[k] == -.infinity ? floor - 2.5 : max(floor - 2.5, top - crown - tall * (1 - up[k])),
                l = q - side * (at.sides.x - 0.3), r = q + side * (at.sides.y - 0.3)
            ring.append((SIMD3(l.x, l.y, z), SIMD3(r.x, r.y, z), top + 0.2, floor, at.d))
        }
        // The two walls above the opening.
        for isRight in [false, true] {
            let first = corners.count
            for r in ring {
                let p = isRight ? r.right : r.left, out = SIMD3(r.d.y, -r.d.x, 0) * (isRight ? 1 : -1)
                corners.append(Corner(p: SIMD3(p.x, p.y, r.top), n: out, tone: Self.body, high: r.top - r.floor))
                corners.append(Corner(p: p, n: out, tone: Self.body, high: p.z - r.floor))
            }
            for k in 1 ..< ring
                .count - 2 { quad(first + k * 2, first + k * 2 + 1, first + k * 2 + 2, first + k * 2 + 3) }
        }
        // and of the posts, half of one at each end
        sides(line, from, a, thick: thick)
        sides(line, b, to, thick: thick)
        // The opening's own inside, round for the light.
        let first = corners.count
        for k in ring.indices {
            let r = ring[k], a = ring[max(0, k - 1)], b = ring[min(ring.count - 1, k + 1)], along = simd_distance(
                SIMD2(a.left.x, a.left.y),
                SIMD2(b.left.x, b.left.y)
            ), rise = b.left.z - a.left.z
            let n = k < 2 ? SIMD3(r.d.x, r.d.y, 0) : k > ring
                .count - 3 ? SIMD3(-r.d.x, -r.d.y, 0) : simd_normalize(SIMD3(
                    r.d.x * rise,
                    r.d.y * rise,
                    -max(0.01, along)
                ))
            corners.append(Corner(p: r.left, n: n, tone: Self.body, high: r.left.z - r.floor))
            corners.append(Corner(p: r.right, n: n, tone: Self.body, high: r.left.z - r.floor))
        }
        for k in 0 ..< ring.count - 1 { quad(first + k * 2, first + k * 2 + 1, first + k * 2 + 2, first + k * 2 + 3) }
    }

    /// One great arch as it is built of concrete or steel: a slim one, with walls on it that carry the deck.
    /// - Parameters:
    ///   - springs: metres under the deck where it begins on either side; 0: at the land
    ///   - isAbove: it rises over the deck, on both sides, and that hangs from it
    private mutating func rib(
        _ line: Line,
        _ from: Double,
        _ to: Double,
        springs: (Double, Double),
        thick: Double,
        isAbove: Bool
    ) {
        let span = to - from
        // (a file may have both of its feet at one place)
        guard span > 2 else { return }
        let n = isWhole ? max(12, min(28, Int(span / 5))) : max(8, min(16, Int(span / 9)))
        func deck(_ s: Double) -> Double {
            line.at(s).p.z - thick
        }
        func foot(_ s: Double, _ given: Double) -> Double {
            let at = line.at(s), land = ground(SIMD2(at.p.x, at.p.y)) ?? at.p.z - span / 4
            // (no steeper than a half circle)
            return given > 0 ? at.p.z - given : max(land - 0.5, deck(s) - span * 0.46)
        }
        let a = foot(from, springs.0), b = foot(to, springs.1), middle = (from + to) / 2, slim = 0.7 + span * 0.011
        let top = isAbove ? deck(middle) + thick + max(4, span * 0.16) : deck(middle) + 0.1
        /// The upper side of the arch there.
        func rise(_ t: Double) -> Double {
            let u = 2 * t - 1,
                low = a + (b - a) * t; return low + (top - low) * (1 - u * u)
        }
        let planes: [(Double) -> (Double, Double)] = isAbove ? [
            { s in let v = line.at(s).sides; return (-v.x - 0.9, -v.x - 0.1) },
            { s in let v = line.at(s).sides; return (v.y + 0.1, v.y + 0.9) }
        ]
            : [{ s in let v = line.at(s).sides, m = (v.y - v.x) / 2, w = (v.x + v.y) * 0.39; return (m - w, m + w) }]
        for plane in planes {
            let first = corners.count
            for k in 0 ... n {
                let t = Double(k) / Double(n), s = from + span * t, at = line.at(s), side = SIMD3(at.d.y, -at.d.x, 0), (
                    x,
                    y
                ) = plane(s), z = rise(t), h = 1 / Double(n)
                let climb = (rise(min(1, t + h)) - rise(max(0, t - h))) / (span * (min(1, t + h) - max(0, t - h))),
                    lean = simd_normalize(SIMD3(
                        -at.d.x * climb,
                        -at.d.y * climb,
                        1
                    )), high = slim * (1 + 0.7 * pow(abs(2 * t - 1), 1.5))
                let o = SIMD3(at.p.x, at.p.y, z), l = o + side * x, r = o + side * y, d = lean * high,
                    land = ground(SIMD2(
                        at.p.x,
                        at.p.y
                    )) ?? z - 5
                for (p, nn) in [
                    (l, lean),
                    (r, lean),
                    (l - d, -lean),
                    (r - d, -lean),
                    (l, -side),
                    (l - d, -side),
                    (r, side),
                    (r - d, side)
                ] { corners.append(Corner(p: p, n: nn, tone: Self.body, high: p.z - land)) }
            }
            for k in 0 ..< n { for c in [0, 2, 4, 6] { quad(
                first + k * 8 + c,
                first + k * 8 + c + 1,
                first + k * 8 + c + 8,
                first + k * 8 + c + 9
            ) } }
        }
        // What carries the deck, or what it hangs from.
        let parts = max(4, Int((span / min(16, max(6, span / 9))).rounded()))
        for k in 1 ..< parts {
            let t = Double(k) / Double(parts), s = from + span * t, at = line.at(s), z = rise(t), under = deck(s)
            if isAbove {
                guard z - at.p.z > 1.5 else { continue }
                for x in [-at.sides.x - 0.3, at.sides.y + 0.3] { let q = SIMD3(
                    at.p.x + at.d.y * x,
                    at.p.y - at.d.x * x,
                    0
                ); rope(SIMD3(q.x, q.y, z - 0.3), SIMD3(q.x, q.y, at.p.z - 0.4), 0.07) }
            } else if under - z > 1.2 {
                let v = at.sides, m = (v.y - v.x) / 2, w = (v.x + v.y) * 0.34, side = SIMD3(at.d.y, -at.d.x, 0),
                    go = SIMD3(
                        at.d.x,
                        at.d.y,
                        0
                    ) * min(0.5, span * 0.004 + 0.15), o = SIMD3(at.p.x, at.p.y, 0), up = SIMD3(0.0, 0, 1)
                let l = o + side * (m - w), r = o + side * (m + w), high = up * (under + 0.15), low = up * (z - 0.4),
                    h = (
                        under - z + 9,
                        under - z + 9,
                        9.0,
                        9.0
                    )
                for g in [1.0, -1] { face(
                    l + go * g + high,
                    r + go * g + high,
                    l + go * g + low,
                    r + go * g + low,
                    simd_normalize(go) * g,
                    high: h
                ) }
                face(l + go + high, l - go + high, l + go + low, l - go + low, -side, high: h)
                face(r + go + high, r - go + high, r + go + low, r - go + low, side, high: h)
            }
        }
    }

    // MARK: Trusses and ropes

    /// A bar of four sides from here to there: `wide` across the bridge, `high` upwards.
    private mutating func bar(
        _ a: SIMD3<Double>,
        _ b: SIMD3<Double>,
        _ side: SIMD3<Double>,
        wide: Double,
        high: Double
    ) {
        let v = b - a
        guard simd_length(v) > 0.1 else { return }
        let up = simd_normalize(simd_cross(side, v)), u = (up.z < 0 ? -up : up) * (high / 2), w = side * (wide / 2),
            n = simd_normalize(u), h = (
                12.0,
                12.0,
                12.0,
                12.0
            )
        // (from afar one sees its two sides)
        if isWhole {
            face(a + u - w, b + u - w, a + u + w, b + u + w, n, high: h)
            face(a - u - w, b - u - w, a - u + w, b - u + w, -n, high: h)
        }
        face(a + u - w, b + u - w, a - u - w, b - u - w, -side, high: h)
        face(a + u + w, b + u + w, a - u + w, b - u + w, side, high: h)
    }

    private mutating func truss(_ s: Stand, _ line: Line, sink: Double) {
        let l = line.length, d = s.middle, n = max(2, Int((l / max(2.5, d * 1.05) / 2).rounded()) * 2), slim = max(
            0.14,
            min(0.5, d * 0.065)
        ), thick = s.thick + sink
        guard l > 8 else { return }
        for isRight in [false, true] {
            func at(_ k: Int, isTop: Bool) -> (p: SIMD3<Double>, side: SIMD3<Double>) {
                let a = line.at(l * Double(k) / Double(n)), side = SIMD3(a.d.y, -a.d.x, 0),
                    x = s
                    .isAbove ? (isRight ? a.sides.y + slim / 2 : -a.sides.x - slim / 2) :
                    (isRight ? a.sides.y : -a.sides.x) * 0.7
                let z = s.isAbove ? (isTop ? d - 0.5 : -0.3) : (isTop ? -thick + 0.1 : -thick - d)
                return (a.p + side * x + SIMD3(0, 0, z), side)
            }
            for k in 0 ..< n {
                let a = at(k, isTop: false), b = at(k + 1, isTop: false), c = at(k, isTop: true), e = at(
                    k + 1,
                    isTop: true
                )
                // (the outer ones lean to the end: a truss begins with a diagonal)
                bar(a.p, b.p, a.side, wide: slim, high: slim * 1.3)
                if k > 0,
                   k < n - 1 || !s.isAbove { bar(c.p, e.p, a.side, wide: slim, high: slim * 1.3) }
                else if !s.isAbove { bar(
                    c.p,
                    e.p,
                    a.side,
                    wide: slim,
                    high: slim * 1.3
                ) }
                if k % 2 == 0 { bar(a.p, e.p, a.side, wide: slim * 0.8, high: slim * 0.8) } else { bar(
                    c.p,
                    b.p,
                    a.side,
                    wide: slim * 0.8,
                    high: slim * 0.8
                ) }
            }
        }
        // Under or over the deck the two are held together.
        guard !s.isAbove || d > 5.2 else { return }
        for k in stride(from: 1, to: n, by: 2) {
            let a = line.at(l * Double(k) / Double(n)), side = SIMD3(a.d.y, -a.d.x, 0),
                z = s.isAbove ? d - 0.5 : -thick - d, f = s.isAbove ? 1 : 0.7
            let p = a.p + SIMD3(0, 0, z), go = SIMD3(a.d.x, a.d.y, 0)
            bar(p - side * (a.sides.x * f), p + side * (a.sides.y * f), go, wide: slim * 0.8, high: slim * 0.8)
        }
    }

    /// Metres a pylon rises over the deck.
    private func tall(_ p: Post, _ s: Stand, _ line: Line) -> Double {
        if p.high > 0 { return p.high }
        let at = s.held.firstIndex { abs($0 - p.at) < 0.6 } ?? 0, a = at > 0 ? s.held[at] - s.held[at - 1] : 0,
            b = at < s.held.count - 1 ? s.held[at + 1] - s.held[at] : 0
        return min(60, max(5, max(a, b) * (s.structure == .cable ? 0.26 : 0.13)))
    }
    /// What goes on over the deck: a leg at each side of it, with a beam between, or one in its middle.
    private mutating func pylon(
        _ at: (p: SIMD3<Double>, d: SIMD2<Double>, sides: SIMD2<Double>),
        _ p: Post,
        _ count: Int,
        _ s: Stand,
        _ line: Line,
        long: Double
    ) {
        let high = tall(p, s, line), side = SIMD2(at.d.y, -at.d.x), q = SIMD2(at.p.x, at.p.y), leg = min(
            2.5,
            max(0.5, high * 0.05)
        ), xs = legs(at, p, count)
        for x in xs { column(
            q + side * x,
            at.d,
            long: max(leg, min(long, 3)),
            wide: leg,
            isRound: false,
            from: at.p.z - 1 + 2.5,
            to: at.p.z + high
        ) }
        if xs.count > 1 { let a = at.p + SIMD3(0, 0, high * 0.88); bar(
            a + SIMD3(side.x, side.y, 0) * xs[0],
            a + SIMD3(side.x, side.y, 0) * xs[1],
            SIMD3(at.d.x, at.d.y, 0),
            wide: leg,
            high: leg
        ) }
    }
    private func legs(_ at: (p: SIMD3<Double>, d: SIMD2<Double>, sides: SIMD2<Double>), _ p: Post,
                      _ count: Int) -> [Double]
    {
        if count > 1 { return [p.beside] }
        return at.sides.x + at.sides.y > 18 && p.wide > 0 && p.wide < 4 ? [p.beside] : [
            -at.sides.x - 0.5,
            at.sides.y + 0.5
        ]
    }

    private mutating func ropes(_ s: Stand, _ line: Line, sink: Double) {
        let l = line.length
        // Its masts, and where the outermost legs of each stand, metres to the right of the line: those side by side are one, as `hold` has them.
        var masts: [(at: Double, high: Double, left: Double, right: Double)] = []
        for p in s.posts where p.kind == .pylon && p.at > 1 && p.at < l - 1 {
            let high = tall(p, s, line)
            if let m = masts.last, p.at - m.at < 0.6 { masts[masts.count - 1] = (
                m.at,
                max(m.high, high),
                min(m.left, p.beside),
                max(m.right, p.beside)
            ) } else {
                let x = legs(line.at(p.at), p, p.count)
                masts.append((p.at, high, x.min()!, x.max()!))
            }
        }
        guard !masts.isEmpty else { return }
        for isRight in [false, true] {
            func edge(_ v: Double, _ z: Double, _ x: Double? = nil) -> SIMD3<Double> {
                let a = line.at(v), side = SIMD3(a.d.y, -a.d.x, 0)
                return a.p + side * (x ?? (isRight ? a.sides.y - 0.1 : 0.1 - a.sides.x)) + SIMD3(0, 0, z)
            }
            func top(_ m: (at: Double, high: Double, left: Double, right: Double),
                     _ part: Double) -> SIMD3<Double>
            {
                edge(
                    m.at,
                    m.high * part,
                    isRight ? m.right : m.left
                )
            }
            if s.structure == .cable {
                for (k, m) in masts.enumerated() {
                    for (far, sign) in [
                        (k == 0 ? m.at : (m.at - masts[k - 1].at) / 2, -1.0),
                        (k == masts.count - 1 ? l - m.at : (masts[k + 1].at - m.at) / 2, 1)
                    ] {
                        let n = max(2, min(12, Int((far - 6) / 9)))
                        guard far > 12 else { continue }
                        for i in 1 ... n { let t = Double(i) / Double(n); rope(
                            top(m, 0.5 + 0.46 * t),
                            edge(m.at + sign * (6 + (far - 8) * t), 0),
                            0.09
                        ) }
                    }
                }
                continue
            }
            // From the ground over the masts to the ground, and hanging in between, with what holds the deck.
            var last = edge(0, 0.2)
            for (k, m) in masts.enumerated() {
                let up = top(m, 0.97)
                if k == 0 { rope(last, up, 0.16) } else {
                    let a = masts[k - 1].at, span = m.at - a, n = max(8, min(24, Int(span / 8))), from = last
                    var p = from
                    for i in 1 ... n {
                        let t = Double(i) / Double(n), v = a + span * t, d = edge(v, 0), chord = from + (up - from) * t,
                            u = 2 * t - 1
                        // (in the middle it comes down to the parapet)
                        let sag = max(0, (from.z + up.z) / 2 - edge(a + span / 2, 1.4).z),
                            z = chord.z - sag * (1 - u * u), q = SIMD3(
                                d.x + (chord.x - d.x) * u * u,
                                d.y + (chord.y - d.y) * u * u,
                                z
                            )
                        rope(p, q, 0.16)
                        if i < n, z - d.z > 1.8 { rope(q, d, 0.05) }
                        p = q
                    }
                }
                last = up
            }
            rope(last, edge(l, 0.2), 0.16)
        }
    }

    // MARK: Closed ones, and shade

    /// A dam is closed: a wall down to the land on both sides, and at both ends.
    mutating func walls(_ line: Line, thick: Double) {
        let n = max(1, Int((line.length / (isWhole ? 4 : 12)).rounded(.up)))
        func add(_ s: Double, _ x: Double, _ out: SIMD2<Double>) {
            let at = line.at(s), q = SIMD2(at.p.x, at.p.y) + SIMD2(at.d.y, -at.d.x) * x, top = at.p.z - thick + 0.2,
                floor = min(
                    ground(q) ?? top - 3,
                    top
                )
            corners.append(Corner(
                p: SIMD3(q.x, q.y, top),
                n: SIMD3(out.x, out.y, 0),
                tone: Self.body,
                high: top - floor
            ))
            corners.append(Corner(
                p: SIMD3(q.x, q.y, floor - 2.5),
                n: SIMD3(out.x, out.y, 0),
                tone: Self.body,
                high: -2.5
            ))
        }
        for isRight in [false, true] {
            let first = corners.count
            for k in 0 ... n { let s = line.length * Double(k) / Double(n), at = line.at(s); add(
                s,
                isRight ? at.sides.y - 0.3 : 0.3 - at.sides.x,
                SIMD2(at.d.y, -at.d.x) * (isRight ? 1 : -1)
            ) }
            for k in 0 ..< n { quad(first + k * 2, first + k * 2 + 1, first + k * 2 + 2, first + k * 2 + 3) }
        }
        for s in [0, line.length] {
            let first = corners.count, at = line.at(s), out = at.d * (s == 0 ? -1 : 1)
            add(s, 0.3 - at.sides.x, out); add(s, at.sides.y - 0.3, out)
            quad(first, first + 1, first + 2, first + 3)
        }
    }

    /// Under a deck that is not high it is darker, softly to its sides: that says how high it is.
    mutating func contact(_ line: Line, _ s: Stand) {
        let l = line.length, n = max(2, Int((l / 11).rounded(.up)))
        guard isWhole, line.points.count > 1, s.most > 0.2 else { return }
        layer = .laid
        defer { layer = .solid }
        var last: Int?
        for k in 0 ... n {
            let at = line.at(l * Double(k) / Double(n)), high = clear(at.p) - s.thick,
                dark = k == 0 || k == n || high < 0.15 ? 0 : 0.34 * exp(-high / 7)
            guard dark > 0.03 || last != nil else { continue }
            let side = SIMD2(at.d.y, -at.d.x), soft = 0.8 + max(0, high) * 0.35, w = (at.sides.x + at.sides.y) / 2,
                middle = (at.sides.y - at.sides.x) / 2, first = corners.count, inner = max(
                    0.2,
                    w - soft * 0.6
                )
            for (x, there) in [(-w - soft, 0.0), (-inner, 1), (inner, 1), (w + soft, 0)] {
                let q = SIMD2(at.p.x, at.p.y) + side * (middle + x), z = (ground(q) ?? at.p.z - 3) + 0.04
                corners.append(Corner(
                    p: SIMD3(q.x, q.y, z),
                    n: SIMD3(0, 0, 1),
                    tone: Self.shade | Self.laid,
                    high: there * dark
                ))
            }
            if let last { for c in 0 ..< 3 { quad(last + c, last + c + 1, first + c, first + c + 1) } }
            last = dark > 0.03 ? first : nil
        }
    }
}
