import CoreLocation
import Foundation
import simd

/// The mouths of tunnels of one square as triangles: the front, the walls that hold the slope beside the way in, and the first metres of the tube with what runs in it. And the galleries: a roof, a wall
/// to the slope, and pillars where one looks out.
///
/// Known are the place, the height, the direction and how wide the way is, and how high the land stands behind the front (`TunnelFile`). The rest is as plain as that: a wall with a
/// coping, a round opening or a box, a tube one looks into until it is dark.
nonisolated struct TunnelMesh {
    /// 16 bytes; `TunnelShader` has the same.
    struct Vertex: BitwiseCopyable, Sendable {
        /// In `step` metres, round the square's middle.
        var x: Int16, y: Int16, z: Int16
        /// Centimetres to the right of the middle of the track or the road. Of a tube's lining: the two flat parts of `face`, 256 times the one and the other.
        var beside: Int16
        var nx: Int8, ny: Int8, nz: Int8
        /// What runs there (`TunnelFile.Way`) or `wall`; and `inside`.
        var tone: UInt8
        /// Centimetres from the middle to the edge of what is painted. Of a tube's lining: how far `face` looks down.
        var edge: UInt16
        /// Decimetres above the floor; inside, how far in.
        var high: Int16

        /// Where a flat piece of a tube's lining looks itself, times 127; `nx`, `ny` and `nz` are those of the round one it stands for. Whoever is behind it sees nothing of it, and that has to be so for all its corners or for none.
        var face: SIMD3<Double> { let y = (Int(beside) + 128) & 255 - 128; return SIMD3(
            Double((Int(beside) - y) / 256),
            Double(y),
            -Double(edge)
        ) }
        /// `beside` and `edge` for that, in metres as `Corner` has them.
        static func face(_ n: SIMD3<Double>) -> (beside: Double, edge: Double) {
            let m = (n * 127)
                .rounded(.toNearestOrAwayFromZero); return (
                    (m.x * 256 + m.y) / 100,
                    max(0, -m.z) / 100
                )
        }
    }
    /// `lining`: a tube's inside, which is only seen from inside: from above its crown would come through the land that lies thinly over it. `roof`: a gallery's.
    static let wall: UInt8 = 8, earth: UInt8 = 9, lining: UInt8 = 10, roof: UInt8 = 11, inside: UInt8 = 16

    let frame: LocalFrame
    /// Metres above the sea of the square's middle, and of a vertex's unit.
    private(set) var base = 0.0, step = 0.05
    private(set) var vertices: [Vertex] = [], indices: [UInt32] = []
    /// How many of the indices, from the first on, are of tunnels' fronts; and with the galleries. The rest are underpasses: those are small, and only drawn from near.
    private(set) var plain = 0, few = 0
    /// Metres round the square's middle, and above the sea: what it fills.
    private(set) var low = SIMD3<Double>(repeating: .infinity), high = SIMD3<Double>(repeating: -.infinity)
    var isEmpty: Bool { indices.isEmpty }

    private struct Corner { var p: SIMD3<Double>, n: SIMD3<Double>, tone: UInt8, beside: Double, edge: Double,
                                high: Double
    }
    private var corners: [Corner] = []
    /// Of the front that is being built: from its own metres to the square's.
    private var origin = SIMD3<Double>.zero, scale = 1.0
    /// What goes into the fronts in and round the square, for the walls of the others: from some metres before the front to where one sees no further, half as wide as it is, and how high at each place. In the square's metres, and above the sea.
    private struct Way {
        let front: Int, line: [SIMD3<Double>], half: Double, high: [Double]
        /// The box round all of it that says something about a wall (`feet`).
        let from: SIMD2<Double>, to: SIMD2<Double>
        init(front: Int, line: [SIMD3<Double>], half: Double, high: [Double]) {
            (self.front, self.line, self.half, self.high) = (front, line, half, high)
            let all = line.map { SIMD2($0.x, $0.y) }
            (from, to) = (
                all.reduce(all[0]) { simd_min($0, $1) } - (half + TunnelMesh.beside),
                all.reduce(all[0]) { simd_max($0, $1) } + (half + TunnelMesh.beside)
            )
        }
    }
    private var ways: [Way] = []

    init(_ index: TunnelIndex, _ key: TileKey) {
        let n = Double(1 << Int(key.level)), y = (Double(key.y) + 0.5) / n
        frame = LocalFrame(CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi,
            longitude: (Double(key.x) + 0.5) / n * 360 - 180
        ))
        let fronts = (index.cells[key]?.fronts ?? []).map { Int($0) },
            isSmall = fronts.map { index.file.isUnderpass(index.file.fronts[$0]) }
        for i in fronts.isEmpty ? [] : index.fronts(in: GroundPages.rect(key), room: 60) { ways += ways(index.file, i) }
        for (i, small) in zip(fronts, isSmall) where !small { front(index.file, i) }
        plain = indices.count
        for i in index.cells[key]?.roofs ?? [] { roof(index.file, index.file.roofs[Int(i)]) }
        few = indices.count
        for (i, small) in zip(fronts, isSmall) where small { front(index.file, i) }
        pack()
    }

    /// Directions, never of no number. (`TunnelFile` reads nothing that has none; and a byte takes no such number.)
    private static func unit(_ v: SIMD2<Double>) -> SIMD2<Double> {
        TunnelMouth.unit(v)
    }
    private static func unit(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let l = simd_length(v); return l > 1e-9 && l
            .isFinite ? v / l : SIMD3(
                0,
                0,
                1
            )
    }

    // MARK: A front

    /// The opening of a hole, from its left foot over its top to the right one: metres to the right of its middle, and above its floor.
    static func opening(_ h: TunnelFile.Hole, out: Double = 0) -> [SIMD2<Double>] {
        let half = h.wide / 2, high = h.high, k = SIMD2(1 + out / half, 1 + out / high)
        guard h.isArch
        else { return [SIMD2(-half, 0), SIMD2(-half, high), SIMD2(half, high), SIMD2(half, 0)].map { $0 * k } }
        // (as high as they are wide the usual ones are half a circle; wide ones are flatter)
        let round = min(half, high * 0.55), n = 8
        return ([SIMD2(-half, 0)] + (0 ... n).map { let a = Double.pi * (1 - Double($0) / Double(n)); return SIMD2(
            cos(a) * half,
            high - round + sin(a) * round
        ) } + [SIMD2(half, 0)]).map { $0 * k }
    }

    /// From the metres of what stands there to the square's.
    private func own(_ place: CLLocationCoordinate2D, _ sea: Double) -> (origin: SIMD3<Double>, scale: Double) {
        let own = LocalFrame(place)
        return (SIMD3((own.x - frame.x) / frame.metre, (frame.y - own.y) / frame.metre, sea), own.metre / frame.metre)
    }
    private func ways(_ file: TunnelFile, _ i: Int) -> [Way] {
        let f = file.fronts[i], (origin, scale) = own(f.place, f.sea)
        return file.holes[f.holes].compactMap { TunnelMouth(file, f, $0) }.map { m in
            let some = Self.cut(Self.sections(m), at: TunnelMouth.inside), before = m.line[0] - SIMD3(
                m.way.x,
                m.way.y,
                0
            ) * 6
            return Way(
                front: i,
                line: ([before] + some.map(\.p)).map { origin + SIMD3($0.x * scale, $0.y * scale, $0.z) },
                half: m.hole.wide / 2,
                high: [m.hole.high] + some.map(\.high)
            )
        }
    }

    /// Metres beside a lower way in the land is as low as that.
    private static let beside = 3.0
    /// A part of a wall, as shares of it from its one end to the other, how far down it goes at both, and whether no tube is under it.
    private struct Foot { var from: Double, to: Double, low: SIMD2<Double>, isUsual: Bool }
    /// How far down the wall of a front goes between two places, where it is `foot` below its floor elsewhere: as far below a way that goes in lower right beside it, since the land there is as low as that (under the walls beside the
    /// road at Zürich's Langstrasse one saw the sky). And not down into a tube that passes under it: there it would hang from the ceiling. That only as far as the tube reaches, for beside it the land before the wall may lie lower;
    /// but for a lower way all of it goes down: nobody sees what is too deep, and the land beside such a way rises as it likes.
    /// - Parameter floor: at the two places
    private func feet(_ i: Int, _ a: SIMD2<Double>, _ b: SIMD2<Double>, floor: SIMD2<Double>, foot: Double) -> [Foot] {
        let floor = floor + origin.z, p = SIMD2(origin.x, origin.y) + a * scale, way = (b - a) * scale,
            corner = simd_min(
                p,
                p + way
            ), other = simd_max(p, p + way)
        /// What passes there, piece by piece: how far along that and to its right a share of the wall is, and how high it and its ceiling are there: at the wall's first place, and how much more at the other.
        var some: [(
            along: SIMD2<Double>,
            beside: SIMD2<Double>,
            z: SIMD2<Double>,
            top: SIMD2<Double>,
            long: Double,
            half: Double,
            isBefore: Bool
        )] = [], cuts = [0.0, 1]
        for w in ways
            where w.front != i && w.from.x <= other.x && w.from.y <= other.y && w.to.x >= corner.x && w.to.y >= corner
            .y
        {
            for (k, (s, e)) in zip(w.line, w.line.dropFirst()).enumerated() {
                let long = simd_distance(SIMD2(s.x, s.y), SIMD2(e.x, e.y))
                guard long > 0.01 else { continue }
                let d = SIMD2(e.x - s.x, e.y - s.y) / long, right = SIMD2(d.y, -d.x), off = p - SIMD2(s.x, s.y),
                    up = (e.z - s.z) / long, over = up + (w.high[k + 1] - w.high[k]) / long
                let along = SIMD2(simd_dot(off, d), simd_dot(way, d)), beside = SIMD2(
                    simd_dot(off, right),
                    simd_dot(way, right)
                )
                some.append((
                    along,
                    beside,
                    SIMD2(s.z + along.x * up, along.y * up),
                    SIMD2(s.z + w.high[k] + along.x * over, along.y * over),
                    long,
                    w.half,
                    k == 0
                ))
                for (v, ends) in [
                    (along, [0, long]),
                    (beside, (k == 0 ? [w.half, w.half + Self.beside] : [w.half + 0.1]).flatMap { [-$0, $0] })
                ] where abs(v.y) > 1e-6 { cuts += ends.map { ($0 - v.x) / v.y } }
            }
        }
        let shortest = 0.02 / max(0.02, simd_length(way))
        var out: [Foot] = [], from = 0.0, least = Double.infinity
        for to in cuts.sorted() where to == 1 || to > from + shortest && to < 1 - shortest {
            let middle = (from + to) / 2, ends = SIMD2(from, to), own = floor.x + (floor.y - floor.x) * ends,
                there = (own.x + own.y) / 2
            var ceiling: SIMD2<Double>?
            for w in some where (0 ... w.long).contains(w.along.x + w.along.y * middle) {
                let beside = abs(w.beside.x + w.beside.y * middle), z = w.z.x + w.z.y * ends,
                    top = w.top.x + 0.05 + w.top.y * ends
                if w
                    .isBefore
                { if beside > w.half, beside < w.half + Self.beside,
                     (z.x + z.y) / 2 > there - 6
                    { least = min(
                        least,
                        z.x - Self.foot,
                        z.y - Self.foot
                    ) }
                } else if beside < w.half + 0.1, (top.x + top.y) / 2 < there + 0.35 { ceiling = simd_max(
                    ceiling ?? top,
                    top
                ) }
            }
            // (no higher than right below its own floor, where a crown comes up to that)
            let low = ceiling.map { simd_max(own - foot, simd_min($0, own - 0.1)) } ?? own - foot
            if ceiling == nil, let last = out.last, last.isUsual { (out[out.count - 1].to, out[out.count - 1].low.y) = (
                to,
                low.y
            ) } else { out.append(Foot(from: from, to: to, low: low, isUsual: ceiling == nil)) }
            from = to
            if to == 1 { break }
        }
        for k in out
            .indices
        {
            out[k].low = (out[k].isUsual ? simd_min(out[k].low, SIMD2(least, least)) : out[k].low) - origin.z
        }
        return out
    }

    private mutating func front(_ file: TunnelFile, _ i: Int) {
        let f = file.fronts[i],
            mouths = file.holes[f.holes].compactMap { TunnelMouth(file, f, $0) }.sorted { $0.middle < $1.middle }
        guard let first = mouths.first else { return }
        (origin, scale) = own(f.place, f.sea)
        let foot = Self.depth(mouths)
        face(f, i, mouths)
        for w in f.wings { wing(f, i, file.wings[w], first) }
        for (k, m) in mouths.enumerated() {
            // (as deep as the front's wall right beside it, and as much more as it stands further in, or one would look through below it)
            let floor = m.line[0].z, ends = [
                max(-f.left, m.middle - m.half - 3),
                min(f.rightEnd, m.middle + m.half + 3)
            ]
            let under = ends
                .flatMap { feet(i, f.right * m.middle, f.right * $0, floor: SIMD2(floor, floor), foot: foot) },
                low = under.filter(\.isUsual).map { min(
                    $0.low.x,
                    $0.low.y
                ) }.min() ?? floor - foot
            // (behind the wall between two openings each has one half)
            let left = k > 0 ? (m.middle - m.half - mouths[k - 1].middle - mouths[k - 1].half) / 2 : .infinity,
                right = k < mouths
                .count - 1 ? (mouths[k + 1].middle - mouths[k + 1].half - m.middle - m.half) / 2 : .infinity
            tube(m, i, Array(file.tracks[m.hole.tracks]), foot: floor - low + Self.end, room: (left, right))
            if m.isFree { shell(m) }
        }
    }

    /// Metres a front reaches over the land behind it: the corners of both are known to some centimetres only, and what is left between them was a line of light along the coping.
    static let lap = 0.06
    /// How thick a wall beside the way in is.
    static let thick = 0.4

    /// The wall itself: upright strips from edge to edge, those over an opening above it.
    private mutating func face(_ f: TunnelFile.Front, _ i: Int, _ mouths: [TunnelMouth]) {
        let line = f.brow(mouths)
        func top(_ v: Double) -> Double {
            TunnelFile.Front.height(line, v)
        }
        let floor = mouths.map { $0.line[0].z }.min()!, deep = Self.depth(mouths)
        /// Of each opening on the wall: its outline, from left to right.
        let holes = mouths
            .map { m in Self.opening(m.hole).map { SIMD2(m.middle + $0.x / m.share, m.line[0].z + $0.y) } }
        var strips: [(from: Double, to: Double, low: SIMD2<Double>, isOver: Bool)] = [], at = line[0].x
        func solid(_ to: Double) {
            let cuts = [at] + line.map(\.x).filter { $0 > at + 0.01 && $0 < to - 0.01 } + [to]
            for (p, q) in zip(cuts, cuts.dropFirst()) where q > p + 0.01 { strips += feet(
                i,
                f.right * p,
                f.right * q,
                floor: SIMD2(floor, floor),
                foot: deep
            ).map { (p + (q - p) * $0.from, p + (q - p) * $0.to, $0.low, false) } }
            at = max(at, to)
        }
        for h in holes {
            solid(h[0].x)
            for (p, q) in zip(h, h.dropFirst()) where q.x > p.x + 0.001 { strips.append((
                p.x,
                q.x,
                SIMD2(p.y, q.y),
                true
            )) }
            at = max(at, h[h.count - 1].x)
        }
        solid(line[line.count - 1].x)

        func place(_ v: Double, _ w: Double,
                   _ z: Double) -> SIMD3<Double>
        {
            let p = f.right * v + f.inward * w; return SIMD3(
                p.x,
                p.y,
                z
            )
        }
        let out = SIMD3(-f.inward.x, -f.inward.y, 0), up = SIMD3(0.0, 0, 1), side = SIMD3(f.right.x, f.right.y, 0),
            wall = TunnelMouth.wall + Self.lap
        // The coping: it stands out a little, so that the wall ends in a shadow.
        let brim = 0.14, thick = 0.38
        for s in strips {
            let (l, r) = (top(s.from), top(s.to))
            quad(
                [place(s.from, 0, s.low.x), place(s.to, 0, s.low.y), place(s.to, 0, r - thick), place(
                    s.from,
                    0,
                    l - thick
                )],
                out
            )
            quad(
                [place(s.from, wall, s.low.x), place(s.to, wall, s.low.y), place(s.to, wall, r), place(
                    s.from,
                    wall,
                    l
                )],
                -out
            )
        }
        // (and below an opening, where the land is far lower: from so deep on that it is never drawn before the way in)
        for (m, h) in zip(mouths, holes) where deep > Self.foot {
            let (from, to, sill) = (h[0].x, h[h.count - 1].x, m.line[0].z - Self.end)
            for s in feet(i, f.right * from, f.right * to, floor: SIMD2(floor, floor), foot: deep) where max(
                s.low.x,
                s.low.y
            ) < sill {
                let (a, b) = (from + (to - from) * s.from, from + (to - from) * s.to)
                quad([place(a, 0, s.low.x), place(b, 0, s.low.y), place(b, 0, sill), place(a, 0, sill)], out)
            }
        }
        for (p, q) in zip(line, line.dropFirst()) {
            quad(
                [place(p.x, -brim, p.y - thick), place(q.x, -brim, q.y - thick), place(q.x, -brim, q.y), place(
                    p.x,
                    -brim,
                    p.y
                )],
                out
            )
            quad(
                [place(p.x, -brim, p.y - thick), place(q.x, -brim, q.y - thick), place(q.x, 0, q.y - thick), place(
                    p.x,
                    0,
                    p.y - thick
                )],
                -up
            )
            quad([place(p.x, -brim, p.y), place(q.x, -brim, q.y), place(q.x, wall, q.y), place(p.x, wall, p.y)], up)
        }
        // (as far down as the wall there; where it ends at an opening's edge that is over the opening)
        for (e, n, foot) in [
            (line[0], -side, strips.first.map { $0.isOver ? floor - deep : $0.low.x }),
            (line[line.count - 1], side, strips.last.map { $0.isOver ? floor - deep : $0.low.y })
        ] {
            let foot = foot ?? floor - deep
            quad([place(e.x, 0, foot), place(e.x, wall, foot), place(e.x, wall, e.y), place(e.x, 0, e.y)], n)
            quad(
                [place(e.x, -brim, e.y - thick), place(e.x, 0, e.y - thick), place(e.x, 0, e.y), place(
                    e.x,
                    -brim,
                    e.y
                )],
                n
            )
        }
    }

    /// A wall beside the way in: its face to the road, its top, its end and its back.
    private mutating func wing(_ f: TunnelFile.Front, _ i: Int, _ w: TunnelFile.Wing, _ m: TunnelMouth) {
        let a = SIMD2(w.from.x, w.from.y), b = SIMD2(w.to.x, w.to.y), along = Self.unit(b - a), isRight = simd_dot(
            a,
            f.right
        ) > m.middle
        // (away from the road)
        let out = isRight ? SIMD2(-along.y, along.x) : SIMD2(along.y, -along.x),
            back = simd_dot(out, f.right) * (isRight ? 1 : -1) > 0 ? out : -out, thick = Self.thick
        let start = SIMD2(m.line[0].x, m.line[0].y), before = SIMD2(m.hole.before.x, m.hole.before.y),
            long = simd_distance(
                before,
                start
            ), slope = long > 3 ? (m.hole.before.z - m.line[0].z) / long : -m.rise
        func floor(_ p: SIMD2<Double>) -> Double {
            m.line[0].z + max(-0.25, min(0.25, slope)) * simd_distance(p, start)
        }
        let feet = feet(i, a, b, floor: SIMD2(floor(a), floor(b)), foot: Self.foot), (af, bf) = (
            feet[0].low.x,
            feet[feet.count - 1].low.y
        ), at = max(af + 1, min(f.top, w.from.z)), bt = max(bf + 1, w.to.z)
        func p(_ q: SIMD2<Double>, _ z: Double) -> SIMD3<Double> {
            SIMD3(q.x, q.y, z)
        }
        let n = SIMD3(back.x, back.y, 0), (ab, bb) = (a + back * thick, b + back * thick)
        for s in feet {
            let (l, r) = (a + (b - a) * s.from, a + (b - a) * s.to), top = at + (bt - at) * SIMD2(s.from, s.to),
                low = simd_min(
                    s.low,
                    top - 0.1
                )
            quad([p(l, low.x), p(r, low.y), p(r, top.y), p(l, top.x)], -n, foot: low.x - floor(a))
            quad(
                [p(l + back * thick, low.x), p(r + back * thick, low.y), p(r + back * thick, top.y), p(
                    l + back * thick,
                    top.x
                )],
                n
            )
        }
        quad(
            [p(a, at), p(b, bt), p(bb, bt), p(ab, at)],
            Self.unit(SIMD3(along.x * (at - bt), along.y * (at - bt), simd_distance(a, b)))
        )
        quad([p(b, bf), p(bb, bf), p(bb, bt), p(b, bt)], SIMD3(along.x, along.y, 0))
    }

    // MARK: A tube

    /// Metres a front's wall goes down below the floor of its openings, and the floor of a tube at the front: the land before that may lie lower, by a metre where a wide road leans to one side.
    static let foot = 1.6
    /// The same where a bridge ends before one: there the land lies as low as the bridge is high, and one looked through below the wall. (Lower than that in some five gorges.)
    static let abutment = 16.0
    /// Of the whole front: its openings share one wall, which goes down as far everywhere if a bridge ends before one of them. The walls beside the way do not: further out there is a bridge or nothing under the road, and they would hang there as a curtain.
    private static func depth(_ mouths: [TunnelMouth]) -> Double {
        mouths
            .contains { $0.hole.meetsBridge } ? abutment : foot
    }
    /// How far behind the front that end of the floor stands, and how far it is from whoever looks past the end of the front's wall, at least: `TunnelShader` draws what lies less than 0.7 m behind the land before that.
    static let end = 1.0, hidden = 0.7
    /// How far in the first of a tube counts as, in metres: what is less than nothing is in daylight (`TunnelShader`), and at its edge a pixel's middle may lie a little outside of a triangle: a bright line stood across the road there.
    static let begins = 0.4

    /// A section of a tube: its middle, what is to its right there, along the front where that is askew, and straight across the way; how far inside it is, and how high there.
    private struct Section { var p: SIMD3<Double>, right: SIMD3<Double>, across: SIMD3<Double>, along: Double,
                                 high: Double
    }

    /// The sections along the tube. The first lies on the front, however askew that is, and so does the last when the other end is seen: the two halves meet there.
    private static func sections(_ m: TunnelMouth) -> [Section] {
        let l = m.line
        var out: [Section] = [], s = 0.0
        let long = zip(l, l.dropFirst()).reduce(0) { $0 + simd_distance(SIMD2($1.0.x, $1.0.y), SIMD2($1.1.x, $1.1.y)) },
            stays = m.half * abs(m.lean) * m.share > long * 0.7
        for i in l.indices {
            if i > 0 { s += simd_distance(SIMD2(l[i].x, l[i].y), SIMD2(l[i - 1].x, l[i - 1].y)) }
            let a = l[max(0, i - 1)], b = l[min(l.count - 1, i + 1)], d = i == 0 ? m.way : Self.unit(SIMD2(
                b.x - a.x,
                b.y - a.y
            )), lean = m.lean * (stays ? 1 : 1 - s / long)
            out.append(Section(
                p: l[i],
                right: SIMD3(d.y + d.x * lean, -d.x + d.y * lean, 0),
                across: SIMD3(d.y, -d.x, 0),
                along: s,
                high: m.ceiling[i].z - l[i].z
            ))
        }
        return out
    }

    /// The first so many metres of them.
    private static func cut(_ some: [Section], at end: Double) -> [Section] {
        guard let i = some.firstIndex(where: { $0.along > end + 0.5 }), i > 0 else { return some }
        let (a, b) = (some[i - 1], some[i]), t = (end - a.along) / (b.along - a.along)
        return t < 0.01 ? Array(some[..<i]) : some[..<i] + [Section(
            p: a.p + (b.p - a.p) * t,
            right: a.right + (b.right - a.right) * t,
            across: Self.unit(a.across + (b.across - a.across) * t),
            along: end,
            high: a.high + (b.high - a.high) * t
        )]
    }

    /// - Parameters:
    ///   - foot: how far its floor goes down at the front, but for where another tube passes under it
    ///   - room: how far that may reach past the opening's edge to the left and to the right
    private mutating func tube(
        _ m: TunnelMouth,
        _ i: Int,
        _ tracks: [Double],
        foot: Double,
        room: (left: Double, right: Double)
    ) {
        let some = Self.cut(Self.sections(m), at: TunnelMouth.inside), long = some[some.count - 1].along, h = m.hole,
            ring = Self.opening(h), half = h.wide / 2, up = SIMD3(
                0.0,
                0,
                1
            )
        // (one that is not deep, since the land over it is not known to be, gets dark all the sooner)
        let faster = h.isThrough ? 1 : max(1, TunnelMouth.inside / long)
        // The lining. Round it is one face, a box has three.
        for (a, b) in zip(some, some.dropFirst()) {
            for k in 1 ..< ring.count {
                // The face's own way, by which it is seen from inside only: behind a front that is askew, and where the ceiling comes down, a wall does not go as the tube's middle does.
                func at(_ s: Section,
                        _ i: Int) -> SIMD3<Double>
                {
                    s.p + s.right * ring[i].x + up * (ring[i].y * s.high / h.high)
                }
                let flat = Self.unit(SIMD2(ring[k].y - ring[k - 1].y, ring[k - 1].x - ring[k].x)),
                    about = a.across * flat.x + up * flat.y, over = simd_cross(
                        at(b, k) - at(a, k - 1),
                        at(a, k) - at(b, k - 1)
                    )
                let own = Vertex
                    .face(simd_length(over) < 1e-6 ? about : Self.unit(simd_dot(over, about) < 0 ? -over : over))
                func lie(_ i: Int) -> SIMD2<Double> {
                    let u = h.isArch ? ring[min(ring.count - 1, i + 1)] - ring[max(0, i - 1)] : ring[k] - ring[k - 1]
                    return Self.unit(SIMD2(u.y, -u.x))
                }
                func corner(_ s: Section, _ i: Int) -> Corner {
                    let n = lie(i)
                    return Corner(
                        p: at(s, i),
                        n: s.across * n.x + up * n.y,
                        tone: Self.lining | Self.inside,
                        beside: own.beside,
                        edge: own.edge,
                        high: Self.begins + s.along * faster
                    )
                }
                add([corner(a, k - 1), corner(b, k - 1), corner(b, k), corner(a, k)])
            }
        }
        // What runs in it: each track has its own middle.
        let lines = h.way.isRail && !tracks.isEmpty ? tracks.sorted() : [0],
            wide = h.way.isRail ? (h.way == .rail ? 1.75 : 1.3) : max(
                0.5,
                half - 0.7
            )
        for (k, t) in lines.enumerated() {
            let from = k == 0 ? -half : (lines[k - 1] + t) / 2,
                to = k == lines.count - 1 ? half : (t + lines[k + 1]) / 2
            guard to > from + 0.05 else { continue }
            for (a, b) in zip(some, some.dropFirst()) {
                // (ballast lies from wall to wall)
                func corner(_ s: Section, _ v: Double) -> Corner {
                    Corner(
                        p: s.p + s.right * v + up * 0.08,
                        n: up,
                        tone: h.way.rawValue | Self.inside,
                        beside: v - t,
                        edge: h.way.isRail ? h.wide : wide,
                        high: Self.begins + s.along * faster
                    )
                }
                add([corner(a, from), corner(a, to), corner(b, to), corner(b, from)])
            }
            // A little behind the front it goes down: one would look through below it, where the land before it lies lower. It is as light as the way out there, and wider than the floor, for whoever looks in from the side.
            // (Not at the front itself: there it was drawn before the land, as a pale sill across half a metre of the way. And further in where the wall beside it is short, or it stood in the grass beside that.)
            let beside = (left: m.walls.left - m.half, right: m.walls.right - m.half), far = Self.end + max(
                0,
                Self.hidden - min(beside.left, beside.right)
            )
            // (to each side by itself: beside a wall that is short on the one one looked past it on the other, behind the wall between two openings)
            let more = (
                left: max(0, min(0.6, beside.left - Self.hidden, room.left)),
                right: max(0, min(0.6, beside.right - Self.hidden, room.right))
            )
            let (l, r) = (
                from / m.share - (k == 0 ? more.left : 0),
                to / m.share + (k == lines.count - 1 ? more.right : 0)
            ), floor = some[0].p.z + m.rise * far / m.share
            func place(_ v: Double) -> SIMD2<Double> {
                m.place(0, v) + m.front.inward * far
            }
            func edge(_ v: Double, _ z: Double) -> Corner {
                let p = place(v); return Corner(
                    p: SIMD3(p.x, p.y, z),
                    n: up,
                    tone: h.way.rawValue | Self.inside,
                    beside: v * m.share - t,
                    edge: h.way.isRail ? h.wide : wide,
                    high: -0.5
                )
            }
            for s in feet(i, place(l), place(r), floor: SIMD2(floor, floor), foot: foot) {
                let (a, b) = (l + (r - l) * s.from, l + (r - l) * s.to)
                add([edge(a, s.low.x), edge(b, s.low.y), edge(b, floor + 0.05), edge(a, floor + 0.05)])
            }
        }
        // Where it ends, for whoever looks in, it is dark.
        guard !h.isThrough, let end = some.last else { return }
        let n = Self.unit(SIMD3(-end.right.y, end.right.x, 0)), own = Vertex.face(-n), first = corners.count
        for q in ring { put(Corner(
            p: end.p + end.right * q.x + up * (q.y * end.high / h.high),
            n: -n,
            tone: Self.lining | Self.inside,
            beside: own.beside,
            edge: own.edge,
            high: Self.begins + long * faster
        )) }
        for k in 1 ..< ring.count - 1 { indices += [UInt32(first), UInt32(first + k), UInt32(first + k + 1)] }
    }

    /// The outside of a tube that stands free, up to where the slope takes it in.
    private mutating func shell(_ m: TunnelMouth) {
        let some = Self.cut(Self.sections(m), at: m.step + 1.5 + m.half * abs(m.lean) * m.share), ring = Self.opening(
            m.hole,
            out: 0.5
        ), up = SIMD3(0.0, 0, 1)
        for (a, last) in zip(some, some.dropFirst()) {
            for k in 1 ..< ring.count {
                func corner(_ s: Section, _ i: Int) -> Corner {
                    let u = m.hole
                        .isArch ? ring[min(ring.count - 1, i + 1)] - ring[max(0, i - 1)] : ring[k] - ring[k - 1],
                        n = Self.unit(SIMD2(
                            -u.y,
                            u.x
                        ))
                    let low = i == 0 || i == ring.count - 1 ? -0.7 : 0
                    return Corner(
                        p: s.p + s.right * ring[i].x + up * (ring[i].y * s.high / m.hole.high + low),
                        n: s.across * n.x + up * n.y,
                        tone: Self.wall,
                        beside: 0,
                        edge: 0,
                        high: ring[i].y + low
                    )
                }
                add([corner(a, k - 1), corner(last, k - 1), corner(last, k), corner(a, k)])
            }
        }
        // Where it goes into the slope the land is left out across its whole width: the slope between that and the tube. (Straight across its line, as the land is cut there, however askew the front is and however the tube bends.)
        guard m.step <= TunnelMouth.inside else { return }
        let wide = m.hole.wide / 2 + TunnelIndex.room + LandCut.ramp + 0.15, top = m.crown + 0.2,
            end = m.end(at: m.step), n = SIMD3(
                -end.way.x,
                -end.way.y,
                0
            ), across = SIMD3(end.way.y, -end.way.x, 0), first = ring[0], last = ring[ring.count - 1]
        for (p, q) in [(SIMD2(-wide, -0.7), SIMD2(first.x, -0.7))] + Array(zip(ring, ring.dropFirst())) + [(
            SIMD2(last.x, -0.7),
            SIMD2(wide, -0.7)
        )] where q.x > p.x + 0.001 {
            add([p, q, SIMD2(q.x, max(q.y, top)), SIMD2(p.x, max(p.y, top))].map { Corner(
                p: end.at + across * $0.x + up * $0.y,
                n: n,
                tone: Self.earth,
                beside: 0,
                edge: 0,
                high: 5
            ) })
        }
        // And over it to where the land goes on, from a little before it: from above one looked through between the two.
        let deep = LandCut.ramp + LandCut.brim.head + Self.lap
        add([(-wide, -Self.lap), (wide, -Self.lap), (wide, deep), (-wide, deep)].map { Corner(
            p: end.at + across * $0.0 - n * $0.1 + up * top,
            n: up,
            tone: Self.earth,
            beside: 0,
            edge: 0,
            high: 5
        ) })
    }

    // MARK: A gallery

    /// Metres from one pillar to the next, about; how thick one is along the way and across; and how far behind the roof's edge it stands. (Usual ones: the survey has the roof, not what holds it.)
    static let pillar = (every: 5.0, along: 0.6, across: 0.5, inset: 0.3)
    /// Metres from the middle of a way to its edge, by what goes there.
    private static let edges: [TunnelFile.Way: Double] = [
        .rail: 1.75,
        .narrow: 1.3,
        .motorway: 4.3,
        .road: 3.5,
        .lane: 1.8,
        .path: 1
    ]

    private mutating func roof(_ file: TunnelFile, _ r: TunnelFile.Roof) {
        let own = LocalFrame(r.place), some = Array(file.corners[r.corners]), up = SIMD3(0.0, 0, 1)
        guard some.count > 1 else { return }
        origin = SIMD3((own.x - frame.x) / frame.metre, (frame.y - own.y) / frame.metre, r.sea)
        scale = own.metre / frame.metre
        func at(_ p: SIMD2<Double>, _ z: Double) -> SIMD3<Double> {
            SIMD3(p.x, p.y, z)
        }
        func flat(_ d: SIMD2<Double>) -> SIMD3<Double> {
            SIMD3(d.x, d.y, 0)
        }
        func across(_ c: TunnelFile.Corner) -> SIMD2<Double> {
            Self.unit(c.right - c.left)
        }
        // (into the slope a little, so that nothing is seen between the two)
        let lap = 0.35, dusk = 0.6, deep = 1.6
        func edge(_ c: TunnelFile.Corner,
                  _ isLeft: Bool) -> SIMD2<Double>
        {
            isLeft ? c.left - across(c) * (r.isOpenLeft ? 0 : lap) : c
                .right + across(c) * (r.isOpenRight ? 0 : lap)
        }

        for (a, b) in zip(some, some.dropFirst()) {
            let (al, ar, bl, br) = (edge(a, true), edge(a, false), edge(b, true), edge(b, false)), top = [
                at(al, a.floor + a.leftUp),
                at(ar, a.floor + a.rightUp),
                at(br, b.floor + b.rightUp),
                at(bl, b.floor + b.leftUp)
            ]
            let n = simd_cross(top[2] - top[0], top[3] - top[1])
            add(top.map { Corner(p: $0, n: Self.unit(n.z < 0 ? -n : n), tone: Self.roof, beside: 0, edge: 0, high: 5) })
            func inner(_ p: SIMD3<Double>, _ n: SIMD3<Double>, _ inside: Double) -> Corner {
                Corner(
                    p: p,
                    n: n,
                    tone: Self.wall | Self.inside,
                    beside: 0,
                    edge: 0,
                    high: inside
                )
            }
            add([
                inner(at(a.left, a.floor + r.high), -up, deep),
                inner(at(a.right, a.floor + r.high), -up, deep),
                inner(at(b.right, b.floor + r.high), -up, deep),
                inner(at(b.left, b.floor + r.high), -up, deep)
            ])
            for isLeft in [true, false] {
                let (p, q) = isLeft ? (a.left, b.left) : (a.right, b.right), d = Self.unit(q - p), out = isLeft ? SIMD2(
                    -d.y,
                    d.x
                ) : SIMD2(d.y, -d.x), isOpen = isLeft ? r.isOpenLeft : r.isOpenRight
                let (pu, qu) = isLeft ? (a.leftUp, b.leftUp) : (a.rightUp, b.rightUp)
                if isOpen {
                    // The roof's own edge.
                    quad(
                        [at(p, a.floor + r.high), at(q, b.floor + r.high), at(q, b.floor + qu), at(p, a.floor + pu)],
                        flat(out),
                        foot: r.high
                    )
                } else {
                    add([
                        inner(at(p, a.floor - 0.3), flat(-out), deep),
                        inner(at(q, b.floor - 0.3), flat(-out), deep),
                        inner(at(q, b.floor + r.high), flat(-out), deep),
                        inner(at(p, a.floor + r.high), flat(-out), deep)
                    ])
                }
            }
            // What runs in it, each way with its own middle.
            let ways = r.ways.sorted(), edge = Self.edges[r.way] ?? 2
            for (i, t) in ways.enumerated() {
                func corner(_ c: TunnelFile.Corner, _ isTo: Bool) -> Corner {
                    let wide = simd_distance(c.left, c.right), low = i == 0 ? 0 : c.way + (ways[i - 1] + t) / 2,
                        high = i == ways.count - 1 ? wide : c.way + (t + ways[i + 1]) / 2, v = max(
                            0,
                            min(wide, isTo ? high : low)
                        )
                    return Corner(
                        p: at(c.left + across(c) * v, c.floor + 0.08),
                        n: up,
                        tone: r.way.rawValue | Self.inside,
                        beside: v - c.way - t,
                        edge: edge,
                        high: dusk
                    )
                }
                add([corner(a, false), corner(a, true), corner(b, true), corner(b, false)])
            }
        }
        if r.isOpenLeft { pillars(some.map { ($0.left, $0.floor, across($0)) }, r.high) }
        if r.isOpenRight { pillars(some.map { ($0.right, $0.floor, -across($0)) }, r.high) }
        // Where it begins in the open one sees the roof from the end, and how thick the wall is.
        for (c, next, end) in [(some[0], some[1], r.first), (some[some.count - 1], some[some.count - 2], r.last)]
            where end == .open
        {
            let n = flat(Self.unit(c.middle - next.middle)), (l, e) = (edge(c, true), edge(c, false))
            quad(
                [at(l, c.floor + r.high), at(e, c.floor + r.high), at(e, c.floor + c.rightUp), at(
                    l,
                    c.floor + c.leftUp
                )],
                n,
                foot: r.high
            )
            if !r.isOpenLeft { quad(
                [at(l, c.floor - 0.5), at(c.left, c.floor - 0.5), at(c.left, c.floor + r.high), at(
                    l,
                    c.floor + r.high
                )],
                n,
                foot: -0.5
            ) }
            if !r.isOpenRight { quad(
                [at(c.right, c.floor - 0.5), at(e, c.floor - 0.5), at(e, c.floor + r.high), at(
                    c.right,
                    c.floor + r.high
                )],
                n,
                foot: -0.5
            ) }
        }
    }

    /// Along an open edge: `line` has its places, the floor there, and what is inwards.
    private mutating func pillars(_ line: [(at: SIMD2<Double>, floor: Double, inwards: SIMD2<Double>)],
                                  _ high: Double)
    {
        let steps = zip(line, line.dropFirst()).map { simd_distance($0.at, $1.at) }, long = steps.reduce(0, +), n = max(
            1,
            Int((long / Self.pillar.every).rounded())
        ), (half, thick) = (Self.pillar.along / 2, Self.pillar.across)
        guard long > 1.5 else { return }
        var (i, before) = (0, 0.0)
        for k in 0 ..< n {
            let s = (Double(k) + 0.5) * long / Double(n)
            while i < steps.count - 1, before + steps[i] < s { before += steps[i]; i += 1 }
            let (a, b) = (line[i], line[i + 1]), t = (s - before) / max(1e-6, steps[i]), d = Self.unit(b.at - a.at),
                z = a.floor + (b.floor - a.floor) * t
            let inwards = simd_dot(SIMD2(-d.y, d.x), a.inwards) > 0 ? SIMD2(-d.y, d.x) : SIMD2(d.y, -d.x),
                p = a.at + (b.at - a.at) * t + inwards * Self.pillar.inset
            func at(_ along: Double, _ into: Double,
                    _ up: Double) -> SIMD3<Double>
            {
                let q = p + d * along + inwards * into; return SIMD3(
                    q.x,
                    q.y,
                    z + up
                )
            }
            func face(_ a: (Double, Double), _ b: (Double, Double), _ n: SIMD2<Double>) {
                quad(
                    [at(a.0, a.1, -0.6), at(b.0, b.1, -0.6), at(b.0, b.1, high), at(a.0, a.1, high)],
                    SIMD3(n.x, n.y, 0),
                    foot: -0.6
                )
            }
            face((-half, 0), (half, 0), -inwards)
            face((-half, 0), (-half, thick), -d)
            face((half, 0), (half, thick), d)
        }
    }

    // MARK: Triangles

    /// A flat piece of wall, its corners round; `foot`: how high over the floor the first is.
    private mutating func quad(_ p: [SIMD3<Double>], _ n: SIMD3<Double>, foot: Double? = nil) {
        let low = foot.map { p[0].z - $0 } ?? 0
        add(p.map { Corner(p: $0, n: n, tone: Self.wall, beside: 0, edge: 0, high: $0.z - low) })
    }
    private mutating func put(_ c: Corner) {
        var c = c
        c.p = SIMD3(origin.x + c.p.x * scale, origin.y + c.p.y * scale, origin.z + c.p.z)
        corners.append(c)
    }
    private mutating func add(_ four: [Corner]) {
        let i = UInt32(corners.count)
        four.forEach { put($0) }
        indices += [i, i + 1, i + 2, i, i + 2, i + 3]
    }

    private mutating func pack() {
        guard !indices.isEmpty else { return }
        for c in corners { low = simd_min(low, c.p); high = simd_max(high, c.p) }
        base = ((low.z + high.z) / 2).rounded()
        let far = max(
            simd_reduce_max(simd_max(simd_abs(SIMD2(low.x, low.y)), simd_abs(SIMD2(high.x, high.y)))),
            (high.z - low.z) / 2 + 1
        )
        step = max(0.02, far / 32_000)
        func small(_ v: Double, _ by: Double) -> Int16 {
            let n = v / by; return n.isFinite ? Int16(max(
                -32_767,
                min(32_767, n.rounded())
            )) : 0
        }
        func byte(_ v: Double) -> Int8 {
            v.isFinite ? Int8(max(-127, min(127, v * 127))) : 0
        }
        vertices = corners.map { c in
            Vertex(
                x: small(c.p.x, step),
                y: small(c.p.y, step),
                z: small(c.p.z - base, step),
                beside: small(c.beside, 0.01),
                nx: byte(c.n.x),
                ny: byte(c.n.y),
                nz: byte(c.n.z),
                tone: c.tone,
                edge: UInt16(min(65_535, (c.edge * 100).rounded())),
                high: small(c.high, 0.1)
            )
        }
        corners = []
    }
}
