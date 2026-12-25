import CoreLocation
import Foundation
import simd

/// A place where the drawn land is not swisstopo's: inside a polygon it is never higher than `most` and never lower than `least`. For landmarks: the land's mesh has a false
/// hump under the hollow pavilion of the Sphinx, and some stations were rebuilt after the scan. The polygons come with the landmarks (`landmarks.json`). And for the mouths of tunnels
/// (`TunnelCuts`): the way in lies free up to the front, and right behind that the land steps up; the step itself is left out of the picture where one looks in.
///
/// The tile gets new points along the polygon and along a line `ramp` outside of it; between the two the land goes steeply from one height to the other. So the mesh stays
/// closed, the cut has a sharp edge, and the land's height, the trees and the houses all see it.
nonisolated struct LandCut: Sendable {
    let most: Double?, least: Double?
    /// Both may rise: metres for each metre east and north, from this place of Mercator's square on.
    let from: SIMD2<Double>, slope: SIMD2<Double>
    /// On Mercator's square, and the same with the ramp round it.
    let inner: [SIMD2<Double>], outer: [SIMD2<Double>]
    let rect: MercatorRect
    /// What is not drawn of the land, a part of the ramp. (It is there all the same for whoever asks how high the land is.)
    let mouth: [SIMD2<Double>]
    /// Metres above the sea of what is built before that: the land behind it begins no higher, so that none is missing over it.
    let crown: Double
    private let metre: Double

    /// Metres. (Coarser tiles than `first` are only seen from so far that the land may be off by more than a cut.)
    static let ramp = 0.25, first = 13

    /// `polygon`: longitude and latitude of its corners, either way round.
    init?(most: Double?, least: Double?, polygon: [[Double]]) {
        guard most != nil || least != nil, polygon.allSatisfy({ $0.count == 2 && $0[0].isFinite && abs($0[1]) < 85 }), let f = polygon.first else { return nil }
        let frame = LocalFrame(CLLocationCoordinate2D(latitude: f[1], longitude: f[0]))
        self.init(most: most, least: least, frame, polygon.map { frame.metres(CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0])) })
    }

    /// - Parameters:
    ///   - polygon: metres round the frame's middle
    ///   - from, slope: `most` and `least` are those at `from`, and rise so much for each metre
    ///   - mouth, crown: what is not drawn, and how high what stands before it is
    init?(most: Double?, least: Double?, _ frame: LocalFrame, _ polygon: [SIMD2<Double>], from: SIMD2<Double> = .zero, slope: SIMD2<Double> = .zero, mouth: [SIMD2<Double>] = [], crown: Double = .infinity) {
        guard most != nil || least != nil else { return nil }
        var p: [SIMD2<Double>] = []
        for m in polygon where p.isEmpty || simd_distance(p[p.count - 1], m) > 0.05 { p.append(m) }
        if p.count > 1, simd_distance(p[0], p[p.count - 1]) <= 0.05 { p.removeLast() }
        let n = p.count, area = p.indices.reduce(0) { $0 + simd_cross(p[$1], p[($1 + 1) % n]).z }
        guard n >= 3, abs(area) > 0.5 else { return nil }
        // Each corner goes out along the middle of its two sides, so that both sides move by `ramp`.
        func out(_ i: Int, _ j: Int) -> SIMD2<Double> { let d = simd_normalize(p[j] - p[i]); return SIMD2(d.y, -d.x) * (area > 0 ? 1 : -1) }
        let wide = p.indices.map { i in
            let a = out((i + n - 1) % n, i), b = out(i, (i + 1) % n)
            return p[i] + (a + b) / max(0.3, 1 + simd_dot(a, b)) * Self.ramp
        }
        func square(_ m: SIMD2<Double>) -> SIMD2<Double> { SIMD2(frame.x + m.x * frame.metre, frame.y - m.y * frame.metre) }
        (self.most, self.least, inner, outer, self.mouth) = (most, least, p.map(square), wide.map(square), mouth.map(square))
        (self.from, self.slope, self.crown, metre) = (square(from), slope, crown, frame.metre)
        rect = MercatorRect(west: outer.map(\.x).min()!, north: outer.map(\.y).min()!, east: outer.map(\.x).max()!, south: outer.map(\.y).max()!)
    }

    /// How high the land may be at a place of Mercator's square, when it is that high now.
    func height(_ h: Double, _ x: SIMD2<Double>) -> Double {
        let up = ((x.x - from.x) * slope.x - (x.y - from.y) * slope.y) / metre
        return max(least.map { $0 + up } ?? -.infinity, min(most.map { $0 + up } ?? .infinity, h))
    }

    /// The tile with the cuts that touch it, one after the other; most tiles come back as they are.
    static func apply(_ cuts: [LandCut], to blob: TileBlob, _ key: TileKey) -> TileBlob {
        guard key.level >= first else { return blob }
        let rect = LandGrid.rect(key), here = cuts.filter { $0.rect.meets(rect) }
        guard !here.isEmpty, let mesh = LandMesh(blob) else { return blob }
        var c = Cutter(mesh, rect)
        for cut in here { c.cut(cut, rect) }
        for cut in here where !cut.mouth.isEmpty { c.open(cut, rect) }
        return (try? c.mesh().blob()) ?? blob
    }
}

