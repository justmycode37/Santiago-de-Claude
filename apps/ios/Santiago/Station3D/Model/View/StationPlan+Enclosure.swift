import Foundation

/// First person: the walls of the floors with gaps where one walks through, how high the ceilings hang, and which wall
/// stands between two places.
nonisolated extension StationPlan {
    static let railing = -2

    struct Face: Decodable, Sendable {
        let triangles: [Float]
        let sides: [Float]
    }

    struct Storey: Decodable, Sendable {
        struct Shop: Decodable, Sendable { let i: Int, lines: [[XY]] }
        struct Front: Decodable, Sendable { let i: Int, line: [XY] }
        let id: Double, over: Double?, height: Double, thickness: Double
        let walls: [[XY]]
        let shops: [Shop], fronts: [Front]
        let overview: [Face], floors: [Face], ceilings: [Face], fills: [Face]
    }

    private struct Envelope: Encodable {
        struct Slab: Encodable { let rings: [[XY]], z: Double, hidden: Bool }
        struct Room: Encodable { let i: Int, ring: [XY] }
        struct Pin: Encodable { let i: Int, at: XY }
        struct Passage: Encodable { let pts: [SIMD3<Double>], width: Double, ramp: Bool, hidden: Bool }
        struct Floor: Encodable {
            let id: Double, z: Double, track: Bool, hidden: Bool
            let slabs: [Slab]
            var rooms: [Room] = []
            var walls: [[XY]] = [], measured: [[XY]] = [], tracks: [[XY]] = [], fills: [[XY]] = []
            var pins: [Pin] = []
        }
        let detail: Bool, overview: Bool, wallsOnly: Bool
        var levels: [Floor] = []
        var nodes: [SIMD4<Double>] = [], links: [[Int]] = [], route: [SIMD4<Double>] = []
        var connectors: [Passage] = [], lifts: [SIMD4<Double>] = []
    }

    /// Only geometry and indices go to the shared renderer. Names, materials and colours stay here.
    func envelope(wallsOnly: Bool) -> [Storey]? {
        func node(_ p: XYL) -> SIMD4<Double> {
            SIMD4(p.x, p.y, p.level, z(p.level))
        }
        var request = Envelope(detail: firstPerson, overview: !firstPerson, wallsOnly: wallsOnly)
        request.route = route?.points.map(node) ?? []
        for level in levels {
            let id = level.id
            let surfaces = slabs(at: id).map { Envelope.Slab(rings: $0.rings, z: $0.z, hidden: !lineIn($0.rings[0])) }
            var floor = Envelope.Floor(id: id, z: level.z, track: trackLevels.contains(id),
                                       hidden: !onLevel(id), slabs: surfaces)
            for (i, room) in solid.rooms.enumerated() where room.level == id && lineIn(room.ring) {
                floor.rooms.append(.init(i: i, ring: room.ring))
            }
            if firstPerson {
                floor.walls = solid.walls.filter {
                    $0.level == id && ($0.kind == "wall" || (id >= 0 && $0.kind == "edge")) && lineIn($0.line)
                }.map(\.line)
                floor.measured = (solid.inside?.walls ?? []).filter { $0.level == id && lineIn($0.line) }.map(\.line)
                floor.fills = (solid.inside?.fills ?? []).filter { $0.level == id && lineIn($0.ring) }.map(\.ring)
                floor.tracks = solid.tracks.filter { trackLevel($0) == id }.map(\.line)
                for (i, pin) in solid.pins.enumerated() where pin.level == id && isShown(XY(pin.x, pin.y)) {
                    floor.pins.append(.init(i: i, at: XY(pin.x, pin.y)))
                }
            }
            request.levels.append(floor)
        }
        if firstPerson {
            let nodes = model.graph.nodes
            request.nodes = nodes.map(node)
            request.links = model.graph.edges.filter {
                !$0.inferred && nodes.indices.contains($0.a) && nodes.indices.contains($0.b)
            }.map { [$0.a, $0.b] }
            for c in solid.connectors {
                if c.kind == "elevator" {
                    if let p = c.xy, isShown(p), let low = c.zs.min(), let high = c.zs.max() {
                        request.lifts.append(SIMD4(p.x, p.y, low, high))
                    }
                } else {
                    let hidden = !c.pts.contains { isShown(XY($0.x, $0.y)) }
                    request.connectors.append(.init(pts: c.pts, width: c.width, ramp: c.kind == "ramp", hidden: hidden))
                }
            }
        }
        return Rules.ask(.architecture, ["plan": request])
    }

    func levelOver(_ id: Double) -> Station3D.Level? {
        architecture[id]?.over.flatMap { level($0) }
    }
    func roomHeight(_ id: Double) -> Double {
        architecture[id]!.height
    }

    /// Pieces of a line, about 2 m each, for which a test holds; `offset` metres to its left.
    static func runs(of line: [XY], closed: Bool, offset: Double = 0,
                     where test: (_ middle: XY, _ normal: XY) -> Bool) -> [[XY]]
    {
        var out: [[XY]] = [], run: [XY] = []
        func flush() {
            if run.count > 1 { out.append(run) }; run = []
        }
        for k in 0 ..< (closed ? line.count : max(0, line.count - 1)) {
            let a = line[k], b = line[(k + 1) % line.count], L = Plane.length(a, b)
            if L < 0.05 { continue }
            let nrm = XY(-(b.y - a.y), b.x - a.x) / L, n = max(1, Int((L / 2).rounded(.up)))
            for j in 0 ..< n {
                let f0 = Double(j) / Double(n), f1 = Double(j + 1) / Double(n)
                if test(a + (b - a) * ((f0 + f1) / 2), nrm) {
                    if run.isEmpty { run.append(a + (b - a) * f0 + nrm * offset) }
                    run.append(a + (b - a) * f1 + nrm * offset)
                } else { flush() }
            }
        }
        flush()
        return out
    }
    func edgeRuns(_ level: Double, where near: (XY) -> Bool) -> [[XY]] {
        shownSlabs(at: level).flatMap { Self.runs(of: $0.rings[0], closed: true) { p, _ in near(p) } }
    }

    func shownWalls(_ kind: String) -> [Solid.Wall] {
        solid.walls
            .filter { $0.kind == kind && onLevel($0.level) && lineIn($0.line) }
    }

    /// The walls of each floor with their doorways.
    func enclose() {
        let av = solid.inside
        for lv in levels where onLevel(lv.id) {
            let open = architecture[lv.id]!.walls
            let pillars = (av?.pillars ?? []).filter { $0.level == lv.id && lineIn($0.ring) }
                .map { Plane.loop($0.ring) }
            let keepOff = shownWalls("rail").filter { $0.level == lv.id }.map(\.line) + liftBoxes(z: lv.z, r: 0.95)
            let shops = blocks.filter { solid.rooms[$0].level == lv.id }
            walls[lv.id] = Self.grid(open + pillars + keepOff + shops.map { Plane.loop(solid.rooms[$0].ring) },
                                     tags: open.map { _ in -1 } + pillars.map { _ in -1 } + keepOff
                                         .map { _ in Self.railing } + shops)
        }
    }

    /// Whether a wall stands between two places on a floor. `whole`: up to the second place itself, railings too; else
    /// the last 80 cm count as reached and `room`'s own walls do not hide it.
    func wallBetween(_ a: XY, _ b: XY, level: Double, room: Int? = nil, whole: Bool = false) -> Bool {
        guard let W = walls[level] else { return false }
        let L = Plane.length(a, b)
        if L < (whole ? 0.01 : 1) { return false }
        let q = whole ? b : a + (b - a) * max(0, (L - 0.8) / L)
        return W.first(from: a, to: q) { s in
            !((room != nil && s.tag == room) || (!whole && s.tag == Self.railing)) && Plane.crosses(a, q, s.a, s.b)
        } != nil
    }

    /// The place moved out of shops and at least `d` metres off the walls.
    func clearOfWalls(_ p: XY, level: Double, _ d: Double) -> XY {
        guard let W = walls[level.rounded()] else { return p }
        var p = p
        if let i = room(at: p, level.rounded()) {
            let r = Plane.loop(solid.rooms[i].ring)
            let q = zip(r, r.dropFirst()).map { a, b in a + (b - a) * Plane.along(p, a, b) }
                .min { Plane.length($0, p) < Plane.length(
                    $1,
                    p
                ) } ?? p
            p = q + (q - p) / max(Plane.length(p, q), 1e-4) * d
        }
        for _ in 0 ..< 2 {
            var push = XY.zero, best = 0.0
            W.each(around: p, within: d) { s in
                let e = s.b - s.a, len = hypot(e.x, e.y)
                if len < 1e-6 { return }
                let v = p - (s.a + e * Plane.along(p, s.a, s.b)), q = hypot(v.x, v.y),
                    n = q < 1e-4 ? XY(-e.y, e.x) / len : v / q
                if q < d && d - q > best { best = d - q; push = n * best }
            }
            if push == .zero { break }
            p += push
        }
        return p
    }
}
