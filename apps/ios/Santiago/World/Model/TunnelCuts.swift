import CoreLocation
import Foundation
import simd

/// A hole of a tunnel's front as it is built: for what is drawn of it and for the land round it, which have to agree to the centimetre. Metres round the front's middle, and above its floor.
nonisolated struct TunnelMouth: Sendable {
    let front: TunnelFile.Front, hole: TunnelFile.Hole
    /// The middle of its floor, from the front inwards.
    let line: [SIMD3<Double>]
    /// The same places at its ceiling, which comes down behind the front where the land over it does.
    let ceiling: [SIMD3<Double>]
    /// Where it goes in, and to the right of that.
    let way: SIMD2<Double>, right: SIMD2<Double>
    /// How much of a metre along the front is one across the way in, and how far the front leans: metres further in for each metre to the right.
    let share: Double, lean: Double
    /// Its middle on the front, metres to the right of the front's, and half of what it takes up there.
    let middle: Double, half: Double

    /// Metres from the front to the back of its wall.
    static let wall = 0.65
    /// Metres behind the front the land's step stands, inside of the wall; more where the tube stands free before the slope.
    let step: Double
    var isFree: Bool { step > 1 }
    /// Metres one looks in; behind that nothing is built but the outside of a tube that stands free for longer.
    static let inside = 36.0

    init?(_ file: TunnelFile, _ f: TunnelFile.Front, _ h: TunnelFile.Hole) {
        (front, hole, line) = (f, h, Array(file.points[h.line]))
        ceiling = h.line.map { file.points[$0] + SIMD3(0, 0, h.high - file.lower[$0]) }
        guard line.count > 1 else { return nil }
        way = Self.unit(SIMD2(line[1].x - line[0].x, line[1].y - line[0].y))
        right = SIMD2(way.y, -way.x)
        // (the file has none that lies flatter against its front than some 60°)
        guard way.x.isFinite, case let c = simd_dot(f.right, right), c > 0.4 else { return nil }
        (share, lean) = (c, simd_dot(f.right, way) / c)
        middle = simd_dot(SIMD2(line[0].x, line[0].y), f.right)
        half = h.wide / 2 / c
        step = h.deep > 1.05 ? h.deep : 0.35
    }

    /// A direction: of a length of nothing, which the file's reader lets no line have, some one, and never no number.
    static func unit(_ v: SIMD2<Double>) -> SIMD2<Double> {
        let l = simd_length(v); return l > 1e-9 && l
            .isFinite ? v / l : SIMD2(
                0,
                1
            )
    }

    /// Metres its floor rises for each metre inwards.
    var rise: Double { (line[1].z - line[0].z) / max(
        0.1,
        simd_distance(SIMD2(line[0].x, line[0].y), SIMD2(line[1].x, line[1].y))
    ) }
    /// Metres above its floor up to which something is built before the land that is left out: the front's wall, or the tube's outside with the slope round it.
    var crown: Double { isFree ? hole.high + 0.4 : front.top - 0.15 - line[0].z }
    /// How far the front's wall reaches from its middle to both sides.
    var walls: (left: Double, right: Double) { (middle + front.left, front.rightEnd - middle) }
    /// Where its line is after so many metres, and which way it goes there.
    func end(at far: Double) -> (at: SIMD3<Double>, way: SIMD2<Double>) {
        var out = (at: line[0], way: way), left = far
        for (a, b) in zip(line, line.dropFirst()) where left > 0.05 {
            let long = simd_distance(SIMD2(a.x, a.y), SIMD2(b.x, b.y))
            out = (long <= left ? b : a + (b - a) * (left / long), Self.unit(SIMD2(b.x - a.x, b.y - a.y)))
            left -= long
        }
        return out
    }
    /// A place so far along the way in from the front and so far to the right, both along the front's own lie.
    func place(_ inside: Double,
               _ right: Double) -> SIMD2<Double>
    {
        SIMD2(line[0].x, line[0].y) + way * (inside / share) + front.right * right
    }
}