/// A tile's mesh while it is cut: its points in metres from the north-west, x to the east and y to the south.
private nonisolated struct Cutter {
    var at: [SIMD2<Double>], height: [Double], lean: [SIMD2<Double>], triangles: [SIMD3<Int>]
    /// Those that are not drawn.
    var hidden: [SIMD3<Int>] = []
    let scale: SIMD2<Double>, metre: Double

    /// Metres: closer than that is the same point, or on the line.
    static let same = 0.02, line = 0.005

    init(_ m: LandMesh, _ rect: MercatorRect) {
        let n = m.points.firstIndex { $0.x & LandMesh.hang != 0 } ?? m.points.count
        metre = 1 / (LocalFrame.equatorM / cosh(.pi * (1 - rect.north - rect.south)))
        scale = SIMD2(rect.width, rect.height) / metre / Double(LandMesh.full)
        let (s, low, range) = (scale, Double(m.low), Double(m.range))
        at = m.points[..<n].map { SIMD2(Double($0.x), Double($0.y)) * s }
        height = m.points[..<n].map { low + Double($0.h) / 65535 * range }
        lean = m.points[..<n].map { SIMD2(Double($0.lean.x), Double($0.lean.y)) / 127 }
        func triangle(_ i: Int) -> SIMD3<Int> { SIMD3(Int(m.triangles[i]), Int(m.triangles[i + 1]), Int(m.triangles[i + 2])) }
        let drawn = m.drawn
        triangles = stride(from: 0, to: drawn, by: 3).map(triangle)
        hidden = stride(from: drawn, to: Int(m.parts[16].first), by: 3).map(triangle)
    }

    func mesh() -> LandMesh {
        let low = height.min() ?? 0, range = max(0.01, (height.max() ?? 0) - low)
        func whole(_ v: Double, _ most: Double) -> Double { max(0, min(most, v.rounded())) }
        let points = at.indices.map { i in
            LandMesh.Point(x: UInt16(whole(at[i].x / scale.x, 32767)), y: UInt16(whole(at[i].y / scale.y, 32767)), h: UInt16(whole((height[i] - low) / range * 65535, 65535)),
                           lean: SIMD2(Int8((lean[i].x * 127).rounded()), Int8((lean[i].y * 127).rounded())))
        }
        var corners: [UInt32] = []
        corners.reserveCapacity((triangles.count + hidden.count) * 3)
        for some in [triangles, hidden] { for t in some { corners.append(UInt32(t.x)); corners.append(UInt32(t.y)); corners.append(UInt32(t.z)) } }
        return LandMesh(low: Float(low), range: Float(range), points, corners, hidden: hidden.count)
    }

    /// The triangles that come near a box, and the others.
    private func near(_ low: SIMD2<Double>, _ high: SIMD2<Double>) -> (some: [SIMD3<Int>], others: [SIMD3<Int>]) {
        var some: [SIMD3<Int>] = [], others: [SIMD3<Int>] = []
        others.reserveCapacity(triangles.count)
        for t in triangles {
            let (a, b, c) = (at[t.x], at[t.y], at[t.z]), from = simd_min(simd_min(a, b), c), to = simd_max(simd_max(a, b), c)
            if from.x <= high.x, to.x >= low.x, from.y <= high.y, to.y >= low.y { some.append(t) } else { others.append(t) }
        }
        return (some, others)
    }

    /// Leaves out what of the ramp is in a mouth. A rock that goes on over the front begins at its top, behind it.
    mutating func open(_ c: LandCut, _ rect: MercatorRect) {
        let ring = c.mouth.map { ($0 - SIMD2(rect.west, rect.north)) / metre }, low = ring.reduce(ring[0]) { simd_min($0, $1) }, high = ring.reduce(ring[0]) { simd_max($0, $1) }
        let isHere = triangles.map { t in
            let m = (at[t.x] + at[t.y] + at[t.z]) / 3
            return m.x > low.x && m.x < high.x && m.y > low.y && m.y < high.y && Self.holds(ring, m)
        }
        guard isHere.contains(true) else { return }
        let new = zip(triangles, isHere).filter(\.1).map(\.0)
        for t in new { for k in 0..<3 { height[t[k]] = min(height[t[k]], c.crown) } }
        hidden += new
        triangles = zip(triangles, isHere).filter { !$0.1 }.map(\.0)
    }

    mutating func cut(_ c: LandCut, _ rect: MercatorRect) {
        let corner = SIMD2(rect.west, rect.north), size = SIMD2(rect.width, rect.height) / metre
        let inner = c.inner.map { ($0 - corner) / metre }, outer = c.outer.map { ($0 - corner) / metre }
        // (only the triangles near by are looked at: a tile has thousands, and a cut some ten corners)
        let (some, others) = near(outer.reduce(outer[0]) { simd_min($0, $1) } - 0.1, outer.reduce(outer[0]) { simd_max($0, $1) } + 0.1)
        guard !some.isEmpty else { return }
        triangles = some
        defer { triangles += others }
        for ring in [outer, inner] {
            let corners = Self.clip(ring, size).compactMap { insert($0) }
            for i in corners.indices { draw(corners[i], corners[(i + 1) % corners.count]) }
        }
        for i in used() where Self.holds(inner, at[i]) {
            let h = c.height(height[i], corner + at[i] * metre)
            if h != height[i] { (height[i], lean[i]) = (h, .zero) }
        }
    }

    /// The part of a polygon on the tile.
    static func clip(_ ring: [SIMD2<Double>], _ size: SIMD2<Double>) -> [SIMD2<Double>] {
        var p = ring
        for side in 0..<4 {
            let axis = side & 1, limit = side < 2 ? 0 : size[axis], sign: Double = side < 2 ? 1 : -1
            var out: [SIMD2<Double>] = []
            for i in p.indices {
                let a = p[i], b = p[(i + 1) % p.count], da = (a[axis] - limit) * sign, db = (b[axis] - limit) * sign
                if da >= 0 { out.append(a) }
                if da * db < 0 { var m = a + (b - a) * (da / (da - db)); m[axis] = limit; out.append(m) }
            }
            p = out
        }
        return p
    }

    /// Inside the polygon or on its edge.
    static func holds(_ ring: [SIMD2<Double>], _ p: SIMD2<Double>) -> Bool {
        var inside = false
        for i in ring.indices {
            let a = ring[i], b = ring[(i + 1) % ring.count], d = b - a, t = max(0, min(1, simd_dot(p - a, d) / simd_length_squared(d)))
            if simd_distance(p, a + d * t) < same { return true }
            if (a.y > p.y) != (b.y > p.y), p.x < a.x + (p.y - a.y) / d.y * d.x { inside.toggle() }
        }
        return inside
    }

    /// The points of the triangles.
    private func used() -> Set<Int> {
        var out = Set<Int>()
        for t in triangles { out.insert(t.x); out.insert(t.y); out.insert(t.z) }
        return out
    }

    private mutating func between(_ i: Int, _ j: Int, _ t: Double) -> Int {
        at.append(at[i] + (at[j] - at[i]) * t)
        height.append(height[i] + (height[j] - height[i]) * t)
        lean.append(lean[i] + (lean[j] - lean[i]) * t)
        return at.count - 1
    }

    /// A new point of the mesh; or the one that is there already.
    private mutating func insert(_ p: SIMD2<Double>) -> Int? {
        var next = (i: -1, away: Self.same * Self.same)
        for t in triangles { for k in 0..<3 { let d = simd_distance_squared(at[t[k]], p); if d < next.away { next = (t[k], d) } } }
        if next.i >= 0 { return next.i }
        var best = -Double.infinity, home = 0, share = SIMD3<Double>.zero
        for (i, t) in triangles.enumerated() {
            let (a, b, c) = (at[t.x], at[t.y], at[t.z]), area = simd_cross(b - a, c - a).z
            guard abs(area) > 1e-9 else { continue }
            let v = simd_cross(p - a, c - a).z / area, w = simd_cross(b - a, p - a).z / area, s = SIMD3(1 - v - w, v, w)
            if s.min() > best { (best, home, share) = (s.min(), i, s) }
        }
        guard best > -1e-3 else { return nil }
        let t = triangles[home], area = abs(simd_cross(at[t.y] - at[t.x], at[t.z] - at[t.x]).z)
        // On an edge: that is split, for both triangles on it.
        for k in 0..<3 {
            let (i, j) = (t[(k + 1) % 3], t[(k + 2) % 3]), d = at[j] - at[i]
            guard share[k] * area / simd_length(d) < Self.line else { continue }
            let m = between(i, j, max(0, min(1, simd_dot(p - at[i], d) / simd_length_squared(d))))
            split([Edge(i, j): m])
            return m
        }
        at.append(p)
        height.append(share.x * height[t.x] + share.y * height[t.y] + share.z * height[t.z])
        lean.append(share.x * lean[t.x] + share.y * lean[t.y] + share.z * lean[t.z])
        let m = at.count - 1
        triangles[home] = SIMD3(t.x, t.y, m)
        triangles += [SIMD3(t.y, t.z, m), SIMD3(t.z, t.x, m)]
        return m
    }

    /// Makes a line between two points an edge of the mesh: whatever it crosses gets a point there.
    private mutating func draw(_ a: Int, _ b: Int) {
        guard a != b else { return }
        let from = at[a], way = at[b] - from, long = simd_length(way), d = way / long
        var new: [Edge: Int] = [:]
        for t in triangles {
            for k in 0..<3 {
                let i = t[k], j = t[(k + 1) % 3], e = Edge(i, j), si = simd_cross(d, at[i] - from).z, sj = simd_cross(d, at[j] - from).z
                guard si * sj < 0, abs(si) > Self.line, abs(sj) > Self.line, new[e] == nil else { continue }
                let f = si / (si - sj), along = simd_dot(at[i] + (at[j] - at[i]) * f - from, d)
                if along > 0, along < long { new[e] = between(i, j, f) }
            }
        }
        split(new)
    }

    struct Edge: Hashable {
        let a: Int, b: Int
        init(_ i: Int, _ j: Int) { (a, b) = (min(i, j), max(i, j)) }
    }

    private mutating func split(_ new: [Edge: Int]) {
        guard !new.isEmpty else { return }
        var out: [SIMD3<Int>] = []
        out.reserveCapacity(triangles.count + new.count * 3)
        for t in triangles {
            let m = (0..<3).map { new[Edge(t[$0], t[($0 + 1) % 3])] }
            switch m.compactMap(\.self).count {
            case 0: out.append(t)
            case 1:
                let k = m.firstIndex { $0 != nil }!, (a, b, c, x) = (t[k], t[(k + 1) % 3], t[(k + 2) % 3], m[k]!)
                out += [SIMD3(a, x, c), SIMD3(x, b, c)]
            case 2:
                let k = (m.firstIndex { $0 == nil }! + 1) % 3, (a, b, c, x, y) = (t[k], t[(k + 1) % 3], t[(k + 2) % 3], m[k]!, m[(k + 1) % 3]!)
                out += [SIMD3(x, b, y), SIMD3(a, x, y), SIMD3(a, y, c)]
            default:
                let (x, y, z) = (m[0]!, m[1]!, m[2]!)
                out += [SIMD3(t.x, x, z), SIMD3(x, t.y, y), SIMD3(z, y, t.z), SIMD3(x, y, z)]
            }
        }
        triangles = out
    }
}
