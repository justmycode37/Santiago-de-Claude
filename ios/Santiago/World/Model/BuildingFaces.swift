import simd

/// Which triangles of a building are one face, and the direction each face looks: so that a wall or a side of a roof has one calm tone,
/// however many pieces it was measured in. Lengths in tenths of a metre.
nonisolated struct BuildingFaces {
    typealias Point = SIMD3<Int32>

    private(set) var points: [Point], isFoot: [Bool]
    /// Three points each.
    private(set) var triangles: [SIMD3<Int32>] = []
    /// The face each triangle is of, and where each face looks: roofs up, walls to either side.
    private(set) var faces: [Int32] = [], normals: [SIMD3<Float>] = []
    /// The faces of a curved roof have their neighbours' light in at their edges: by point and face.
    private var bent: [UInt64: SIMD3<Float>] = [:]

    /// What is one: points closer than this; triangles that differ less, as the cosine.
    static let near: Int32 = 3, same: Float = 0.990, alike: Float = 0.996
    /// A face with less than 1.5 m² or 0.7 m across is not seen as one: it has its neighbour's tone.
    static let small: (area: Float, wide: Float) = (150, 7)
    /// So is a strip of up to 1.3 m on something eight times its size: the sides of a pillar, a ledge.
    static let strip: (wide: Float, of: Float) = (13, 8)
    /// A step in a roof is a part of the roof up to this height; above it, it is a wall.
    static let step: Float = 7
    /// A step of up to 25° between two faces narrower than 6 m is a bend, and one of up to 12° between faces narrower than 15 m.
    static let bend: (cosine: Float, wide: Float) = (0.906, 60), slight: (cosine: Float, wide: Float) = (0.978, 150)

    init(_ given: [Point], isFoot foot: [Bool], _ list: [SIMD3<Int32>]) {
        (points, isFoot) = ([], [])
        let to = join(given, foot)
        var seen: Set<UInt64> = []
        seen.reserveCapacity(list.count)
        for t in list {
            let a = to[Int(t.x)], b = to[Int(t.y)], c = to[Int(t.z)]
            // (faces that come twice, each wall has a back, are one)
            if a != b, b != c, a != c, seen.insert(Self.key(a, b, c)).inserted { triangles.append(SIMD3(a, b, c)) }
        }
        if !triangles.isEmpty { close(); group() }
    }

    /// A point in the middle of a neighbour's edge leaves pinholes along it, a dotted line on the screen: that edge gets the point too.
    private mutating func close() {
        var count: [UInt64: Int] = [:]
        count.reserveCapacity(triangles.count * 2)
        for t in triangles { for (p, q) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] { count[Self.pair(p, q), default: 0] += 1 } }
        let open = count.filter { $0.value == 1 }.keys.sorted()
        // The ends of such edges from west to east.
        let ends = Set(open.flatMap { [Int32($0 >> 32), Int32($0 & 0xffff_ffff)] }).sorted { (points[Int($0)].x, $0) < (points[Int($1)].x, $1) }
        var on: [UInt64: [Int32]] = [:]
        for k in open {
            let a = Int32(k >> 32), b = Int32(k & 0xffff_ffff), p = at(a), d = at(b) - p, long = simd_length(d)
            guard long > Float(Self.near) * 3 else { continue }
            let west = min(points[Int(a)].x, points[Int(b)].x) - Self.near, east = max(points[Int(a)].x, points[Int(b)].x) + Self.near
            var (low, high) = (0, ends.count)
            while low < high { let m = (low + high) / 2; if points[Int(ends[m])].x < west { low = m + 1 } else { high = m } }
            var found: [(along: Float, of: Int32)] = []
            while low < ends.count, points[Int(ends[low])].x <= east {
                let e = ends[low], v = at(e) - p, s = simd_dot(v, d) / long
                low += 1
                if e != a, e != b, s > Float(Self.near), s < long - Float(Self.near), simd_length_squared(v - d * (s / long)) <= 4 { found.append((s, e)) }
            }
            if !found.isEmpty { on[k] = found.sorted { ($0.along, $0.of) < ($1.along, $1.of) }.map(\.of) }
        }
        guard !on.isEmpty else { return }
        var out: [SIMD3<Int32>] = [], left = Array(triangles.reversed())
        out.reserveCapacity(triangles.count + on.count * 2)
        while let t = left.popLast() {
            guard let (a, b, c) = [(t.x, t.y, t.z), (t.y, t.z, t.x), (t.z, t.x, t.y)].first(where: { on[Self.pair($0.0, $0.1)] != nil }) else { out.append(t); continue }
            let k = Self.pair(a, b), between = on[k]!
            on[k] = nil
            let row = [a] + (a < b ? between : between.reversed()) + [b]
            for i in 1..<row.count where row[i] != c && row[i - 1] != c { left.append(SIMD3(row[i - 1], row[i], c)) }
        }
        triangles = out
    }

    static func key(_ a: Int32, _ b: Int32, _ c: Int32) -> UInt64 {
        let low = min(a, b, c), high = max(a, b, c), mid = a ^ b ^ c ^ low ^ high
        return UInt64(low) << 42 | UInt64(mid) << 21 | UInt64(high)
    }
    private static func pair(_ a: Int32, _ b: Int32) -> UInt64 { UInt64(UInt32(min(a, b))) << 32 | UInt64(UInt32(max(a, b))) }

    func at(_ i: Int32) -> SIMD3<Float> { SIMD3<Float>(points[Int(i)]) }

    /// Where a face looks at one of its points.
    func normal(_ face: Int32, at point: Int32) -> SIMD3<Float> {
        bent.isEmpty ? normals[Int(face)] : bent[UInt64(UInt32(point)) << 32 | UInt64(UInt32(face))] ?? normals[Int(face)]
    }

    /// Points that are nearly at one place become one: that is what closes hairline gaps and takes the crumbs off the eaves.
    private mutating func join(_ given: [Point], _ foot: [Bool]) -> [Int32] {
        let size = Self.near + 1
        func cell(_ p: Point) -> Point { Point((p.x + 40_000) / size, (p.y + 40_000) / size, (p.z + 80_000) / size) }
        func hash(_ c: Point) -> UInt64 { UInt64(UInt32(c.x)) << 42 | UInt64(UInt32(c.y)) << 21 | UInt64(UInt32(c.z)) }
        var there: [UInt64: Int32] = [:], next: [Int32] = []
        there.reserveCapacity(given.count)
        return given.indices.map { i in
            let p = given[i], c = cell(p)
            for x in -1...1 { for y in -1...1 { for z in -1...1 {
                var j = there[hash(c &+ Point(Int32(x), Int32(y), Int32(z)))] ?? -1
                while j >= 0 {
                    let d = points[Int(j)] &- p
                    if isFoot[Int(j)] == foot[i], d.x * d.x + d.y * d.y + d.z * d.z <= Self.near * Self.near { return j }
                    j = next[Int(j)]
                }
            } } }
            let n = Int32(points.count), h = hash(c)
            points.append(p)
            isFoot.append(foot[i])
            next.append(there[h] ?? -1)
            there[h] = n
            return n
        }
    }

    private mutating func group() {
        let count = triangles.count
        var cross = [SIMD3<Float>](repeating: .zero, count: count), longest = [Float](repeating: 0, count: count), area = longest
        var sides: [(key: UInt64, of: Int32)] = []
        sides.reserveCapacity(count * 3)
        for (i, t) in triangles.enumerated() {
            let a = at(t.x), b = at(t.y), c = at(t.z), n = simd_cross(b - a, c - a)
            (cross[i], area[i], longest[i]) = (n, simd_length(n) / 2, max(simd_distance(a, b), simd_distance(b, c), simd_distance(c, a)))
            for (p, q) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] { sides.append((Self.pair(p, q), Int32(i))) }
        }
        sides.sort { ($0.key, $0.of) < ($1.key, $1.of) }
        // Triangles beside each other, and how long the edge between them is.
        var beside: [(a: Int32, b: Int32, long: Float)] = [], from = 0
        beside.reserveCapacity(count * 2)
        // (edges upright that have nothing beside them: the wall next to it has its points at other heights)
        var upright: [(of: Int32, x: Int32, y: Int32, low: Int32, high: Int32)] = []
        while from < sides.count {
            var to = from + 1
            while to < sides.count, sides[to].key == sides[from].key { to += 1 }
            if to - from > 1 {
                let k = sides[from].key, long = simd_distance(at(Int32(k >> 32)), at(Int32(k & 0xffff_ffff)))
                for i in from..<min(to, from + 4) { for j in i + 1..<min(to, from + 4) where i < j { beside.append((sides[i].of, sides[j].of, long)) } }
            } else {
                let p = points[Int(sides[from].key >> 32)], q = points[Int(sides[from].key & 0xffff_ffff)]
                if abs(p.x - q.x) < 3, abs(p.y - q.y) < 3, abs(p.z - q.z) > 5 { upright.append((sides[from].of, p.x, p.y, min(p.z, q.z), max(p.z, q.z))) }
            }
            from = to
        }
        var starts = [Int](repeating: 0, count: count + 1), next = [Int32](repeating: 0, count: beside.count * 2)
        for s in beside { starts[Int(s.a) + 1] += 1; starts[Int(s.b) + 1] += 1 }
        for i in 0..<count { starts[i + 1] += starts[i] }
        var fill = starts
        for s in beside { next[fill[Int(s.a)]] = s.b; fill[Int(s.a)] += 1; next[fill[Int(s.b)]] = s.a; fill[Int(s.b)] += 1 }

        // One face: from its largest triangle on, all beside it that look the same way. A sliver has no direction of its own.
        func isSliver(_ i: Int) -> Bool { area[i] * 2 < 2 * longest[i] }
        faces = [Int32](repeating: -1, count: count)
        var sums: [SIMD3<Float>] = [], areas: [Float] = [], long: [Float] = [], stack: [Int32] = []
        for seed in (0..<count).sorted(by: { (area[$0], $1) > (area[$1], $0) }) where faces[seed] < 0 {
            let f = Int32(sums.count)
            var sum = cross[seed], all = area[seed], far = longest[seed]
            faces[seed] = f
            stack.append(Int32(seed))
            while let i = stack.popLast() {
                for j in next[starts[Int(i)]..<starts[Int(i) + 1]] where faces[Int(j)] < 0 {
                    let g = Int(j), d = simd_dot(sum, cross[g]), thin = isSliver(g)
                    guard thin || abs(d) >= Self.same * simd_length(sum) * area[g] * 2 else { continue }
                    faces[g] = f
                    all += area[g]
                    far = max(far, longest[g])
                    if !thin { sum += d < 0 ? -cross[g] : cross[g]; stack.append(j) }
                }
            }
            sums.append(sum)
            areas.append(all)
            long.append(far)
        }
        normals = sums.map { n in
            let l = simd_length(n), u = l > 0 ? n / l : SIMD3(0, 0, 1)
            return u.z < 0 ? -u : u
        }
        let n = normals.count
        var low = [Float](repeating: .infinity, count: n), high = [Float](repeating: -.infinity, count: n)
        for (i, t) in triangles.enumerated() {
            let f = Int(faces[i])
            for p in [t.x, t.y, t.z] { let z = Float(points[Int(p)].z); (low[f], high[f]) = (min(low[f], z), max(high[f], z)) }
        }
        let isWall = (0..<n).map { abs(normals[$0].z) < 0.25 && high[$0] - low[$0] > Self.step }

        // The borders between faces.
        var borders: [UInt64: Float] = [:]
        upright.sort { ($0.x, $0.y, $0.of, $0.low) < ($1.x, $1.y, $1.of, $1.low) }
        for i in upright.indices {
            let a = upright[i]
            for b in upright[(i + 1)...] {
                if b.x > a.x + 3 { break }
                let long = min(a.high, b.high) - max(a.low, b.low)
                if abs(b.y - a.y) <= 3, long > 0, faces[Int(a.of)] != faces[Int(b.of)] { borders[Self.pair(faces[Int(a.of)], faces[Int(b.of)]), default: 0] += Float(long) }
            }
        }
        for s in beside where faces[Int(s.a)] != faces[Int(s.b)] { borders[Self.pair(faces[Int(s.a)], faces[Int(s.b)]), default: 0] += s.long }
        func wide(_ f: Int) -> Float { areas[f] / max(long[f], 1) }

        // Walls and roofs that look nearly the same way have one tone, wherever on the building they are.
        var tones: [Int] = []
        for f in 0..<n {
            if let t = tones.first(where: { abs(simd_dot(normals[$0], normals[f])) > Self.alike }) { normals[f] = normals[t] } else if tones.count < 48 { tones.append(f) }
        }

        // What is too small to be a face of its own has the tone of the one it has the longest border with: a wall that of a wall, never of a roof
        // (it would be a white line down the front), a low step that of the roof before that of a wall.
        let given = areas, isStrip = (0..<n).map { wide($0) < Self.strip.wide }
        var isSmall = (0..<n).map { areas[$0] < Self.small.area || wide($0) < Self.small.wide }
        let list = borders.sorted { $0.key < $1.key }
        for _ in 0..<3 where isSmall.contains(true) || isStrip.contains(true) {
            var best: [Int: (isRoof: Int, long: Float, area: Float, from: Int)] = [:]
            for (k, l) in list {
                let a = Int(k >> 32), b = Int(k & 0xffff_ffff)
                for (s, g) in [(a, b), (b, a)] where areas[s] > 0 && !isSmall[g] && (isSmall[s] || isStrip[s] && given[s] * Self.strip.of < areas[g]) && (!isWall[s] || isWall[g]) {
                    let isRoof = !isWall[s] && normals[g].z > 0.25 ? 1 : 0
                    if let o = best[s], (o.isRoof, o.long, o.area) >= (isRoof, l, areas[g]) { continue }
                    best[s] = (isRoof, l, areas[g], g)
                }
            }
            if best.isEmpty { break }
            for (s, o) in best { (normals[s], isSmall[s], areas[s]) = (normals[o.from], false, 0) }
        }
        // (a low step that touches nothing: the tone of the building's largest roof)
        if let roof = (0..<n).filter({ areas[$0] > 0 && normals[$0].z > 0.25 }).max(by: { areas[$0] < areas[$1] }) {
            for f in 0..<n where areas[f] > 0 && !isWall[f] && normals[f].z < 0.25 { (normals[f], areas[f]) = (normals[roof], 0) }
        }

        // Bends: the light goes over from one face to the next.
        var soft: [Int32: [Int32]] = [:]
        for (k, _) in list {
            let a = Int(k >> 32), b = Int(k & 0xffff_ffff), d = abs(simd_dot(normals[a], normals[b]))
            let across = d > Self.slight.cosine ? Self.slight.wide : Self.bend.wide
            guard d > Self.bend.cosine, d < 0.9999, areas[a] > 0, areas[b] > 0, wide(a) < across, wide(b) < across else { continue }
            soft[Int32(a), default: []].append(Int32(b))
            soft[Int32(b), default: []].append(Int32(a))
        }
        guard !soft.isEmpty else { return }
        var touching: [Int32: Set<Int32>] = [:]
        for (i, t) in triangles.enumerated() where soft[faces[i]] != nil { for p in [t.x, t.y, t.z] { touching[p, default: []].insert(faces[i]) } }
        for (p, all) in touching where all.count > 1 {
            for f in all {
                let own = normals[Int(f)]
                var sum = own
                for g in soft[f] ?? [] where all.contains(g) { let o = normals[Int(g)]; sum += simd_dot(o, own) < 0 ? -o : o }
                bent[UInt64(UInt32(p)) << 32 | UInt64(UInt32(f))] = simd_normalize(sum)
            }
        }
    }

    /// The same building with the points in one small cube made one: triangles that collapse go. - Returns: them, and each one's face
    func coarser(_ grid: Int32) -> [(corners: SIMD3<Int32>, face: Int32)] {
        func hash(_ i: Int) -> UInt64 {
            // (a foot stays a foot)
            let p = points[i], z = isFoot[i] ? 0 : (p.z + 80_000) / grid + 1
            return UInt64(UInt32((p.x + 40_000) / grid)) << 42 | UInt64(UInt32((p.y + 40_000) / grid)) << 21 | UInt64(UInt32(z))
        }
        var stand: [UInt64: Int32] = [:]
        for i in points.indices {
            // The highest one stands for all: roofs keep their height.
            if let s = stand[hash(i)], points[Int(s)].z >= points[i].z { continue }
            stand[hash(i)] = Int32(i)
        }
        let instead = points.indices.map { stand[hash($0)] ?? Int32($0) }
        var out: [(SIMD3<Int32>, Int32)] = [], seen: Set<UInt64> = []
        for (i, t) in triangles.enumerated() {
            let a = instead[Int(t.x)], b = instead[Int(t.y)], c = instead[Int(t.z)]
            if a != b, b != c, a != c, seen.insert(Self.key(a, b, c)).inserted { out.append((SIMD3(a, b, c), faces[i])) }
        }
        return out
    }
}
