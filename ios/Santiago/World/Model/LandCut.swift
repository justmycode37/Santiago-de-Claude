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
    /// - Parameter tubes: rings on Mercator's square; where one lies over the tile's edge no skirt hangs from it (`TunnelIndex.tubes`)
    static func apply(_ cuts: [LandCut], tubes: [[SIMD2<Double>]] = [], to blob: TileBlob, _ key: TileKey) -> TileBlob {
        guard key.level >= first else { return blob }
        let rect = LandGrid.rect(key), here = cuts.filter { $0.rect.meets(rect) }, corner = SIMD2(rect.west, rect.north), size = SIMD2(rect.width, rect.height)
        let bare = tubes.map { $0.map { ($0 - corner) / size * Double(LandMesh.full) } }.filter { ring in
            // (what lies inside of the tile, or beside it, is not over its edge)
            let low = ring.reduce(ring[0]) { simd_min($0, $1) }, high = ring.reduce(ring[0]) { simd_max($0, $1) }, full = Double(LandMesh.full)
            return low.x < full && low.y < full && high.x > 0 && high.y > 0 && (low.x < 0 || low.y < 0 || high.x > full || high.y > full)
        }
        guard !here.isEmpty || !bare.isEmpty, let mesh = LandMesh(blob) else { return blob }
        var c = Cutter(mesh, rect, near: here.map(\.rect))
        for cut in here { c.cut(cut, rect) }
        for cut in here where !cut.mouth.isEmpty { c.open(cut, rect) }
        return (try? c.mesh(bare).blob()) ?? blob
    }
}

