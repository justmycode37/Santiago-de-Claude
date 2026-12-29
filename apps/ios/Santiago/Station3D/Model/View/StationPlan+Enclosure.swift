import Foundation

/// First person: the walls of the floors with gaps where one walks through, how high the ceilings hang, and which wall
/// stands between two places.
nonisolated extension StationPlan {
    private struct Crossing { var a: XY; var b: XY; var gap: Double }
    static let railing = -2

    /// The floor above most of this one, if any: what its ceiling hangs from.
    func levelOver(_ id: Double) -> Station3D.Level? {
        if let known = overLevels[id] { return known }
        var pts: [XY] = []
        for s in shownSlabs(at: id) {
            let r = s.rings[0], b = Plane.Box(r), step = max(4, ((b.x1 - b.x0) * (b.y1 - b.y0) / 60).squareRoot())
            for x in stride(from: b.x0 + step / 2, to: b.x1, by: step) {
                for y in stride(from: b.y0 + step / 2, to: b.y1, by: step)
                    where Plane.isInside(XY(x, y), r)
                { pts.append(XY(
                    x,
                    y
                )) }
            }
        }
        let found = pts.isEmpty ? nil : levels.drop { $0.id <= id }.first { up in
            let over = slabs(at: up.id)
            return Double(pts.count { p in over.contains { Plane.isInside(p, $0.rings[0]) } }) >= max(
                1,
                Double(pts.count) / 6
            )
        }
        overLevels[id] = .some(found)
        return found
    }

    func roomHeight(_ level: Double) -> Double {
        guard let lv = self.level(level.rounded()) ?? self.level(level), let up = levelOver(lv.id) else { return min(
            Self.roomMax,
            2.4
        ) }
        let room = (up.z - lv.z) * stretch - slabThickness(up.id) - 0.05
        return min(Self.roomMax, room > 0.5 ? room : 2.4)
    }

    /// The ways, stairs and escalators through a floor's height band: walls open where they pass.
    private func crossings(_ lv: Station3D.Level, height h: Double) -> [Crossing] {
        var out: [Crossing] = []
        let z0 = lv.z - 0.5, z1 = lv.z + h / stretch
        func clip(_ a: XY, _ za: Double, _ b: XY, _ zb: Double, _ gap: Double) {
            var t0 = 0.0, t1 = 1.0
            if abs(zb - za) > 1e-6 {
                let ta = (z0 - za) / (zb - za), tb = (z1 - za) / (zb - za)
                (t0, t1) = (max(0, min(ta, tb)), min(1, max(ta, tb)))
            } else if za < z0 || za > z1 { return }
            if t1 > t0 { out.append(Crossing(a: a + (b - a) * t0, b: a + (b - a) * t1, gap: gap)) }
        }
        let N = model.graph.nodes
        for e in model.graph.edges where !e.inferred && N.indices.contains(e.a) && N.indices.contains(e.b) {
            let a = N[e.a], c = N[e.b], da = a.level - lv.id, dc = c.level - lv.id
            if abs(da) <= 1.2 || abs(dc) <= 1.2 || da * dc <= 0 { clip(a.xy, z(a.level), c.xy, z(c.level), Self.doorM) }
        }
        if let pts = route?.points { for (a, b) in zip(pts, pts.dropFirst()) { clip(
            a.xy,
            z(a.level),
            b.xy,
            z(b.level),
            2.2
        ) } }
        for c in solid.connectors where c.kind != "elevator" {
            let gap = max(Self.doorM, (c.width == 0 ? 1.5 : c.width) + 0.8)
            for (a, b) in zip(c.pts, c.pts.dropFirst()) { clip(XY(a.x, a.y), a.z, XY(b.x, b.y), b.z, gap) }
        }
        return out
    }

    /// The lines with a gap wherever a crossing passes.
    private func withDoors(_ lines: [[XY]], _ cross: [Crossing]) -> [[XY]] {
        let grid = SegmentGrid(cell: 8)
        for (i, c) in cross.enumerated() { grid.add(c.a, c.b, tag: i) }
        var out: [[XY]] = []
        for line in lines {
            for s in line.indices.dropLast() {
                let a = line[s], b = line[s + 1], d = b - a, L = Plane.length(a, b)
                if L < 0.05 { continue }
                var cut: [(Double, Double)] = []
                grid.first(from: a, to: b) { seg in
                    let c = cross[seg.tag], e = c.b - c.a, den = d.x * e.y - d.y * e.x, el = hypot(e.x, e.y)
                    if el < 1e-6 { return false }
                    func off(_ p: XY) -> Double {
                        abs((p.x - a.x) * d.y - (p.y - a.y) * d.x)
                    }
                    func at(_ p: XY) -> Double {
                        ((p.x - a.x) * d.x + (p.y - a.y) * d.y) / (L * L)
                    }
                    if abs(den) / (L * el) < 0.17 {
                        if min(off(c.a), off(c.b)) / L > 0.4 { return false }
                        let s0 = at(c.a), s1 = at(c.b)
                        if max(s0, s1) >= -0.02 && min(s0, s1) <= 1.02 { cut.append((
                            min(s0, s1) - 0.5 / L,
                            max(s0, s1) + 0.5 / L
                        )) }
                        return false
                    }
                    let t = ((c.a.x - a.x) * e.y - (c.a.y - a.y) * e.x) / den,
                        u = ((c.a.x - a.x) * d.y - (c.a.y - a.y) * d.x) / den
                    if t < -0.5 / L || t > 1 + 0.5 / L || u < -0.05 || u > 1.05 { return false }
                    let half = min(c.gap / 2 / max(abs(den) / (L * el), 0.35), 4) / L
                    cut.append((t - half, t + half))
                    return false
                }
                cut.sort { $0.0 < $1.0 }
                var gaps: [(Double, Double)] = []
                for c in cut {
                    if let last = gaps.last,
                       c.0 - last.1 < 1.2 / L { gaps[gaps.count - 1].1 = max(last.1, c.1) } else { gaps.append(c) }
                }
                var t0 = 0.0, cutBefore = s == 0
                func piece(_ u0: Double, _ u1: Double, _ cutAfter: Bool) {
                    if u1 - u0 > 0.02 / L &&
                        !((u1 - u0) * L < 1 && cutBefore && cutAfter && !gaps.isEmpty)
                    { out.append([
                        a + d * u0,
                        a + d * u1
                    ]) }
                }
                for (c0, c1) in gaps where t0 < 1 {
                    if c0 > t0 { piece(t0, min(c0, 1), true) }
                    (t0, cutBefore) = (max(t0, c1), true)
                }
                if t0 < 1 { piece(t0, 1, s + 2 == line.count) }
            }
        }
        return out.filter { Plane.length($0[0], $0[1]) > 0.05 }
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
            var lines = shownWalls("wall").filter { $0.level == lv.id }.map(\.line)
            if lv.id < 0 {
                let measured = (av?.walls ?? []).filter { $0.level == lv.id && lineIn($0.line) }.map(\.line),
                    known = Self.grid(measured)
                lines += measured + edgeRuns(lv.id) { !(known.isNear($0, within: 1.8) || tracks(on: lv.id).isNear(
                    $0,
                    within: 4.5
                )) }
            } else { lines += shownWalls("edge").filter { $0.level == lv.id }.map(\.line) }
            let open = withDoors(lines, crossings(lv, height: roomHeight(lv.id)))
            let pillars = (av?.pillars ?? []).filter { $0.level == lv.id && lineIn($0.ring) }
                .map { Plane.loop($0.ring) }
            let keepOff = shownWalls("rail").filter { $0.level == lv.id }.map(\.line) + liftBoxes(z: lv.z, r: 0.95)
            let shops = blocks.filter { solid.rooms[$0].level == lv.id }
            openWalls[lv.id] = open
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
