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
    /// - Parameter tubes: rings on Mercator's square; where one lies over the tile's edge no skirt hangs from it (`TunnelIndex.changes`)
    static func apply(_ cuts: [LandCut], tubes: [[SIMD2<Double>]] = [], to blob: TileBlob, _ key: TileKey) -> TileBlob {
        guard key.level >= first, !cuts.isEmpty || !tubes.isEmpty else { return blob }
        let rect = LandGrid.rect(key), here = cuts.filter { $0.rect.meets(rect) }, corner = SIMD2(rect.west, rect.north), size = SIMD2(rect.width, rect.height)
        let bare = tubes.map { $0.map { ($0 - corner) / size * Double(LandMesh.full) } }.filter { ring in
            // (what lies inside of the tile, or beside it, is not over its edge; and one that is nowhere is over none)
            guard ring.count > 2, ring.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return false }
            let low = ring.reduce(ring[0]) { simd_min($0, $1) }, high = ring.reduce(ring[0]) { simd_max($0, $1) }, full = Double(LandMesh.full)
            return low.x < full && low.y < full && high.x > 0 && high.y > 0 && (low.x < 0 || low.y < 0 || high.x > full || high.y > full)
        }
        guard !here.isEmpty || !bare.isEmpty, let mesh = LandMesh(blob) else { return blob }
        var c = Cutter(mesh, rect, near: here.map(\.rect))
        guard !c.isEmpty || !bare.isEmpty else { return blob }
        for cut in here { c.cut(cut, rect) }
        for cut in here where !cut.mouth.isEmpty { c.open(cut, rect) }
        return (try? c.mesh(mesh, bare).blob()) ?? blob
    }
}

