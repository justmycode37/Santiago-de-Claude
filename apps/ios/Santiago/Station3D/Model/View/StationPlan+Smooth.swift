import Foundation

/// The way as a walker takes it: corners rounded, off the walls and edges towards the open floor, through the middle of
/// doorways (station3d-solid.ts `buildSmooth`).
nonisolated extension StationPlan {
    /// A point each half metre of the route: metres along it, place and level, and whether it is walked (not a lift or
    /// stairs, which keep their line).
    struct SmoothWay: Sendable {
        var along: [Double] = [], xy: [XY] = [], level: [Double] = [], walk: [Bool] = []

        func at(_ m: Double) -> XYL? {
            guard let first = along.first, let last = along.last else { return nil }
            func p(_ i: Int) -> XYL {
                XYL(xy[i].x, xy[i].y, level[i])
            }
            if m <= first { return p(0) }
            if m >= last { return p(along.count - 1) }
            var lo = 0, hi = along.count - 1
            while hi - lo > 1 { let mid = (lo + hi) >> 1; if along[mid] <= m { lo = mid } else { hi = mid } }
            let f = (m - along[lo]) / max(1e-6, along[hi] - along[lo]), q = xy[lo] + (xy[hi] - xy[lo]) * f
            return XYL(q.x, q.y, level[lo] + (level[hi] - level[lo]) * f)
        }
    }

    static func isWalk(_ k: StationRouter.StepKind) -> Bool {
        k == .walk || k == .arrive
    }

    private static let everyM = 0.5, windowM = 2.5, openM = 2.8, taperM = 4.0, shiftWindowM = 6.0, shiftMax = 4.0

    func makeSmooth() -> SmoothWay? {
        guard let r = route, !r.same else { return nil }
        var sw = SmoothWay()
        for s in r.steps {
            for k in s.from ..< max(s.from, s.to) {
                let p = r.points[k], q = r.points[k + 1], a0 = r.dists[k], a1 = r.dists[k + 1]
                if a1 - a0 < 1e-3 { continue }
                let n = max(1, Int(((a1 - a0) / Self.everyM).rounded(.up)))
                let joined = sw.along.last.map { abs($0 - a0) < 1e-6 } ?? false && sw.level.last == p.level
                for j in (joined ? 1 : 0) ... n {
                    let f = Double(j) / Double(n)
                    sw.along.append(a0 + (a1 - a0) * f)
                    sw.xy.append(p.xy + (q.xy - p.xy) * f)
                    sw.level.append(p.level + (q.level - p.level) * f)
                    sw.walk.append(Self.isWalk(s.kind))
                }
            }
        }
        let N = sw.along.count
        guard N >= 2 else { return nil }
        if r.isLaid { return sw }
        func same(_ i: Int,
                  _ j: Int) -> Bool
        {
            sw.walk[i] && sw.walk[j] && sw.level[i].rounded() == sw.level[j].rounded()
        }
        func window(_ i: Int, _ w: Double, _ fn: (Int) -> Void) {
            var j = i
            while j >= 0, sw.along[i] - sw.along[j] <= w { fn(j); j -= 1 }
            j = i + 1
            while j < N, sw.along[j] - sw.along[i] <= w { fn(j); j += 1 }
        }

        // corners rounded: the mean of the points nearby, as far as the floor goes on both ways
        var P = sw.xy
        for i in 0 ..< N where sw.walk[i] {
            var w = min(Self.windowM, sw.along[i] - sw.along[0], sw.along[N - 1] - sw.along[i])
            for dir in [-1, 1] {
                var j = i + dir
                while j >= 0, j < N, abs(sw.along[j] - sw.along[i]) <= w {
                    if !same(i, j) { w = min(w, abs(sw.along[j - dir] - sw.along[i])); break }
                    j += dir
                }
            }
            var sum = XY.zero, n = 0.0
            window(i, w + 1e-6) { sum += sw.xy[$0]; n += 1 }
            P[i] = sum / n
        }

        // where each walked run starts and ends, and the doorways in it
        var runA = [Double](repeating: 0, count: N), runB = runA, doors: [Double] = []
        for i in 0 ..< N { runA[i] = i > 0 && same(i - 1, i) ? runA[i - 1] : sw.along[i] }
        for i in (0 ..< N).reversed() { runB[i] = i < N - 1 && same(i, i + 1) ? runB[i + 1] : sw.along[i] }
        for i in 0 ..< (N - 1) where same(i, i + 1) {
            let a = sw.xy[i], b = sw.xy[i + 1], L = Plane.length(a, b)
            if L < 1e-6 { continue }
            let found = obstacles(on: Int(sw.level[i].rounded())).first(from: a, to: b) { s in
                let e = s.b - s.a, l = max(hypot(e.x, e.y), 1e-9)
                return abs((b.x - a.x) * e.y - (b.y - a.y) * e.x) / (L * l) > 0.5 && Plane.crosses(a, b, s.a, s.b)
            }
            if found != nil { doors.append(sw.along[i]) }
        }

        // off the walls, towards the open floor
        var shift = [Double](repeating: 0, count: N), nrm = [XY](repeating: .zero, count: N)
        for i in 0 ..< N where sw.walk[i] && abs(sw.level[i] - sw.level[i].rounded()) <= 0.05 {
            let t = P[min(N - 1, i + 3)] - P[max(0, i - 3)], tl = hypot(t.x, t.y)
            if tl < 0.5 { continue }
            nrm[i] = XY(-t.y, t.x) / tl
            let lv = Int(sw.level[i].rounded()), W = obstacles(on: lv), here = isWalkable(lv, P[i]), room0 = W.distance(
                P[i],
                within: Self.openM
            )
            if room0 >= Self.openM && here { continue }
            var best = here ? room0 : -1
            for step in -16 ... 16 where step != 0 {
                let o = Double(step) * 0.25, q = P[i] + nrm[i] * o
                if !isWalkable(lv, q) || (here && W.isCrossed(from: P[i], to: q)) { continue }
                let room = W.distance(q, within: Self.openM) - 0.04 * abs(o)
                if room > best + 0.05 { best = room; shift[i] = o }
            }
        }
        for i in 0 ..< N where nrm[i] != .zero {
            var sum = 0.0, n = 0.0
            let near = doors
                .reduce(min(sw.along[i] - runA[i], runB[i] - sw.along[i])) { min($0, abs(sw.along[i] - $1)) }
            window(i, Self.shiftWindowM) { if nrm[$0] != .zero { sum += shift[$0]; n += 1 } }
            P[i] += nrm[i] * ((n > 0 ? sum / n : 0) * min(1, max(0, near / Self.taperM)))
        }
        for i in 0 ..< N where sw.walk[i] { P[i] = clearOfWalls(P[i], level: sw.level[i], Self.clearM) }

        // where that leads through a wall the route does not cross, the route's own line again
        for _ in 0 ..< 3 {
            var changed = false
            for i in 0 ..< (N - 1) where same(i, i + 1) {
                let lv = Int(sw.level[i].rounded()), O = obstacles(on: lv)
                func hit(_ a: XY, _ b: XY) -> Bool {
                    wallBetween(a, b, level: Double(lv), whole: true) || O.isCrossed(
                        from: a,
                        to: b
                    )
                }
                if !hit(P[i], P[i + 1]) || hit(sw.xy[i], sw.xy[i + 1]) { continue }
                for j in max(0, i - 4) ... min(N - 1, i + 5) where sw.walk[j] { P[j] = sw.xy[j]; changed = true }
            }
            if !changed { break }
        }
        sw.xy = P
        return sw
    }

    /// The points of a step as drawn: smoothed where it is walked.
    func points(of s: StationRouter.Step) -> [XYL] {
        guard let r = route else { return [] }
        let own = Array(r.points[s.from ... max(s.from, s.to)])
        guard let sw = smooth, Self.isWalk(s.kind), r.dists[s.to] - r.dists[s.from] >= 0.5,
              let a = sw.at(r.dists[s.from]), let b = sw.at(r.dists[s.to]) else { return own }
        let d0 = r.dists[s.from] + 1e-3, d1 = r.dists[s.to] - 1e-3
        return [a] + sw.along.indices.filter { sw.along[$0] > d0 && sw.along[$0] < d1 }.map { XYL(
            sw.xy[$0].x,
            sw.xy[$0].y,
            sw.level[$0]
        ) } + [b]
    }
}