/// A tile's mesh while it is cut: its points in metres from the north-west, x to the east and y to the south. A tile has up to some ten thousand triangles and a cut a hundred near it, so nothing here
/// goes over all of them more than once: what lies near any cut is found first, and split where it is.
private nonisolated struct Cutter {
    private typealias Three = SIMD3<Int32>
    private var at: [SIMD2<Double>], height: [Double], lean: [SIMD2<Double>], triangles: [Three]
    /// Those that are not drawn: some of the tile's own, and by their number those left out here.
    private var hidden: [Three] = [], isHidden: [Bool] = []
    /// The triangles near any of the cuts, and near the one that is made: their numbers, and the box each lies in (or lay in before it was split): west, north, and less than nothing for east and south.
    private struct Near { var i: Int32, box: SIMD4<Float> }
    private var active: [Near] = [], some: [Near] = []
    /// When a point was looked at last.
    private var seen: [Int32], turn: Int32 = 0
    /// The points the line that is drawn has made, by the edges they are on.
    private var new: [(a: Int32, b: Int32, m: Int32)] = []
    private let scale: SIMD2<Double>, metre: Double

    /// Metres: closer than that is the same point, or on the line.
    static let same = 0.02, line = 0.005

    init(_ m: LandMesh, _ rect: MercatorRect, near boxes: [MercatorRect]) {
        let n = m.points.firstIndex { $0.x & LandMesh.hang != 0 } ?? m.points.count
        metre = 1 / (LocalFrame.equatorM / cosh(.pi * (1 - rect.north - rect.south)))
        scale = SIMD2(rect.width, rect.height) / metre / Double(LandMesh.full)
        let (s, low, range) = (scale, Double(m.low), Double(m.range))
        at = m.points[..<n].map { SIMD2(Double($0.x), Double($0.y)) * s }
        height = m.points[..<n].map { low + Double($0.h) / 65535 * range }
        lean = m.points[..<n].map { SIMD2(Double($0.lean.x), Double($0.lean.y)) / 127 }
        seen = [Int32](repeating: 0, count: n)
        func triangle(_ i: Int) -> Three { Three(Int32(m.triangles[i]), Int32(m.triangles[i + 1]), Int32(m.triangles[i + 2])) }
        let drawn = m.drawn
        triangles = stride(from: 0, to: drawn, by: 3).map(triangle)
        hidden = stride(from: drawn, to: Int(m.parts[16].first), by: 3).map(triangle)
        // The squares of a net over the tile a cut comes near to, and the triangles that touch one of them.
        let side = 64, cell = Int(LandMesh.full) / side + 1
        var isNear = [Bool](repeating: false, count: side * side)
        func square(_ v: Double) -> Int { max(0, min(side - 1, Int(max(-1, min(2, v)) * Double(LandMesh.full)) / cell)) }
        for b in boxes {
            let room = 0.2 * metre
            for y in square((b.north - room - rect.north) / rect.height)...square((b.south + room - rect.north) / rect.height) {
                for x in square((b.west - room - rect.west) / rect.width)...square((b.east + room - rect.west) / rect.width) { isNear[y * side + x] = true }
            }
        }
        m.points.withUnsafeBufferPointer { p in
            for (i, t) in triangles.enumerated() {
                let (a, b, c) = (p[Int(t.x)], p[Int(t.y)], p[Int(t.z)])
                let west = Int(min(a.x, b.x, c.x)) / cell, east = Int(max(a.x, b.x, c.x)) / cell, north = Int(min(a.y, b.y, c.y)) / cell, south = Int(max(a.y, b.y, c.y)) / cell
                search: for y in north...south { for x in west...east where isNear[y * side + x] { active.append(Near(i: Int32(i), box: box(t))); break search } }
            }
        }
    }

    func mesh(_ bare: [[SIMD2<Double>]]) -> LandMesh {
        let low = height.min() ?? 0, range = max(0.01, (height.max() ?? 0) - low)
        func whole(_ v: Double, _ most: Double) -> Double { max(0, min(most, v.rounded())) }
        let points = at.indices.map { i in
            LandMesh.Point(x: UInt16(whole(at[i].x / scale.x, 32767)), y: UInt16(whole(at[i].y / scale.y, 32767)), h: UInt16(whole((height[i] - low) / range * 65535, 65535)),
                           lean: SIMD2(Int8((lean[i].x * 127).rounded()), Int8((lean[i].y * 127).rounded())))
        }
        var corners: [UInt32] = [], out = hidden
        corners.reserveCapacity((triangles.count + hidden.count) * 3)
        func put(_ t: Three) { corners.append(UInt32(t.x)); corners.append(UInt32(t.y)); corners.append(UInt32(t.z)) }
        for (i, t) in triangles.enumerated() { if i < isHidden.count, isHidden[i] { out.append(t) } else { put(t) } }
        out.forEach(put)
        return LandMesh(low: Float(low), range: Float(range), points, corners, hidden: out.count, bare: bare)
    }

    /// Sets `some`: the triangles that come near a box.
    private mutating func look(_ low: SIMD2<Double>, _ high: SIMD2<Double>) {
        some.removeAll(keepingCapacity: true)
        let to = Self.other(low, high)
        for t in active where all(t.box .<= to) { some.append(t) }
    }
    /// What a box that meets this one has no more than.
    private static func other(_ low: SIMD2<Double>, _ high: SIMD2<Double>) -> SIMD4<Float> { SIMD4(Float(high.x), Float(high.y), -Float(low.x), -Float(low.y)) + 0.02 }
    private func box(_ t: Three) -> SIMD4<Float> {
        let (a, b, c) = (at[Int(t.x)], at[Int(t.y)], at[Int(t.z)]), low = simd_min(simd_min(a, b), c), high = simd_max(simd_max(a, b), c)
        return SIMD4(Float(low.x), Float(low.y), -Float(high.x), -Float(high.y))
    }

    /// Leaves out what of the ramp is in a mouth, once all is cut. A rock that goes on over the front begins at its top, behind it.
    mutating func open(_ c: LandCut, _ rect: MercatorRect) {
        let ring = c.mouth.map { ($0 - SIMD2(rect.west, rect.north)) / metre }, low = ring.reduce(ring[0]) { simd_min($0, $1) }, high = ring.reduce(ring[0]) { simd_max($0, $1) }
        look(low, high)
        for i in some.lazy.map(\.i) {
            let t = triangles[Int(i)], m = (at[Int(t.x)] + at[Int(t.y)] + at[Int(t.z)]) / 3
            guard m.x > low.x, m.x < high.x, m.y > low.y, m.y < high.y, Self.holds(ring, m) else { continue }
            if isHidden.isEmpty { isHidden = [Bool](repeating: false, count: triangles.count) }
            isHidden[Int(i)] = true
            for k in 0..<3 { height[Int(t[k])] = min(height[Int(t[k])], c.crown) }
        }
    }

    mutating func cut(_ c: LandCut, _ rect: MercatorRect) {
        let corner = SIMD2(rect.west, rect.north), size = SIMD2(rect.width, rect.height) / metre
        let inner = c.inner.map { ($0 - corner) / metre }, outer = c.outer.map { ($0 - corner) / metre }
        look(outer.reduce(outer[0]) { simd_min($0, $1) } - 0.1, outer.reduce(outer[0]) { simd_max($0, $1) } + 0.1)
        guard !some.isEmpty else { return }
        for ring in [outer, inner] {
            let corners = Self.clip(ring, size).compactMap { insert($0) }
            for i in corners.indices { draw(corners[i], corners[(i + 1) % corners.count]) }
        }
        let low = inner.reduce(inner[0]) { simd_min($0, $1) } - Self.same, high = inner.reduce(inner[0]) { simd_max($0, $1) } + Self.same
        turn += 1
        for j in some.lazy.map(\.i) {
            let t = triangles[Int(j)]
            for k in 0..<3 {
                let i = Int(t[k]), p = at[i]
                guard seen[i] != turn else { continue }
                seen[i] = turn
                guard p.x >= low.x, p.x <= high.x, p.y >= low.y, p.y <= high.y, Self.holds(inner, p) else { continue }
                let h = c.height(height[i], corner + p * metre)
                if h != height[i] { (height[i], lean[i]) = (h, .zero) }
            }
        }
    }

    /// The part of a polygon on the tile.
    static func clip(_ ring: [SIMD2<Double>], _ size: SIMD2<Double>) -> [SIMD2<Double>] {
        guard ring.contains(where: { $0.x < 0 || $0.y < 0 || $0.x > size.x || $0.y > size.y }) else { return ring }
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
            if simd_distance_squared(p, a + d * t) < same * same { return true }
            if (a.y > p.y) != (b.y > p.y), p.x < a.x + (p.y - a.y) / d.y * d.x { inside.toggle() }
        }
        return inside
    }

    private static func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }

    private mutating func point(_ p: SIMD2<Double>, _ h: Double, _ l: SIMD2<Double>) -> Int32 {
        at.append(p); height.append(h); lean.append(l); seen.append(0)
        return Int32(at.count - 1)
    }
    private mutating func between(_ i: Int32, _ j: Int32, _ t: Double) -> Int32 {
        let (i, j) = (Int(i), Int(j))
        return point(at[i] + (at[j] - at[i]) * t, height[i] + (height[j] - height[i]) * t, lean[i] + (lean[j] - lean[i]) * t)
    }
    private mutating func add(_ t: Three) {
        let new = Near(i: Int32(triangles.count), box: box(t))
        triangles.append(t); active.append(new); some.append(new)
    }

    /// A new point of the mesh; or the one that is there already.
    private mutating func insert(_ p: SIMD2<Double>) -> Int32? {
        var next = (i: Int32(-1), away: Self.same * Self.same), best = -Double.infinity, home = -1, share = SIMD3<Double>.zero
        let here = Self.other(p - 0.1, p + 0.1)
        for n in some where all(n.box .<= here) {
            let i = n.i, t = triangles[Int(i)], (a, b, c) = (at[Int(t.x)], at[Int(t.y)], at[Int(t.z)])
            for k in 0..<3 { let d = simd_distance_squared(at[Int(t[k])], p); if d < next.away { next = (t[k], d) } }
            let area = Self.cross(b - a, c - a)
            guard abs(area) > 1e-9 else { continue }
            let v = Self.cross(p - a, c - a) / area, w = Self.cross(b - a, p - a) / area, s = SIMD3(1 - v - w, v, w)
            if s.min() > best { (best, home, share) = (s.min(), Int(i), s) }
        }
        if next.i >= 0 { return next.i }
        guard best > -1e-3 else { return nil }
        let t = triangles[home], (a, b, c) = (Int(t.x), Int(t.y), Int(t.z)), area = abs(Self.cross(at[b] - at[a], at[c] - at[a]))
        // On an edge: that is split, for both triangles on it.
        for k in 0..<3 {
            let (i, j) = (t[(k + 1) % 3], t[(k + 2) % 3]), d = at[Int(j)] - at[Int(i)]
            guard share[k] * area / simd_length(d) < Self.line else { continue }
            let m = between(i, j, max(0, min(1, simd_dot(p - at[Int(i)], d) / simd_length_squared(d))))
            for n in 0..<some.count {
                let o = triangles[Int(some[n].i)]
                func on(_ x: Int32, _ y: Int32) -> Int32 { x == i && y == j || x == j && y == i ? m : -1 }
                let three = Three(on(o.x, o.y), on(o.y, o.z), on(o.z, o.x))
                if three.max() >= 0 { split(Int(some[n].i), three) }
            }
            return m
        }
        let m = point(p, share.x * height[a] + share.y * height[b] + share.z * height[c], share.x * lean[a] + share.y * lean[b] + share.z * lean[c])
        triangles[home] = Three(t.x, t.y, m)
        add(Three(t.y, t.z, m))
        add(Three(t.z, t.x, m))
        return m
    }

    /// Makes a line between two points an edge of the mesh: whatever it crosses gets a point there.
    private mutating func draw(_ a: Int32, _ b: Int32) {
        guard a != b else { return }
        let from = at[Int(a)], way = at[Int(b)] - from, long = simd_length(way), d = way / long
        new.removeAll(keepingCapacity: true)
        // (those that are split are not looked at again: their pieces end at the line)
        let here = Self.other(simd_min(from, from + way), simd_max(from, from + way))
        for n in 0..<some.count where all(some[n].box .<= here) {
            let i = Int(some[n].i), t = triangles[i]
            let off = SIMD3(Self.cross(d, at[Int(t.x)] - from), Self.cross(d, at[Int(t.y)] - from), Self.cross(d, at[Int(t.z)] - from))
            guard off.min() < -Self.line, off.max() > Self.line else { continue }
            var three = Three(repeating: -1)
            for k in 0..<3 {
                let l = (k + 1) % 3
                guard off[k] * off[l] < 0, abs(off[k]) > Self.line, abs(off[l]) > Self.line else { continue }
                // (always from the lower number to the higher: so both triangles at an edge find the same)
                let isUp = t[k] < t[l], (p, q) = isUp ? (t[k], t[l]) : (t[l], t[k]), (sp, sq) = isUp ? (off[k], off[l]) : (off[l], off[k]), f = sp / (sp - sq)
                let along = simd_dot(at[Int(p)] + (at[Int(q)] - at[Int(p)]) * f - from, d)
                guard along > 0, along < long else { continue }
                if let old = new.first(where: { $0.a == p && $0.b == q }) { three[k] = old.m } else { three[k] = between(p, q, f); new.append((p, q, three[k])) }
            }
            if three.max() >= 0 { split(i, three) }
        }
    }

    /// In its place: `new` has the points on its three edges, less than nothing where there is none.
    private mutating func split(_ i: Int, _ new: Three) {
        let t = triangles[i], many = (0..<3).reduce(0) { $0 + (new[$1] >= 0 ? 1 : 0) }
        switch many {
        case 0: break
        case 1:
            let k = new.x >= 0 ? 0 : new.y >= 0 ? 1 : 2, (a, b, c, x) = (t[k], t[(k + 1) % 3], t[(k + 2) % 3], new[k])
            triangles[i] = Three(a, x, c)
            add(Three(x, b, c))
        case 2:
            let k = ((new.x < 0 ? 0 : new.y < 0 ? 1 : 2) + 1) % 3, (a, b, c, x, y) = (t[k], t[(k + 1) % 3], t[(k + 2) % 3], new[k], new[(k + 1) % 3])
            triangles[i] = Three(x, b, y)
            add(Three(a, x, y))
            add(Three(a, y, c))
        default:
            triangles[i] = Three(t.x, new.x, new.z)
            add(Three(new.x, t.y, new.y))
            add(Three(new.z, new.y, t.z))
            add(Three(new.x, new.y, new.z))
        }
    }
}
