import Foundation
import simd

/// The way as drawn: a round line in the accent with a deeper case through the station, arrowheads on it, the paths to the coach doors
/// and, at eye height, a line on the floor (station3d-solid.ts `drawRoute`, `floorLine`, `drawActive`).
nonisolated struct StationWayMesh: Sendable {
    typealias V3 = SIMD3<Float>
    static let lift: Float = 0.55, thick: Float = 0.5, thin: Float = 0.24, arrowM: Float = 9
    var core = MeshData()
    /// The case: seen from inside only, so that it rims the core.
    var rim = MeshData()
    /// Seen through everything else.
    var xray = MeshData()
    var marks = MeshData()

    /// The spot in front of a coach door and inside it.
    struct Door: Hashable,
        Sendable { var board: Bool; var level: Double; var spot: Station3D.XY; var inside: Station3D.XY }

    private static func isThin(_ k: StationRouter.StepKind) -> Bool {
        k != .walk && k != .elevator
    }
    private static let arrowhead = [V3(0.75, 0, 0), V3(-0.45, 0, -0.45), V3(-0.2, 0, 0), V3(-0.45, 0, 0.45)],
                       floorArrow = [
                           V3(0.3, 0, 0),
                           V3(-0.18, 0, -0.2),
                           V3(-0.08, 0, 0),
                           V3(-0.18, 0, 0.2)
                       ]

    private mutating func arrows(
        _ pts: [V3],
        every m: Float,
        lift: Float,
        _ shape: [V3],
        minimum: Float,
        on walk: [Bool]?,
        _ colour: SIMD4<Float>
    ) {
        var run: Float = 0, next = m / 2
        for i in pts.indices.dropLast() {
            let a = pts[i], b = pts[i + 1], flat = hypot(b.x - a.x, b.z - a.z)
            if flat < minimum { continue }
            if let walk, !walk[i] { run += flat; next = max(next, run + m / 3); continue }
            let f = normalize(b - a), z = normalize(cross(f, V3(0, 1, 0))), y = cross(z, f)
            while next <= run + flat {
                let o = a + (b - a) * ((next - run) / flat) + V3(0, lift, 0),
                    p = shape.map { o + f * $0.x + y * $0.y + z * $0.z }
                marks.triangle(p[0], p[1], p[2], colour); marks.triangle(p[0], p[2], p[3], colour)
                next += m
            }
            run += flat
        }
    }
    private mutating func tube(_ pts: [V3], _ r: Float, _ rimR: Float, _ look: StationLook) {
        rim.tube(pts, radius: rimR, look.routeCase)
        core.tube(pts, radius: r, look.route)
    }

    /// From the end of the way to the door, or from the door to its start.
    static func doorPaths(_ doors: [Door], plan: StationPlan) -> [[V3]] {
        guard let pts = plan.route?.points, let a = pts.first, let z = pts.last else { return [] }
        return doors.map { d in
            let floor = plan.z(d.level), spot = plan.scene(d.spot, floor, lift: lift), inside = plan.scene(
                d.inside,
                floor,
                lift: 1.3
            ), end = plan.scene(d.board ? z : a, lift: lift)
            let path = distance(end, spot) < 12 ? [end, spot, inside] : [spot, inside]
            return d.board ? path : path.reversed()
        }
    }

    static func whole(_ plan: StationPlan, doors: [Door], look: StationLook) -> StationWayMesh {
        var m = StationWayMesh()
        guard let route = plan.route, !route.same else { return m }
        let paths = doorPaths(doors, plan: plan)
        if plan.firstPerson { m.floorLine(plan, paths, look); return m }
        let pieces = route.steps.filter { $0.to > $0.from }.map { (
            pts: plan.points(of: $0).map { plan.scene($0, lift: lift) },
            thin: isThin($0.kind),
            walk: $0.kind == .walk
        ) }
        for p in pieces {
            let r = p.thin ? thin : thick
            m.tube(p.pts, r, r * 1.55, look)
            m.xray.tube(p.pts, radius: r, look.route)
        }
        for (a, b) in zip(pieces, pieces.dropFirst()) {
            guard let p = b.pts.first else { continue }
            let r = a.thin && b.thin ? thin : thick
            m.rim.sphere(p, radius: r * 1.55, look.routeCase); m.core.sphere(p, radius: r * 1.02, look.route)
        }
        for p in paths { m.tube(p, 0.5, 0.78, look) }
        if let a = pieces.first?.pts.first, let z = pieces.last?.pts.last {
            // (the start is open, the end filled)
            for p in [a, z] { m.marks.cylinder(p - V3(0, 0.25, 0), radius: 1.15, height: 0.5, look.routeCase) }
            m.marks.cylinder(a - V3(0, 0.2, 0), radius: 0.8, height: 0.8, look.white)
            m.marks.cylinder(z - V3(0, 0.2, 0), radius: 0.8, height: 0.8, look.route)
        }
        var line: [V3] = [], walk: [Bool] = []
        for p in pieces where p.pts.count > 1 { line += p.pts; walk += [Bool](
            repeating: p.walk,
            count: p.pts.count - 1
        ) + [false] }
        m.arrows(line, every: arrowM, lift: thick * 1.12, arrowhead, minimum: 0.3, on: walk, look.onRoute)
        return m
    }

    private mutating func floorLine(_ plan: StationPlan, _ paths: [[V3]], _ look: StationLook) {
        guard let sw = plan.smooth else { return }
        let line = sw.xy.indices
            .map { plan.scene(sw.xy[$0], plan.z(sw.level[$0]), lift: 0.03 + (sw.walk[$0] ? 0 : 0.22)) }
        core.ribbon(line, 0.5, look.route)
        for p in paths { for (a, b) in zip(p, p.dropFirst()) where hypot(b.x - a.x, b.z - a.z) > 0.1 { core.band(
            a,
            b,
            0.5,
            lift: 0.03 - Self.lift,
            look.route
        ) } }
        arrows(line, every: 4, lift: 0.02, Self.floorArrow, minimum: 0.05, on: nil, look.onRoute)
    }

    /// The step shown, brighter and with a white rim.
    static func active(_ plan: StationPlan, step i: Int, look: StationLook) -> StationWayMesh {
        var m = StationWayMesh()
        guard let route = plan.route, route.steps.indices.contains(i), !plan.firstPerson else { return m }
        let s = route.steps[i], pts = plan.points(of: s).map { plan.scene($0, lift: lift) },
            r = isThin(s.kind) && s.kind != .arrive ? thin * 1.2 : thick * 1.25
        m.rim.tube(pts, radius: r * 1.6, look.rim)
        m.core.tube(pts, radius: r, look.route)
        return m
    }
}
