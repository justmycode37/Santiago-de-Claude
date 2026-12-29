import Foundation

/// Following a route: where a position is along it (station-route.ts `snap`), and why there is none.
nonisolated extension StationRouter {
    /// JavaScript's `Math.round` (halves go up, also below zero), so that numbers read as on the web.
    static func jsRound(_ v: Double) -> Double {
        (v + 0.5).rounded(.down)
    }

    /// A position projected on a route.
    struct Snap: Hashable, Sendable {
        /// The piece points[index] → points[index + 1], and how far along it (0…1).
        var index: Int
        var t: Double
        var point: XYL
        /// Metres from the position to `point`.
        var dist: Double
        /// Metres walked and left to walk.
        var along: Double
        var remaining: Double
        var step: Int
        /// The furthest you have been along the route.
        var progress: Double
    }

    /// What is known already: the last snap (so that the way back or a floor away is not jumped to), and the level.
    struct SnapHint: Sendable {
        var last: Snap?
        var level: Double?
        init(last: Snap? = nil, level: Double? = nil) {
            self.last = last; self.level = level
        }
    }

    static func snap(_ route: Route, _ xy: XY, hint: SnapHint = SnapHint()) -> Snap? {
        let pts = route.points, D = route.dists
        guard let p0 = pts.first, D.count == pts.count else { return nil }
        if pts.count == 1 {
            return Snap(
                index: 0,
                t: 0,
                point: p0,
                dist: hypot(xy.x - p0.x, xy.y - p0.y),
                along: 0,
                remaining: 0,
                step: route.step(atPiece: 0),
                progress: 0
            )
        }
        let total = D[D.count - 1]
        // metres of climb at each point, lifts left out, and the pieces that are lifts
        var climb = [0.0], lifts: [Int] = []
        for i in 1 ..< pts.count {
            let p = pts[i - 1], q = pts[i], flat = hypot(q.x - p.x, q.y - p.y), dl = abs(q.level - p.level)
            climb.append(climb[i - 1] + (flat < 0.05 ? 0 : dl))
            if flat < 0.05 && dl > 0.3 { lifts.append(i - 1) }
        }
        func climbAt(_ i: Int, _ t: Double) -> Double {
            climb[i] + t * (climb[i + 1] - climb[i])
        }
        let prev = hint.last
        let prevIndex = prev.map { min($0.index, pts.count - 2) } ?? 0
        let prevClimb = prev.map { climbAt(prevIndex, $0.t) } ?? 0
        var best: (score: Double, index: Int, t: Double, point: XYL, dist: Double, along: Double)?
        for i in 0 ..< (pts.count - 1) {
            let p = pts[i], q = pts[i + 1]
            let dx = q.x - p.x, dy = q.y - p.y, l2 = dx * dx + dy * dy
            let raw: Double
            if l2 > 1e-6 { raw = ((xy.x - p.x) * dx + (xy.y - p.y) * dy) / l2 }
            else if let hl = hint.level, q.level != p.level { raw = (hl - p.level) / (q.level - p.level) }
            else { raw = prev != nil && prevIndex >= i ? 1 : 0 }
            let t = max(0, min(1, raw))
            let point = XYL(p.x + t * dx, p.y + t * dy, p.level + t * (q.level - p.level))
            let d = hypot(xy.x - point.x, xy.y - point.y), along = D[i] + t * (D[i + 1] - D[i])
            var score = d + (hint.level.map { 10 * max(0, abs(point.level - $0) - 0.3) } ?? 0)
            if let prev {
                let jump = along - prev.along, back = max(-jump, prev.progress - along),
                    dc = abs(climbAt(i, t) - prevClimb)
                score += back > 3 ? 0.5 * (back - 3) : jump > 30 ? 0.2 * (jump - 30) : 0
                if dc > 0.3 { score += 15 * (dc - 0.3) }
                for li in lifts {
                    if prevIndex < li && i > li { score += max(0, D[li] - prev.along - 5) }
                    else if prevIndex > li && i < li { score += max(0, prev.along - D[li] - 5) }
                }
            }
            if best == nil || score < best!.score - 1e-9 { best = (score, i, t, point, d, along) }
        }
        guard let b = best else { return nil }
        return Snap(
            index: b.index,
            t: b.t,
            point: b.point,
            dist: b.dist,
            along: b.along,
            remaining: max(0, total - b.along),
            step: route.step(atPiece: b.index),
            progress: max(b.along, prev?.progress ?? 0)
        )
    }

    /// Why there is no route, or only one that ends early or leads through something closed.
    enum Why: String, Sendable {
        case unknownStop = "unknown-stop", unknownEntrance = "unknown-entrance", unknownNode = "unknown-node",
             unknownPosition = "unknown-position"
        case notConnected = "not-connected", closed
    }

    static func why(_ model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs = Prefs()) -> Why? {
        guard !model.graph.nodes.isEmpty else { return .unknownPosition }
        let P = prepare(model), day = Settings(prefs).day
        for ep in [from, to] where resolve(P, ep, day: day).isEmpty {
            switch ep {
            case .stop: return .unknownStop
            case .entrance: return .unknownEntrance
            case .node: return .unknownNode
            case .position, .matched: return .unknownPosition
            }
        }
        guard let pl = plan(model, from, to, prefs) else { return .notConnected }
        return pl.incomplete || pl.through ? .closed : nil
    }

    /// Prepares a model ahead of its first route.
    static func warm(_ model: Station3D.Model) {
        _ = prepare(model).closed(on: today())
    }
}
