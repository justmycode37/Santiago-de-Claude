import Foundation
import simd

/// The station as triangles, made off the main actor from a `StationPlan`: seen from above with everything drawn out
/// 2.2 times in height, or at eye height with ceilings and shop fronts (station3d-solid.ts `build`).
nonisolated struct StationWorld: Sendable {
    typealias V3 = SIMD3<Float>
    typealias Colour = SIMD4<Float>
    typealias XY = Station3D.XY

    /// Everything that is not see-through.
    var body = MeshData()
    /// Railings, balustrades and lift shafts; the shafts of the way's lifts are not cut away.
    var glass = MeshData()
    var wayGlass = MeshData()
    /// The buildings of a station that only has a layout, see-through.
    var shell = MeshData()
    /// Outlines (alpha as given); `wayLines` are not cut away.
    var lines = MeshData()
    var wayLines = MeshData()
    /// Marks on the floor that are not cut away: the landings of the way's lifts.
    var wayMarks = MeshData()
    // eye height only: surfaces with a pattern
    var floors = MeshData()
    var walls = MeshData()
    var ceilings = MeshData()
    var beds = MeshData()
    /// By kind of shop; "room" has a plain door.
    var fronts: [String: MeshData] = [:]

    static let wallH: Float = 2.2, kerbH: Float = 0.22, railH: Float = 1, roomH = 1.6

    static func make(_ plan: StationPlan, look: StationLook) -> StationWorld {
        guard !plan.architecture.isEmpty else { return StationWorld() }
        var b = StationWorldBuilder(plan: plan, look: look)
        if plan.firstPerson { b.eyeHeight() } else { b.overview() }
        return b.out
    }
}

