import Foundation

/// What a way by bike counts with.
nonisolated struct BikePrefs: Hashable, Sendable {
    /// Your speed on the flat.
    var kmh = 16.0
    /// The height you climb in an hour (m).
    var climb = 600.0
    /// The hardest trails it takes (S0…S5).
    var max = 2
    /// Only by bike: no lift down.
    var noLiftDown = false
}

/// The quickest way by bike through one area, along its trails and up its lifts (apps/web/src/extensions/mtb/route.ts).
nonisolated enum BikeRouter {
    static let grades = 0 ... 5
    /// Pushing the bike, m/s.
    static let pushSpeed = 0.9
    /// The steepest climb ridden, by difficulty; steeper is pushed.
    static let steepest = [0.2, 0.15, 0.12, 0.05, 0, 0]
    private static let flat = [1, 0.8, 0.6, 0.4, 0.25, 0.2]
    private static let downhill = [1.8, 1.3, 0.9, 0.55, 0.3, 0.2]
    private static let uphill = [1, 0.85, 0.7, 0.5, 0.5, 0.5]
    private static let maxSpeed = 50 / 3.6
    /// The wait at a lift, with a bike to load (s).
    static let liftWait = 240.0

    private static func pushSeconds(_ m: Double, _ dz: Double, _ climb: Double) -> Double {
        dz > 0 ? hypot(m / pushSpeed, min(dz, 0.4 * m) / (0.6 * climb / 3600)) : m / pushSpeed
    }

    /// The time for m metres of a trail of difficulty d that rises dz metres.
    static func seconds(_ m: Double, rising dz: Double, grade d: Int, kmh: Double, climb: Double) -> Double {
        guard m > 0 else { return 0 }
        let g = max(-0.4, min(0.4, dz / m)), v = kmh / 3.6, c = climb / 3600
        if g <= 0 {
            let a = -g
            let f = a < 0.06 ? flat[d] + (downhill[d] - flat[d]) * a / 0.06 : a <= 0.15 ? downhill[d] : downhill[d] *
                max(
                    0.5,
                    1 - 2.5 * (a - 0.15)
                )
            return m / min(maxSpeed, max(pushSpeed, v * f))
        }
        return g <= steepest[d] ? hypot(m / (v * flat[d] * uphill[d]), g * m / (c * uphill[d])) : pushSeconds(
            m,
            g * m,
            climb
        )
    }

    /// How hard a trail counts: as mapped, else S1 for a path and S0 for the others.
    static func grade(_ t: SportWay) -> Int {
        t.grade ?? (t.kind == "path" ? 1 : 0)
    }

    /// A trail's heights evened out over 100 m (50 m towards its ends): the terrain model's steps are no climbs.
    static func profile(_ t: SportWay) -> [Double] {
        let z = t.heights, n = z.count
        var at = [0.0]
        for i in 1 ..< n { at.append(at[i - 1] + SportGeo.distM(t.path[i - 1], t.path[i])) }
        func piece(_ j: Int, _ lo: Double, _ hi: Double) -> Double {
            let x0 = max(at[j - 1], lo), x1 = min(at[j], hi)
            guard x1 > x0 else { return 0 }
            func height(_ x: Double) -> Double {
                z[j - 1] + (z[j] - z[j - 1]) * (x - at[j - 1]) / (at[j] - at[j - 1])
            }
            return (x1 - x0) * (height(x0) + height(x1)) / 2
        }
        return at.enumerated().map { i, a in
            let r = min(50, a, at[n - 1] - a), lo = a - r, hi = a + r
            guard r > 0 else { return z[i] }
            var s = 0.0, j = i
            while j > 0, at[j] > lo { s += piece(j, lo, hi); j -= 1 }
            j = i + 1
            while j < n, at[j - 1] < hi { s += piece(j, lo, hi); j += 1 }
            return s / (2 * r)
        }
    }

    /// The nearest point of the network within `reachM` of p: on a trail, or a lift's station.
    static func nearest(_ area: SportArea, _ p: SportPoint) -> (metres: Double, point: SportPoint)? {
        var best = SportGeo.nearestWay(area.ways, p, within: SportGeo.reachM + 1e-9).map {
            (metres: $0.at.d, point: SportGeo.point(area.ways[$0.way].path, $0.at.i, $0.at.t))
        }
        for l in area.lifts {
            for q in [l.bottom, l.top] {
                let m = SportGeo.distM(q, p)
                if m <= SportGeo.reachM, m < best?.metres ?? .infinity { best = (m, q) }
            }
        }
        return best
    }

    static func route(_ area: SportArea, from: SportPoint, to: SportPoint,
                      _ prefs: BikePrefs = BikePrefs()) -> SportRoute?
    {
        graph(area, from: from, to: to, prefs).flatMap { search(area, $0, max: prefs.max) }
    }

    /// The quickest way for each difficulty, easiest first, and only those worth it (`SportGraph.options`).
    static func options(
        _ area: SportArea,
        from: SportPoint,
        to: SportPoint,
        kmh: Double,
        climb: Double,
        noLiftDown: Bool = false
    ) -> [SportRoute] {
        guard let g = graph(area, from: from, to: to,
                            BikePrefs(kmh: kmh, climb: climb, max: 5, noLiftDown: noLiftDown)) else { return [] }
        return SportGraph.options([1, 2, 3, 4, 5], solve: { search(area, g, max: $0) }, harder: { $0 > $1 })
    }

    /// The tops of the lifts that surely carry bikes: where a trip by public transport can end.
    static func stations(_ area: SportArea) -> [SportPoint] {
        SportGeo.dedup(area.lifts.filter { $0.ridesDown && !$0.unconfirmed }.map(\.top)) { $0 }
    }

    // MARK: The graph

    private struct Graph {
        var points: [SportPoint] = []
        var out: [[SportEdge]] = []
        var S = 0, T = 0
        var direct = 0.0

        mutating func node(_ p: SportPoint) -> Int {
            points.append(p)
            out.append([])
            return points.count - 1
        }
    }

    /// Where the start or the end is beside a trail between two of its points: a point of its own there.
    private struct Snap { var node: Int, way: Int, i: Int, t: Double, p: SportPoint, z: Double }

    private static func graph(_ area: SportArea, from: SportPoint, to: SportPoint, _ prefs: BikePrefs) -> Graph? {
        let lifts = area.lifts, nl = lifts.count
        var v = SportVertices()
        let ends = lifts.enumerated().map { f, l in (a: v.vertex(l.bottom, on: f), b: v.vertex(l.top, on: f)) }
        let nodes = area.ways.enumerated().map { j, t in t.path.map { v.vertex($0, on: nl + j) } }
        let n = v.points.count, foot = n + 2
        var g = Graph(
            points: v.points + [from, to] + v.points,
            out: Array(repeating: [], count: 2 * n + 2),
            S: n,
            T: n + 1,
            direct: SportGeo.distM(from, to)
        )

        // Lifts: a ride can go on to the next piece of the same lift without a new wait, by a point only the ride reaches.
        func chain(_ f: Int, down: Bool) -> [Int] {
            let l = lifts[f]
            if down, !(l.goesOn && l.ridesDown) { return [] }
            return lifts.indices.filter { i in
                let o = lifts[i]
                return o.name == l.name && o.kind == l
                    .kind && (down ? i != f && o.top == l.bottom : o.goesOn && o.bottom == l.top)
            }
        }
        let ups = lifts.indices.map { chain($0, down: false) }, downs = lifts.indices.map { chain($0, down: true) }
        let upTo = lifts.indices.map { ups[$0].isEmpty ? ends[$0].b : g.node(lifts[$0].top) }
        let downTo = lifts.indices.map { downs[$0].isEmpty ? ends[$0].a : g.node(lifts[$0].bottom) }
        func add(_ f: Int, down: Bool, from a: Int, to b: Int, end: Int) {
            let m = SportGeo.lengthM(lifts[f].path)
            g.out[a].append(SportEdge(
                to: b,
                s: lifts[f].rideSeconds(length: m) + liftWait,
                m: m,
                f: f,
                path: .lift(reversed: down)
            ))
            if b == end { return }
            g.out[b].append(SportEdge(to: end, s: 0, m: 0, f: f, path: .none))
            for o in down ? downs[f] : ups[f] {
                let m = SportGeo.lengthM(lifts[o].path)
                g.out[b].append(SportEdge(
                    to: down ? downTo[o] : upTo[o],
                    s: lifts[o].rideSeconds(length: m),
                    m: m,
                    f: o,
                    goesOn: true,
                    path: .lift(reversed: down)
                ))
            }
        }
        for f in lifts.indices {
            add(f, down: false, from: ends[f].a, to: upTo[f], end: ends[f].b)
            if lifts[f].ridesDown,
               !prefs.noLiftDown { add(f, down: true, from: ends[f].b, to: downTo[f], end: ends[f].a) }
        }

        // Trails, both ways unless one-way; the heights of their points (NaN at a lift's station off them).
        let heights = area.ways.map(profile)
        var height = [Double](repeating: .nan, count: n)
        func along(_ j: Int, _ a: Int, _ b: Int, _ dz: Double) {
            let d = grade(area.ways[j]), m = SportGeo.distM(g.points[a], g.points[b])
            if a == b || !(m > 0) { return }
            func edge(_ to: Int, _ dz: Double) -> SportEdge {
                SportEdge(
                    to: to,
                    s: seconds(m, rising: dz, grade: d, kmh: prefs.kmh, climb: prefs.climb),
                    m: m,
                    dz: dz,
                    f: nl + j,
                    grade: d,
                    path: .line
                )
            }
            g.out[a].append(edge(b, dz))
            if area.ways[j].twoWay { g.out[b].append(edge(a, -dz)) }
        }
        for (j, line) in nodes.enumerated() {
            let z = heights[j]
            for (i, p) in line.enumerated() where height[p].isNaN { height[p] = z[i] }
            for i in 1 ..< line.count { along(j, line[i - 1], line[i], z[i] - z[i - 1]) }
        }

        // Walks, pushing the bike.
        func walk(_ to: Int, _ m: Double, _ dz: Double) -> SportEdge {
            SportEdge(
                to: to,
                s: pushSeconds(m, dz, prefs.climb),
                m: m,
                f: -1,
                path: .line
            )
        }
        let grid = SportGrid(v.points)
        SportGraph.addWalks(v, grid, into: &g.out, foot: foot) { i, j, m in walk(j, m, height[j - foot] - height[i]) }

        func snap(_ p: SportPoint) -> [Snap] {
            area.ways.enumerated().compactMap { j, t in
                let b = SportGeo.beside(t.path, p), len = SportGeo.distM(t.path[b.i - 1], t.path[b.i])
                if b.d > SportGeo.reachM || b.t * len < 1 || (1 - b.t) * len < 1 { return nil }
                let z = heights[j], at = SportGeo.point(t.path, b.i, b.t),
                    zp = z[b.i - 1] + (z[b.i] - z[b.i - 1]) * b.t,
                    node = g.node(at)
                along(j, nodes[j][b.i - 1], node, zp - z[b.i - 1])
                along(j, node, nodes[j][b.i], z[b.i] - zp)
                return Snap(node: node, way: j, i: b.i, t: b.t, p: at, z: zp)
            }
        }
        let starts = snap(from), stops = snap(to)
        func heightAt(_ p: SportPoint, _ snaps: [Snap]) -> Double {
            var d = Double.infinity, z = Double.nan
            for s in snaps where SportGeo.distM(p, s.p) < d { (d, z) = (SportGeo.distM(p, s.p), s.z) }
            grid.near(p, SportGeo.reachM) { i, m in if m < d, !height[i].isNaN { (d, z) = (m, height[i]) } }
            return z
        }
        let zFrom = heightAt(from, starts), zTo = heightAt(to, stops)
        for s in starts {
            g.out[g.S].append(walk(s.node, SportGeo.distM(from, s.p), s.z - zFrom))
            // Both on one segment: straight along it.
            for e in stops where e.way == s.way && e.i == s.i && SportGeo.distM(s.p, e.p) >= 1 {
                if s.t < e.t { along(s.way, s.node, e.node, e.z - s.z) }
                else { along(s.way, e.node, s.node, s.z - e.z) }
            }
        }
        for e in stops { g.out[e.node].append(walk(g.T, SportGeo.distM(e.p, to), zTo - e.z)) }
        grid.near(from, SportGeo.reachM) { i, m in g.out[g.S].append(walk(foot + i, m, height[i] - zFrom)) }
        grid.near(to, SportGeo.reachM) { i, m in g.out[i].append(walk(g.T, m, zTo - height[i])) }
        if g.direct <= SportGeo.reachM { g.out[g.S].append(walk(g.T, g.direct, zTo - zFrom)) }
        if g.out[g.S].isEmpty { return nil }
        for i in 0 ..< n { g.out[foot + i] = g.out[i].filter { $0.f >= 0 } }
        return g
    }

    private static func search(_ area: SportArea, _ g: Graph, max limit: Int) -> SportRoute? {
        let found = SportGraph.dijkstra(g.out, from: g.S, to: g.T) { $0.grade <= limit }
        guard found.best[g.T] < .infinity else { return nil }
        var hardest = 0
        let legs = SportGraph.legs(found, from: g.S, to: g.T, points: g.points, lifts: area.lifts) { e, path in
            var leg = SportLeg(
                kind: .walk,
                name: "",
                metres: e.m,
                seconds: e.s,
                up: max(0, e.dz),
                down: max(0, -e.dz),
                path: path
            )
            if e.f >= area.lifts.count {
                let t = area.ways[e.f - area.lifts.count]
                hardest = max(hardest, grade(t))
                (leg.kind, leg.name, leg.grade) = (.way, t.label, t.grade)
            } else if e.f >= 0 {
                (leg.kind, leg.name, leg.liftKind) = (.lift, area.lifts[e.f].name ?? "", area.lifts[e.f].kind)
            }
            return leg
        }
        if g.direct > SportGeo.reachM, !legs.contains(where: { $0.kind != .walk && $0.metres > 0 }) { return nil }
        func sum(_ k: KeyPath<SportLeg, Double>) -> Double {
            legs.reduce(0) { $0 + $1[keyPath: k] }
        }
        return SportRoute(
            seconds: found.best[g.T],
            metres: sum(\.metres),
            up: sum(\.up),
            down: sum(\.down),
            legs: legs,
            hardest: hardest
        )
    }
}
