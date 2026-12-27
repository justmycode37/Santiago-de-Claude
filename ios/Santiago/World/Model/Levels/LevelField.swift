import Foundation
import simd

/// A grid over a station that says of each place how far inside an outline it lies, metres (below 0: outside). What is left out of the world while a level is looked at is where it is above 0,
/// and as a picture (`bytes`) it is what the shaders ask: read between its points it has edges far finer than its cells.
nonisolated struct LevelField: Sendable {
    /// The middle of the first cell, and how far one is from the next; metres.
    let low: SIMD2<Double>, cell: Double
    let width: Int, height: Int
    private(set) var metres: [Float]

    /// How many metres on either side of the edge the picture tells apart.
    static let reach: Float = 6

    init(low: SIMD2<Double>, high: SIMD2<Double>, cell: Double) {
        (self.low, self.cell) = (low, cell)
        width = max(2, Int(((high.x - low.x) / cell).rounded(.up)) + 1)
        height = max(2, Int(((high.y - low.y) / cell).rounded(.up)) + 1)
        metres = Array(repeating: -Self.reach, count: width * height)
    }

    /// From its first cell's outer corner to its last one's.
    var size: SIMD2<Double> { SIMD2(Double(width), Double(height)) * cell }
    var corner: SIMD2<Double> { low - cell / 2 }
    func place(_ i: Int, _ j: Int) -> SIMD2<Double> { low + SIMD2(Double(i), Double(j)) * cell }

    /// Between the cells as the graphics chip reads it.
    func at(_ p: SIMD2<Double>) -> Float {
        let q = (p - low) / cell, x = min(max(q.x, 0), Double(width - 1)), y = min(max(q.y, 0), Double(height - 1))
        let i = min(width - 2, Int(x)), j = min(height - 2, Int(y)), f = Float(x - Double(i)), g = Float(y - Double(j)), k = j * width + i
        return (metres[k] * (1 - f) + metres[k + 1] * f) * (1 - g) + (metres[k + width] * (1 - f) + metres[k + width + 1] * f) * g
    }
    /// - Returns: false also beside the grid
    func contains(_ p: SIMD2<Double>) -> Bool {
        let q = p - corner
        return q.x >= 0 && q.y >= 0 && q.x < size.x && q.y < size.y && at(p) > 0
    }

    /// One byte a cell, 128 at the edge.
    var bytes: [UInt8] { metres.map { UInt8(min(255, max(0, ($0 / Self.reach * 127 + 128).rounded()))) } }

    // MARK: Made

    /// All that lies within `close` metres of several of the shapes counts as between them, and the whole then reaches `margin` metres beyond them: corridors side by side become one place to look into, not trenches.
    static func round(_ shapes: [[SIMD2<Double>]], ways: [(line: [SIMD2<Double>], half: Double)] = [], close: Double, margin: Double, low: SIMD2<Double>, high: SIMD2<Double>, cell: Double) -> LevelField {
        var f = LevelField(low: low, high: high, cell: cell)
        var isIn = [Bool](repeating: false, count: f.metres.count)
        for s in shapes { f.fill(s, &isIn) }
        for w in ways { for (a, b) in zip(w.line, w.line.dropFirst()) { f.fill(from: a, to: b, half: w.half, &isIn) } }
        let far = f.away(from: isIn), wide = Float(max(close, margin)), back = wide - Float(margin)
        let isNear = far.map { $0 > wide }
        let deep = f.away(from: isNear)
        for i in f.metres.indices { f.metres[i] = deep[i] > back ? deep[i] - back : back == 0 ? wide - far[i] : deep[i] - back }
        return f
    }

    /// The same with straight edges: what lies within `close` metres of each other gets one outline without a bay, `margin` metres round it. One looks at a floor as at a model that somebody has cut out, not into a pond.
    static func outline(_ shapes: [[SIMD2<Double>]], ways: [(line: [SIMD2<Double>], half: Double)] = [], close: Double, margin: Double, low: SIMD2<Double>, high: SIMD2<Double>, cell: Double) -> LevelField {
        let f = round(shapes, ways: ways, close: close, margin: 0, low: low, high: high, cell: cell)
        var isIn = f.metres.map { $0 > 0 }, hulls: [[SIMD2<Double>]] = []
        // (two outlines that touch become one, until none do)
        for _ in 0..<6 {
            let new = f.groups(isIn).map(hull).filter { $0.count > 2 }
            let isSame = new.count == hulls.count
            hulls = new
            if isSame { break }
            for h in hulls { f.fill(h, &isIn) }
        }
        return exact(hulls, ways: [], grown: margin, like: f)
    }

    /// The cells of each thing that hangs together, those at its edge.
    private func groups(_ isIn: [Bool]) -> [[SIMD2<Double>]] {
        var seen = [Bool](repeating: false, count: isIn.count), out: [[SIMD2<Double>]] = [], next: [Int] = []
        for first in isIn.indices where isIn[first] && !seen[first] {
            var edge: [SIMD2<Double>] = []
            seen[first] = true
            next = [first]
            while let k = next.popLast() {
                let i = k % width, j = k / width
                var isEdge = i == 0 || j == 0 || i == width - 1 || j == height - 1
                for (di, dj) in [(-1, 0), (1, 0), (0, -1), (0, 1)] where i + di >= 0 && i + di < width && j + dj >= 0 && j + dj < height {
                    let n = k + dj * width + di
                    if !isIn[n] { isEdge = true } else if !seen[n] { seen[n] = true; next.append(n) }
                }
                if isEdge { edge.append(place(i, j)) }
            }
            out.append(edge)
        }
        return out
    }

    /// The line one would stretch round some places, against the clock.
    static func hull(_ some: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let p = some.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        guard p.count > 2 else { return p }
        func half(_ points: some Sequence<SIMD2<Double>>) -> [SIMD2<Double>] {
            var h: [SIMD2<Double>] = []
            for q in points {
                while h.count > 1, case let a = h[h.count - 1] - h[h.count - 2], case let b = q - h[h.count - 1], a.x * b.y - a.y * b.x <= 1e-9 { h.removeLast() }
                h.append(q)
            }
            return h.dropLast()
        }
        return half(p) + half(p.reversed())
    }

    /// Shapes as they are: near their edges each place is measured, not counted in cells. `grown`: metres wider than they are.
    static func exact(_ shapes: [[SIMD2<Double>]], ways: [(line: [SIMD2<Double>], half: Double)], grown: Double, like o: LevelField) -> LevelField {
        var f = o
        let room = Double(reach) + max(0, grown) + o.cell
        f.metres = Array(repeating: -reach, count: o.metres.count)
        /// The places within `room` of a line, and how far they are from it.
        func near(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ each: (Int, Double) -> Void) {
            let p = (simd_min(a, b) - room - o.low) / o.cell, q = (simd_max(a, b) + room - o.low) / o.cell
            let i0 = max(0, Int(p.x.rounded(.up))), i1 = min(o.width - 1, Int(q.x)), j0 = max(0, Int(p.y.rounded(.up))), j1 = min(o.height - 1, Int(q.y))
            guard i0 <= i1, j0 <= j1 else { return }
            let d = b - a, l = simd_length_squared(d)
            for j in j0...j1 { for i in i0...i1 {
                let v = o.place(i, j) - a, t = l > 0 ? min(1, max(0, simd_dot(v, d) / l)) : 0, away = simd_length(v - d * t)
                if away < room { each(j * o.width + i, away) }
            } }
        }
        var away = [Float](repeating: .infinity, count: o.metres.count), touched: [Int] = [], isIn = [Bool](repeating: false, count: o.metres.count)
        for s in shapes where s.count > 2 {
            var inside: [ClosedRange<Int>] = []
            o.rows(of: s) { inside.append($0); for k in $0 { isIn[k] = true } }
            for k in s.indices { near(s[k], s[(k + 1) % s.count]) { n, d in if away[n] == .infinity { touched.append(n) }; away[n] = min(away[n], Float(d)) } }
            for r in inside { for n in r { f.metres[n] = max(f.metres[n], away[n] == .infinity ? reach * 2 : away[n] + Float(grown)) } }
            for n in touched { if !isIn[n] { f.metres[n] = max(f.metres[n], Float(grown) - away[n]) }; away[n] = .infinity }
            touched.removeAll(keepingCapacity: true)
            for r in inside { for n in r { isIn[n] = false } }
        }
        for w in ways { for (a, b) in zip(w.line, w.line.dropFirst()) { near(a, b) { n, d in f.metres[n] = max(f.metres[n], Float(w.half + grown - d)) } } }
        return f
    }

    private func fill(_ ring: [SIMD2<Double>], _ isIn: inout [Bool]) { rows(of: ring) { for k in $0 { isIn[k] = true } } }
    /// The cells in a ring, a piece of a row at a time.
    private func rows(of ring: [SIMD2<Double>], _ each: (ClosedRange<Int>) -> Void) {
        guard ring.count > 2 else { return }
        var cuts: [Double] = []
        let y0 = ring.reduce(.infinity) { min($0, $1.y) }, y1 = ring.reduce(-.infinity) { max($0, $1.y) }
        let j0 = max(0, Int(((y0 - low.y) / cell).rounded(.up))), j1 = min(height - 1, Int(((y1 - low.y) / cell).rounded(.down)))
        guard j0 <= j1 else { return }
        for j in j0...j1 {
            let y = low.y + Double(j) * cell
            cuts.removeAll(keepingCapacity: true)
            for k in ring.indices {
                let a = ring[k], b = ring[(k + 1) % ring.count]
                if (a.y > y) != (b.y > y) { cuts.append(a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x)) }
            }
            cuts.sort()
            for k in stride(from: 0, to: cuts.count - 1, by: 2) {
                let i0 = max(0, Int(((cuts[k] - low.x) / cell).rounded(.up))), i1 = min(width - 1, Int(((cuts[k + 1] - low.x) / cell).rounded(.down)))
                if i0 <= i1 { each(j * width + i0...j * width + i1) }
            }
        }
    }

    private func fill(from a: SIMD2<Double>, to b: SIMD2<Double>, half: Double, _ isIn: inout [Bool]) {
        let p = (simd_min(a, b) - half - low) / cell, q = (simd_max(a, b) + half - low) / cell
        let i0 = max(0, Int(p.x)), i1 = min(width - 1, Int(q.x) + 1), j0 = max(0, Int(p.y)), j1 = min(height - 1, Int(q.y) + 1)
        guard i0 <= i1, j0 <= j1 else { return }
        for j in j0...j1 { for i in i0...i1 where Self.distance(place(i, j), a, b) < half { isIn[j * width + i] = true } }
    }

    /// From a place to the nearest point of a line.
    private static func distance(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let d = b - a, l = simd_length_squared(d)
        return simd_distance(p, l > 0 ? a + d * min(1, max(0, simd_dot(p - a, d) / l)) : a)
    }

    /// Metres to the nearest cell that is one of these: exact, a row at a time and then a column at a time (Felzenszwalb and Huttenlocher).
    private func away(from isOne: [Bool]) -> [Float] {
        let none: Float = 1e12, n = max(width, height)
        var d = isOne.map { $0 ? 0 : none }, line = [Float](repeating: 0, count: n), out = line, foot = [Int](repeating: 0, count: n), edge = [Float](repeating: 0, count: n + 1)
        func pass(_ count: Int) {
            var k = 0
            (foot[0], edge[0], edge[1]) = (0, -.infinity, .infinity)
            for q in 1..<count {
                func meet(_ v: Int) -> Float { ((line[q] + Float(q * q)) - (line[v] + Float(v * v))) / Float(2 * (q - v)) }
                var s = meet(foot[k])
                while s <= edge[k], k > 0 { k -= 1; s = meet(foot[k]) }
                if s > edge[k] { k += 1 }
                (foot[k], edge[k], edge[k + 1]) = (q, s, .infinity)
            }
            k = 0
            for q in 0..<count {
                while edge[k + 1] < Float(q) { k += 1 }
                let v = foot[k]
                out[q] = Float((q - v) * (q - v)) + line[v]
            }
        }
        for j in 0..<height {
            for i in 0..<width { line[i] = d[j * width + i] }
            pass(width)
            for i in 0..<width { d[j * width + i] = min(none, out[i]) }
        }
        for i in 0..<width {
            for j in 0..<height { line[j] = d[j * width + i] }
            pass(height)
            for j in 0..<height { d[j * width + i] = min(none, out[j]) }
        }
        return d.map { $0.squareRoot() * Float(cell) }
    }

    // MARK: Its edge

    /// The edge as pieces of some metre, each with the inside on its left, and the way inwards at both of its ends.
    func edge() -> [(a: SIMD2<Double>, b: SIMD2<Double>, na: SIMD2<Float>, nb: SIMD2<Float>)] {
        var out: [(a: SIMD2<Double>, b: SIMD2<Double>, na: SIMD2<Float>, nb: SIMD2<Float>)] = []
        func inwards(_ p: SIMD2<Double>) -> SIMD2<Float> {
            let h = cell, v = SIMD2(at(p + SIMD2(h, 0)) - at(p - SIMD2(h, 0)), at(p + SIMD2(0, h)) - at(p - SIMD2(0, h))), l = simd_length(v)
            return l > 1e-6 ? v / l : SIMD2(1, 0)
        }
        for j in 0..<height - 1 { for i in 0..<width - 1 {
            let k = j * width + i, v = [metres[k], metres[k + 1], metres[k + width + 1], metres[k + width]], isIn = v.map { $0 > 0 }
            if isIn[0] == isIn[1], isIn[1] == isIn[2], isIn[2] == isIn[3] { continue }
            let c = [place(i, j), place(i + 1, j), place(i + 1, j + 1), place(i, j + 1)]
            // (against the clock: where it leaves the inside, and where it comes back into it)
            var leaves: [SIMD2<Double>] = [], enters: [SIMD2<Double>] = []
            for s in 0..<4 {
                let e = (s + 1) % 4
                guard isIn[s] != isIn[e] else { continue }
                let p = c[s] + (c[e] - c[s]) * Double(v[s] / (v[s] - v[e]))
                if isIn[s] { leaves.append(p) } else { enters.append(p) }
            }
            for (a, b) in zip(leaves, enters.count == 2 && isIn[0] ? [enters[1], enters[0]] : enters) where simd_distance(a, b) > 1e-6 { out.append((a, b, inwards(a), inwards(b))) }
        } }
        return out
    }
}
