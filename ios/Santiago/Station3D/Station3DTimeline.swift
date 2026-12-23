import Foundation

/// The play-through of a route: a walker goes the way with a clock made of the router's seconds per step (so a lift
/// ride, which has no metres, takes its time too), at `speed` times walking pace.
nonisolated struct Station3DTimeline: Sendable {
    typealias XYL = Station3D.XYL
    let route: StationRouter.Route
    /// Seconds (real walking time) at which each step starts; the last entry is the total.
    let starts: [Double]

    init(_ route: StationRouter.Route) {
        self.route = route
        var acc = 0.0
        var s: [Double] = []
        for st in route.steps {
            s.append(acc)
            if st.kind != .arrive { acc += Double(max(st.seconds, st.kind == .elevator ? 20 : 1)) }
        }
        s.append(acc)
        starts = s
    }

    var total: Double { starts.last ?? 0 }

    /// The step under way at time t.
    func step(at t: Double) -> Int {
        for i in route.steps.indices.reversed() where route.steps[i].kind != .arrive && t >= starts[i] { return i }
        return 0
    }

    /// When a step starts.
    func time(ofStep i: Int) -> Double { starts[max(0, min(i, starts.count - 1))] }

    /// Where the walker is at time t (clamped to the route).
    func position(at t: Double) -> XYL {
        guard !route.points.isEmpty else { return XYL(0, 0, 0) }
        if t >= total { return route.points[route.points.count - 1] }
        let i = step(at: max(0, t))
        let st = route.steps[i]
        let dur = starts[i + 1] - starts[i]
        let f = dur > 0 ? max(0, min(1, (t - starts[i]) / dur)) : 1
        return point(inStep: st, fraction: f)
    }

    /// A point a fraction of the way through a step: by metres where it has some, else by the change of level (a lift).
    func point(inStep st: StationRouter.Step, fraction f: Double) -> XYL {
        let pts = route.points, D = route.dists
        let a = min(st.from, pts.count - 1), b = min(st.to, pts.count - 1)
        if b <= a { return pts[a] }
        let d0 = D[a], d1 = D[b]
        if d1 - d0 > 0.05 { return route.point(at: d0 + f * (d1 - d0)) }
        // no length: weigh the pieces by how much each climbs
        var w: [Double] = [0]
        for k in (a + 1)...b { w.append(w[w.count - 1] + abs(pts[k].level - pts[k - 1].level) + hypot(pts[k].x - pts[k - 1].x, pts[k].y - pts[k - 1].y)) }
        let total = w[w.count - 1]
        guard total > 0 else { return pts[b] }
        let target = f * total
        var k = 1
        while k < w.count - 1 && w[k] < target { k += 1 }
        let p = pts[a + k - 1], q = pts[a + k]
        let seg = w[k] - w[k - 1], u = seg > 0 ? (target - w[k - 1]) / seg : 1
        return XYL(p.x + u * (q.x - p.x), p.y + u * (q.y - p.y), p.level + u * (q.level - p.level))
    }

    /// Metres along the route at time t (for looking ahead).
    func metres(at t: Double) -> Double {
        let p = position(at: t)
        let i = step(at: max(0, t))
        let st = route.steps[i]
        var best = route.dists[min(st.from, route.dists.count - 1)], bd = Double.infinity
        let lo = min(st.from, route.points.count - 1), hi = min(max(st.to, lo + 1), route.points.count - 1)
        guard hi > lo else { return best }
        for k in lo..<hi {
            let a = route.points[k], b = route.points[k + 1]
            let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
            let u = l2 > 1e-9 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2)) : 0
            let d = hypot(p.x - (a.x + u * dx), p.y - (a.y + u * dy)) + abs(p.level - (a.level + u * (b.level - a.level)))
            if d < bd { bd = d; best = route.dists[k] + u * (route.dists[k + 1] - route.dists[k]) }
        }
        return best
    }
}