nonisolated extension TunnelFile.Front {
    /// Between which places, metres to the right of its middle, its wall is as high as `top`: over its openings and a little beside them.
    func flat(_ mouths: [TunnelMouth]) -> (from: Double, to: Double) {
        (
            max(-left, mouths.map { $0.middle - $0.half }.min()! - 0.9),
            min(rightEnd, mouths.map { $0.middle + $0.half }.max()! + 0.9)
        )
    }
    /// The top of its wall from left to right: metres to the right of its middle, and over its sea.
    func brow(_ mouths: [TunnelMouth]) -> [SIMD2<Double>] {
        let (a, b) = flat(mouths)
        var line = [SIMD2(a, top), SIMD2(b, top)]
        if left > -a + 0.1 { line.insert(SIMD2(-left, leftUp), at: 0) }
        if rightEnd > b + 0.1 { line.append(SIMD2(rightEnd, rightUp)) }
        return line
    }
    /// The height of a line of corners from left to right.
    static func height(_ line: [SIMD2<Double>], _ v: Double) -> Double {
        guard let i = line.firstIndex(where: { $0.x >= v }) else { return line[line.count - 1].y }
        guard i > 0 else { return line[0].y }
        let (a, b) = (line[i - 1], line[i])
        return a.y + (b.y - a.y) * (v - a.x) / max(1e-6, b.x - a.x)
    }
}

