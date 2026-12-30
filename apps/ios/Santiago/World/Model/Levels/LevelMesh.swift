import Foundation
import simd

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
        var solid = 0 ..< 0, glass = 0 ..< 0
        var low = SIMD3<Double>(repeating: .infinity), high = SIMD3<Double>(repeating: -.infinity)
        /// What one looks into.
        var field: LevelField
        /// Where there is no such ground: on its floors and tracks, and where a flight goes up or down. None over the street.
        var room: LevelField?
        /// How far it is on it to the next thing that stands there: a wall, a block, a flight up.
        var near: LevelField
        /// The floors its stairs lead down to, from the lowest on; of one above the street all between that and it.
        var under: [Int]
    }

    /// Metres of one step: enough for 1 km either way.
    static let step = 1.0 / 32
    /// How high walls are drawn: lower than they are, so that one looks into the corridors.
    static let wall = 2.0, wallWide = 0.24, slab = 0.35, railing = 1.05
    /// Metres between two points of the fields, how far the outline of the deepest floor goes beyond it, and half of what a track takes.
    static let cell = 1.0, margin = 7.0, bed = 2.6
    /// How far a track's bed goes on after its end, and how far beyond its platforms a tunnel is open.
    static let buffer = 8.0, tunnel = 45.0

    private(set) var vertices: [LevelVertex] = [], indices: [UInt32] = [], floors: [Floor] = []
    var bytes: Int { vertices.count * MemoryLayout<LevelVertex>.stride + indices.count * 4 }

    /// - Parameters:
    ///   - offered: the floors, by their numbers; the lowest first
    ///   - scale: from the model's metres to those of a `LocalFrame` round its origin
    ///   - cell: metres between two points of the fields (the tests, whose code isn't optimised, look at the large stations a little coarser)
    init(_ model: Station3D.Model, _ solid: Solid, floors offered: [Double], scale: XY, cell: Double = LevelMesh.cell) {
        let plan = StationPlan(
            model: model,
            solid: solid,
            route: nil,
            showAll: true,
            firstPerson: true,
            wallsOnly: true
        )
        guard !plan.architecture.isEmpty else { return }
        let levels = plan.levels.filter { offered.contains($0.id) }
        let tracks = Dictionary(uniqueKeysWithValues: Dictionary(
            grouping: solid.tracks.filter { $0.kind != "tram" && $0.line.count > 1 },
            by: plan.trackLevel
        ).map { l, all in
            // (a tunnel is looked into at its platforms, not all along)
            (
                l,
                l < 0 ? all.flatMap { Self.pieces(
                    $0,
                    near: plan.slabs(at: l).map { $0.rings[0] }.filter { abs(Triangulation.area($0)) > 100 }
                ) } : all
            )
        }), flights = solid.connectors.filter { $0.kind != "elevator" && $0.pts.count > 1 }
        // (the stops on the street beside a station are the map's own)
        let slabs = Dictionary(uniqueKeysWithValues: levels.map { l in (
            l.id,
            l.id == 0 ? Self.own(plan.slabs(at: 0), tracks[0] ?? []) : plan.slabs(at: l.id)
        ) })
        var all: [XY] = slabs.values.flatMap { $0.flatMap { $0.rings[0] } }
        for l in levels { for t in tracks[l.id] ?? [] { all += t.line } }
        for c in flights { all += c.pts.map { XY($0.x, $0.y) } }
        for r in solid.rooms { all += r.ring }
        let room = Self.margin + Double(LevelField.reach) + Self.buffer
        guard let first = all.first else { return }
        let low = all.reduce(first, simd_min) * scale - room, high = all.reduce(first, simd_max) * scale + room
        // (a grid of a million places at most)
        let empty = LevelField(
            low: low,
            high: high,
            cell: max(cell, ((high.x - low.x) * (high.y - low.y) / 1_000_000).squareRoot())
        )
        func on(_ r: [XY]) -> [XY] {
            r.map { $0 * scale }
        }
        // (a track ends some metres before what stops the trains: its bed goes on up to that)
        func ways(_ l: Double) -> [LevelField.Way] {
            (tracks[l] ?? []).map { (
                on(Self.longer($0.line, by: Self.buffer)),
                Self.bed
            ) }
        }
        func way(_ c: Solid.Connector) -> LevelField.Way {
            (
                c.pts.map { XY($0.x, $0.y) * scale },
                min(2.6, max(1, c.width)) / 2 + 0.2
            )
        }

        var b = Builder(plan: plan, scale: scale)
        for (n, lv) in levels.enumerated() {
            let own = slabs[lv.id] ?? [],
                through = flights
                .filter { c in c.pts.contains { $0.z < lv.z - 0.6 } && c.pts.contains { $0.z > lv.z - 0.7 } },
                stairs = flights.filter { c in c.pts.contains { abs($0.z - lv.z) < 0.8 } },
                blocks = plan.solid.rooms.filter { $0.level == lv.id && $0.ring.count > 2 }.map(\.ring)
            // (a landing by itself, far off in the ground, is no place to look into)
            // (a lift beside its floor belongs to it)
            var lifts: [[XY]] = []
            for c in solid.connectors
                where lv.id >= 0 && c.kind == "elevator" && c.zs.contains(where: { abs($0 - lv.z) < 0.8 })
            {
                guard let p = c.xy,
                      own.contains(where: { Self.isNear([p], $0.rings[0], isRing: true, 2) }) else { continue }
                lifts.append(on([p + XY(-1.2, -1.2), p + XY(1.2, -1.2), p + XY(1.2, 1.2), p + XY(-1.2, 1.2)]))
            }
            func shapes(_ l: Double) -> [[XY]] {
                (slabs[l] ?? [])
                    .filter { l >= 0 || abs(Triangulation.area($0.rings[0])) > 30 }
                    .map { on($0.rings[0]) } + (solid.inside?.fills ?? []).filter { $0.level == l }.map { on($0.ring) }
            }
            // (nothing stands between the eye and it, whatever the depth: so a little room round it is enough)
            let field = lv.id < 0 ? LevelField.outline(
                shapes(lv.id) + blocks.map(on),
                ways: ways(lv.id) + stairs.map(way),
                close: 12,
                margin: min(Self.margin, 3 - lv.z * 0.4),
                least: 60,
                like: empty
            )
                : LevelField.whole(
                    levels.filter { $0.id >= 0 && $0.id <= lv.id }.flatMap { shapes($0.id) } + lifts,
                    ways: levels.filter { $0.id >= 0 && $0.id <= lv.id }.flatMap { ways($0.id) } + stairs
                        .filter { c in c.pts.contains { p in abs(p.z - lv.z) < 0.8 && own.contains { Self.isNear(
                            [XY(p.x, p.y)],
                            $0.rings[0],
                            isRing: true,
                            2
                        ) } } }.map(way),
                    grown: 0.6,
                    shut: 5000,
                    like: empty
                )
            let down = stairs.filter { c in c.pts.contains { $0.z < lv.z - 0.6 } }
            let floor = own.map { s in Solid.Slab(
                level: s.level,
                z: s.z,
                rings: [s.rings[0]] + s.rings.dropFirst().filter { $0.count > 2 }
            ) }
            // (a hole in a floor is open where stairs lead down through it, and a small one always; the others are what the corridors go round)
            let solidly = floor.map { s in [s.rings[0]] + s.rings.dropFirst().filter { !Self.isOpen($0, through) } }
            let under = levels.indices.filter { k in
                let l = levels[k]
                return k < n &&
                    (lv.id > 0 ? l.id >= 0 : down.contains { c in c.pts.contains { abs($0.z - l.z) < 0.8 } })
            }
            let beds = (tracks[lv.id] ?? []).map(\.z)
            var f = Floor(
                id: lv.id,
                z: lv.z,
                soil: min(lv.z - Self.slab - 0.02, (beds.min() ?? .infinity) - 0.12),
                top: lv.id < 0 ? lv.z + Self.wall - 0.04 : lv.z - 0.06,
                field: field,
                near: field,
                under: under
            )
            if lv.id <= 0 { f.room = LevelField.rooms(
                solidly.map { $0.map(on) } + blocks.map { [on($0)] },
                ways: ways(lv.id),
                stairs: stairs.map(way),
                grown: 0.12,
                like: field
            ) }
            let upright = plan.architecture[lv.id]!.walls
                .map { (on($0), Self.wallWide / 2) } + stairs.filter { c in c.pts.contains { $0.z > lv.z + 0.6 } }
                .map(way)
            f.near = LevelField.beside(blocks.map { [on($0)] }, ways: upright, in: f.room, like: field)
            let part = b.floor(lv, floor, tracks[lv.id] ?? [], f)
            f.solid = indices.count ..< indices.count + part.solid.count
            indices += part.solid
            f.glass = indices.count ..< indices.count + part.glass.count
            indices += part.glass
            for i in part
                .solid
            { let v = b.vertices[Int(i)],
                  p = SIMD3(Double(v.x), Double(v.y), Double(v.z)) * Self.step; f.low = simd_min(
                      f.low,
                      p
                  ); f.high = simd_max(f.high, p)
            }
            floors.append(f)
        }
        vertices = b.vertices
    }

    /// The slabs of the street that are the station's: those at its tracks, large ones, and what lies against them.
    private static func own(_ all: [Solid.Slab], _ tracks: [Solid.Track]) -> [Solid.Slab] {
        var mine = all
            .filter { s in abs(Triangulation.area(s.rings[0])) >= 800 || tracks.contains { $0.line.count > 1 && isNear(
                s.rings[0],
                $0.line,
                isRing: false,
                8
            ) } }
        guard !mine.isEmpty else { return all }
        var rest = all.filter { s in !mine.contains { $0.rings[0] == s.rings[0] } }
        while true {
            let new = rest.filter { s in mine.contains { isNear(s.rings[0], $0.rings[0], isRing: true, 3) } }
            guard !new.isEmpty else { return mine }
            mine += new
            rest.removeAll { s in new.contains { $0.rings[0] == s.rings[0] } }
        }
    }

    /// Whether a ring comes as near as that to a line, or to another ring.
    private static func isNear(_ r: [XY], _ line: [XY], isRing: Bool, _ d: Double) -> Bool {
        let a = r.reduce(r[0], simd_min) - d, b = r.reduce(r[0], simd_max) + d
        for k in 0 ..< (isRing ? line.count : line.count - 1) {
            let p = line[k], q = line[(k + 1) % line.count], lo = simd_min(p, q), hi = simd_max(p, q)
            guard lo.x < b.x, hi.x > a.x, lo.y < b.y, hi.y > a.y else { continue }
            for i in r.indices where Plane.distance(r[i], p, q) < d || Plane.distance(
                (r[i] + r[(i + 1) % r.count]) / 2,
                p,
                q
            ) < d || Plane.distance(p, r[i], r[(i + 1) % r.count]) < d { return true }
        }
        return false
    }

    /// What of a track lies at these platforms, or a little beyond.
    private static func pieces(_ t: Solid.Track, near platforms: [[XY]]) -> [Solid.Track] {
        var line: [XY] = [], out: [Solid.Track] = []
        func close() {
            if line.count > 1 { var p = t; p.line = line; out.append(p) }; line = []
        }
        for (n, (a, b)) in zip(t.line, t.line.dropFirst()).enumerated() {
            let steps = max(1, Int((Plane.length(a, b) / 6).rounded(.up)))
            for k in (n == 0 ? 0 : 1) ... steps {
                let p = a + (b - a) * (Double(k) / Double(steps))
                if platforms
                    .contains(where: { isNear([p], $0, isRing: true, tunnel) || Plane.isInside(p, $0) })
                {
                    line.append(p)
                } else { close() }
            }
        }
        close()
        return out
    }

    /// A line that goes on straight at both ends.
    private static func longer(_ l: [XY], by d: Double) -> [XY] {
        guard let a = l.first, let b = l.last, l.count > 1 else { return l }
        func on(_ p: XY, _ from: XY) -> XY {
            let v = p - from, n = simd_length(v); return n > 1e-6 ? p + v / n * d : p
        }
        return [on(a, l[1])] + l + [on(b, l[l.count - 2])]
    }

    private static func isOpen(_ hole: [XY], _ down: [Solid.Connector]) -> Bool {
        let size = abs(Triangulation.area(hole)), flights = down.filter { c in Plane.isInside(
            c.pts.reduce(.zero) { $0 + XY($1.x, $1.y) } / Double(c.pts.count),
            hole
        ) }
        return size < 30 || size < 14 * flights.reduce(0) { $0 + min(2.6, max(1, $1.width)) * zip(
            $1.pts,
            $1.pts.dropFirst()
        ).reduce(0) { $0 + simd_distance(XY($1.0.x, $1.0.y), XY($1.1.x, $1.1.y)) } }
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
        init(plan: StationPlan, scale: XY) {
            (self.plan, self.scale) = (plan, scale)
        }

        private mutating func corner(_ p: V3, _ n: V3, _ tone: LevelTone, _ uv: SIMD2<Double>? = nil) -> UInt32 {
            func short(_ v: Double) -> Int16 {
                Int16(max(-32767, min(32767, v.rounded())))
            }
            let s = LevelMesh.step, t = uv ?? SIMD2(0, (p.z - foot) * 32)
            vertices.append(LevelVertex(
                x: short(p.x * scale.x / s),
                y: short(p.y * scale.y / s),
                z: short(p.z / s),
                tone: tone.rawValue,
                nx: Int8((n.x * 127).rounded()),
                ny: Int8((n.y * 127).rounded()),
                nz: Int8((n.z * 127).rounded()),
                u: short(t.x),
                v: short(t.y)
            ))
            return UInt32(vertices.count - 1)
        }
        private mutating func quad(
            _ a: V3,
            _ b: V3,
            _ c: V3,
            _ d: V3,
            _ tone: LevelTone,
            into list: WritableKeyPath<Builder, [UInt32]> = \.solid
        ) {
            let n0 = cross(b - a, d - a), l = length(n0), m0 = l > 1e-9 ? n0 : cross(c - b, a - b), k = length(m0)
            guard k > 1e-9 else { return }
            let n = m0 / k, i = [corner(a, n, tone), corner(b, n, tone), corner(c, n, tone), corner(d, n, tone)]
            self[keyPath: list] += [i[0], i[1], i[2], i[0], i[2], i[3]]
        }
        private mutating func area(_ rings: [[XY]], z: Double, _ tone: LevelTone) {
            var vertices: [XY: UInt32] = [:]
            for xy in Triangulation.triangles(rings) {
                if let index = vertices[xy] {
                    solid.append(index)
                } else {
                    let index = corner(V3(xy, z), V3(0, 0, 1), tone)
                    vertices[xy] = index
                    solid.append(index)
                }
            }
        }
        /// Its sides, from `low` up to `high`, seen from outside.
        private mutating func sides(_ rings: [[XY]], low: Double, high: Double, _ tone: LevelTone) {
            for (n, r) in rings.enumerated() where r.count > 2 {
                let r = (Triangulation.area(r) > 0) == (n == 0) ? r : r.reversed()
                for k in r.indices { let a = r[k], b = r[(k + 1) % r.count]; if a != b { quad(
                    V3(a, low),
                    V3(b, low),
                    V3(b, high),
                    V3(a, high),
                    tone
                ) } }
            }
        }
        /// A bar between two points, `wide` across and from `low` to `high` over them.
        private mutating func bar(
            _ a: V3,
            _ b: V3,
            wide: Double,
            low: Double,
            high: Double,
            side: LevelTone,
            top: LevelTone,
            longer: Double = 0
        ) {
            var d = V3(b.x - a.x, b.y - a.y, 0)
            let l = length(d)
            guard l > 0.02 else { return }
            d /= l
            let s = V3(-d.y, d.x, 0) * (wide / 2), p = a - d * longer, q = b + d * longer, h = V3(0, 0, high), g = V3(
                0,
                0,
                low
            )
            quad(p - s + h, q - s + h, q + s + h, p + s + h, top)
            quad(p - s + g, q - s + g, q - s + h, p - s + h, side)
            quad(q + s + g, p + s + g, p + s + h, q + s + h, side)
            quad(q - s + g, q + s + g, q + s + h, q - s + h, side)
            quad(p + s + g, p - s + g, p - s + h, p + s + h, side)
        }

        /// Where the ground beside a floor ends: upright, from under the floor to its top.
        private mutating func banks(_ f: Floor) {
            for e in f.room?.edge() ?? [] where f.field.at(e.a) > 0 || f.field.at(e.b) > 0 {
                var at: [UInt32] = []
                for (p, n) in [(e.a, e.na), (e.b, e.nb)] { for z in [f.soil, f.top] { at.append(corner(
                    V3(p / scale, z),
                    V3(SIMD2<Double>(n), 0),
                    .wall
                )) } }
                solid += [at[0], at[2], at[3], at[0], at[3], at[1]]
            }
        }

        /// - Parameters:
        ///   - slabs: those of its floor that are the station's
        ///   - f: where it is looked into: what stands beside that is left out
        mutating func floor(_ lv: Station3D.Level, _ slabs: [Solid.Slab], _ tracks: [Solid.Track],
                            _ f: Floor) -> (solid: [UInt32], glass: [UInt32])
        {
            (solid, glass, foot) = ([], [], lv.z)
            let scale = scale
            func isIn(_ p: XY) -> Bool {
                f.field.at(p * scale) > -0.5
            }
            func isIn(_ r: [XY]) -> Bool {
                isIn(r.reduce(.zero, +) / Double(max(1, r.count)))
            }
            let isPlatform = plan.trackLevels.contains(lv.id), tone: LevelTone = isPlatform ? .platform : .floor,
                thick = isPlatform ? plan.bedDepth(lv.id) + 0.1 : LevelMesh.slab
            for s in slabs {
                area(s.rings, z: lv.z, tone)
                sides(s.rings, low: lv.z - thick, high: lv.z, .side)
            }
            if isPlatform { edges(lv, isIn) }
            for l in plan.architecture[lv.id]!.walls {
                for (a, b) in zip(l, l.dropFirst()) where isIn(a) && isIn(b) { bar(
                    V3(a, lv.z),
                    V3(b, lv.z),
                    wide: LevelMesh.wallWide,
                    low: 0,
                    high: LevelMesh.wall,
                    side: .wall,
                    top: .top,
                    longer: LevelMesh.wallWide / 2
                ) }
            }
            for r in plan.solid.rooms where r.level == lv.id && r.ring.count > 2 && isIn(r.ring) {
                sides([r.ring], low: lv.z, high: lv.z + LevelMesh.wall - 0.1, .room)
                area([r.ring], z: lv.z + LevelMesh.wall - 0.1, .roof)
            }
            for p in plan.solid.inside?.pillars ?? [] where p.level == lv.id && p.ring.count > 2 && isIn(p.ring) {
                sides([p.ring], low: lv.z, high: lv.z + LevelMesh.wall, .pillar)
                area([p.ring], z: lv.z + LevelMesh.wall, .top)
            }
            for t in tracks { track(t); bed(LevelMesh.longer(t.line, by: LevelMesh.buffer), f.soil) }
            for w in plan.solid.walls where w.kind == "rail" && w.level == lv.id { railing(w.line, lv.z, isIn) }
            for (n, c) in plan.solid.connectors.enumerated() {
                if c
                    .kind ==
                    "elevator"
                { if let p = c.xy, isIn(p), c.zs.contains(where: { abs($0 - lv.z) < 0.8 }) { lift(
                    p,
                    lv.z
                ) }; continue }
                guard let lo = c.pts.map(\.z).min(), let hi = c.pts.map(\.z).max(), lo - 0.6 < lv.z, hi + 0.6 > lv.z,
                      c.pts.allSatisfy({ f.field.at(XY(
                          $0.x,
                          $0.y
                      ) * scale) > 0.3 }) else { continue }
                // (the floor goes on under the stairs up)
                if lo > lv.z - 0.6 { bed(
                    c.pts.map { XY($0.x, $0.y) },
                    lv.z - 0.03,
                    half: min(2.6, max(1, c.width)) / 2 + 0.6,
                    tone
                ) }
                if flights[n] == nil {
                    let was = solid
                    solid = []
                    flight(c)
                    flights[n] = solid
                    solid = was
                }
                solid += flights[n]!
            }
            banks(f)
            return (solid, glass)
        }

        /// The ground along a line.
        private mutating func bed(
            _ line: [XY],
            _ z: Double,
            half: Double = LevelMesh.bed + 0.2,
            _ tone: LevelTone = .soil
        ) {
            for (a, b) in zip(line, line.dropFirst()) where Plane.length(a, b) > 0.02 {
                let d = (b - a) / Plane.length(a, b) * half, s = XY(-d.y, d.x), p = a - d * 0.4, q = b + d * 0.4
                quad(V3(p - s, z), V3(q - s, z), V3(q + s, z), V3(p + s, z), tone)
            }
        }

        /// The white line along the platforms' edges.
        private mutating func edges(_ lv: Station3D.Level, _ isIn: (XY) -> Bool) {
            let near = plan.tracks(on: lv.id)
            for run in plan.edgeRuns(lv.id, where: { near.isNear($0, within: 3.2) }) {
                for (a, b) in zip(run, run.dropFirst()) where Plane.length(a, b) >= 0.3 && isIn(a) {
                    let f = (b - a) / Plane.length(a, b), m = (a + b) / 2
                    var n = XY(-f.y, f.x)
                    if !plan.isOnFloor(lv.id, m + n) { n = -n }
                    guard plan.isOnFloor(lv.id, m + n) else { continue }
                    let p = V3(a + n * 0.85, lv.z + 0.02), q = V3(b + n * 0.85, lv.z + 0.02), w = V3(n * 0.18, 0)
                    if dot(cross(q - p, w), V3(0, 0, 1)) > 0 { quad(p, q, q + w, p + w, .line) } else { quad(
                        q,
                        p,
                        p + w,
                        q + w,
                        .line
                    ) }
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
                let i = [
                    corner(V3(a - s, z), up, .track, SIMD2(along * 32, -over)),
                    corner(V3(b - s, z), up, .track, SIMD2((along + l) * 32, -over)),
                    corner(V3(b + s, z), up, .track, SIMD2((along + l) * 32, over)),
                    corner(V3(a + s, z), up, .track, SIMD2(along * 32, over))
                ]
                solid += [i[0], i[1], i[2], i[0], i[2], i[3]]
                along += l
                // (as many sleepers as fit into the numbers)
                if along > 900 { along = 0 }
            }
        }

        private mutating func railing(_ line: [XY], _ z: Double, _ isIn: (XY) -> Bool) {
            for (a, b) in zip(line, line.dropFirst()) where Plane.length(a, b) > 0.02 && isIn(a) && isIn(b) {
                quad(
                    V3(a, z),
                    V3(b, z),
                    V3(b, z + LevelMesh.railing),
                    V3(a, z + LevelMesh.railing),
                    .pane,
                    into: \.glass
                )
                bar(
                    V3(a, z),
                    V3(b, z),
                    wide: 0.07,
                    low: LevelMesh.railing,
                    high: LevelMesh.railing + 0.06,
                    side: .post,
                    top: .post
                )
            }
        }

        private mutating func lift(_ p: XY, _ z: Double) {
            let r = 1.05, h = 2.4, c = [XY(-r, -r), XY(r, -r), XY(r, r), XY(-r, r)].map { p + $0 }
            area([c], z: z + 0.03, .riser)
            for k in 0 ..< 4 {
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
                else if c.kind == "stairs", abs(q.z - p.z) > 0.05 { stairs(
                    p,
                    q,
                    wide: wide,
                    steps: Double(c.steps ?? Int(rise / 0.17)) * abs(q.z - p.z) / rise
                ) } else { ramp(p, q, wide: wide) }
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
            let (lo, hi) = q.z >= p.z ? (p, q) : (q, p), run = V3(hi.x - lo.x, hi.y - lo.y, 0), len = length(run),
                fall = hi.z - lo.z
            guard len > 0.2 else { return }
            let n = max(2, min(Int(steps.rounded()), 40, Int(len / 0.26))), s = V3(-run.y, run.x, 0) / len * (wide / 2),
                thick = min(
                    0.4,
                    fall / 2
                )
            func at(_ f: Double, _ z: Double) -> V3 {
                V3(lo.x + run.x * f, lo.y + run.y * f, z)
            }
            for k in 0 ..< n {
                let f0 = Double(k) / Double(n), f1 = Double(k + 1) / Double(n), z0 = lo.z + fall * f0,
                    z1 = lo.z + fall * f1 + (k == n - 1 ? 0.01 : 0)
                quad(at(f0, z0) + s, at(f0, z0) - s, at(f0, z1) - s, at(f0, z1) + s, .riser)
                quad(at(f0, z1) - s, at(f1, z1) - s, at(f1, z1) + s, at(f0, z1) + s, .step)
            }
            // Its cheeks: a hand higher than the steps.
            let c = s * (1 + 0.16 / wide), up = 0.22
            for k in [-1.0, 1] {
                let a = at(0, lo.z) + c * k, b = at(1, hi.z) + c * k, i = s * (0.24 / wide) * -k
                let a0 = V3(a.x, a.y, lo.z - 0.05), b0 = V3(b.x, b.y, hi.z - thick), a1 = V3(a.x, a.y, lo.z + up),
                    b1 = V3(
                        b.x,
                        b.y,
                        hi.z + up
                    )
                if k < 0 { quad(a0, b0, b1, a1, .side); quad(a1, b1, b1 + i, a1 + i, .side) } else { quad(
                    b0,
                    a0,
                    a1,
                    b1,
                    .side
                ); quad(b1, a1, a1 + i, b1 + i, .side) }
                if k < 0 { quad(b1 + i, a1 + i, V3(a0.x, a0.y, lo.z) + i, V3(b0.x, b0.y, hi.z) + i, .side) }
                else { quad(
                    a1 + i,
                    b1 + i,
                    V3(b0.x, b0.y, hi.z) + i,
                    V3(a0.x, a0.y, lo.z) + i,
                    .side
                ) }
            }
            quad(
                at(1, hi.z - thick) - s,
                at(0, lo.z - 0.05) - s,
                at(0, lo.z - 0.05) + s,
                at(1, hi.z - thick) + s,
                .side
            )
        }

        private mutating func escalator(_ p: V3, _ q: V3, _ dir: String?) {
            let (lo, hi) = q.z >= p.z ? (p, q) : (q, p), run = V3(hi.x - lo.x, hi.y - lo.y, 0), len = length(run)
            guard len > 0.2 else { return }
            let f = (hi - lo) / length(hi - lo), side = V3(-run.y, run.x, 0) / len, half = 0.52, up = V3(0, 0, 0.1),
                s = side * half
            quad(lo - s + up, hi - s + up, hi + s + up, lo + s + up, .belt)
            // Arrows the way it runs.
            if dir == "up" || dir == "down" {
                let l = length(hi - lo), go = dir == "up" ? f : -f, from = dir == "up" ? lo : hi, gap = 1.5,
                    w = side * (dir == "up" ? 0.36 : -0.36), lift = V3(
                        0,
                        0,
                        0.13
                    )
                for k in 0 ..< max(0, Int((l - 0.4) / gap)) {
                    let tip = from + go * (Double(k) * gap + 1.2) + lift, back = go * 0.4, thick = go * 0.24
                    quad(tip - back - thick - w, tip - thick, tip, tip - back - w, .arrow)
                    quad(tip - thick, tip - back - thick + w, tip - back + w, tip, .arrow)
                }
            }
            for k in [-1.0, 1] {
                let i = side * (half * k), o = side * ((half + 0.16) * k), low = V3(0, 0, -0.75), top = V3(0, 0, 0.95)
                if k < 0 { quad(lo + o + low, hi + o + low, hi + o + top, lo + o + top, .side); quad(
                    hi + i,
                    lo + i,
                    lo + i + top,
                    hi + i + top,
                    .side
                ) } else { quad(hi + o + low, lo + o + low, lo + o + top, hi + o + top, .side); quad(
                    lo + i,
                    hi + i,
                    hi + i + top,
                    lo + i + top,
                    .side
                ) }
                if k < 0 { quad(lo + o + top, hi + o + top, hi + i + top, lo + i + top, .rail) } else { quad(
                    lo + i + top,
                    hi + i + top,
                    hi + o + top,
                    lo + o + top,
                    .rail
                ) }
                for (e, n) in [(lo, -1.0), (hi, 1.0)] {
                    let a = e + (k * n > 0 ? i : o), b = e + (k * n > 0 ? o : i)
                    quad(b + low, a + low, a + top, b + top, .side)
                }
            }
        }
    }
}
