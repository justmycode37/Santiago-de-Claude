import Foundation

/// The play-through of a way: how long each step is shown, and where the walker is at a time (station3d-solid.ts
/// `buildTimeline`, `poseAt`). Six times walking pace from above, three and a half at eye height; no step is too short
/// to see or so long that it drags.
nonisolated struct StationPlay: Sendable {
    struct Pose: Sendable {
        var point: Station3D.XYL
        var step: Int
        /// Metres along the way.
        var along: Double
        /// The way the walker goes in plan; nil in a lift.
        var direction: Station3D.XY?
    }
    struct Piece: Sendable {
        var step: Int; var start: Double; var end: Double; var first: Int; fileprivate var metres: [
            Double
        ]; fileprivate var eased: Bool
    }

    static let speed = 6.0, firstPersonSpeed = 3.5
    let route: StationRouter.Route
    private(set) var pieces: [Piece] = []
    var duration: Double { pieces.last?.end ?? 0 }

    init(_ route: StationRouter.Route, firstPerson: Bool, height z: (Double) -> Double) {
        self.route = route
        var t = 0.0
        for (i, s) in route.steps.enumerated() where s.kind != .arrive && s.to > s.from {
            let conn = s.kind != .walk, sec = Double(s.seconds)
            let d = firstPerson ? min(conn ? 14 : 30, max(conn ? 3 : 1.5, sec / Self.firstPersonSpeed)) : min(
                conn ? 5 : 9,
                max(conn ? 2.5 : 1.2, sec / Self.speed)
            )
            var m = [0.0]
            for k in (s.from + 1) ... s.to {
                let p = route.points[k - 1], q = route.points[k], dz = z(q.level) - z(p.level)
                m.append(m[m.count - 1] + (pow(q.x - p.x, 2) + pow(q.y - p.y, 2) + dz * dz).squareRoot())
            }
            pieces.append(Piece(step: i, start: t, end: t + d, first: s.from, metres: m, eased: conn))
            t += d
        }
    }

    func piece(ofStep i: Int) -> Piece? {
        pieces.first { $0.step == i }
    }

    func pose(at t: Double) -> Pose? {
        guard let pc = pieces.first(where: { t < $0.end }) ?? pieces.last else { return nil }
        var f = min(1, max(0, (t - pc.start) / max(1e-6, pc.end - pc.start)))
        if pc.eased { f = f * f * (3 - 2 * f) }
        let cum = pc.metres, L = cum[cum.count - 1] * f
        var k = 0
        while k + 2 < cum.count && cum[k + 1] < L { k += 1 }
        let seg = cum[k + 1] - cum[k], u = seg > 0 ? min(1, max(0, (L - cum[k]) / seg)) : 1
        let i = pc.first + k, a = route.points[i], q = route.points[i + 1], d = q.xy - a.xy, len = hypot(d.x, d.y)
        return Pose(point: .init(a.x + d.x * u, a.y + d.y * u, a.level + (q.level - a.level) * u), step: pc.step,
                    along: route.dists[i] + (route.dists[i + 1] - route.dists[i]) * u,
                    direction: len > 0.3 ? d / len : nil)
    }
}