nonisolated extension TunnelIndex {
    /// Coarser tiles stay as they are: they are only seen from so far that a front is two points wide. And those before `fineFrom` keep the galleries' roofs as land, and are closed over underpasses.
    static let from = 14, fineFrom = 15
    /// From here on one sees what lies at the foot of a wall.
    static let sharpFrom = 17
    /// And from here on how the land ends beside a gallery's open edge: a long line that is seen from far.
    static let ledgesFrom = 16

    /// The land has a gallery's roof as its own: that goes, down to the way in it. On the open side the step's foot is up to a metre and a half outside of the edge; and as far as the land is set right there (`ledges`) the lid has to reach.
    private func below(_ r: TunnelFile.Roof, _ rough: Double, _ out: inout [LandCut]) {
        let all = Array(file.corners[r.corners]), frame = LocalFrame(r.place),
            beyond = (rough < LandGrid.nominal(Self.ledgesFrom) * 1.5 ? LandCut.far : 1.5) + min(
                4,
                rough
            ), beside = (left: r.isOpenLeft ? beyond : 0, right: r.isOpenRight ? beyond : 0)
        // (pieces lie over each other a little; before a tunnel there is a wall at once)
        func lap(_ end: TunnelFile.Roof.End) -> Double {
            end == .open ? 1.5 + min(4, rough) : end == .tunnel ? 0 : 0.4
        }
        let edges = all.map { c in let e = TunnelMouth.unit(c.right - c.left); return (
            left: c.left - e * beside.left,
            right: c.right + e * beside.right
        ) }
        var from = 0
        while from < all.count - 1 {
            var to = from + 1, deep = 0.0
            while to + 1 < all.count, let d = Self.even(all, edges, from, to + 1) { to += 1; deep = d }
            let a = all[from], b = all[to], long = max(0.05, simd_distance(a.middle, b.middle)),
                slope = TunnelMouth.unit(b.middle - a.middle) * ((b.floor - a.floor) / long)
            var left = edges[from ... to].map(\.left), right = edges[from ... to].map(\.right)
            let p = TunnelMouth.unit(all[from + 1].middle - a.middle) * (from == 0 ? lap(r.first) : 0.4),
                q = TunnelMouth.unit(b.middle - all[to - 1].middle) * (to == all.count - 1 ? lap(r.last) : 0.4),
                n = to - from
            left[0] -= p; right[0] -= p; left[n] += q; right[n] += q
            if let c = LandCut(
                most: r.sea + a.floor - deep,
                least: nil,
                frame,
                left.reversed() + right,
                from: a.middle,
                slope: slope,
                keeps: Self.keeps.under,
                hasLid: true
            ) { out.append(c) }
            from = to
        }
    }
    /// Beside a gallery's open edge the land goes down to what lies below it, often by many metres, and the edge of that was as uneven as swisstopo's step is, up to 1.7 m outside of the pillars: a ragged strip of ground. A wall holds the way there: the land beside it is
    /// as low as a little further out (`LandCut.Foot`), and steps up to the floor along the gallery's edge. Where a path or a road runs in that strip the land goes no further down than to that.
    private func ledges(_ r: TunnelFile.Roof) -> [LandCut] {
        let all = Array(file.corners[r.corners]), frame = LocalFrame(r.place)
        var out: [LandCut] = []
        for (isOpen, line, other, beside) in [
            (r.isOpenLeft, all.map(\.left), all.map(\.right), all.map(\.besideLeft)),
            (r.isOpenRight, all.map(\.right), all.map(\.left), all.map(\.besideRight))
        ] where isOpen {
            // In straight pieces, each with a way beside it or without.
            var ends = [0]
            for i in line.indices.dropFirst(2) {
                let a = line[ends[ends.count - 1]], d = TunnelMouth.unit(line[i] - a)
                if simd_distance(line[i], a) > 60 || abs((beside[i - 1] ?? -99) - (beside[i - 2] ?? -99)) > 0.3 ||
                    (ends[ends.count - 1] + 1 ..< i).contains(where: { abs(simd_cross(
                        d,
                        line[$0] - a
                    ).z) > 0.12 }) { ends.append(i - 1) }
            }
            ends.append(line.count - 1)
            let ways = zip(ends, ends.dropFirst()).map { TunnelMouth.unit(line[$1] - line[$0]) }
            for (k, way) in ways.enumerated() {
                let (i, j) = (ends[k], ends[k + 1]), side = SIMD2(way.y, -way.x), away = simd_dot(
                    line[i] - other[i],
                    side
                ) > 0 ? side : -side
                // (round a bend's outside they meet)
                func more(_ next: SIMD2<Double>, _ isAhead: Bool) -> SIMD2<Double> {
                    let turn = simd_dot(next, away) * (isAhead ? -1 : 1)
                    return turn > 0 ? way * (LandCut.far * min(0.5, turn / (1 + max(0, simd_dot(next, way))))) : .zero
                }
                let a = line[i] - (k > 0 ? more(ways[k - 1], false) : .zero), b = line[j] + (k + 1 < ways.count ? more(
                    ways[k + 1],
                    true
                ) : .zero)
                // (as high as the highest way beside it, along the floor)
                let rise = (all[j].floor - all[i].floor) / max(0.05, simd_distance(line[i], line[j])),
                    high = beside[i ..< j].compactMap(\.self).max() ?? -100
                let least = (i ... j).map { all[$0].floor - simd_dot(line[$0] - line[i], way) * rise }.max()! + high
                if let c = LandCut(
                    foot: a,
                    b,
                    out: away,
                    inside: -LandCut.ramp,
                    fades: 0,
                    least: r.sea + least,
                    frame,
                    from: line[i],
                    slope: way * rise
                ) { out.append(c) }
            }
        }
        return out
    }
    /// Whether so much of a gallery is straight and even enough to be one cut: its way climbs evenly to 10 cm, and its edges go on all along.
    /// - Returns: how much lower the cut has to be than its way at the first corner, so that no land comes up through that; nil: it is not
    private static func even(
        _ all: [TunnelFile.Corner],
        _ edges: [(left: SIMD2<Double>, right: SIMD2<Double>)],
        _ from: Int,
        _ to: Int
    ) -> Double? {
        let a = all[from], way = all[to].middle - a.middle, long = simd_length(way), d = TunnelMouth.unit(way),
            rise = (all[to].floor - a.floor) / max(
                0.05,
                long
            )
        guard long < 80 else { return nil }
        var low = 0.0, high = 0.0
        for i in from ... to {
            for p in [all[i].left, all[i].right] {
                let off = all[i].floor - a.floor - simd_dot(p - a.middle, d) * rise; low = min(
                    low,
                    off
                ); high = max(high, off)
            }
            guard i > from else { continue }
            let step = all[i].middle - all[i - 1].middle
            guard simd_dot(step, d) > 0.94 * simd_length(step), simd_dot(edges[i].left - edges[i - 1].left, d) > 0,
                  simd_dot(
                      edges[i].right - edges[i - 1].right,
                      d
                  ) > 0 else { return nil }
        }
        return high - low < 0.1 ? -low : nil
    }

    /// `LandCut.keeps` of what is raised over a tube, and of the way in.
    static let keeps = (over: 0.6, under: 0.15)
    /// Metres the land beside a hole goes with it.
    static let room = 0.3
    /// Metres from a front's middle beyond which it changes nothing of the land.
    static let reach = 75.0

    /// What the fronts in and round a tile change of its land: first all it is raised to behind them, then what lies in the way in, which has to be free whatever stands beside it.
    /// The coarser the tile the wider the step at a front is in it: so far before and behind that it is set right.
    /// - Returns: `tubes`: those one looks into, on Mercator's square: a tile's skirt, which hangs down from its edge, would be a wall across them, and ends at their ceiling.
    func changes(in r: MercatorRect, level: Int) -> (cuts: [LandCut], tubes: [LandTube]) {
        guard level >= Self.from else { return ([], []) }
        let rough = LandGrid.nominal(level)
        var over: [LandCut] = [], under: [LandCut] = [], ledges: [LandCut] = [],
            feet: [(front: Int, cuts: [LandCut])] = [], walls: [(
                front: Int,
                some: [LandCut.Wall]
            )] = [], tubes: [LandTube] = []
        if level >= Self.fineFrom { for i in roofs(in: r, room: Self.reach + 40) { below(
            file.roofs[i],
            rough,
            &under
        ); if level >= Self.ledgesFrom { ledges += self.ledges(file.roofs[i]) } } }
        for i in fronts(in: r, room: Self.reach) {
            let f = file.fronts[i], mouths = file.holes[f.holes].compactMap { TunnelMouth(file, f, $0) },
                frame = LocalFrame(f.place)
            guard Self.opens(mouths, level) else { continue }
            for m in mouths { tubes += Self.tubes(m, frame) }
            for m in mouths { under += Self.ways(m, frame, least: 1 + 1.5 * rough) }
            if level >= Self.sharpFrom { feet.append((i, self.feet(f, mouths, frame))); walls.append((
                i,
                self.walls(f, mouths, frame)
            )) }
            for m in mouths where level > Self.fineFrom && !m.isFree && m.hole.earth > m.step { over += Self.covers(
                m,
                frame,
                m.hole.earth + 1.5 * rough
            ) }
            // (a tube that stands free has the slope as it is)
            guard !mouths.contains(where: \.isFree) else { continue }
            let (a, b) = f.flat(mouths), step = mouths.map(\.step).max()!
            // Behind the wall there is earth up to its top, but for the edge.
            let from = step + LandCut.ramp, to = max(from + 2, f.fill + 0.5) + 2.5 * rough
            func corner(_ v: Double, _ w: Double) -> SIMD2<Double> {
                f.right * v + f.inward * w
            }
            let (left, right) = (a + LandCut.ramp, b - LandCut.ramp), back = [
                corner(left, from),
                corner(right, from),
                corner(right, to),
                corner(left, to)
            ]
            if let c = LandCut(most: nil, least: f.sea + f.top - 0.35, frame, back, keeps: Self.keeps.over) {
                over.append(c)
            }
        }
        // (no earth on a way that goes in right behind the wall, nor over another front's wall there)
        let some = feet.flatMap { f in
            let others = walls.flatMap { $0.front == f.front ? [] : $0.some }
            return f.cuts.map { $0.isFree(of: under) && $0.isFree(of: others) ? $0 : $0.withoutBack }
        }
        return (over + under + ledges + some, tubes)
    }
    func cuts(in r: MercatorRect, level: Int) -> [LandCut] {
        changes(in: r, level: level).cuts
    }
    /// Only the tubes: for what hangs from a line in the tile (`LandMesh.innerSkirt`).
    func tubes(in r: MercatorRect, level: Int) -> [LandTube] {
        guard level >= Self.from else { return [] }
        return fronts(in: r, room: Self.reach).flatMap { i -> [LandTube] in
            let f = file.fronts[i], mouths = file.holes[f.holes].compactMap { TunnelMouth(file, f, $0) },
                frame = LocalFrame(f.place)
            return Self.opens(mouths, level) ? mouths.flatMap { Self.tubes($0, frame) } : []
        }
    }
    /// (what stays closed keeps its skirt, too)
    private static func opens(_ mouths: [TunnelMouth],
                              _ level: Int) -> Bool
    {
        !mouths.isEmpty && (
            level >= fineFrom || !mouths.allSatisfy(\.hole.isUnderpass)
        )
    }

    /// Whose openings a tile has: a square whose fronts are drawn together (`cells`), and what of it they are for: its tunnels, its galleries, its underpasses.
    struct Opening: Equatable,
        Sendable { let square: TileKey; var tunnels = false, galleries = false, underpasses = false }
    /// The squares whose fronts and galleries leave something out of a tile (`LandCut.mouth`, `LandCut.hasLid`): all that do, and maybe one that just touches it.
    func openings(in key: TileKey) -> [Opening] {
        guard Int(key.level) >= Self.from else { return [] }
        let r = LandGrid.rect(key)
        var out: [Opening] = []
        func add(_ frame: LocalFrame, _ kind: WritableKeyPath<Opening, Bool>) {
            let square = Self.square(of: SIMD2(frame.x, frame.y)),
                n = out.firstIndex { $0.square == square } ?? out.count
            if n == out.count { out.append(Opening(square: square)) }
            out[n][keyPath: kind] = true
        }
        if Int(key.level) >= Self.fineFrom {
            for i in roofs(in: r, room: Self.reach + 40) {
                let roof = file.roofs[i], frame = LocalFrame(roof.place), edges = file.corners[roof.corners].flatMap { [
                    $0.left,
                    $0.right
                ] }
                // (a cut reaches up to so far beyond the roof: `below`)
                let low = edges.reduce(edges[0]) { simd_min($0, $1) } - 8, high = edges.reduce(edges[0]) { simd_max(
                    $0,
                    $1
                ) } + 8
                let box = MercatorRect(
                    west: frame.x + low.x * frame.metre,
                    north: frame.y - high.y * frame.metre,
                    east: frame.x + high.x * frame.metre,
                    south: frame.y - low.y * frame.metre
                )
                if box.meets(r) { add(frame, \.galleries) }
            }
        }
        for i in fronts(in: r, room: Self.reach) {
            let f = file.fronts[i], isUnderpass = file.isUnderpass(f), frame = LocalFrame(f.place)
            guard Int(key.level) >= Self.fineFrom || !isUnderpass else { continue }
            let beside = SIMD2(
                max(0, r.west - frame.x, frame.x - r.east),
                max(0, r.north - frame.y, frame.y - r.south)
            ) / frame.metre
            guard simd_length(beside) < max(f.left, f.rightEnd) + min(
                Self.reach,
                file.holes[f.holes].map(\.deep).max() ?? 0
            ) + 2 else { continue }
            add(frame, isUnderpass ? \.underpasses : \.tunnels)
        }
        return out
    }

    /// A tube, piece by piece, on Mercator's square. (Its ceiling a little higher than it is: a piece may bend by 20 cm.)
    private static func tubes(_ m: TunnelMouth, _ frame: LocalFrame) -> [LandTube] {
        func square(_ p: SIMD2<Double>) -> SIMD2<Double> {
            SIMD2(
                frame.x + p.x * frame.metre,
                frame.y - p.y * frame.metre
            )
        }
        let half = m.hole.wide / 2 + 0.1
        return pieces(m.ceiling, TunnelMouth.inside + 1).enumerated().map { i, p in
            var s = strip(p, half, before: 0.4, after: 0.4)
            let all = p[p.count - 1] - p[0], rise = SIMD2(all.x, all.y) * (all.z / max(
                0.01,
                all.x * all.x + all.y * all.y
            ))
            if i == 0 { (s.left[0], s.right[0]) = (m.place(0, -half / m.share), m.place(0, half / m.share)) }
            return LandTube(
                ring: (s.left + s.right.reversed()).map(square),
                top: m.front.sea + p[0].z + 0.3,
                from: square(SIMD2(p[0].x, p[0].y)),
                slope: SIMD2(rise.x, -rise.y) / frame.metre
            )
        }
    }

    /// A tube's line up to so many metres, in pieces that are straight and even enough to be one cut each.
    private static func pieces(_ line: [SIMD3<Double>], _ far: Double) -> [[SIMD3<Double>]] {
        var some = [line[0]], left = far
        for (a, b) in zip(line, line.dropFirst()) where left > 0.05 {
            let long = simd_distance(SIMD2(a.x, a.y), SIMD2(b.x, b.y))
            some.append(long <= left ? b : a + (b - a) * (left / long))
            left -= long
        }
        func isEven(_ p: ArraySlice<SIMD3<Double>>) -> Bool {
            let a = p[p.startIndex], d = p[p.endIndex - 1] - a, long = simd_length(SIMD2(d.x, d.y))
            return long > 0.1 && p.allSatisfy { q in
                let e = q - a, along = (e.x * d.x + e.y * d.y) / long
                return abs(e.x * d.y - e.y * d.x) / long < 1 && abs(e.z - d.z * along / long) < 0.2
            }
        }
        var out: [[SIMD3<Double>]] = [], from = 0
        for i in some.indices.dropFirst(2)
            where !isEven(some[from ... i]) { out.append(Array(some[from ... (i - 1)])); from = i - 1 }
        return out + [Array(some[from...])]
    }
    /// One of them: how it goes at its two ends and how it climbs, and its two edges, so far beside it and so far beyond both ends.
    private static func strip(
        _ p: [SIMD3<Double>],
        _ half: Double,
        before: Double,
        after: Double,
        steepest: Double = 0.15
    )
        -> (first: SIMD2<Double>, last: SIMD2<Double>, slope: SIMD2<Double>, left: [SIMD2<Double>],
            right: [SIMD2<Double>])
    {
        let q = p.map { SIMD2($0.x, $0.y) },
            ways = q.indices.map { TunnelMouth.unit(q[min(q.count - 1, $0 + 1)] - q[max(
                0,
                $0 - 1
            )]) }, n = q.count - 1, all = q[n] - q[0], long = max(0.02, simd_length(all))
        func edge(_ sign: Double) -> [SIMD2<Double>] {
            q.indices
                .map {
                    q[$0] + SIMD2(ways[$0].y, -ways[$0].x) * (half * sign) + ways[$0] *
                        ($0 == 0 ? -before : $0 == n ? after : 0)
                }
        }
        return (
            ways[0],
            ways[n],
            all / long * max(-steepest, min(steepest, (p[n].z - p[0].z) / long)),
            edge(-1),
            edge(1)
        )
    }

    /// The walls of a front as they are drawn (`TunnelMesh`): its own, and those beside the way in.
    private func walls(_ f: TunnelFile.Front, _ mouths: [TunnelMouth], _ frame: LocalFrame) -> [LandCut.Wall] {
        func wall(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ thick: SIMD2<Double>, _ top: SIMD2<Double>) -> LandCut
            .Wall
        {
            func square(_ m: SIMD2<Double>) -> SIMD2<Double> {
                SIMD2(
                    frame.x + m.x * frame.metre,
                    frame.y - m.y * frame.metre
                )
            }
            return LandCut.Wall(
                from: square(a),
                to: square(b),
                thick: square(thick) - square(.zero),
                top: top + f.sea,
                metre: frame.metre
            )
        }
        let line = f.brow(mouths), brim = f.inward * LandCut.Back.brim, middle = mouths.map(\.middle).min()!
        return zip(line, line.dropFirst()).map { wall(
            f.right * $0.x - brim,
            f.right * $1.x - brim,
            brim + f.inward * (TunnelMouth.wall + TunnelMesh.lap),
            SIMD2($0.y, $1.y)
        ) } + file.wings[f.wings].map { w in
            let a = SIMD2(w.from.x, w.from.y), b = SIMD2(w.to.x, w.to.y), along = TunnelMouth.unit(b - a), side = SIMD2(
                along.y,
                -along.x
            ), isAway = (simd_dot(side, f.right) > 0) == (simd_dot(a, f.right) > middle)
            return wall(a, b, (isAway ? side : -side) * TunnelMesh.thick, SIMD2(min(f.top, w.from.z), w.to.z))
        }
    }

    /// The land at the foot of a front's walls (`LandCut.Foot`): of those beside the way in, and of its own between them and beside its openings.
    private func feet(_ f: TunnelFile.Front, _ all: [TunnelMouth], _ frame: LocalFrame) -> [LandCut] {
        let mouths = all.sorted { $0.middle < $1.middle }, m = mouths[0], start = SIMD2(m.line[0].x, m.line[0].y),
            told = SIMD2(
                m.hole.before.x,
                m.hole.before.y
            ), long = simd_distance(told, start)
        // (as high as the floor before the front, `TunnelMesh.wing`, and a little less)
        let slope = -m.way * (long > 3 ? max(-0.25, min(0.25, (m.hole.before.z - m.line[0].z) / long)) : -m.rise),
            low = f.sea + mouths.map { $0.line[0].z }.min()! - 0.3
        var out: [LandCut?] = [], ends = (left: -f.left, right: f.rightEnd), isHeld = (left: false, right: false),
            brow = f.brow(mouths)
        for w in file.wings[f.wings] {
            let a = SIMD2(w.from.x, w.from.y), b = SIMD2(w.to.x, w.to.y), along = TunnelMouth.unit(b - a),
                at = simd_dot(
                    a,
                    f.right
                ), isRight = at > m.middle, side = SIMD2(along.y, -along.x),
                toward = (simd_dot(side, f.right) > 0) == isRight ? -side : side
            if isRight { ends.right = min(ends.right, at); isHeld.right = true }
            else { ends.left = max(ends.left, at); isHeld.left = true }
            let begins = TunnelMouth.wall / 2, foot = a - along * begins, away = isRight ? f.right : -f.right
            // (from there outwards)
            let line = (isRight ? brow : brow.reversed()).map { SIMD2(isRight ? $0.x - at : at - $0.x, $0.y + f.sea) }
            let back = LandCut.Back(
                wall: SIMD2(min(f.top, w.from.z), w.to.z) + f.sea,
                begins: begins,
                front: line,
                inward: SIMD3(simd_dot(foot, f.inward), simd_dot(along, f.inward), -simd_dot(toward, f.inward)),
                aside: SIMD3(simd_dot(foot - a, away), simd_dot(along, away), -simd_dot(toward, away))
            )
            out.append(LandCut(
                foot: foot,
                b,
                out: toward,
                inside: 0.08,
                fades: min(1, simd_distance(a, b) / 3),
                back: back,
                least: low,
                frame,
                from: start,
                slope: slope
            ))
        }
        // (a tube that stands free has no slope beside its opening)
        guard !mouths.contains(where: \.isFree) else { return out.compactMap(\.self) }
        func face(_ from: Double, _ to: Double, _ fades: Bool) {
            out.append(LandCut(
                foot: f.right * from,
                f.right * to,
                out: -f.inward,
                inside: mouths.map(\.step).max()!,
                fades: fades ? min(1, abs(to - from) / 3) : 0,
                least: low,
                frame,
                from: start,
                slope: slope
            ))
        }
        // (a way that comes in askew leaves a corner of land before the one side of its opening, wider the further out: up to there, but for a third of the opening)
        let holes = mouths.map { m in
            let off = LandCut.far * simd_dot(m.way, f.right) / max(0.3, simd_dot(m.way, f.inward)),
                most = m.half * 4 / 3
            return (
                left: m.middle - m.half - Self.room + min(most, max(0, -off)),
                right: m.middle + m.half + Self.room - min(most, max(0, off))
            )
        }
        // (what is close to a wall beside the way in is set right with that)
        if holes[0].left - ends
            .left > (isHeld.left ? LandCut.far : 0.2) { face(holes[0].left, ends.left, !isHeld.left) }
        for (a, b) in zip(holes, holes.dropFirst()) where b.left - a.right > 0.2 { face(a.right, b.left, false) }
        if ends.right - holes[holes.count - 1].right > (isHeld.right ? LandCut.far : 0.2) { face(
            holes[holes.count - 1].right,
            ends.right,
            !isHeld.right
        ) }
        return out.compactMap(\.self)
    }

    /// The land over a tube, no lower than its ceiling, as far as it is.
    private static func covers(_ m: TunnelMouth, _ frame: LocalFrame, _ far: Double) -> [LandCut] {
        let half = m.hole.wide / 2 + room, begins = m.step + LandCut.ramp
        return pieces(m.ceiling, far).enumerated().compactMap { i, p in
            var s = strip(p, half, before: 0.4, after: 0.4, steepest: 1)
            // (it begins right behind the front, as askew as that)
            if i == 0 { (s.left[0], s.right[0]) = (m.place(begins, -m.half - room), m.place(begins, m.half + room)) }
            // (and nowhere before that: where the way goes in very askew the one edge of its next places still lies up to three metres before the front, and the earth stood in the opening as a wedge)
            let front = simd_dot(m.place(begins, 0), m.front.inward)
            func behind(_ p: SIMD2<Double>) -> SIMD2<Double> {
                let short = front - simd_dot(
                    p,
                    m.front.inward
                ); return short > 0 ? p + m.way * (short / m.share) : p
            }
            (s.left, s.right) = (s.left.map(behind), s.right.map(behind))
            return LandCut(
                most: nil,
                least: m.front.sea + p[0].z + 0.4,
                frame,
                s.left + s.right.reversed(),
                from: SIMD2(p[0].x, p[0].y),
                slope: s.slope,
                keeps: keeps.over
            )
        }
    }

    /// The way in, no higher than its floor.
    private static func ways(_ m: TunnelMouth, _ frame: LocalFrame, least: Double) -> [LandCut] {
        let half = m.half + room, start = SIMD2(m.line[0].x, m.line[0].y), told = SIMD2(
            m.hole.before.x,
            m.hole.before.y
        ), long = simd_distance(told, start), sea = m.front.sea
        let before = long >= least ? told : start - (long > 1 ? (start - told) / long : m.way) * least
        // (a road may well be steep, but not on the last step before the front)
        let slope = long > 3 ? (start - told) / long * max(-0.25, min(0.25, (m.line[0].z - m.hole.before.z) / long)) : m
            .way * m.rise
        let near = min(m.step, 0.35), walls = m.walls
        // (never wider than the wall that stands before the step: where two fronts share the room between them that ends close beside the opening)
        func sides(_ inside: Double) -> (left: Double, right: Double) {
            // (an askew way comes nearer to one end of the wall the further in it is)
            (
                min(half, max(m.half - 0.1, walls.left + inside * m.lean - LandCut.ramp)),
                min(half, max(m.half - 0.1, walls.right - inside * m.lean - LandCut.ramp))
            )
        }
        /// Where the land's step is left out: between its foot and its head, a little wider than the way in. (Where the wall ends beside that it ends in the wall: 2 cm beyond it were open from above.)
        func mouth(_ at: Double) -> [SIMD2<Double>] {
            func edge(_ inside: Double) -> [SIMD2<Double>] {
                [
                    m.place(inside, -min(half + 0.6, walls.left + inside * m.lean - 0.02)),
                    m.place(inside, min(half + 0.6, walls.right - inside * m.lean - 0.02))
                ]
            }
            return edge(at - LandCut.brim.foot) + edge(at + LandCut.ramp + LandCut.brim.head).reversed()
        }
        var out: [LandCut?] = []
        let (first, last) = (sides(0), sides(near)), deep = simd_dot(start - before, m.front.inward)
        out.append(LandCut(
            most: sea + m.line[0].z,
            least: nil,
            frame,
            [
                before - m.front.right * first.left,
                before + m.front.right * first.right,
                m.place(near, last.right),
                m.place(near, -last.left)
            ],
            from: start,
            slope: slope,
            mouth: m.isFree ? [] : mouth(near),
            crown: sea + m.line[0].z + m.crown,
            keeps: keeps.under,
            fades: deep > 0.3 ? (before, before + m.front.inward * min(LandCut.far, deep)) : nil
        ))
        guard m.isFree else { return out.compactMap(\.self) }
        // The tube stands before the slope: no land in it, as far as one looks in, piece by piece along its line.
        let some = pieces(m.line, min(m.step, TunnelMouth.inside + 1)), wide = m.hole.wide / 2 + room
        for (i, p) in some.enumerated() {
            let isLast = i == some.count - 1, end = p[p.count - 1], q = SIMD2(end.x, end.y)
            // (they lie over each other a little, so that nothing is left between two; the first begins as askew as the front)
            var s = strip(p, wide, before: 0.4, after: isLast ? 0 : 0.6)
            if i == 0 { let back = SIMD2(p[0].x, p[0].y) - s.first * 0.4; (s.left[0], s.right[0]) = (
                back - m.front.right * half,
                back + m.front.right * half
            ) }
            // (to both sides as far as the cut goes and hardly more: the collar of earth has to cover it)
            let across = SIMD2(s.last.y, -s.last.x), beside = wide + LandCut.ramp + 0.05,
                behind = LandCut.ramp + LandCut.brim.head
            let side = across * beside, deep = s.last * behind, near = q - s.last * LandCut.brim.foot
            let hidden: [SIMD2<Double>] = isLast && m.step <= TunnelMouth.inside ? [
                near - side,
                near + side,
                q + deep + side,
                q + deep - side
            ] : []
            out.append(LandCut(
                most: sea + p[0].z,
                least: nil,
                frame,
                s.left + s.right.reversed(),
                from: SIMD2(p[0].x, p[0].y),
                slope: s.slope,
                mouth: hidden,
                crown: sea + end.z + m.crown,
                keeps: keeps.under
            ))
        }
        return out.compactMap(\.self)
    }
}
