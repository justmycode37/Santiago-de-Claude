import CoreGraphics
import Foundation
import simd

/// The station at eye height: walls with their doorways, ceilings, shop fronts, track beds and tunnels (station3d-solid.ts
/// `enclose`, `shopFronts`, `povTracks`, `surveyed`).
nonisolated extension StationWorldBuilder {
    private static let trackCeiling = 4.1
    private static let white = SIMD4<Float>(repeating: 1)

    mutating func eyeHeight() {
        let solid = plan.solid, av = solid.inside
        for s in solid.slabs where plan.onLevel(s.level) && !s.rings.isEmpty && plan.lineIn(s.rings[0]) {
            let t = plan.slabThickness(s.level), z = plan.level(s.level)?.z ?? s.z, side = LinearColour.dim(
                look.eyeFloor,
                0.8
            )
            for area in cut(s.rings, holes: holes(from: z - t - 2.3, to: z - 0.05, lifts: false, trimTop: true)) {
                out.floors.area(area.map { $0.map { V($0, s.z) } }, look.eyeFloor, uvScale: 1 / 2.4)
                for (n, r) in area.enumerated() {
                    let r = (Triangulation.area(r) > 0) == (n == 0) ? r : r.reversed()
                    for k in r.indices { let a = V(r[k], s.z), b = V(r[(k + 1) % r.count], s.z), d = V3(
                        0,
                        Float(t),
                        0
                    ); out.body.quad(a - d, b - d, b, a, side) }
                }
                out.body.area(area.map { $0.map { V($0, s.z, -Float(t)) } }, up: false, side)
            }
        }
        for lv in plan.levels where plan.onLevel(lv.id) {
            let h = plan.roomHeight(lv.id)
            for l in plan.openWalls[lv.id] ?? [] { strip(
                l,
                z: lv.z,
                height: Float(h),
                look.eyeWall,
                into: \.walls,
                uvLength: 1.2
            ) }
            if lv.id < 0 { ceiling(lv, h) }
        }
        if let av { surveyed(av) }
        railings()
        let fronted = shopFronts()
        tracks()
        connectors()
        pins(solid.pins.enumerated().filter { !fronted.contains($0.offset) && plan.keeps(
            $0.element.level,
            XY($0.element.x, $0.element.y)
        ) && plan.room(at: XY($0.element.x, $0.element.y), $0.element.level) == nil }.map(\.element))
    }

    // MARK: - Openings

    private struct Hole { var a: XY; var b: XY; var r: Double }

    /// Where stairs, escalators and lifts pass a floor's thickness.
    private func holes(from z0: Double, to z1: Double, lifts: Bool, trimTop: Bool) -> [Hole] {
        var out: [Hole] = []
        for c in plan.solid.connectors {
            if c.kind == "elevator" {
                if lifts, let p = c.xy, let lo = c.zs.min(), let hi = c.zs.max(), lo < z1, hi > z0,
                   plan.isShown(p)
                { out.append(Hole(
                    a: p,
                    b: p,
                    r: 1.6
                )) }
                continue
            }
            guard c.pts.contains(where: { plan.isShown(XY($0.x, $0.y)) }) else { continue }
            let r = c.width / 2 + (trimTop ? 0.35 : 0.6)
            for (p, q) in zip(c.pts, c.pts.dropFirst()) {
                if max(p.z, q.z) < z0 || min(p.z, q.z) > z1 || abs(q.z - p.z) < 0.05 { continue }
                let (lo, hi) = p.z <= q.z ? (p, q) : (q, p)
                let t0 = max(0, (z0 - lo.z) / (hi.z - lo.z)), t1 = min(1, (z1 - lo.z) / (hi.z - lo.z)), d = XY(
                    hi.x - lo.x,
                    hi.y - lo.y
                )
                let a = XY(lo.x, lo.y) + d * t0
                var b = XY(lo.x, lo.y) + d * t1
                if trimTop && hi.z <= z1 + 0.3 {
                    let L = Plane.length(a, b)
                    if L <= r { continue }
                    b -= (b - a) / L * r
                }
                out.append(Hole(a: a, b: b, r: r))
            }
        }
        return out
    }

    private static func path(_ rings: [[XY]]) -> CGPath {
        let p = CGMutablePath()
        for r in rings where r.count > 2 { p.addLines(between: r.map { CGPoint(x: $0.x, y: $0.y) }); p.closeSubpath() }
        return p
    }
    /// The area without the openings, as outlines with their holes.
    private func cut(_ rings: [[XY]], holes: [Hole]) -> [[[XY]]] {
        guard let outer = rings.first else { return [] }
        let box = Plane.Box(outer), near = holes.filter { Plane.Box([$0.a, $0.b]).grown($0.r).overlaps(box) }
        if near.isEmpty { return [rings] }
        var path = Self.path(rings).normalized(using: .evenOdd)
        for h in near {
            let d = Plane.length(h.a, h.b), f = d > 1e-6 ? (h.b - h.a) / d : XY(1, 0), s = XY(-f.y, f.x) * h.r,
                e = f * (h.r * 0.5)
            let q = [h.a - e - s, h.b + e - s, h.b + e + s, h.a - e + s]
            path = path.subtracting(Self.path([q]), using: .winding)
        }
        return Self.areas(of: path)
    }
    private static func areas(of path: CGPath) -> [[[XY]]] {
        var rings: [[XY]] = [], cur: [XY] = []
        func end() {
            if cur.count > 1, Plane.length(cur[0], cur[cur.count - 1]) < 1e-6 { cur.removeLast() }
            if cur.count > 2, abs(Triangulation.area(cur)) > 0.02 { rings.append(cur) }
            cur = []
        }
        path.applyWithBlock { e in
            let p = e.pointee
            switch p.type {
            case .moveToPoint: end(); cur = [XY(p.points[0].x, p.points[0].y)]
            case .addLineToPoint: cur.append(XY(p.points[0].x, p.points[0].y))
            case .addQuadCurveToPoint: cur.append(XY(p.points[1].x, p.points[1].y))
            case .addCurveToPoint: cur.append(XY(p.points[2].x, p.points[2].y))
            default: end()
            }
        }
        end()
        // a ring inside an odd number of others is a hole, of the smallest that holds it
        let order = rings.sorted { abs(Triangulation.area($0)) > abs(Triangulation.area($1)) }
        var out: [[[XY]]] = []
        for r in order {
            let m = (r[0] + r[1]) / 2, holders = out.indices.filter { Plane.isInside(m, out[$0][0]) }
            if let h = holders.last,
               !out[h].dropFirst().contains(where: { Plane.isInside(m, $0) }) { out[h].append(r) }
            else { out.append([r]) }
        }
        return out
    }

    // MARK: - Overhead

    private mutating func ceiling(_ lv: Station3D.Level, _ h: Double) {
        let wells = plan.levelOver(lv.id).map { plan.slabs(at: $0.id).flatMap { $0.rings.dropFirst() } } ?? []
        let open = holes(from: lv.z + h - 2.4, to: lv.z + h + 0.6, lifts: true, trimTop: false)
        let rings = plan.shownSlabs(at: lv.id).map { $0.rings[0] } + (plan.solid.inside?.fills ?? [])
            .filter { $0.level == lv.id && plan.lineIn($0.ring) }.map(\.ring)
        for r in rings {
            for a in cut([r] + wells.filter { w in w.allSatisfy { Plane.isInside($0, r) } }, holes: open) {
                out.ceilings.area(
                    a.map { $0.map { V($0, lv.z, Float(h)) } },
                    up: false,
                    look.eyeCeiling,
                    uvScale: 1 / 2.4
                )
            }
        }
    }

    private mutating func surveyed(_ av: Solid.Inside) {
        func level(_ b: Solid.Inside.Block) -> Station3D
            .Level?
        {
            plan.onLevel(b.level) && plan.lineIn(b.ring) ? plan.level(b.level) : nil
        }
        let t = Float(StationPlan.slabT)
        for f in av.fills { if let lv = level(f) { let c = colour(ofLevel: f.level); prism(
            [f.ring],
            y0: Float(lv.z) - t,
            height: t,
            top: c,
            side: c,
            outlined: false
        ) } }
        for p in av.pillars {
            if let lv = level(p) {
                let h = p.level < 0 ? plan.roomHeight(p.level) : (p.top ?? lv.z + 4.6) - lv.z
                prism(
                    [p.ring],
                    y0: Float(lv.z),
                    height: Float(h),
                    top: look.eyeWall,
                    side: look.eyeWall,
                    outlined: false
                )
            }
        }
        for k in av.canopies where plan.onLevel(k.level) && plan.lineIn(k.ring) { prism(
            [k.ring],
            y0: Float(k.top ?? 0),
            height: 0.3,
            top: look.eyeCeiling,
            side: look.eyeCeiling,
            outlined: false
        ) }
    }

    // MARK: - Shops

    /// Shop fronts on the closed rooms and, for shops known only as a point, on the wall beside them; gives those points.
    private mutating func shopFronts() -> Set<Int> {
        func front(_ kind: String, _ line: [XY], _ z: Double, _ h: Double) {
            let k = ["shop", "food", "service", "toilets"].contains(kind) ? kind : kind == "room" ? "room" : "shop"
            var tmp = StationWorldBuilder(plan: plan, look: look)
            tmp.strip(line, z: z, height: Float(h) - 0.02, lift: 0.02, Self.white, into: \.walls, uvLength: 2)
            out.fronts[k, default: MeshData()].append(tmp.out.walls)
        }
        for i in plan.blocks {
            let r = plan.solid.rooms[i], h = plan.roomHeight(r.level)
            front(r.kind, Plane.loop(r.ring), r.z, h)
            out.body.area([r.ring.map { V($0, r.z, Float(h)) }], look.eyeCeiling)
        }
        var fronted = Set<Int>(), taken: [Int: [(Double, Double)]] = [:]
        for (n, p) in plan.solid.pins.enumerated() {
            let at = XY(p.x, p.y)
            guard plan.keeps(p.level, at), plan.room(at: at, p.level) == nil, let W = plan.walls[p.level],
                  let lv = plan.level(p.level) else { continue }
            var best = 5.0, found: SegmentGrid.Segment?
            W.each(around: at, within: best) { s in
                let d = s.tag == -1 ? Plane.distance(at, s.a, s.b) : .infinity
                if d < best { best = d; found = s }
            }
            guard let s = found else { continue }
            let L = Plane.length(s.a, s.b)
            if L < 1.5 { continue }
            let f = (s.b - s.a) / L, t = Plane.along(at, s.a, s.b) * L, t0 = max(0, t - 2), t1 = min(L, t + 2)
            let key = [s.a.x, s.a.y, s.b.x, s.b.y].hashValue
            if t1 - t0 < 1.5 || (taken[key] ?? []).contains(where: { min($0.1, t1) - max($0.0, t0) > 0.5 }) { continue }
            taken[key, default: []].append((t0, t1))
            let side = f.x * (at.y - s.a.y) - f.y * (at.x - s.a.x) < 0 ? -1.0 : 1, off = XY(-f.y, f.x) * side * 0.04
            front(p.kind, [s.a + f * t0 + off, s.a + f * t1 + off], lv.z, plan.roomHeight(lv.id))
            fronted.insert(n)
        }
        return fronted
    }

    // MARK: - Tracks

    private mutating func tracks() {
        let ts = plan.shownTracks
        for t in ts {
            let tram = t.kind == "tram", lv = plan.trackLevel(t), under = lv < 0 && !tram
            let railH: Float = tram ? 0.03 : plan.solid.trackBedDepths[Int(lv.rounded())] != nil ? 0.15 : 0.17
            let ceil = Float(plan.z(lv) + max(Self.trackCeiling, plan.roomHeight(lv) + 0.3))
            func flat(
                _ a: V3,
                _ b: V3,
                _ y: Float,
                _ w: Float,
                up: Bool = true,
                _ colour: Colour,
                _ m: WritableKeyPath<StationWorld, MeshData>,
                uvScale: Float
            ) {
                let d = b - a, l = hypot(d.x, d.z), s = V3(-d.z, 0, d.x) / l * (w / 2)
                let q = [a + s, b + s, b - s, a - s].map { V3($0.x, y, $0.z) }
                out[keyPath: m].quad(
                    q[0],
                    q[1],
                    q[2],
                    q[3],
                    colour,
                    normal: V3(0, up ? 1 : -1, 0),
                    uv: q.map { SIMD2($0.x, $0.z) * uvScale }
                )
            }
            for (p, q) in zip(t.line, t.line.dropFirst()) {
                let a = V(p, t.z), b = V(q, t.z), d = b - a, l = hypot(d.x, d.z)
                if l < 0.05 { continue }
                if !tram { flat(a, b, a.y, under ? 9 : 3.2, look.bed, \.beds, uvScale: 0.25) }
                let side = V3(-d.z, 0, d.x) / l * (tram ? 0.5 : 0.72)
                for sgn: Float in [1, -1] { flat(
                    a + side * sgn,
                    b + side * sgn,
                    a.y + railH,
                    0.08,
                    look.steel,
                    \.body,
                    uvScale: 0
                ) }
                if under { flat(a, b, ceil, 9, up: false, look.eyeCeiling, \.ceilings, uvScale: 1 / 2.4) }
            }
            if !under { continue }
            // the tunnel's sides where no platform and no other track lies beside it
            let edges = plan.edges(on: lv), others = plan.tracks(on: lv)
            for sgn in [1.0, -1] {
                for line in StationPlan.runs(of: t.line, closed: false, offset: 4.5 * sgn, where: { m, n in
                    let p = m + n * (sgn * 4.6)
                    return !(plan.isOnFloor(lv, p) || edges.isNear(p, within: 1.2) || others.isNear(p, within: 1.8))
                }) { strip(
                    line,
                    z: t.z,
                    height: ceil - Float(t.z),
                    LinearColour.dim(look.eyeWall, 0.7),
                    into: \.beds,
                    uvLength: 4,
                    uvTop: (ceil - Float(t.z)) / 4
                ) }
            }
        }
        for lv in plan.levels where plan.onLevel(lv.id) && plan.trackLevels.contains(lv.id) {
            let near = plan.tracks(on: lv.id)
            if lv.id < 0, ts.contains(where: { $0.kind != "tram" && plan.railLevel($0.z) == lv.id }) {
                let h = plan.roomHeight(lv.id)
                for r in plan.edgeRuns(lv.id, where: { near.isNear($0, within: 4.5) }) { strip(
                    r,
                    z: lv.z,
                    height: Float(max(Self.trackCeiling, h + 0.3) - h),
                    lift: Float(h),
                    look.eyeWall
                ) }
            }
            // the white line along the platform's edge
            for run in plan.edgeRuns(lv.id, where: { near.isNear($0, within: 3.2) }) {
                for (a, b) in zip(run, run.dropFirst()) where Plane.length(a, b) >= 0.3 {
                    let f = (b - a) / Plane.length(a, b), m = (a + b) / 2
                    var n = XY(-f.y, f.x) * 1.2
                    if !plan.isOnFloor(lv.id, m + n) { n = -n }
                    if plan.isOnFloor(lv.id, m + n) { out.wayMarks.band(
                        V(a + n, lv.z),
                        V(b + n, lv.z),
                        0.1,
                        lift: 0.014,
                        LinearColour.hex(0xF4F4F0)
                    ) }
                }
            }
        }
    }
}
