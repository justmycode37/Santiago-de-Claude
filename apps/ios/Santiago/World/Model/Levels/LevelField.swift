import Foundation
import simd

/// A grid over a station that says of each place how far inside an outline it lies, metres (below 0: outside). What is left out of the world while a level is looked at is where it is above 0,
/// and as a picture (`bytes`) it is what the shaders ask: read between its points it has edges far finer than its cells.
nonisolated struct LevelField: Sendable {
    /// The middle of the first cell, and how far one is from the next; metres.
    let low: SIMD2<Double>, cell: Double
    let width: Int, height: Int
    /// One a cell, 128 at the edge: `reach` metres to either side.
    private(set) var bytes: [UInt8]

    /// How many metres on either side of the edge the picture tells apart.
    static let reach: Float = 6
    /// Metres before a level's rim over which there is less and less of what goes away there, the vehicles.
    static let soft: Float = 2.5

    init(low: SIMD2<Double>, high: SIMD2<Double>, cell: Double) {
        (self.low, self.cell) = (low, cell)
        width = max(2, Int(((high.x - low.x) / cell).rounded(.up)) + 1)
        height = max(2, Int(((high.y - low.y) / cell).rounded(.up)) + 1)
        bytes = Array(repeating: 0, count: width * height)
    }
    private init(like o: LevelField, _ metres: [Float]) {
        self = o
        bytes = metres.map { UInt8(min(255, max(0, ($0 / Self.reach * 127 + 128).rounded()))) }
        // (whatever is asked for, it ends within the grid: its edge is always closed)
        for i in 0 ..< width { (bytes[i], bytes[bytes.count - 1 - i]) = (0, 0) }
        for j in 0 ..< height { (bytes[j * width], bytes[(j + 1) * width - 1]) = (0, 0) }
    }

    /// From its first cell's outer corner to its last one's.
    var size: SIMD2<Double> { SIMD2(Double(width), Double(height)) * cell }
    var corner: SIMD2<Double> { low - cell / 2 }
    func place(_ i: Int, _ j: Int) -> SIMD2<Double> {
        low + SIMD2(Double(i), Double(j)) * cell
    }
    private func metres(_ k: Int) -> Float {
        (Float(bytes[k]) - 128) / 127 * Self.reach
    }

    /// Between the cells as the graphics chip reads it.
    func at(_ p: SIMD2<Double>) -> Float {
        let q = (p - low) / cell, x = min(max(q.x, 0), Double(width - 1)), y = min(max(q.y, 0), Double(height - 1))
        let i = min(width - 2, Int(x)), j = min(height - 2, Int(y)), f = Float(x - Double(i)), g = Float(y - Double(j)),
            k = j * width + i
        return (metres(k) * (1 - f) + metres(k + 1) * f) * (1 - g) +
            (metres(k + width) * (1 - f) + metres(k + width + 1) * f) * g
    }
    /// - Returns: false also beside the grid
    func contains(_ p: SIMD2<Double>) -> Bool {
        let q = p - corner
        return q.x >= 0 && q.y >= 0 && q.x < size.x && q.y < size.y && at(p) > 0
    }

    // MARK: Made

    typealias Ring = [SIMD2<Double>]
    typealias Way = (line: Ring, half: Double)

    /// The place round a floor under the ground: what lies within `close` metres of each other gets one outline with straight edges and without a bay, `margin` metres round it. One looks at a floor as at a model that somebody
    /// has cut out, not into a pond, and corridors side by side are one place, not trenches.
    /// - Parameter least: a thing smaller than this, square metres, gets none beside others (a lift's shaft)
    static func outline(
        _ shapes: [Ring],
        ways: [Way] = [],
        close: Double,
        margin: Double,
        least: Double = 0,
        like f: LevelField
    ) -> LevelField {
        var isIn = [Bool](repeating: false, count: f.bytes.count), hulls: [Ring] = []
        for s in shapes { f.fill([s], &isIn) }
        for w in ways { for (a, b) in zip(w.line, w.line.dropFirst()) { f.fill(from: a, to: b, half: w.half, &isIn) } }
        let far = f.away(from: isIn).map { $0 > Float(close) }
        isIn = f.away(from: far).map { $0 > 0 }
        // (two outlines that touch become one, until none do)
        for _ in 0 ..< 6 {
            let new = f.groups(isIn).map(hull).filter { $0.count > 2 }
            let isSame = new.count == hulls.count
            hulls = new
            if isSame { break }
            for h in hulls { f.fill([h], &isIn) }
        }
        let big = hulls.filter { size($0) >= least }
        return LevelField(
            like: f,
            measured((big.isEmpty ? hulls : big).map { [$0] }, ways: [], grown: margin, soft: 14, like: f)
        )
    }

    /// The place round floors on the street and over it: as they are, and with what they shut in.
    /// - Parameter shut: square metres a yard between them may have to go with them; the land goes on in a larger one
    static func whole(_ shapes: [Ring], ways: [Way], grown: Double, shut: Double, like f: LevelField) -> LevelField {
        var m = measured(shapes.map { [$0] }, ways: ways, grown: grown, like: f)
        for g in f.pieces(m.map { $0 <= 0 })
            where !g.isOpen && Double(g.cells.count) * f.cell * f
            .cell <= shut { for k in g.cells { m[k] = 0.1 - m[k] } }
        return LevelField(like: f, m)
    }

    /// The cells of each thing that hangs together, and whether it reaches the grid's edge.
    private func pieces(_ isIn: [Bool]) -> [(cells: [Int], isOpen: Bool)] {
        var seen = [Bool](repeating: false, count: isIn.count), out: [(cells: [Int], isOpen: Bool)] = []
        for first in isIn.indices where isIn[first] && !seen[first] {
            var cells = [first], isOpen = false, n = 0
            seen[first] = true
            while n < cells.count {
                let k = cells[n], i = k % width, j = k / width
                n += 1
                if i == 0 || j == 0 || i == width - 1 || j == height - 1 { isOpen = true }
                func look(_ m: Int) {
                    if isIn[m], !seen[m] { seen[m] = true; cells.append(m) }
                }
                if i > 0 { look(k - 1) }
                if i < width - 1 { look(k + 1) }
                if j > 0 { look(k - width) }
                if j < height - 1 { look(k + width) }
            }
            out.append((cells, isOpen))
        }
        return out
    }
    /// Those of them at its edge.
    private func groups(_ isIn: [Bool]) -> [Ring] {
        pieces(isIn).map { g in
            g.cells.filter { k in
                let i = k % width, j = k / width
                return i == 0 || j == 0 || i == width - 1 || j == height - 1 || !isIn[k - 1] || !isIn[k + 1] ||
                    !isIn[k - width] || !isIn[k + width]
            }.map { place($0 % width, $0 / width) }
        }
    }

    /// Square metres of a ring.
    private static func size(_ r: Ring)
        -> Double
    {
        abs(r.indices.reduce(0) { $0 + r[$1].x * r[($1 + 1) % r.count].y - r[($1 + 1) % r.count].x * r[$1].y }) / 2
    }

    /// The line one would stretch round some places, against the clock.
    static func hull(_ some: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let p = some.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        guard p.count > 2 else { return p }
        func half(_ points: some Sequence<SIMD2<Double>>) -> [SIMD2<Double>] {
            var h: [SIMD2<Double>] = []
            for q in points {
                while h.count > 1, case let a = h[h.count - 1] - h[h.count - 2], case let b = q - h[h.count - 1],
                      a.x * b.y - a.y * b.x <= 1e-9 { h.removeLast() }
                h.append(q)
            }
            return h.dropLast()
        }
        return half(p) + half(p.reversed())
    }

    /// Shapes as they are, each with its holes: near their edges each place is measured, not counted in cells. `grown`: metres wider than they are.
    static func exact(_ shapes: [[Ring]], ways: [Way] = [], grown: Double,
                      like o: LevelField) -> LevelField
    {
        LevelField(
            like: o,
            measured(shapes, ways: ways, grown: grown, like: o)
        )
    }

    /// Floors and tracks with the stairs to them. What is left of the ground between a stair and the floor beside it, less than two metres wide, goes: it would stand there as a row of teeth.
    static func rooms(_ shapes: [[Ring]], ways: [Way], stairs: [Way], grown: Double, like o: LevelField) -> LevelField {
        var m = measured(shapes, ways: ways + stairs, grown: grown, like: o)
        if !stairs.isEmpty {
            let far = o.away(from: m.map { $0 < -0.9 }), beside = measured([], ways: stairs, grown: 1.6, like: o)
            for k in m.indices where m[k] <= 0 && beside[k] > 0 && far[k] > 2.3 { m[k] = 0.3 }
        }
        return LevelField(like: o, m)
    }
    /// How far each place is from these things, and from the edge of the rooms they stand in.
    static func beside(_ shapes: [[Ring]], ways: [Way], in rooms: LevelField?, like o: LevelField) -> LevelField {
        var m = measured(shapes, ways: ways, grown: 0, like: o)
        for k in m.indices { m[k] = min(-m[k], rooms?.metres(k) ?? .infinity) }
        return LevelField(like: o, m)
    }
    /// - Parameter soft: metres over which two shapes grow together: one goes over into the other in a bow, without a corner and without a crack between them
    private static func measured(_ shapes: [[Ring]], ways: [Way], grown: Double, soft: Double = 0,
                                 like o: LevelField) -> [Float]
    {
        let room = Double(reach) + max(0, grown) + o.cell + soft
        var metres = [Float](repeating: -reach - Float(soft), count: o.bytes.count)
        func join(_ n: Int, _ v: Float) {
            let a = metres[n], h = soft > 0 ? max(0, Float(soft) - abs(a - v)) : 0
            metres[n] = max(a, v) + (soft > 0 ? h * h / Float(4 * soft) : 0)
        }
        /// The places within `room` of a line, and how far they are from it.
        func near(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ each: (Int, Double) -> Void) {
            let p = (simd_min(a, b) - room - o.low) / o.cell, q = (simd_max(a, b) + room - o.low) / o.cell
            let i0 = max(0, Int(p.x.rounded(.up))), i1 = min(o.width - 1, Int(q.x)), j0 = max(0, Int(p.y.rounded(.up))),
                j1 = min(
                    o.height - 1,
                    Int(q.y)
                )
            guard i0 <= i1, j0 <= j1 else { return }
            let d = b - a, l = simd_length_squared(d)
            // (a long slanting line has a box far larger than what is near it: of each row only what lies between two lines beside it)
            let half = abs(d.y) > 0 ? room * l.squareRoot() / abs(d.y) / o.cell : .infinity,
                isCut = half < Double(i1 - i0)
            for j in j0 ... j1 {
                var from = i0, to = i1
                if isCut {
                    let x = (a.x + (o.low.y + Double(j) * o.cell - a.y) * d.x / d.y - o.low.x) / o.cell
                    (from, to) = (max(i0, Int((x - half).rounded(.down))), min(i1, Int((x + half).rounded(.up))))
                }
                guard from <= to else { continue }
                for i in from ... to {
                    let v = o.place(i, j) - a, t = l > 0 ? min(1, max(0, simd_dot(v, d) / l)) : 0,
                        away = simd_length_squared(v - d * t)
                    if away < room * room { each(j * o.width + i, away) }
                }
            }
        }
        var away = [Float](repeating: .infinity, count: metres.count), touched: [Int] = [], isIn = [Bool](
            repeating: false,
            count: metres.count
        )
        for s in shapes {
            var inside: [ClosedRange<Int>] = []
            o.rows(of: s) { inside.append($0); for k in $0 { isIn[k] = true } }
            for r in s { for k in r.indices { near(r[k], r[(k + 1) % r.count]) { n, d in
                if away[n] == .infinity { touched.append(n) }; away[n] = min(
                    away[n],
                    Float(d)
                )
            } } }
            for r in inside { for n in r { join(
                n,
                away[n] == .infinity ? reach * 2 + Float(grown) : away[n].squareRoot() + Float(grown)
            ) } }
            for n in touched { if !isIn[n] { join(n, Float(grown) - away[n].squareRoot()) }; away[n] = .infinity }
            touched.removeAll(keepingCapacity: true)
            for r in inside { for n in r { isIn[n] = false } }
        }
        for w in ways { for (a, b) in zip(w.line, w.line.dropFirst()) { near(a, b) { n, d in metres[n] = max(
            metres[n],
            Float(w.half + grown - d.squareRoot())
        ) } } }
        return metres
    }

    private func fill(_ rings: [Ring], _ isIn: inout [Bool]) {
        rows(of: rings) { for k in $0 { isIn[k] = true } }
    }
    /// The cells in a shape, a piece of a row at a time.
    private func rows(of rings: [Ring], _ each: (ClosedRange<Int>) -> Void) {
        // (each edge once, in the rows it crosses)
        var cuts: [Int: [Double]] = [:]
        for ring in rings where ring.count > 2 {
            for k in ring.indices {
                let a = ring[k], b = ring[(k + 1) % ring.count], (lo, hi) = a.y < b.y ? (a, b) : (b, a)
                let j0 = max(0, Int(((lo.y - low.y) / cell).rounded(.up))), j1 = min(
                    height - 1,
                    Int(((hi.y - low.y) / cell).rounded(.up)) - 1
                )
                guard j0 <= j1 else { continue }
                for j in j0 ...
                    j1
                {
                    cuts[j, default: []]
                        .append(lo.x + (low.y + Double(j) * cell - lo.y) / (hi.y - lo.y) * (hi.x - lo.x))
                }
            }
        }
        for (j, some) in cuts {
            let x = some.sorted()
            for k in stride(from: 0, to: x.count - 1, by: 2) {
                let i0 = max(0, Int(((x[k] - low.x) / cell).rounded(.up))), i1 = min(
                    width - 1,
                    Int(((x[k + 1] - low.x) / cell).rounded(.down))
                )
                if i0 <= i1 { each(j * width + i0 ... j * width + i1) }
            }
        }
    }

    private func fill(from a: SIMD2<Double>, to b: SIMD2<Double>, half: Double, _ isIn: inout [Bool]) {
        let p = (simd_min(a, b) - half - low) / cell, q = (simd_max(a, b) + half - low) / cell
        let i0 = max(0, Int(p.x)), i1 = min(width - 1, Int(q.x) + 1), j0 = max(0, Int(p.y)), j1 = min(
            height - 1,
            Int(q.y) + 1
        )
        guard i0 <= i1, j0 <= j1 else { return }
        for j in j0 ...
            j1 { for i in i0 ... i1 where Self.distance(place(i, j), a, b) < half { isIn[j * width + i] = true } }
    }

    /// From a place to the nearest point of a line.
    private static func distance(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let d = b - a, l = simd_length_squared(d)
        return simd_distance(p, l > 0 ? a + d * min(1, max(0, simd_dot(p - a, d) / l)) : a)
    }

    /// Metres to the nearest cell that is one of these: exact, a row at a time and then a column at a time (Felzenszwalb and Huttenlocher).
    private func away(from isOne: [Bool]) -> [Float] {
        let none: Float = 1e12, n = max(width, height)
        var d = isOne.map { $0 ? 0 : none }, line = [Float](repeating: 0, count: n), out = line, foot = [Int](
            repeating: 0,
            count: n
        ), edge = [Float](repeating: 0, count: n + 1)
        func pass(_ count: Int) {
            var k = 0
            (foot[0], edge[0], edge[1]) = (0, -.infinity, .infinity)
            for q in 1 ..< count {
                func meet(_ v: Int) -> Float {
                    ((line[q] + Float(q * q)) - (line[v] + Float(v * v))) /
                        Float(2 * (q - v))
                }
                var s = meet(foot[k])
                while s <= edge[k], k > 0 { k -= 1; s = meet(foot[k]) }
                if s > edge[k] { k += 1 }
                (foot[k], edge[k], edge[k + 1]) = (q, s, .infinity)
            }
            k = 0
            for q in 0 ..< count {
                while edge[k + 1] < Float(q) { k += 1 }
                let v = foot[k]
                out[q] = Float((q - v) * (q - v)) + line[v]
            }
        }
        for j in 0 ..< height {
            for i in 0 ..< width { line[i] = d[j * width + i] }
            pass(width)
            for i in 0 ..< width { d[j * width + i] = min(none, out[i]) }
        }
        for i in 0 ..< width {
            for j in 0 ..< height { line[j] = d[j * width + i] }
            pass(height)
            for j in 0 ..< height { d[j * width + i] = min(none, out[j]) }
        }
        return d.map { $0.squareRoot() * Float(cell) }
    }

    // MARK: Its edge

    /// The edge as pieces of some metre, each with the inside on its left, and the way inwards at both of its ends.
    func edge() -> [(a: SIMD2<Double>, b: SIMD2<Double>, na: SIMD2<Float>, nb: SIMD2<Float>)] {
        var out: [(a: SIMD2<Double>, b: SIMD2<Double>, na: SIMD2<Float>, nb: SIMD2<Float>)] = []
        func inwards(_ p: SIMD2<Double>) -> SIMD2<Float> {
            let h = cell, v = SIMD2(
                at(p + SIMD2(h, 0)) - at(p - SIMD2(h, 0)),
                at(p + SIMD2(0, h)) - at(p - SIMD2(0, h))
            ), l = simd_length(v)
            return l > 1e-6 ? v / l : SIMD2(1, 0)
        }
        for j in 0 ..< height - 1 { for i in 0 ..< width - 1 {
            let k = j * width + i, b = (
                bytes[k] > 128,
                bytes[k + 1] > 128,
                bytes[k + width + 1] > 128,
                bytes[k + width] > 128
            )
            if b.0 == b.1, b.1 == b.2, b.2 == b.3 { continue }
            let v = [metres(k), metres(k + 1), metres(k + width + 1), metres(k + width)], isIn = v.map { $0 > 0 }
            let c = [place(i, j), place(i + 1, j), place(i + 1, j + 1), place(i, j + 1)]
            // (against the clock: where it leaves the inside, and where it comes back into it)
            var leaves: [SIMD2<Double>] = [], enters: [SIMD2<Double>] = []
            for s in 0 ..< 4 {
                let e = (s + 1) % 4
                guard isIn[s] != isIn[e] else { continue }
                let p = c[s] + (c[e] - c[s]) * Double(v[s] / (v[s] - v[e]))
                if isIn[s] { leaves.append(p) } else { enters.append(p) }
            }
            for (a, b) in zip(leaves, enters.count == 2 && isIn[0] ? [enters[1], enters[0]] : enters)
                where simd_distance(
                    a,
                    b
                ) > 1e-6 { out.append((a, b, inwards(a), inwards(b))) }
        } }
        return out
    }

    /// The same as whole lines, each closed, a point every metre or so, with the way inwards at each: evened over its neighbours, so that a wall along it is one, not many.
    func rings() -> [(points: [SIMD2<Double>], inwards: [SIMD2<Double>])] {
        var next: [SIMD2<Int64>: Int] = [:], out: [(points: [SIMD2<Double>], inwards: [SIMD2<Double>])] = []
        let all = edge()
        // (two pieces meet to a hair's breadth)
        func key(_ p: SIMD2<Double>) -> SIMD2<Int64> {
            SIMD2<Int64>((p * 1000).rounded(.toNearestOrEven))
        }
        for (n, e) in all.enumerated() { next[key(e.a)] = n }
        var isUsed = [Bool](repeating: false, count: all.count)
        for first in all.indices where !isUsed[first] {
            var points: [SIMD2<Double>] = [], inwards: [SIMD2<Double>] = [], n = first
            while !isUsed[n] {
                isUsed[n] = true
                let e = all[n]
                if points.last
                    .map({ simd_distance($0, e.a) > cell * 0.7 }) ??
                    true { points.append(e.a); inwards.append(SIMD2<Double>(e.na)) }
                let k = key(e.b)
                guard let m = next[k] ?? next[k &+ SIMD2(1, 0)] ?? next[k &- SIMD2(1, 0)] ?? next[k &+ SIMD2(0, 1)] ??
                    next[k &- SIMD2(
                        0,
                        1
                    )] else { break }
                n = m
            }
            guard points.count > 5 else { continue }
            let c = points.count, even = inwards.indices.map { i in
                let v = (-2 ... 2).reduce(SIMD2<Double>.zero) { $0 + inwards[(i + $1 + c) % c] }, l = simd_length(v)
                return l > 1e-6 ? v / l : inwards[i]
            }
            out.append((points, even))
        }
        return out
    }
}