/// The part of a tile's mesh that lies near its cuts, while it is cut: the points in metres from the north-west, x to the east and y to the south. A tile has up to some ten thousand triangles and a cut a hundred near it: the others are
/// neither looked at one by one nor sorted anew, they go back into the tile as they lie.
private nonisolated struct Cutter {
    private typealias Three = SIMD3<Int32>
    /// First those of the tile's points that are near a cut, then the new ones.
    private var at: [SIMD2<Double>] = [], height: [Double] = [], lean: [SIMD2<Double>] = [], isChanged: [Bool] = []
    /// Which of the tile's points the first are.
    private var number: [UInt32] = []
    /// First those of the tile's triangles, in its order, then the new ones. `box`: west, north, and less than nothing for east and south.
    private var triangles: [Three] = [], box: [SIMD4<Float>] = [], isHidden: [Bool] = []
    /// The part of the tile each belongs to; and of the tile's own the first of its corners there, and whether it is another one now.
    private var home: [UInt8] = [], place: [Int32] = [], isOther: [Bool] = []
    /// A net over the tile: the triangles that come near to one of its squares, or did before they were split, one after the other.
    private var first: [Int32], links: [(next: Int32, i: Int32)] = []
    private let square: SIMD2<Double>
    private static let net = 32
    /// Those near the cut that is made.
    private var some: [Int32] = []
    /// When a triangle and a point were looked at last.
    private var met: [Int32] = [], seen: [Int32] = [], turn: Int32 = 0
    /// The points the line that is drawn has made, by the edges they are on.
    private var new: [(a: Int32, b: Int32, m: Int32)] = []
    private let scale: SIMD2<Double>, metre: Double

    /// Metres: closer than that is the same point, or on the line.
    static let same = 0.02, line = 0.005
    var isEmpty: Bool { triangles.isEmpty }

    init(_ m: LandMesh, _ rect: MercatorRect, near boxes: [MercatorRect]) {
        metre = 1 / (LocalFrame.equatorM / cosh(.pi * (1 - rect.north - rect.south)))
        scale = SIMD2(rect.width, rect.height) / metre / Double(LandMesh.full)
        square = SIMD2(rect.width, rect.height) / metre / Double(Self.net)
        first = [Int32](repeating: -1, count: Self.net * Self.net)
        // The squares of a finer net a cut comes near to; the triangles that touch one of them are the ones.
        let side = 64, cell = Int(LandMesh.full) / side + 1
        var isNear = [Bool](repeating: false, count: side * side)
        func of(_ v: Double) -> Int { max(0, min(side - 1, Int(max(-1, min(2, v)) * Double(LandMesh.full)) / cell)) }
        for b in boxes {
            let room = 0.2 * metre
            for y in of((b.north - room - rect.north) / rect.height)...of((b.south + room - rect.north) / rect.height) {
                for x in of((b.west - room - rect.west) / rect.width)...of((b.east + room - rect.west) / rect.width) { isNear[y * side + x] = true }
            }
        }
        var found: [(corner: Int32, home: UInt8)] = []
        m.points.withUnsafeBufferPointer { p in m.triangles.withUnsafeBufferPointer { t in isNear.withUnsafeBufferPointer { isNear in
            func touches(_ west: Int, _ north: Int, _ east: Int, _ south: Int) -> Bool {
                var y = north / cell
                while y <= south / cell {
                    var x = west / cell
                    while x <= east / cell { if isNear[y * side + x] { return true }; x += 1 }
                    y += 1
                }
                return false
            }
            for k in 0..<16 {
                let part = m.parts[k]
                guard part.count > 0, touches(Int(part.west), Int(part.north), Int(part.east), Int(part.south)) else { continue }
                var i = Int(part.first)
                let end = i + Int(part.count)
                while i < end {
                    let a = p[Int(t[i])], b = p[Int(t[i + 1])], c = p[Int(t[i + 2])]
                    if touches(Int(min(a.x, b.x, c.x)), Int(min(a.y, b.y, c.y)), Int(max(a.x, b.x, c.x)), Int(max(a.y, b.y, c.y))) { found.append((Int32(i), UInt8(k))) }
                    i += 3
                }
            }
        } } }
        guard !found.isEmpty else { return }
        // The points of those get numbers of their own.
        var own = [Int32](repeating: -1, count: m.points.count)
        let low = Double(m.low), range = Double(m.range)
        func point(_ i: UInt32) -> Int32 {
            if own[Int(i)] >= 0 { return own[Int(i)] }
            let p = m.points[Int(i)]
            own[Int(i)] = Int32(at.count)
            number.append(i)
            return add(SIMD2(Double(p.x), Double(p.y)) * scale, low + Double(p.h) / 65535 * range, SIMD2(Double(p.lean.x), Double(p.lean.y)) / 127)
        }
        for f in found {
            let i = Int(f.corner)
            add(Three(point(m.triangles[i]), point(m.triangles[i + 1]), point(m.triangles[i + 2])), f.home, f.corner)
        }
    }

    /// The tile with what was cut. What is new of a part stays in it, since it lies in the triangles that were there: so none is sorted anew, and the parts' boxes stay, too.
    func mesh(_ m: LandMesh, _ bare: [[SIMD2<Double>]]) -> LandMesh {
        let n = m.points.firstIndex { $0.x & LandMesh.hang != 0 } ?? m.points.count, old = (low: Double(m.low), range: Double(m.range))
        var low = old.low, high = low + old.range
        for i in at.indices where isChanged[i] { low = min(low, height[i]); high = max(high, height[i]) }
        let isSame = low == old.low && high == old.low + old.range, range = isSame ? old.range : max(0.01, high - low)
        func whole(_ v: Double, _ most: Double) -> UInt16 { UInt16(max(0, min(most, v.rounded()))) }
        func byte(_ v: Double) -> Int8 { Int8(max(-127, min(127, (v * 127).rounded()))) }
        var points: [LandMesh.Point] = []
        points.reserveCapacity(m.points.count + 2 * at.count)
        points += m.points[..<n]
        if !isSame {
            let k = old.range / range, up = (old.low - low) / range * 65535
            for i in points.indices { points[i].h = whole(Double(points[i].h) * k + up, 65535) }
        }
        for i in at.indices where i >= number.count || isChanged[i] {
            let h = whole((height[i] - low) / range * 65535, 65535), l = SIMD2(byte(lean[i].x), byte(lean[i].y))
            if i < number.count { points[Int(number[i])].h = h; points[Int(number[i])].lean = l } else { points.append(LandMesh.Point(x: whole(at[i].x / scale.x, 32767), y: whole(at[i].y / scale.y, 32767), h: h, lean: l)) }
        }

        var parts = m.parts, corners: [UInt32] = [], hidden: [Int] = [], own = [[Int]](repeating: [], count: 16), more = own
        for i in triangles.indices {
            let p = Int(home[i])
            if place[i] < 0 { more[p].append(i) } else if isOther[i] || isHidden[i] { own[p].append(i) }
            for k in 0..<3 where isChanged[Int(triangles[i][k])] {
                let h = Float(height[Int(triangles[i][k])])
                (parts[p].low, parts[p].high) = (min(parts[p].low, h), max(parts[p].high, h))
            }
        }
        corners.reserveCapacity(m.triangles.count + 4 * 3 * more.reduce(0) { $0 + $1.count })
        func put(_ i: Int) {
            for k in 0..<3 { let c = Int(triangles[i][k]); corners.append(c < number.count ? number[c] : UInt32(n + c - number.count)) }
        }
        for p in 0..<16 {
            var from = Int(m.parts[p].first)
            let end = from + Int(m.parts[p].count), begin = corners.count
            for i in own[p] {
                corners += m.triangles[from..<Int(place[i])]
                from = Int(place[i]) + 3
                if isHidden[i] { hidden.append(i) } else { put(i) }
            }
            corners += m.triangles[from..<end]
            for i in more[p] { if isHidden[i] { hidden.append(i) } else { put(i) } }
            (parts[p].first, parts[p].count) = (UInt32(begin), UInt32(corners.count - begin))
        }
        corners += m.triangles[m.drawn..<Int(m.parts[16].first)]
        hidden.forEach(put)
        return LandMesh(low: Float(low), range: Float(range), points, corners, parts: parts, bare: bare)
    }

    /// Sets `some`: the triangles that come near a box.
    private mutating func look(_ low: SIMD2<Double>, _ high: SIMD2<Double>) {
        some.removeAll(keepingCapacity: true)
        turn += 1
        let to = Self.other(low, high), (x, y) = squares(low - 0.05, high + 0.05)
        for y in y { for x in x {
            var k = first[y * Self.net + x]
            while k >= 0 {
                let l = links[Int(k)], i = Int(l.i)
                k = l.next
                guard met[i] != turn else { continue }
                met[i] = turn
                if all(box[i] .<= to) { some.append(l.i) }
            }
        } }
    }
    private func squares(_ low: SIMD2<Double>, _ high: SIMD2<Double>) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        func one(_ v: Double, _ size: Double) -> Int { Int(max(0, min(Double(Self.net - 1), v / size))) }
        return (one(low.x, square.x)...one(high.x, square.x), one(low.y, square.y)...one(high.y, square.y))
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
        for i in some {
            let t = triangles[Int(i)], m = (at[Int(t.x)] + at[Int(t.y)] + at[Int(t.z)]) / 3
            guard m.x > low.x, m.x < high.x, m.y > low.y, m.y < high.y, Self.holds(ring, m) else { continue }
            isHidden[Int(i)] = true
            for k in 0..<3 where height[Int(t[k])] > c.crown { (height[Int(t[k])], isChanged[Int(t[k])]) = (c.crown, true) }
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
        for j in some {
            let t = triangles[Int(j)]
            for k in 0..<3 {
                let i = Int(t[k]), p = at[i]
                guard seen[i] != turn else { continue }
                seen[i] = turn
                guard p.x >= low.x, p.x <= high.x, p.y >= low.y, p.y <= high.y, Self.holds(inner, p) else { continue }
                let h = c.height(height[i], corner + p * metre)
                if h != height[i] { (height[i], lean[i], isChanged[i]) = (h, .zero, true) }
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

    @discardableResult private mutating func add(_ p: SIMD2<Double>, _ h: Double, _ l: SIMD2<Double>) -> Int32 {
        at.append(p); height.append(h); lean.append(l); seen.append(0); isChanged.append(false)
        return Int32(at.count - 1)
    }
    private mutating func between(_ i: Int32, _ j: Int32, _ t: Double) -> Int32 {
        let (i, j) = (Int(i), Int(j))
        return add(at[i] + (at[j] - at[i]) * t, height[i] + (height[j] - height[i]) * t, lean[i] + (lean[j] - lean[i]) * t)
    }
    /// - Parameters:
    ///   - part: of the tile
    ///   - corner: where it stands there; less than nothing: it is new, and near the cut that is made
    private mutating func add(_ t: Three, _ part: UInt8, _ corner: Int32 = -1) {
        let i = Int32(triangles.count), b = box(t), (x, y) = squares(SIMD2(Double(b.x), Double(b.y)), SIMD2(-Double(b.z), -Double(b.w)))
        triangles.append(t); box.append(b); home.append(part); place.append(corner); isHidden.append(false); isOther.append(false); met.append(turn)
        for y in y { for x in x { links.append((first[y * Self.net + x], i)); first[y * Self.net + x] = Int32(links.count - 1) } }
        if corner < 0 { some.append(i) }
    }
    /// One in the place of another it is a part of: from here on it is only looked at where it lies itself.
    private mutating func set(_ i: Int, _ t: Three) { (triangles[i], box[i], isOther[i]) = (t, box(t), true) }

    /// A new point of the mesh; or the one that is there already.
    private mutating func insert(_ p: SIMD2<Double>) -> Int32? {
        var next = (i: Int32(-1), away: Self.same * Self.same), best = -Double.infinity, inside = -1, share = SIMD3<Double>.zero
        let here = Self.other(p - 0.1, p + 0.1)
        for i in some where all(box[Int(i)] .<= here) {
            let t = triangles[Int(i)], (a, b, c) = (at[Int(t.x)], at[Int(t.y)], at[Int(t.z)])
            for k in 0..<3 { let d = simd_distance_squared(at[Int(t[k])], p); if d < next.away { next = (t[k], d) } }
            let area = Self.cross(b - a, c - a)
            guard abs(area) > 1e-9 else { continue }
            let v = Self.cross(p - a, c - a) / area, w = Self.cross(b - a, p - a) / area, s = SIMD3(1 - v - w, v, w)
            if s.min() > best { (best, inside, share) = (s.min(), Int(i), s) }
        }
        if next.i >= 0 { return next.i }
        guard best > -1e-3 else { return nil }
        let t = triangles[inside], (a, b, c) = (Int(t.x), Int(t.y), Int(t.z)), area = abs(Self.cross(at[b] - at[a], at[c] - at[a]))
        // On an edge: that is split, for both triangles on it.
        for k in 0..<3 {
            let (i, j) = (t[(k + 1) % 3], t[(k + 2) % 3]), d = at[Int(j)] - at[Int(i)]
            guard share[k] * area / simd_length(d) < Self.line else { continue }
            let m = between(i, j, max(0, min(1, simd_dot(p - at[Int(i)], d) / simd_length_squared(d))))
            for n in 0..<some.count where all(box[Int(some[n])] .<= here) {
                let o = triangles[Int(some[n])]
                func on(_ x: Int32, _ y: Int32) -> Int32 { x == i && y == j || x == j && y == i ? m : -1 }
                let three = Three(on(o.x, o.y), on(o.y, o.z), on(o.z, o.x))
                if three.max() >= 0 { split(Int(some[n]), three) }
            }
            return m
        }
        let m = add(p, share.x * height[a] + share.y * height[b] + share.z * height[c], share.x * lean[a] + share.y * lean[b] + share.z * lean[c])
        let part = home[inside]
        set(inside, Three(t.x, t.y, m))
        add(Three(t.y, t.z, m), part)
        add(Three(t.z, t.x, m), part)
        return m
    }

    /// Makes a line between two points an edge of the mesh: whatever it crosses gets a point there.
    private mutating func draw(_ a: Int32, _ b: Int32) {
        guard a != b else { return }
        let from = at[Int(a)], way = at[Int(b)] - from, long = simd_length(way), d = way / long
        new.removeAll(keepingCapacity: true)
        // (those that are split are not looked at again: their pieces end at the line)
        let here = Self.other(simd_min(from, from + way), simd_max(from, from + way))
        for n in 0..<some.count where all(box[Int(some[n])] .<= here) {
            let i = Int(some[n]), t = triangles[i]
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
        let t = triangles[i], part = home[i], many = (0..<3).reduce(0) { $0 + (new[$1] >= 0 ? 1 : 0) }
        switch many {
        case 0: break
        case 1:
            let k = new.x >= 0 ? 0 : new.y >= 0 ? 1 : 2, (a, b, c, x) = (t[k], t[(k + 1) % 3], t[(k + 2) % 3], new[k])
            set(i, Three(a, x, c))
            add(Three(x, b, c), part)
        case 2:
            let k = ((new.x < 0 ? 0 : new.y < 0 ? 1 : 2) + 1) % 3, (a, b, c, x, y) = (t[k], t[(k + 1) % 3], t[(k + 2) % 3], new[k], new[(k + 1) % 3])
            set(i, Three(x, b, y))
            add(Three(a, x, y), part)
            add(Three(a, y, c), part)
        default:
            set(i, Three(t.x, new.x, new.z))
            add(Three(new.x, t.y, new.y), part)
            add(Three(new.z, new.y, t.z), part)
            add(Three(new.x, new.y, new.z), part)
        }
    }
}