nonisolated struct StationWorldBuilder {
    typealias V3 = SIMD3<Float>
    typealias Colour = SIMD4<Float>
    typealias XY = Station3D.XY
    typealias Solid = Station3D.Solid

    let plan: StationPlan
    let look: StationLook
    var out = StationWorld()
    var S: Double { plan.stretch }

    func V(_ x: Double, _ y: Double, _ z: Double, _ lift: Float = 0) -> V3 {
        plan.scene(XY(x, y), z, lift: lift)
    }
    func V(_ p: XY, _ z: Double, _ lift: Float = 0) -> V3 {
        plan.scene(p, z, lift: lift)
    }

    /// Streets are the colour of stone, the floors below them bluer the deeper they lie.
    func colour(ofLevel id: Double) -> Colour {
        let L = plan.levels, i = L.firstIndex { $0.id == id } ?? 0
        guard let top = L.firstIndex(where: { $0.id == 0 }) else { return LinearColour.mix(
            look.top,
            look.deep,
            Float(i) / Float(max(1, L.count - 1))
        ) }
        return LinearColour.mix(look.top, look.deep, min(1, max(0, Float(top - i) / Float(max(1, top)))))
    }

    /// A block standing on y0 with its outline.
    mutating func prism(
        _ rings: [[XY]],
        y0: Float,
        height h: Float,
        top: Colour,
        side: Colour,
        outlined: Bool = true,
        into m: WritableKeyPath<StationWorld, MeshData> = \.body
    ) {
        guard let outer = rings.first, outer.count > 2 else { return }
        let y1 = y0 + h
        func ring(_ r: [XY], _ y: Float) -> [V3] {
            r.map { var v = V($0, 0); v.y = y; return v }
        }
        let solid = out[keyPath: m].solid
        out[keyPath: m].solid = m == \.body
        out[keyPath: m].area(rings.map { ring($0, y1) }, top)
        out[keyPath: m].area(rings.map { ring($0, y0) }, up: false, side)
        for (n, r) in rings.enumerated() where r.count > 2 {
            // (seen from outside: the outline counter-clockwise, holes the other way)
            let r = (Triangulation.area(r) > 0) == (n == 0) ? r : r.reversed()
            for k in r.indices {
                let a = V(r[k], 0), b = V(r[(k + 1) % r.count], 0), p = V3(a.x, y0, a.z), q = V3(b.x, y0, b.z), up = V3(
                    0,
                    h,
                    0
                )
                out[keyPath: m].quad(p, q, q + up, p + up, side)
                guard outlined else { continue }
                out.lines.line(p + up, q + up, faint(0.35))
                let c = V(r[(k + 2) % r.count], 0), d = normalizeXZ(b - a), e = normalizeXZ(c - b)
                if d.x * e.x + d.z * e.z < 0.766 { out.lines.line(q, q + up, faint(0.35)) }
            }
        }
        out[keyPath: m].solid = solid
    }
    private func normalizeXZ(_ v: V3) -> V3 {
        let l = hypot(v.x, v.z); return l < 1e-6 ? .zero :
            V3(v.x / l, 0, v.z / l)
    }
    func faint(_ alpha: Float) -> Colour {
        var c = look.outline; c.w = alpha; return c
    }

    /// Standing panels along lines, `h` high.
    mutating func strip(
        _ line: [XY],
        z: Double,
        height h: Float,
        lift: Float = 0,
        _ colour: Colour,
        into m: WritableKeyPath<StationWorld, MeshData> = \.body,
        uvLength: Float = 1,
        uvTop: Float = 1
    ) {
        var run: Float = 0
        for (p, q) in zip(line, line.dropFirst()) {
            let a = V(p, z, lift), b = V(q, z, lift), up = V3(0, h, 0), l = distance(a, b)
            if l < 1e-4 { continue }
            let u0 = run / uvLength, u1 = (run + l) / uvLength
            run += l
            out[keyPath: m].quad(
                a,
                b,
                b + up,
                a + up,
                colour,
                uv: [SIMD2(u0, 0), SIMD2(u1, 0), SIMD2(u1, uvTop), SIMD2(u0, uvTop)]
            )
        }
    }

    /// Upload Rust's XY triangles with the texture axes and normals used by SceneKit.
    mutating func surface(_ face: StationPlan.Face, y: Float, up: Bool, colour: Colour,
                          into mesh: WritableKeyPath<StationWorld, MeshData>, textured: Bool = false)
    {
        let vertices = face.triangles, centre = plan.centre
        func point(_ i: Int) -> V3 {
            V3(vertices[i] - Float(centre.x), y, Float(centre.y) - vertices[i + 1])
        }
        func uv(_ v: V3) -> SIMD2<Float> {
            textured ? SIMD2(v.x, v.z) / 2.4 : .zero
        }
        for i in stride(from: 0, to: vertices.count, by: 6) {
            let a = point(i), b = point(i + (up ? 2 : 4)), c = point(i + (up ? 4 : 2))
            out[keyPath: mesh].triangle(a, b, c, colour, normal: V3(0, up ? 1 : -1, 0), uv: (uv(a), uv(b), uv(c)))
        }
    }

    mutating func slab(_ face: StationPlan.Face, topY: Float, thickness: Float, top: Colour, side: Colour,
                       outline: Bool = false, textured: Bool = false)
    {
        let edges = face.sides, centre = plan.centre, bottom = topY - thickness
        func point(_ i: Int) -> V3 {
            V3(edges[i] - Float(centre.x), bottom, Float(centre.y) - edges[i + 1])
        }
        let solid = out.body.solid
        out.body.solid = outline
        surface(face, y: topY, up: true, colour: top, into: textured ? \.floors : \.body, textured: textured)
        surface(face, y: bottom, up: false, colour: side, into: \.body)
        let lift = V3(0, thickness, 0)
        for i in stride(from: 0, to: edges.count, by: 4) {
            let a = point(i), b = point(i + 2)
            out.body.quad(a, b, b + lift, a + lift, side)
            if outline {
                out.lines.line(a + lift, b + lift, faint(0.35))
                let next = point((i + 6) % edges.count)
                if dot(normalizeXZ(b - a), normalizeXZ(next - b)) < 0.766 { out.lines.line(b, b + lift, faint(0.35)) }
            }
        }
        out.body.solid = solid
    }

    // MARK: - From above

    mutating func overview() {
        let solid = plan.solid
        for lv in plan.levels where plan.onLevel(lv.id) {
            let top = colour(ofLevel: lv.id)
            for (s, face) in zip(plan.shownSlabs(at: lv.id), plan.architecture[lv.id]!.overview) {
                slab(face, topY: Float(s.z * S), thickness: Float(StationPlan.slabT), top: top,
                     side: LinearColour.dim(top, 0.62), outline: true)
            }
        }
        for w in plan.shownWalls("wall") { strip(w.line, z: w.z, height: StationWorld.wallH, look.wall) }
        for w in plan.shownWalls("edge") { strip(w.line, z: w.z, height: StationWorld.kerbH, look.kerb) }
        railings()
        for r in solid.rooms where plan.onLevel(r.level) && plan.lineIn(r.ring) {
            let c = look.room
            prism(
                [r.ring],
                y0: Float(r.z * S) + 0.02,
                height: Float(min(r.height, StationWorld.roomH)),
                top: c,
                side: LinearColour.dim(c, 0.85)
            )
        }
        for t in plan.shownTracks {
            let tram = t.kind == "tram", lift: Float = tram ? 0.04 : 0.15
            let line = t.line.map { V($0, t.z) }
            if !tram { out.body.ribbon(line, 3, look.track) }
            for side: Float in tram ? [0.5, -0.5] : [0.72, -0.72] { out.body.ribbon(
                line,
                0.14,
                offset: side,
                lift: lift,
                look.rail
            ) }
        }
        connectors()
        pins(solid.pins.filter { plan.keeps($0.level, XY($0.x, $0.y)) })
        for sh in solid.shell where sh.kind != "deck" && plan.isAround(sh.ring) {
            let r = Plane.loop(sh.ring)
            for (a, b) in zip(r, r.dropFirst()) { out.lines.line(V(a, sh.base, 0.08), V(b, sh.base, 0.08), faint(0.4)) }
        }
        if plan.model.layoutNote != nil {
            var pane = look.room
            pane.w = 0.34
            for sh in solid.shell { prism(
                [sh.ring] + sh.holes,
                y0: Float(sh.base * S),
                height: Float((sh.top - sh.base) * S),
                top: pane,
                side: pane,
                into: \.shell
            ) }
        }
    }

    mutating func railings() {
        for w in plan.shownWalls("rail") { strip(
            w.line,
            z: w.z,
            height: StationWorld.railH,
            glassColour(0.32),
            into: \.glass
        ) }
    }
    func glassColour(_ alpha: Float) -> Colour {
        var c = look.glass; c.w = alpha; return c
    }

    mutating func pins(_ list: [Solid.Pin]) {
        for p in list {
            let foot = V(p.x, p.y, p.z), c = look.pin
            out.body.bar(foot, foot + V3(0, 1.6, 0), 0.14, c)
            out.body.sphere(foot + V3(0, 1.8, 0), radius: 0.45, c, around: 10, down: 8)
        }
    }
}

