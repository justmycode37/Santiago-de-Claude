import Foundation
import simd

/// The station at eye height: walls with their doorways, ceilings, shop fronts, track beds and tunnels (station3d-solid.ts
/// `enclose`, `shopFronts`, `povTracks`, `surveyed`).
nonisolated extension StationWorldBuilder {
    private static let trackCeiling = 4.1
    private static let white = SIMD4<Float>(repeating: 1)

    mutating func eyeHeight() {
        let solid = plan.solid, av = solid.inside
        for lv in plan.levels where plan.onLevel(lv.id) {
            let storey = plan.architecture[lv.id]!, h = storey.height
            for (s, face) in zip(plan.shownSlabs(at: lv.id), storey.floors) {
                slab(face, topY: Float(s.z * S), thickness: Float(storey.thickness), top: look.eyeFloor,
                     side: LinearColour.dim(look.eyeFloor, 0.8), textured: true)
            }
            for face in storey.fills {
                let c = colour(ofLevel: lv.id)
                slab(face, topY: Float(lv.z), thickness: Float(StationPlan.slabT), top: c, side: c)
            }
            for l in storey.walls { strip(
                l,
                z: lv.z,
                height: Float(h),
                look.eyeWall,
                into: \.walls,
                uvLength: 1.2
            ) }
            for face in storey.ceilings {
                surface(face, y: Float(lv.z + h), up: false, colour: look.eyeCeiling, into: \.ceilings, textured: true)
            }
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

    private mutating func surveyed(_ av: Solid.Inside) {
        func level(_ b: Solid.Inside.Block) -> Station3D
            .Level?
        {
            plan.onLevel(b.level) && plan.lineIn(b.ring) ? plan.level(b.level) : nil
        }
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
        var fronted = Set<Int>()
        for lv in plan.levels where plan.onLevel(lv.id) {
            let level = plan.architecture[lv.id]!
            for shop in level.shops {
                let r = plan.solid.rooms[shop.i]
                for line in shop.lines { front(r.kind, line, r.z, level.height) }
                out.body.area([r.ring.map { V($0, r.z, Float(level.height)) }], up: false, look.eyeCeiling)
            }
            for item in level.fronts {
                front(plan.solid.pins[item.i].kind, item.line, lv.z, level.height)
                fronted.insert(item.i)
            }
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
