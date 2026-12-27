import Foundation
import simd

/// What a face of a level is made of: `LevelShader`'s table has the same order.
nonisolated enum LevelTone: UInt8, Sendable, CaseIterable {
    case floor, platform, side, wall, top, room, roof, step, riser, belt, arrow, rail, track, line, post, pane, pillar, rim, soil
    /// The ground cut open between the corridors, and the street beside a hall.
    case earth
}

/// A corner as the graphics chip gets it: 16 bytes.
nonisolated struct LevelVertex: BitwiseCopyable, Equatable, Sendable {
    /// Steps of `LevelMesh.step` round the model's origin, and over level 0.
    var x: Int16 = 0, y: Int16 = 0, z: Int16 = 0
    var tone: UInt8 = 0, pad: UInt8 = 0
    var nx: Int8 = 0, ny: Int8 = 0, nz: Int8 = 127, pad2: Int8 = 0
    /// Of a track: 1/32 m along, 1/512 of half the gauge across. Of all else `v` is the height over the floor, 1/32 m.
    var u: Int16 = 0, v: Int16 = 0
}

/// All floors of a station as triangles (docs/world-levels.md): from the tour's model, at true heights, and open above. Made in one go, away from the main thread.
nonisolated struct LevelMesh: Sendable {
    typealias XY = SIMD2<Double>
    typealias Solid = Station3D.Solid

    /// One floor: its triangles, of what is solid and of what is glass (corners of `indices`).
    struct Floor: Sendable {
        var id: Double, z: Double
        /// The ground between its corridors: under its floor, or under its tracks.
        var soil: Double
        /// How high the ground goes on beside the floor: a man's height over it, cut through there as the walls are; on the street to its foot.
        var top: Double
        var solid = 0..<0, glass = 0..<0
        var low = SIMD3<Double>(repeating: .infinity), high = SIMD3<Double>(repeating: -.infinity)
        /// What one looks into, and where its ground is open for the stairs down.
        var field: LevelField, open: LevelField
        /// Where there is no such ground: on its floors and tracks, and where a flight goes up.
        var room: LevelField
        /// The floors its stairs lead down to, from the lowest on; of one above the street all between that and it.
        var under: [Int]
    }

    /// Metres of one step: enough for 1 km either way.
    static let step = 1.0 / 32
    /// How high walls are drawn: lower than they are, so that one looks into the corridors.
    static let wall = 2.0, wallWide = 0.24, slab = 0.35, railing = 1.05
    /// Metres between two points of the fields.
    static let cell = 1.0

    private(set) var vertices: [LevelVertex] = [], indices: [UInt32] = [], floors: [Floor] = []
    var bytes: Int { vertices.count * MemoryLayout<LevelVertex>.stride + indices.count * 4 }

    /// - Parameters:
    ///   - offered: the floors, by their numbers; the lowest first
    ///   - scale: from the model's metres to those of a `LocalFrame` round its origin
    init(_ model: Station3D.Model, _ solid: Solid, floors offered: [Double], scale: XY) {
        let plan = StationPlan(model: model, solid: solid, route: nil, showAll: true, firstPerson: true)
        var b = Builder(plan: plan, scale: scale)
        let levels = plan.levels.filter { offered.contains($0.id) }
        var parts: [(solid: [UInt32], glass: [UInt32])] = []
        for lv in levels { parts.append(b.floor(lv)) }
        vertices = b.vertices
        let all = solid.slabs.flatMap { $0.rings.first ?? [] } + solid.tracks.filter { $0.kind != "tram" }.flatMap(\.line), room = 40.0
        guard let first = all.first else { return }
        let low = all.reduce(first, simd_min) * scale - room, high = all.reduce(first, simd_max) * scale + room
        // (a grid of a million places at most)
        let cell = max(Self.cell, ((high.x - low.x) * (high.y - low.y) / 1_000_000).squareRoot())
        for (n, lv) in levels.enumerated() {
            let shown = lv.id <= 0 ? [lv] : levels.filter { $0.id >= 0 && $0.id <= lv.id }, deep = max(0, -lv.z)
            let shapes = shown.flatMap { l in plan.slabs(at: l.id).map { $0.rings[0].map { $0 * scale } } + (solid.inside?.fills ?? []).filter { $0.level == l.id }.map { $0.ring.map { $0 * scale } } }
            let ways = shown.flatMap { l in solid.tracks.filter { $0.kind != "tram" && plan.trackLevel($0) == l.id }.map { ($0.line.map { $0 * scale }, 2.6) } }
            // (nothing stands between the eye and it, whatever the depth: so a little room round it is enough)
            let field = lv.id < 0 ? LevelField.outline(shapes, ways: ways, close: 12, margin: min(7, 3 + deep * 0.4), low: low, high: high, cell: cell)
                : LevelField.round(shapes, ways: ways, close: lv.id > 0 ? 3 : 10, margin: lv.id > 0 ? 1 : 0.5, low: low, high: high, cell: cell)
            let flights = solid.connectors.filter { c in c.kind != "elevator" && c.pts.count > 1 }
            let down = flights.filter { c in c.pts.contains { $0.z < lv.z - 0.6 } && c.pts.contains { $0.z > lv.z - 0.6 } }
            let up = flights.filter { c in c.pts.contains { abs($0.z - lv.z) < 0.8 } }
            let room = plan.slabs(at: lv.id).map { $0.rings[0].map { $0 * scale } } + plan.solid.rooms.filter { $0.level == lv.id && $0.ring.count > 2 }.map { $0.ring.map { $0 * scale } }
            let walks = up.map { c in (c.pts.map { XY($0.x, $0.y) * scale }, min(2.6, max(1, c.width)) / 2 + 0.2) }
            let holes = plan.slabs(at: lv.id).flatMap { $0.rings.dropFirst().map { $0.map { $0 * scale } } }
            let wells = down.map { c -> ([XY], Double) in (Self.below(c.pts, lv.z - 0.1).map { XY($0.x, $0.y) * scale }, min(2.6, max(1, c.width)) / 2) }.filter { $0.0.count > 1 }
            let beds = solid.tracks.filter { $0.kind != "tram" && plan.trackLevel($0) == lv.id }.map(\.z)
            let under = levels.indices.filter { k in
                let l = levels[k]
                if k >= n { return false }
                return lv.id > 0 ? l.id >= 0 : down.contains { c in c.pts.contains { abs($0.z - l.z) < 0.8 } }
            }
            let tubes = solid.tracks.filter { $0.kind != "tram" && plan.trackLevel($0) == lv.id }.map { ($0.line.map { $0 * scale }, lv.id < 0 ? 2.5 : 1.7) }
            var f = Floor(id: lv.id, z: lv.z, soil: min(lv.z - Self.slab - 0.02, (beds.min() ?? .infinity) - 0.12), top: lv.id < 0 ? lv.z + Self.wall - 0.04 : lv.z - 0.06, field: field,
                          open: LevelField.exact(lv.id > 0 ? [] : holes, ways: lv.id > 0 ? [] : wells, grown: 0.05, like: field),
                          room: LevelField.exact(lv.id > 0 ? [] : room, ways: lv.id > 0 ? [] : tubes + walks, grown: 0.12, like: field), under: under)
            if lv.id <= 0 { parts[n].solid += b.banks(f); vertices = b.vertices }
            f.solid = indices.count..<indices.count + parts[n].solid.count
            indices += parts[n].solid
            f.glass = indices.count..<indices.count + parts[n].glass.count
            indices += parts[n].glass
            for i in indices[f.solid] { let v = vertices[Int(i)], p = SIMD3(Double(v.x), Double(v.y), Double(v.z)) * Self.step; f.low = simd_min(f.low, p); f.high = simd_max(f.high, p) }
            floors.append(f)
        }
    }

    /// The part of a flight that lies lower than this.
    static func below(_ pts: [SIMD3<Double>], _ z: Double) -> [SIMD3<Double>] {
        var out: [SIMD3<Double>] = []
        for (a, b) in zip(pts, pts.dropFirst()) {
            if a.z <= z, out.isEmpty { out.append(a) }
            if (a.z > z) != (b.z > z) { out.append(a + (b - a) * ((z - a.z) / (b.z - a.z))) }
            if b.z <= z { out.append(b) }
        }
        return out
    }

    // MARK: -

    private struct Builder {
        typealias V3 = SIMD3<Double>
        let plan: StationPlan, scale: XY
        var vertices: [LevelVertex] = [], solid: [UInt32] = [], glass: [UInt32] = []
        /// The floor `v` is counted from.
        private var foot = 0.0
        /// Flights are the same on each of their floors: made once.
        private var flights: [Int: [UInt32]] = [:]
        init(plan: StationPlan, scale: XY) { (self.plan, self.scale) = (plan, scale) }

        private mutating func corner(_ p: V3, _ n: V3, _ tone: LevelTone, _ uv: SIMD2<Double>? = nil) -> UInt32 {
            func short(_ v: Double) -> Int16 { Int16(max(-32767, min(32767, v.rounded()))) }
            let s = LevelMesh.step, t = uv ?? SIMD2(0, (p.z - foot) * 32)
            vertices.append(LevelVertex(x: short(p.x * scale.x / s), y: short(p.y * scale.y / s), z: short(p.z / s), tone: tone.rawValue,
                                        nx: Int8((n.x * 127).rounded()), ny: Int8((n.y * 127).rounded()), nz: Int8((n.z * 127).rounded()), u: short(t.x), v: short(t.y)))
            return UInt32(vertices.count - 1)
        }
        private mutating func quad(_ a: V3, _ b: V3, _ c: V3, _ d: V3, _ tone: LevelTone, into list: WritableKeyPath<Builder, [UInt32]> = \.solid) {
            let n0 = cross(b - a, d - a), l = length(n0), m0 = l > 1e-9 ? n0 : cross(c - b, a - b), k = length(m0)
            guard k > 1e-9 else { return }
            let n = m0 / k, i = [corner(a, n, tone), corner(b, n, tone), corner(c, n, tone), corner(d, n, tone)]
            self[keyPath: list] += [i[0], i[1], i[2], i[0], i[2], i[3]]
        }
        private mutating func area(_ rings: [[XY]], z: Double, _ tone: LevelTone) {
            var at: [UInt32] = []
            for r in rings { for p in r { at.append(corner(V3(p, z), V3(0, 0, 1), tone)) } }
            for t in Triangulation.triangles(rings) { solid += [at[t.0], at[t.1], at[t.2]] }
        }
        /// Its sides, from `low` up to `high`, seen from outside.
        private mutating func sides(_ rings: [[XY]], low: Double, high: Double, _ tone: LevelTone) {
            for (n, r) in rings.enumerated() where r.count > 2 {
                let r = (Triangulation.area(r) > 0) == (n == 0) ? r : r.reversed()
                for k in r.indices { let a = r[k], b = r[(k + 1) % r.count]; if a != b { quad(V3(a, low), V3(b, low), V3(b, high), V3(a, high), tone) } }
            }
        }
        /// A bar between two points, `wide` across and from `low` to `high` over them.
        private mutating func bar(_ a: V3, _ b: V3, wide: Double, low: Double, high: Double, side: LevelTone, top: LevelTone, longer: Double = 0) {
            var d = V3(b.x - a.x, b.y - a.y, 0)
            let l = length(d)
            guard l > 0.02 else { return }
            d /= l
            let s = V3(-d.y, d.x, 0) * (wide / 2), p = a - d * longer, q = b + d * longer, h = V3(0, 0, high), g = V3(0, 0, low)
            quad(p - s + h, q - s + h, q + s + h, p + s + h, top)
            quad(p - s + g, q - s + g, q - s + h, p - s + h, side)
            quad(q + s + g, p + s + g, p + s + h, q + s + h, side)
            quad(q - s + g, q + s + g, q + s + h, q - s + h, side)
            quad(p + s + g, p - s + g, p - s + h, p + s + h, side)
        }

        /// Where the ground beside a floor ends: upright, from under the floor to its top.
        mutating func banks(_ f: Floor) -> [UInt32] {
            (solid, foot) = ([], f.z)
            for e in f.room.edge() where f.field.at(e.a) > 0 || f.field.at(e.b) > 0 {
                var at: [UInt32] = []
                for (p, n) in [(e.a, e.na), (e.b, e.nb)] { for z in [f.soil, f.top] { at.append(corner(V3(p / scale, z), V3(SIMD2<Double>(n), 0), .wall)) } }
                solid += [at[0], at[2], at[3], at[0], at[3], at[1]]
            }
            return solid
        }

        mutating func floor(_ lv: Station3D.Level) -> (solid: [UInt32], glass: [UInt32]) {
            (solid, glass, foot) = ([], [], lv.z)
            let isPlatform = plan.trackLevels.contains(lv.id), tone: LevelTone = isPlatform ? .platform : .floor, thick = isPlatform ? plan.bedDepth(lv.id) + 0.1 : LevelMesh.slab
            for s in plan.slabs(at: lv.id) {
                area(s.rings, z: lv.z, tone)
                sides(s.rings, low: lv.z - thick, high: lv.z, .side)
            }
            edges(lv)
            for l in plan.openWalls[lv.id] ?? [] where l.count > 1 {
                for (a, b) in zip(l, l.dropFirst()) { bar(V3(a, lv.z), V3(b, lv.z), wide: LevelMesh.wallWide, low: 0, high: LevelMesh.wall, side: .wall, top: .top, longer: LevelMesh.wallWide / 2) }
            }
            for r in plan.solid.rooms where r.level == lv.id && r.ring.count > 2 {
                sides([r.ring], low: lv.z, high: lv.z + LevelMesh.wall - 0.1, .room)
                area([r.ring], z: lv.z + LevelMesh.wall - 0.1, .roof)
            }
            for p in plan.solid.inside?.pillars ?? [] where p.level == lv.id && p.ring.count > 2 {
                sides([p.ring], low: lv.z, high: lv.z + LevelMesh.wall, .pillar)
                area([p.ring], z: lv.z + LevelMesh.wall, .top)
            }
            for t in plan.solid.tracks where t.kind != "tram" && plan.trackLevel(t) == lv.id { track(t) }
            for w in plan.solid.walls where w.kind == "rail" && w.level == lv.id { railing(w.line, lv.z) }
            for (n, c) in plan.solid.connectors.enumerated() {
                if c.kind == "elevator" { if let p = c.xy, c.zs.contains(where: { abs($0 - lv.z) < 0.8 }) { lift(p, lv.z) }; continue }
                guard let lo = c.pts.map(\.z).min(), let hi = c.pts.map(\.z).max(), lo - 0.6 < lv.z, hi + 0.6 > lv.z else { continue }
                if flights[n] == nil {
                    let was = solid
                    solid = []
                    flight(c)
                    flights[n] = solid
                    solid = was
                }
                solid += flights[n]!
            }
            return (solid, glass)
        }

        /// The white line along the platforms' edges.
        private mutating func edges(_ lv: Station3D.Level) {
            guard plan.trackLevels.contains(lv.id) else { return }
            let near = plan.tracks(on: lv.id)
            for run in plan.edgeRuns(lv.id, where: { near.isNear($0, within: 3.2) }) {
                for (a, b) in zip(run, run.dropFirst()) where Plane.length(a, b) >= 0.3 {
                    let f = (b - a) / Plane.length(a, b), m = (a + b) / 2
                    var n = XY(-f.y, f.x)
                    if !plan.isOnFloor(lv.id, m + n) { n = -n }
                    guard plan.isOnFloor(lv.id, m + n) else { continue }
                    let p = V3(a + n * 0.85, lv.z + 0.02), q = V3(b + n * 0.85, lv.z + 0.02), w = V3(n * 0.18, 0)
                    if dot(cross(q - p, w), V3(0, 0, 1)) > 0 { quad(p, q, q + w, p + w, .line) } else { quad(q, p, p + w, q + w, .line) }
                }
            }
        }

        private mutating func track(_ t: Solid.Track) {
            var along = 0.0
            let half = 1.6, over = 512 * half / 0.7175
            for (a, b) in zip(t.line, t.line.dropFirst()) {
                let l = Plane.length(a, b)
                guard l > 0.02 else { continue }
                let f = (b - a) / l, s = XY(-f.y, f.x) * half, up = V3(0, 0, 1), z = t.z + 0.1
                let i = [corner(V3(a - s, z), up, .track, SIMD2(along * 32, -over)), corner(V3(b - s, z), up, .track, SIMD2((along + l) * 32, -over)),
                         corner(V3(b + s, z), up, .track, SIMD2((along + l) * 32, over)), corner(V3(a + s, z), up, .track, SIMD2(along * 32, over))]
                solid += [i[0], i[1], i[2], i[0], i[2], i[3]]
                along += l
                // (as many sleepers as fit into the numbers)
                if along > 900 { along = 0 }
            }
        }

        private mutating func railing(_ line: [XY], _ z: Double) {
            for (a, b) in zip(line, line.dropFirst()) where Plane.length(a, b) > 0.02 {
                quad(V3(a, z), V3(b, z), V3(b, z + LevelMesh.railing), V3(a, z + LevelMesh.railing), .pane, into: \.glass)
                bar(V3(a, z), V3(b, z), wide: 0.07, low: LevelMesh.railing, high: LevelMesh.railing + 0.06, side: .post, top: .post)
            }
        }

        private mutating func lift(_ p: XY, _ z: Double) {
            let r = 1.05, h = 2.4, c = [XY(-r, -r), XY(r, -r), XY(r, r), XY(-r, r)].map { p + $0 }
            area([c], z: z + 0.03, .riser)
            for k in 0..<4 {
                let a = c[k], b = c[(k + 1) % 4]
                quad(V3(a, z), V3(b, z), V3(b, z + h), V3(a, z + h), .pane, into: \.glass)
                bar(V3(a, z), V3(b, z), wide: 0.14, low: h, high: h + 0.12, side: .post, top: .post, longer: 0.07)
                let i = (p - a) / length(p - a) * 0.1
                bar(V3(a - i, z), V3(a + i, z), wide: 0.2, low: 0, high: h, side: .post, top: .post)
            }
        }

        private mutating func flight(_ c: Solid.Connector) {
            guard let a = c.pts.first, let b = c.pts.last else { return }
            let rise = max(1e-3, abs(b.z - a.z)), was = foot
            defer { foot = was }
            foot = min(a.z, b.z)
            for (p, q) in zip(c.pts, c.pts.dropFirst()) where distance(p, q) >= 0.05 {
                let wide = min(max(1, c.width), 2.6)
                if c.kind == "escalator", abs(q.z - p.z) > 0.05 { escalator(p, q, c.dir) }
                else if c.kind == "stairs", abs(q.z - p.z) > 0.05 { stairs(p, q, wide: wide, steps: Double(c.steps ?? Int(rise / 0.17)) * abs(q.z - p.z) / rise) }
                else { ramp(p, q, wide: wide) }
            }
        }

        private mutating func ramp(_ p: V3, _ q: V3, wide: Double) {
            let d = XY(q.x - p.x, q.y - p.y), l = length(d)
            guard l > 0.02 else { return }
            let s = V3(XY(-d.y, d.x) / l * (wide / 2), 0), up = V3(0, 0, 0.03), t = V3(0, 0, -0.35)
            quad(p - s + up, q - s + up, q + s + up, p + s + up, .step)
            quad(p - s + t, q - s + t, q - s + up, p - s + up, .side)
            quad(q + s + t, p + s + t, p + s + up, q + s + up, .side)
        }

        private mutating func stairs(_ p: V3, _ q: V3, wide: Double, steps: Double) {
            let (lo, hi) = q.z >= p.z ? (p, q) : (q, p), run = V3(hi.x - lo.x, hi.y - lo.y, 0), len = length(run), fall = hi.z - lo.z
            guard len > 0.2 else { return }
            let n = max(2, min(Int(steps.rounded()), 40, Int(len / 0.26))), s = V3(-run.y, run.x, 0) / len * (wide / 2), thick = min(0.4, fall / 2)
            func at(_ f: Double, _ z: Double) -> V3 { V3(lo.x + run.x * f, lo.y + run.y * f, z) }
            for k in 0..<n {
                let f0 = Double(k) / Double(n), f1 = Double(k + 1) / Double(n), z0 = lo.z + fall * f0, z1 = lo.z + fall * f1 + (k == n - 1 ? 0.01 : 0)
                quad(at(f0, z0) + s, at(f0, z0) - s, at(f0, z1) - s, at(f0, z1) + s, .riser)
                quad(at(f0, z1) - s, at(f1, z1) - s, at(f1, z1) + s, at(f0, z1) + s, .step)
            }
            // Its cheeks: a hand higher than the steps.
            let c = s * (1 + 0.16 / wide), up = 0.22
            for k in [-1.0, 1] {
                let a = at(0, lo.z) + c * k, b = at(1, hi.z) + c * k, i = s * (0.24 / wide) * -k
                let a0 = V3(a.x, a.y, lo.z - 0.05), b0 = V3(b.x, b.y, hi.z - thick), a1 = V3(a.x, a.y, lo.z + up), b1 = V3(b.x, b.y, hi.z + up)
                if k < 0 { quad(a0, b0, b1, a1, .side); quad(a1, b1, b1 + i, a1 + i, .side) } else { quad(b0, a0, a1, b1, .side); quad(b1, a1, a1 + i, b1 + i, .side) }
                if k < 0 { quad(b1 + i, a1 + i, V3(a0.x, a0.y, lo.z) + i, V3(b0.x, b0.y, hi.z) + i, .side) } else { quad(a1 + i, b1 + i, V3(b0.x, b0.y, hi.z) + i, V3(a0.x, a0.y, lo.z) + i, .side) }
            }
            quad(at(1, hi.z - thick) - s, at(0, lo.z - 0.05) - s, at(0, lo.z - 0.05) + s, at(1, hi.z - thick) + s, .side)
        }

        private mutating func escalator(_ p: V3, _ q: V3, _ dir: String?) {
            let (lo, hi) = q.z >= p.z ? (p, q) : (q, p), run = V3(hi.x - lo.x, hi.y - lo.y, 0), len = length(run)
            guard len > 0.2 else { return }
            let f = (hi - lo) / length(hi - lo), side = V3(-run.y, run.x, 0) / len, half = 0.52, up = V3(0, 0, 0.1), s = side * half
            quad(lo - s + up, hi - s + up, hi + s + up, lo + s + up, .belt)
            // Arrows the way it runs.
            if dir == "up" || dir == "down" {
                let l = length(hi - lo), go = dir == "up" ? f : -f, from = dir == "up" ? lo : hi, gap = 1.5, w = side * (dir == "up" ? 0.36 : -0.36), lift = V3(0, 0, 0.13)
                for k in 0..<max(0, Int((l - 0.4) / gap)) {
                    let tip = from + go * (Double(k) * gap + 1.2) + lift, back = go * 0.4, thick = go * 0.24
                    quad(tip - back - thick - w, tip - thick, tip, tip - back - w, .arrow)
                    quad(tip - thick, tip - back - thick + w, tip - back + w, tip, .arrow)
                }
            }
            for k in [-1.0, 1] {
                let i = side * (half * k), o = side * ((half + 0.16) * k), low = V3(0, 0, -0.75), top = V3(0, 0, 0.95)
                if k < 0 { quad(lo + o + low, hi + o + low, hi + o + top, lo + o + top, .side); quad(hi + i, lo + i, lo + i + top, hi + i + top, .side) }
                else { quad(hi + o + low, lo + o + low, lo + o + top, hi + o + top, .side); quad(lo + i, hi + i, hi + i + top, lo + i + top, .side) }
                if k < 0 { quad(lo + o + top, hi + o + top, hi + i + top, lo + i + top, .rail) } else { quad(lo + i + top, hi + i + top, hi + o + top, lo + o + top, .rail) }
                for (e, n) in [(lo, -1.0), (hi, 1.0)] {
                    let a = e + (k * n > 0 ? i : o), b = e + (k * n > 0 ? o : i)
                    quad(b + low, a + low, a + top, b + top, .side)
                }
            }
        }
    }
}
