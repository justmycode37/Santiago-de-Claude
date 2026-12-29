import Foundation
import simd

/// The deck: how it comes to the land at its ends, its top and what it is like from below, and how it opens into another one.
nonisolated extension BridgeMesh {
    // MARK: Down to the land

    /// Metres before an end along which a deck comes down or up by this much: the more, the longer, so that no road has a kink there.
    static func ease(_ gap: Double) -> Double {
        min(farthest, max(9, abs(gap) * 14))
    }
    static let farthest = 24.0
    /// How much of the way from the land up to the deck there is so many metres from the end.
    /// - Parameters:
    ///   - length: the whole deck's
    ///   - gap: metres it comes down or up
    static func eased(_ s: Double, _ length: Double, _ gap: Double) -> Double {
        let t = min(
            1,
            max(0, s / min(ease(gap), max(1, length / 2)))
        ); return t * t * (3 - 2 * t)
    }
    /// Metres the land and an end of a deck may differ for the deck to come down to it: beyond that it ends in a bank.
    static let most = 2.5
    /// Metres an end comes down or up, for so many it lies under the land. Up only a little: a bank may cover the end of a deck, but no road leaps up before it.
    static func comes(_ gap: Double) -> Double {
        abs(gap) < most ? min(gap, 0.6) : 0
    }

    /// How high the land is that an end comes down to: what is under it, or up to 3 m behind it where that is higher, for the land is drawn more roughly than an abutment's edge is, and has fallen away there already. Never higher than the end is itself.
    static func bank(_ end: Double, under: Double, behind: (Double) -> Double?) -> Double {
        guard under < end - 0.25 else { return under }
        return max(under, min(end - 0.06, max(behind(1.5) ?? under, behind(3) ?? under)))
    }

    /// A line as high as it is drawn, and how it lies at its ends.
    struct Rest {
        var line: Line
        /// The first and the last end is on the land, or a bank covers it, and what runs there goes on on that.
        var lands = [false, false]
        /// … or it is far above it, and nothing goes on.
        var hangs = [false, false]
        /// Metres the walls to its left and its right, as the line runs, stay as high as the deck behind each end: as far as what they hold goes on there (`apron`).
        var walls = [SIMD2(repeating: BridgeMesh.beyond), SIMD2(repeating: BridgeMesh.beyond)]

        /// A slip road that runs out beside a carriageway there (`BridgeJoints.Lane`).
        struct Lane {
            /// Metres of the line that are not the survey's; the last ones of those along which it has no parapet on the carriageway's side, along which that side lies on the carriageway, and along which it has no line there.
            var long: Double, wall: Double, over: Double, tip: Double
            /// That side is its right one, as the line runs.
            var isRight: Bool
            /// The carriageway's pieces.
            var onto: Set<Int>
        }
        var lanes: [Lane?] = [nil, nil]
        /// Metres the line begins before the survey's.
        var start = 0.0
        /// Where it stands on its own: a lane beside a carriageway is held by what holds that.
        var free: ClosedRange<Double> { let a = lanes[0]?.long ?? 0; return a ... max(
            a,
            line.length - (lanes[1]?.long ?? 0)
        ) }
        /// Whether a side lies on a carriageway so many metres along a line that is this one there: then it has no edge. Less than none: its left one; more: its right one.
        /// - Parameter isLine: whether its line has ended there, too: that goes on to the carriageway's
        func open(_ s: Double, _ whole: Double, isLine: Bool = false) -> Int {
            for (e, lane) in lanes
                .enumerated()
            { if let lane,
                 (e == 0 ? s : whole - s) < (isLine ? lane.tip : lane.over) +
                 0.01 { return lane.isRight ? 1 : -1 }
            }
            return 0
        }
    }
    /// How far the land is off at an end, at a place and height that a way comes to from there.
    private func landing(_ end: SIMD3<Double>, _ back: SIMD2<Double>) -> Double? {
        ground(SIMD2(end.x, end.y)).map { l in
            Self.bank(
                end.z,
                under: l
            ) { ground(SIMD2(end.x, end.y) + back * $0) } + 0.06 - end.z
        }
    }
    /// - Parameter chains: at its first and its last end
    func settled(_ given: Line, _ goesOn: BridgeFile.Ends, stays: Bool, chains: [BridgeChain?] = [nil, nil]) -> Rest {
        var out = Rest(line: given)
        guard given.points.count > 1 else { return out }
        let whole = given.length
        // (metres to the land behind that end, and of how long a deck)
        var gaps = SIMD2<Double>.zero, far = SIMD2<Double>.zero, long = SIMD2(whole, whole)
        for e in 0 ..< 2 {
            var gap = 0.0
            if let c = chains[e] { (far[e], long[e]) = (c.far, c.length) }
            if !(e == 0 ? goesOn.first : goesOn.last) {
                guard let off = landing(
                    e == 0 ? given.points.first! : given.points.last!,
                    given.at(e == 0 ? 0 : whole).d * (e == 0 ? -1 : 1)
                ) else { continue }
                gap = stays ? 0 : Self.comes(off)
                (out.lands[e], out.hangs[e]) = (off - gap > -0.35 && off - gap < Self.most, off - gap < -0.35)
            } else if let c = chains[e] {
                let r = index.file.pieces[c.last].points, k = c.end == 0 ? r.lowerBound : r.upperBound - 1,
                    end = point(index.file.points[k]), next = point(index.file.points[c.end == 0 ? k + 1 : k - 1])
                gap = landing(end, Line.way(SIMD2(end.x - next.x, end.y - next.y))).map(Self.comes) ?? 0
            }
            guard abs(gap) > 0.005 else { continue }
            gaps[e] = gap
            let room = min(Self.ease(gap), long[e] / 2) - far[e]
            guard room > 0 else { continue }
            let s = [0.2, 0.4, 0.6, 0.8, 1].map { $0 * room }
            out.line.add(e == 0 ? s : s.map { whole - $0 })
        }
        guard gaps != .zero else { return out }
        for i in out.line.points.indices {
            let s = out.line.along[i]
            out.line.points[i].z += gaps.x * (1 - Self.eased(far.x + s, long.x, gaps.x)) + gaps.y * (1 - Self.eased(
                far.y + whole - s,
                long.y,
                gaps.y
            ))
        }
        return out
    }

    // MARK: Its top, its sides and its underside

    /// A place on the edge of a deck, and which way is off it.
    struct Edge { var p: SIMD3<Double>, out: SIMD2<Double> }
    /// A deck as it was drawn: its middle line, its left and right edge as that runs, with those of its mouths, and at which of its two ends it has one.
    struct Drawn { var line: Line, left: [Edge] = [], right: [Edge] = [], mouths = [false, false] }

    /// Metres along which a road gets as wide as the ground's picture has it where it goes on.
    static let widens = 8.0
    /// As wide as the road on the land, at the ends that lie there; its slab is never narrower than it was.
    func fit(_ line: inout Line, _ rest: Rest, painted: Double, width: Double) {
        guard painted > 0 else { return }
        for e in 0 ..< 2 where rest.lands[e] {
            if painted > width + 0.1 { let more = (painted - width) / 2; line.widen(
                line.sides[e == 0 ? 0 : line.sides.count - 1] + SIMD2(more, more),
                over: min(Self.widens, line.length / 3),
                atEnd: e == 1
            ) } else if painted < width -
                0.1
            { let s = min(Self.widens, line.length / 3); line.add(e == 0 ? [s / 2, s] : [
                line.length - s,
                line.length - s / 2
            ]) }
        }
    }

    /// Without the points nobody misses: of a road near by 5 cm to a side and 3 cm up (`WorldDecks` has what runs there that near to it), of one far away a pixel there.
    func thin(_ line: inout Line) {
        if isWhole { line.thin(flat: 0.05, high: 0.03) } else
        { line.thin(
            flat: 0.3,
            high: 0.05
        ) }
    }

    /// - Parameters:
    ///   - width: metres of what runs on it, `margins`: beyond that to its edges
    ///   - painted: metres wide what runs there is where it goes on on the land; 0: as here
    ///   - under: what it is like from below; nil: it lies on a body
    ///   - isDense: its line has the points it needs, for more than the deck
    mutating func deck(
        _ rest: Rest,
        _ goesOn: BridgeFile.Ends,
        tone: UInt8,
        width: Double,
        margins: SIMD2<Double>,
        painted: Double,
        under: Stand?,
        thick: Double,
        sink: Double,
        ends: [BridgeJoints.End?] = [nil, nil],
        isClosed: Bool = true,
        isDense: Bool = false
    ) -> Drawn {
        var line = rest.line, ends = ends, out = Drawn(line: line)
        guard line.points.count > 1 else { return out }
        let half = width / 2 + (margins.x + margins.y) / 2, isWider = painted > width + 0.1, isPainted = painted > 0
        // (up to where it opens into another one; and as wide as the next one where that goes on; some centimetres into it, or the land would shine through in single points)
        let into = 0.04
        for (e, end) in ends.enumerated() { switch end {
        case .mouth(let m): if !line.cut(m.from - into, atEnd: e == 1) { ends[e] = nil }
        case .on(let at, let out, _, _, _, _):
            let end = e == 0 ? line.points.first! : line.points.last!
            guard line.cut(simd_dot(SIMD2(end.x - at.x, end.y - at.y), out), atEnd: e == 1)
            else { ends[e] = nil; continue }
            line.move(at + SIMD3(out.x * into, out.y * into, sink), atEnd: e == 1)
        case nil: break
        } }
        if !isDense { thin(&line) }
        fit(&line, rest, painted: painted, width: width)
        // (a pavement beside the road gets wider or narrower there by itself: the road goes on as it is)
        var rims: [(to: SIMD2<Double>, from: Double)?] = [nil, nil]
        for (e, end) in ends.enumerated() {
            let sides: SIMD2<Double>, rim: SIMD2<Double>, over: Double
            switch end {
            case .mouth: (sides, rim, over) = (SIMD2(half, half), SIMD2(half, half) - width / 2, 6)
            case .on(_, _, let s, let r, _, let o): (sides, rim, over) = (s, r, o)
            case nil: continue
            }
            let from = min(over, line.length / 2)
            if simd_length(rim - margins) >
                0.05 { line.add([e == 1 ? line.length - from : from]); rims[e] = (rim, from) }
            line.widen(sides, over: over, atEnd: e == 1)
        }
        if let under, under.isDeep { line.add(under.places(in: line.length, parts: isWhole ? 10 : 4)) }
        for i in line.points.indices { line.points[i].z -= sink }
        let n = line.points.count, whole = line.length, first = corners.count
        // Across: from edge to edge, its top a little further in than its sides, for the light goes round the edge; then what it is like from below.
        // (from afar there is nothing to see of all that but its top and its two sides, and of what lies on a body its top)
        let isBeam = under?.isDeep == true, shape: Shape
        if !isWhole { shape = under == nil ? .sheet : .strip } else if under == nil { shape = .strip }
        else if isBeam { shape = .box } else { shape = width > 3 ? .slab : .board }
        let rows = shape.rows
        for i in 0 ..< n {
            let p = line.points[i], (d, bent) = bend(line, i, ends)
            // (as wide in a bend as before it)
            let off = SIMD2(d.y, -d.x) * bent, side = SIMD3(d.y, -d.x, 0), high = clear(p)
            let left = line.sides[i].x, right = line.sides[i].y, round = min(0.3, (left + right) / 6)
            // What is painted along its edge stays there also where one side gets wider: it is as far from the middle of both sides.
            // (a line beside the carriageway would be another one next to that one's: it falls out)
            let open = rest.open(line.along[i], whole), bare = rest.open(line.along[i], whole, isLine: true)
            var rim = margins
            for e in 0 ..< 2 { if let r = rims[e] { rim += (r.to - margins) * max(
                0,
                1 - (e == 0 ? line.along[i] : whole - line.along[i]) / r.from
            ) } }
            let ways = SIMD2(left - (bare < 0 ? -1 : rim.x), right - (bare > 0 ? -1 : rim.y)),
                middle = (ways.x - ways.y) / 2
            var paint = max(0.1, (ways.x + ways.y) / 2)
            if isPainted, !isWider {
                for e in 0 ..< 2 where rest.lands[e] {
                    let s = (e == 0 ? line.along[i] : whole - line.along[i]) / min(Self.widens, whole / 3)
                    if s < 1 { paint += (min(paint, painted / 2) - paint) * (1 - s * s * (3 - 2 * s)) }
                }
            }
            func add(_ x: Double, _ down: Double, _ n: SIMD3<Double>) {
                corners.append(Corner(
                    p: SIMD3(p.x + off.x * x, p.y + off.y * x, p.z - down),
                    n: n,
                    tone: tone,
                    beside: x + middle,
                    edge: paint,
                    high: high - down
                ))
            }
            let up = SIMD3(0.0, 0, 1)
            switch shape {
            case .sheet, .strip, .box:
                add(-left, 0, up)
                add(right, 0, up)
            case .board, .slab:
                add(-left, 0, open < 0 ? up : simd_normalize(up - side))
                add(-left + round, 0, up)
                add(right - round, 0, up)
                add(right, 0, open > 0 ? up : simd_normalize(up + side))
            }
            // (nor is there a step down to it)
            func edge(_ deep: Double, _ sign: Int) -> Double {
                open == sign ? 0 : deep
            }
            /// How deep its beam is. (A lane's gets less deep as it gets narrower.)
            func beam() -> Double {
                let full = under!.depth(line.along[i], whole); return open == 0 ? full : min(
                    full,
                    0.7 + (left + right) * 0.6
                )
            }
            switch shape {
            case .sheet: break
            case .strip where isBeam:
                let deep = beam(), m = (right - left) / 2, foot = (left + right) * 0.23
                add(m + foot, edge(deep, 1), simd_normalize(side - up * 0.35))
                add(m - foot, edge(deep, -1), simd_normalize(-side - up * 0.35))
            case .strip, .board:
                add(right, edge(thick, 1), simd_normalize(side - up * 0.35))
                add(-left, edge(thick, -1), simd_normalize(-side - up * 0.35))
            case .slab:
                let inner = min(1, (left + right) / 6)
                add(right, edge(thick * 0.6, 1), simd_normalize(side - up * 0.35))
                add(right - inner, thick, -up)
                add(-left + inner, thick, -up)
                add(-left, edge(thick * 0.6, -1), simd_normalize(-side - up * 0.35))
            case .box:
                // The edge of a plate that reaches out over the beam; each face has its own tone.
                let deep = beam(), wide = (left + right) / 2, m = (right - left) / 2, web = wide * 0.56,
                    foot = wide * 0.46
                for s in [1.0, -1] {
                    let e = s > 0 ? right : -left, o = side * s, rim = edge(0.4, s > 0 ? 1 : -1)
                    add(e, 0, simd_normalize(o - up * 0.2))
                    add(e, rim, simd_normalize(o - up * 0.2))
                    add(e, rim, -up)
                    add(m + web * s, 0.65, -up)
                    add(m + web * s, 0.65, simd_normalize(o - up * 0.15))
                    add(m + foot * s, deep, simd_normalize(o - up * 0.15))
                    add(m + foot * s, deep, -up)
                }
            }
            out.left.append(Edge(p: SIMD3(p.x - off.x * left, p.y - off.y * left, p.z), out: -SIMD2(d.y, -d.x)))
            out.right.append(Edge(p: SIMD3(p.x + off.x * right, p.y + off.y * right, p.z), out: SIMD2(d.y, -d.x)))
        }
        for i in 0 ..< n - 1 { for (a, b) in shape.faces { quad(
            first + i * rows + a,
            first + i * rows + b,
            first + (i + 1) * rows + a,
            first + (i + 1) * rows + b
        ) } }
        // (one that lies on others has no underside)
        for e in 0 ..< 2 {
            guard case .mouth(let m)? = ends[e] else { continue }
            mouth(m, tone: tone, width: width, half: half, thick: thick, under: under != nil)
            out.mouths[e] = true
            func edge(_ l: [SIMD3<Double>], _ sign: Double) -> [Edge] {
                l.indices.dropFirst().compactMap { k in let d = l[k] - l[k - 1], v = simd_length(SIMD2(
                    d.x,
                    d.y
                )); return v > 0.05 ? Edge(p: l[k], out: SIMD2(d.y, -d.x) / v * sign) : nil }
            }
            // (its left is this one's right where it leads out at the first end)
            if e ==
                0
            {
                out.left = edge(m.right, 1).reversed() + out.left; out.right = edge(m.left, -1).reversed() + out.right
            } else { out.left += edge(
                m.left,
                -1
            ); out.right += edge(m.right, 1) }
        }
        out.line = line
        // The beam is closed where another deck goes on, for that may have none.
        if shape == .box { for e in 0 ..< 2 where e == 0 ? goesOn.first : goesOn.last {
            let k = first + (e == 0 ? 0 : (n - 1) * rows), at = line.at(e == 0 ? 0 : whole), off = SIMD3(
                at.d.x,
                at.d.y,
                0
            ) * (e == 0 ? -1 : 1)
            let c = [6, 13, 7, 14].map { corners[k + $0] }
            face(
                c[0].p,
                c[1].p,
                c[2].p,
                c[3].p,
                off,
                high: (Double(c[0].high), Double(c[1].high), Double(c[2].high), Double(c[3].high))
            )
        } }
        // Where nothing goes on it ends in a wall, down into the land also where that falls away beside it.
        for e in 0 ..< 2 where isClosed && !(e == 0 ? goesOn.first : goesOn.last) && (isWhole || !rest.lands[e]) {
            let at = line.at(e == 0 ? 0 : whole), n = SIMD3(at.d.x, at.d.y, 0) * (e == 0 ? -1 : 1), side = SIMD3(
                at.d.y,
                -at.d.x,
                0
            )
            let high = [-at.sides.x, 0, at.sides.y].map { clear(at.p + side * $0) }.max()!, deep = under != nil ? max(
                thick * 0.6,
                high + 1.5
            ) : 0.2
            let l = at.p - side * at.sides.x, r = at.p + side * at.sides.y, down = SIMD3(0, 0, deep)
            face(l, r, l - down, r - down, n, high: (high, high, high - deep, high - deep))
        }
        return out
    }

    /// Metres a slab's own top is drawn below the survey's height, for what runs on it lies on that.
    static let lower = 0.25
    /// The pavements beside a deck's road go on on a slab, whose top is lower than the road: they come down to that within some metres. Else one would see in under the deck's end from there, as a dark line across the pavement.
    /// - Parameters:
    ///   - slab: its line, as high as its top is drawn
    ///   - way: which way the road goes on on that
    mutating func pavements(_ end: BridgeJoints.End?, _ e: Int, onto slab: Line, _ way: SIMD2<Double>) {
        guard case .on(let at, let out, let sides, let rims, let bent, _)? = end else { return }
        let d = e == 0 ? -out : out, right = SIMD2(d.y, -d.x) * bent, p = SIMD2(at.x, at.y),
            last = slab.points.count - 1
        /// The slab's top at a place, and how many metres that is inside its edge; nil: before its first end or behind its last one.
        func top(_ q: SIMD2<Double>) -> (z: Double, deep: Double)? {
            var best: (z: Double, deep: Double)?, least = Double.infinity
            for k in 1 ... last {
                let a = slab.points[k - 1], v = slab.points[k] - a, f = SIMD2(v.x, v.y),
                    l = slab.along[k] - slab.along[k - 1], u = q - SIMD2(
                        a.x,
                        a.y
                    ), s = simd_dot(u, f) / l, t = min(1, max(0, s / l)), away = simd_length(u - f * t)
                guard away < least else { continue }
                least = away
                if k == 1 && s < -0.05 || k == last && s > l + 0.05 { best = nil; continue }
                let x = (u.x * f.y - u.y * f.x) / l, w = slab.sides[k - 1] + (slab.sides[k] - slab.sides[k - 1]) * t
                best = (z: a.z + v.z * t, deep: x > 0 ? w.y - x : w.x + x)
            }
            return best
        }
        for (sign, side, rim) in [(-1.0, sides.x, rims.x), (1, sides.y, rims.y)] where rim > 0.1 {
            // (from a little inside the road's edge, which is over it)
            let outer = p + right * sign * side, inner = p + right * sign * (side - rim - 0.1)
            // (one that climbs is as high as the joint a little further on: what counts is how low it is there)
            if let here = top(inner + way * 0.06), at.z - here.z < 0.08 { continue }
            // (it may begin a little further on)
            for long in [1.5, 2.5, 3.5] {
                var far = outer + way * long
                let near = inner + way * long
                guard let i = top(near), i.deep > 0, let o = top(far), o.deep > -rim else { continue }
                far += Line.way(near - far) * max(0, -o.deep)
                guard abs(at.z - o.z) < 1 else { break }
                // (it ends under the slab's top, by more than that may be off: thinned by 3 cm, and rounded by half of the mesh's step)
                let a = [SIMD3(outer.x, outer.y, at.z), SIMD3(far.x, far.y, o.z - 0.1)], b = [
                    SIMD3(inner.x, inner.y, at.z),
                    SIMD3(near.x, near.y, i.z - 0.1)
                ], isLeft = (sign < 0) == (e == 1), (l, r) = isLeft ? (a, b) : (b, a)
                face(l[0], r[0], l[1], r[1], SIMD3(0, 0, 1), high: (2, 2, 2, 2))
                break
            }
        }
    }

    /// Which way a line runs at one of its points, and how many times as long a cut across it is there as it is wide.
    private func bend(_ line: Line, _ i: Int, _ ends: [BridgeJoints.End?]) -> (d: SIMD2<Double>, bent: Double) {
        let n = line.points.count
        // (cut as the one that goes on there is)
        if i == 0 || i == n - 1, case .on(_, let out, _, _, let far, _)? = ends[i == 0 ? 0 : 1] { return (
            i == 0 ? -out : out,
            far
        ) }
        // (its mouth begins as the survey's line runs there: in a bend this one, with fewer points, runs a little otherwise, and one would see between them)
        if i == 0 || i == n - 1, case .mouth(let m)? = ends[i == 0 ? 0 : 1], let l = m.left.first,
           let r = m.right.first
        {
            let across = Line.way(SIMD2(r.x - l.x, r.y - l.y)), out = SIMD2(-across.y, across.x)
            return (i == 0 ? -out : out, 1)
        }
        let p = line.points[i], a = line.points[max(0, i - 1)], b = line.points[min(n - 1, i + 1)]
        if i == 0 { return (Line.way(SIMD2(b.x - p.x, b.y - p.y)), 1) }
        let da = Line.way(SIMD2(p.x - a.x, p.y - a.y))
        if i == n - 1 { return (da, 1) }
        let db = Line.way(SIMD2(b.x - p.x, b.y - p.y)), d = simd_length(da + db) > 0.2 ? simd_normalize(da + db) : db
        return (d, min(1.5, 1 / max(0.3, simd_dot(d, db))))
    }

    /// What there is of a cross-section, and which two of its corners a face goes between.
    private enum Shape {
        case sheet, strip, board, slab, box
        var rows: Int { switch self { case .sheet: 2; case .strip: 4; case .board: 6; case .slab: 8; case .box: 16 } }
        var faces: [(Int, Int)] {
            switch self {
            case .sheet: [(0, 1)]
            case .strip: [(3, 0), (0, 1), (1, 2)]
            case .board: [(5, 0), (0, 1), (1, 2), (2, 3), (3, 4), (4, 5)]
            case .slab: [(7, 0), (0, 1), (1, 2), (2, 3), (3, 4), (4, 5), (5, 6), (6, 7)]
            case .box: [(0, 1), (2, 3), (4, 5), (6, 7), (9, 10), (11, 12), (13, 14), (8, 15)]
            }
        }
    }

    /// The last part of a deck, where it opens into another one: its edges are led round, and it goes in over that one's edge.
    private mutating func mouth(
        _ m: BridgeJoints.Mouth,
        tone: UInt8,
        width: Double,
        half: Double,
        thick: Double,
        under: Bool
    ) {
        let n = m.left.count, first = corners.count, inner = 0.9, up = SIMD3(0.0, 0.0, 1.0)
        guard isWhole else { return mouth(m, fromAfar: tone, edge: width / 2, thick: thick) }
        // (one side may stand still where the other still goes on straight)
        func way(_ l: [SIMD3<Double>], _ k: Int) -> SIMD2<Double> {
            func flat(_ i: Int) -> SIMD2<Double> {
                SIMD2(l[i].x, l[i].y)
            }
            let a = (0 ..< k).last { simd_distance(flat($0), flat(k)) > 0.02 } ?? k,
                b = (k ..< n).first { simd_distance(
                    flat($0),
                    flat(k)
                ) > 0.02 } ?? k, d = flat(b) - flat(a)
            return simd_length(d) > 0.001 ? simd_normalize(d) : SIMD2(1, 0)
        }
        // (four more for the two lines along a road between wide rims: each lies in a strip that stays as wide as it is)
        let rows = m.road == nil ? 10 : 14
        for k in 0 ..< n {
            let l = m.left[k], r = m.right[k]
            // (it begins as the deck before it ends, or one would see between them)
            let across = Line.way(SIMD2(r.x - l.x, r.y - l.y)), straight = SIMD2(-across.y, across.x),
                dl = k == 0 ? straight : way(
                    m.left,
                    k
                ), dr = k == 0 ? straight : way(m.right, k)
            let left = SIMD3(-dl.y, dl.x, 0), right = SIMD3(dr.y, -dr.x, 0), round = min(0.3, half / 3), hl = clear(l),
                hr = clear(r)
            func add(_ p: SIMD3<Double>, _ x: Double, _ down: Double, _ n: SIMD3<Double>, _ high: Double) {
                corners.append(Corner(
                    p: p - SIMD3(0, 0, down),
                    n: n,
                    tone: tone,
                    beside: x,
                    edge: width / 2,
                    high: high - down
                ))
            }
            let deep = under ? thick * 0.6 : thick
            add(l - left, -half + 1, thick, -up, hl)
            add(l, -half, deep, simd_normalize(left - up * 0.35), hl)
            add(l, -half, 0, simd_normalize(left + up), hl)
            add(l - left * round, -half + round, 0, up, hl)
            add(
                l - left * (m.road == nil ? inner : round * 1.5),
                -half + (m.road == nil ? inner : round * 1.5),
                0,
                up,
                hl
            )
            if let road = m.road {
                let a = road.left[k], b = road.right[k], x = width / 2 + BridgeJoints.kerb,
                    da = k == 0 ? straight : way(
                        road.left,
                        k
                    ), db = k == 0 ? straight : way(road.right, k)
                add(a, -x, 0, up, hl)
                add(a - SIMD3(-da.y, da.x, 0) * inner, -x + inner, 0, up, hl)
                add(b - SIMD3(db.y, -db.x, 0) * inner, x - inner, 0, up, hr)
                add(b, x, 0, up, hr)
            }
            add(
                r - right * (m.road == nil ? inner : round * 1.5),
                half - (m.road == nil ? inner : round * 1.5),
                0,
                up,
                hr
            )
            add(r - right * round, half - round, 0, up, hr)
            add(r, half, 0, simd_normalize(right + up), hr)
            add(r, half, deep, simd_normalize(right - up * 0.35), hr)
            add(r - right, half - 1, thick, -up, hr)
        }
        for k in 0 ..< n - 1 { for c in 0 ..< (under ? rows : rows - 1) where under || c > 0 { quad(
            first + k * rows + c,
            first + k * rows + (c + 1) % rows,
            first + (k + 1) * rows + c,
            first + (k + 1) * rows + (c + 1) % rows
        ) } }
        // (over the other one's edge, and what is painted along that)
        let last = corners.count, steps = m.lip.count - 1
        for k in 0 ... steps {
            for q in [m.edge[k], m.lip[k]] { corners.append(Corner(
                p: q,
                n: up,
                tone: tone,
                edge: width / 2,
                high: clear(q)
            )) }
        }
        for k in 0 ..< steps { quad(last + k * 2, last + k * 2 + 1, last + k * 2 + 2, last + k * 2 + 3) }
        // (and what lies between its own last edge and that one's, where that bends away from it)
        guard let gap = m.gap else { return }
        let more = corners.count
        for k in 0 ... steps { for q in [gap[k], m.edge[k]] { corners.append(Corner(
            p: q,
            n: up,
            tone: tone,
            edge: width / 2,
            high: clear(q)
        )) } }
        for k in 0 ..< steps { quad(more + k * 2, more + k * 2 + 1, more + k * 2 + 2, more + k * 2 + 3) }
    }
    /// The same from afar: every other piece of it, its top and its two sides.
    private mutating func mouth(_ m: BridgeJoints.Mouth, fromAfar tone: UInt8, edge: Double, thick: Double) {
        let n = m.left.count, first = corners.count, up = SIMD3(0.0, 0.0, 1.0), down = up * thick,
            rows = (0 ..< n).filter { $0 == n - 1 || $0 % 2 == 0 }
        for k in rows {
            let l = m.left[k], r = m.right[k], across = Line.way(SIMD2(r.x - l.x, r.y - l.y)), side = SIMD3(
                across.x,
                across.y,
                0
            ), hl = clear(l), hr = clear(r)
            corners.append(Corner(p: l, n: up, tone: tone, edge: edge, high: hl))
            corners.append(Corner(p: r, n: up, tone: tone, edge: edge, high: hr))
            corners.append(Corner(p: r - down, n: side, tone: tone, edge: edge, high: hr - thick))
            corners.append(Corner(p: l - down, n: -side, tone: tone, edge: edge, high: hl - thick))
        }
        for k in 0 ..< rows.count - 1 { for (a, b) in Shape.strip.faces { quad(
            first + k * 4 + a,
            first + k * 4 + b,
            first + k * 4 + 4 + a,
            first + k * 4 + 4 + b
        ) } }
        guard let gap = m.gap else { return }
        let last = corners.count
        for k in gap.indices { for q in [gap[k], m.lip[k]] { corners.append(Corner(
            p: q,
            n: up,
            tone: tone,
            edge: edge,
            high: clear(q)
        )) } }
        for k in 0 ..< gap.count - 1 { quad(last + k * 2, last + k * 2 + 1, last + k * 2 + 2, last + k * 2 + 3) }
    }
}