nonisolated extension StationPlan {
    /// A place in the scene: metres from the station's middle, x east, y up, z south.
    func scene(_ p: XY, _ z: Double, lift: Float = 0) -> SIMD3<Float> {
        SIMD3(
            Float(p.x - centre.x),
            Float(z * stretch) + lift,
            Float(-(p.y - centre.y))
        )
    }
    func scene(_ p: XYL, lift: Float = 0) -> SIMD3<Float> {
        scene(p.xy, z(p.level), lift: lift)
    }
    /// And back.
    func place(_ v: SIMD3<Float>) -> XY {
        XY(Double(v.x) + centre.x, Double(-v.z) + centre.y)
    }
    /// The floor at a height in the scene.
    func level(atSceneY y: Float) -> Double {
        level(ofHeight: Double(y) / stretch)
    }

    /// The place lies on a floor, or within a metre of its edge.
    func isOnSlab(_ p: XY, z: Double) -> Bool {
        guard let lv = levels.first(where: { abs($0.z - z) < 0.3 }) else { return true }
        func near(_ r: [XY]) -> Bool {
            let l = Plane.loop(r); return zip(l, l.dropFirst()).contains { Plane.distance(
                p,
                $0,
                $1
            ) < 1 }
        }
        return slabs(at: lv.id).contains { s in
            near(s.rings[0]) || s.rings.dropFirst().contains(where: near)
                || (Plane.isInside(p, s.rings[0]) && !s.rings.dropFirst().contains { Plane.isInside(p, $0) })
        }
    }
}
