import CoreLocation
import Foundation
import simd

/// One tile of the land as the app keeps it: swisstopo's irregular mesh, its points on Mercator's map, its triangles sorted into 4 × 4 parts so that
/// what is out of sight need not be drawn, and a skirt round its edge that hides the step to a neighbour of another level.
///
/// The mesh is kept as it comes: an even grid of as many triangles is up to ten times further off at a cliff (Lauterbrunnen, level 13: 91 m
/// instead of 9 m at the worst percent).
nonisolated struct LandMesh: Sendable {
    /// 8 bytes. x and y are 0…32767 from the north-west; the highest bit of x says "skirt". h: 0…65535 of `range`.
    struct Point: BitwiseCopyable, Sendable {
        var x: UInt16, y: UInt16, h: UInt16
        /// How far the way up leans to the east and to the north, −127…127. The lowest bit of the two says how much of a wall the point is a part of (`wall`), so a new lean is always made with `lean(_:wall:)`.
        var lean: SIMD2<Int8>

        /// How much of a wall the point is a part of, in thirds: 0…3.
        var wall: Int { Self.wall(lean) }
        @inline(__always) static func wall(_ lean: SIMD2<Int8>) -> Int {
            Int(lean.x & 1) << 1 | Int(lean.y & 1)
        }

        /// The nearest numbers that say that much of a wall, at most 1/127 off. (Beside its triangles a tile's lean goes on beyond all measure, where they do not cover it.)
        @inline(__always) static func lean(_ way: SIMD2<Float>, wall: Int = 0) -> SIMD2<Int8> {
            func near(_ v: Float, _ odd: Float) -> Int8 {
                let x = ((v * 127 - odd) / 2).rounded() * 2 + odd, most = 126 + odd
                return x > -most ? x < most ? Int8(x) : Int8(most) : x.isNaN ? Int8(odd) : Int8(-most)
            }
            return SIMD2(near(way.x, Float(wall >> 1 & 1)), near(way.y, Float(wall & 1)))
        }
    }

    /// A sixteenth of the tile: its triangles, and the box round them (as in `Point`, heights in metres).
    struct Part: BitwiseCopyable, Sendable {
        var first: UInt32 = 0, count: UInt32 = 0
        var west: Float = 0, north: Float = 0, east: Float = 0, south: Float = 0
        var low: Float = 0, high: Float = 0
    }

    static let version = 9
    static let side = 4, full: Float = 32767, hang: UInt16 = 0x8000

    var low: Float, range: Float
    var points: [Point]
    var triangles: [UInt32]
    /// Row by row from the north-west, and after them the skirt. (Between the two, in no part, what of the surface is not drawn: `LandCut.mouth`. And behind the skirt, in no part either, `lids`.)
    var parts: [Part]
    /// Indices of the surface that are drawn.
    var drawn: Int { Int(parts[15].first + parts[15].count) }
    /// Those of the land as it was where a cut has taken some away that is not to be missed yet (`LandCut.hasLid`): it lies over what is there now, and is no part of the surface whose height one asks for.
    var lids: Range<Int> { Int(parts[16].first + parts[16].count) ..< triangles.count }
    /// The points that are a quay's (`LandCut`), by their numbers, in order: those of its face, and the level land and water beside that. A tile without a quay has none, and nothing of them on the disk.
    var quays: [UInt32] = []

    init(_ mesh: QuantizedMesh, _ key: TileKey) {
        let n = mesh.u.count, rect = LandGrid.rect(key)
        let count = Double(1 << Int(key.level)), south = Double(key.y) / count * 180 - 90,
            west = Double(key.x) / count * 180 - 180, degrees = 180 / count
        let low = mesh.low, range = max(0.01, mesh.high - mesh.low)
        // The points' rows are even in degrees; on the map they are not. (Exact at 65 rows, between them the curve through three.)
        let steps = 64
        let rows = (0 ... steps)
            .map {
                (LocalFrame.y(south + degrees * Double($0) / Double(steps)) - rect.north) / rect
                    .height * Double(Self.full)
            }
        // The earth's axes, east and north. (One pair is enough for a tile, but at the coarsest levels.)
        func axes(_ lon: Double, _ lat: Double) -> (SIMD3<Float>, SIMD3<Float>) {
            let (o, a) = (lon * .pi / 180, lat * .pi / 180)
            return (
                SIMD3(Float(-sin(o)), Float(cos(o)), 0),
                SIMD3(Float(-sin(a) * cos(o)), Float(-sin(a) * sin(o)), Float(cos(a)))
            )
        }
        let middle = axes(west + degrees / 2, south + degrees / 2)
        var points: [Point] = []
        points.reserveCapacity(n + 1024)
        let ups = mesh.normals
        for i in 0 ..< n {
            let t = Double(mesh.v[i]) / Double(Self.full) * Double(steps), k = min(Int(t), steps - 1), f = t - Double(k)
            let bend = k + 2 <= steps ? (rows[k + 2] - 2 * rows[k + 1] + rows[k]) / 2 :
                (rows[k + 1] - 2 * rows[k] + rows[k - 1]) / 2
            let y = rows[k] + (rows[k + 1] - rows[k]) * f + bend * f * (f - 1)
            var lean = SIMD2<Float>.zero
            if !ups.isEmpty {
                let (e, o) = key.level > 8 ? middle : axes(
                    west + degrees * Double(mesh.u[i]) / 32767,
                    south + degrees * Double(mesh.v[i]) / 32767
                )
                lean = SIMD2(simd_dot(ups[i], e), simd_dot(ups[i], o))
            }
            points.append(Point(
                x: mesh.u[i],
                y: UInt16(max(0, min(32767, y.rounded()))),
                h: UInt16((Float(mesh.h[i]) / 32767 * 65535).rounded()),
                lean: Point.lean(lean)
            ))
        }

        if !ups.isEmpty, key.level >= 10 {
            let metre = LocalFrame(CLLocationCoordinate2D(latitude: south + degrees / 2, longitude: west + degrees / 2))
                .metre
            Self.calm(&points, mesh.triangles, range: range, wide: rect.width / metre, tall: rect.height / metre)
        }

        self.init(low: low, range: range, points, mesh.triangles)
    }

    /// Of the surface's points and triangles: sorts them into parts and hangs the skirt round it.
    init(low: Float, range: Float, _ points: [Point], _ corners: [UInt32]) {
        // Each triangle goes to the part its middle is in, the parts one after the other.
        let t = corners.count / 3, cell = 3 * 32768 / Self.side
        var home = [UInt8](repeating: 0, count: t), sizes = [Int](repeating: 0, count: 16)
        for i in 0 ..< t {
            let (a, b, c) = (
                points[Int(corners[i * 3])],
                points[Int(corners[i * 3 + 1])],
                points[Int(corners[i * 3 + 2])]
            )
            let p = (Int(a.y) + Int(b.y) + Int(c.y)) / cell * Self.side + (Int(a.x) + Int(b.x) + Int(c.x)) / cell
            home[i] = UInt8(p)
            sizes[p] += 1
        }
        var at = [Int](repeating: 0, count: 16), parts = [Part](repeating: Part(), count: 17)
        for p in 0 ..< 16 { at[p] = p == 0 ? 0 : at[p - 1] + sizes[p - 1]; parts[p] = Part(
            first: UInt32(at[p] * 3),
            count: UInt32(sizes[p] * 3),
            west: 32767,
            north: 32767,
            east: 0,
            south: 0,
            low: .infinity,
            high: -.infinity
        ) }
        var triangles = [UInt32](repeating: 0, count: t * 3)
        let toMetres = range / 65535
        for i in 0 ..< t {
            let p = Int(home[i]), o = at[p] * 3
            at[p] += 1
            for k in 0 ..< 3 {
                let v = corners[i * 3 + k], q = points[Int(v)], h = low + Float(q.h) * toMetres
                triangles[o + k] = v
                parts[p].west = min(parts[p].west, Float(q.x)); parts[p].east = max(parts[p].east, Float(q.x))
                parts[p].north = min(parts[p].north, Float(q.y)); parts[p].south = max(parts[p].south, Float(q.y))
                parts[p].low = min(parts[p].low, h); parts[p].high = max(parts[p].high, h)
            }
        }
        self.init(low: low, range: range, points, triangles, parts: parts)
    }

    /// Of a surface that is sorted: hangs the skirt round it. Behind the triangles of the parts may be others, which are not drawn.
    /// - Parameters:
    ///   - parts: 17; the last, the skirt, is set here
    ///   - tubes: x and y as of the points: over them the skirt ends at their ceiling, or it would be a wall across a tunnel that goes on in the next tile
    ///   - lid: `lids`, with points of its own
    ///   - quays: which of the surface's points are a quay's, in order
    init(
        low: Float,
        range: Float,
        _ surface: [Point],
        _ sorted: [UInt32],
        parts own: [Part],
        tubes: [LandTube] = [],
        lid: (points: [Point], triangles: [UInt32]) = ([], []),
        quays some: [UInt32] = []
    ) {
        var points = surface, triangles = sorted, parts = own, lines = [[Int]](repeating: [], count: 4), quays = some
        let isQuay = Set(some)
        surface.withUnsafeBufferPointer { p in
            var i = 0
            while i < p.count {
                let (x, y) = (p[i].x, p[i].y)
                if y == 0 { lines[0].append(i) } else if y == 32767 { lines[1].append(i) }
                if x == 0 { lines[2].append(i) } else if x == 32767 { lines[3].append(i) }
                i += 1
            }
        }
        // The skirt: the points of each edge once more, hanging (how deep, the frame says), and two triangles between two of them.
        let first = triangles.count
        for edge in 0 ..< 4 {
            let line = lines[edge].sorted { edge < 2 ? points[$0].x < points[$1].x : points[$0].y < points[$1].y }
            guard line.count > 1 else { continue }
            let from = points.count
            for i in line {
                var p = points[i]
                p.x |= Self.hang
                if !isQuay.isEmpty, isQuay.contains(UInt32(i)) { quays.append(UInt32(points.count)) }
                points.append(p)
            }
            let gaps = Self.gaps(tubes, isVertical: edge >= 2, at: edge % 2 == 0 ? 0 : Double(Self.full))
            for i in 0 ..< line.count - 1 {
                let (a, b, c, d) = (UInt32(line[i]), UInt32(line[i + 1]), UInt32(from + i), UInt32(from + i + 1))
                if !gaps.isEmpty {
                    let (p, q) = (points[line[i]], points[line[i + 1]]), u = Double(edge < 2 ? p.x : p.y),
                        v = Double(edge < 2 ? q.x : q.y), here = gaps.filter { $0.from < v && $0.to > u }
                    if !here.isEmpty {
                        // In pieces, over the tubes and beside them, each with points of its own: always one of the edge, and then what hangs from that.
                        let ends = ([u, v] + here.flatMap { [$0.from, $0.to] }.filter { $0 > u && $0 < v }).sorted()
                        for (s, t) in zip(ends, ends.dropFirst()) where t - s >= 1 {
                            let over = here.filter { $0.from < (s + t) / 2 && $0.to > (s + t) / 2 }
                            func ceiling(_ at: Double) -> Double? {
                                over
                                    .map { ($0.top(at) - Double(low)) / Double(range) * 65535 }.max()
                            }
                            // (where the land goes up through the ceiling, at the step behind a front, it hangs from there on only: from the step's foot on it was a strip across the opening)
                            var some = [s, t]
                            if let a = ceiling(s), let b = ceiling(t), case let (c, d) = (
                                Double(p.h) + (Double(q.h) - Double(p.h)) * (s - u) / (v - u) - a,
                                Double(p.h) + (Double(q.h) - Double(p.h)) * (t - u) / (v - u) - b
                            ), c * d < 0 {
                                some.insert(s + (t - s) * c / (c - d), at: 1)
                            }
                            for (s, t) in zip(some, some.dropFirst()) {
                                let n = UInt32(points.count)
                                for at in [s, t] {
                                    let m = Self.between(p, q, (at - u) / (v - u))
                                    points.append(m)
                                    guard let top = ceiling(at) else { points.append(Point(
                                        x: m.x | Self.hang,
                                        y: m.y,
                                        h: m.h,
                                        lean: m.lean
                                    )); continue }
                                    points.append(Point(
                                        x: m.x,
                                        y: m.y,
                                        h: UInt16(max(0, min(Double(m.h), top.rounded()))),
                                        lean: m.lean
                                    ))
                                }
                                triangles += [n, n + 1, n + 2, n + 2, n + 1, n + 3]
                            }
                        }
                        continue
                    }
                }
                triangles += [a, c, b, b, c, d]
            }
        }
        parts[16] = Part(
            first: UInt32(first),
            count: UInt32(triangles.count - first),
            west: 0,
            north: 0,
            east: Self.full,
            south: Self.full,
            low: low,
            high: low + range
        )
        let own = UInt32(points.count)
        points += lid.points
        triangles += lid.triangles.map { $0 + own }
        (self.low, self.range, self.points, self.triangles, self.parts, self.quays) = (
            low,
            range,
            points,
            triangles,
            parts,
            quays
        )
    }
    /// Where a tube lies under an edge of the tile, or under a line in it: from where to where along that, and how high its ceiling is there.
    private struct Gap {
        var from: Double, to: Double, tops: (Double, Double)
        func top(_ at: Double) -> Double {
            tops.0 + (tops.1 - tops.0) * (at - from) / max(1e-9, to - from)
        }
    }
    /// Those under the line x = `at`, or y = `at`.
    private static func gaps(_ tubes: [LandTube], isVertical: Bool, at: Double) -> [Gap] {
        let (along, across) = isVertical ? (1, 0) : (0, 1)
        func place(_ v: Double) -> SIMD2<Double> {
            isVertical ? SIMD2(at, v) : SIMD2(v, at)
        }
        return tubes.flatMap { tube -> [Gap] in
            let ring = tube.ring, hits = ring.indices.compactMap { i -> Double? in
                let a = ring[i], b = ring[(i + 1) % ring.count]
                return (a[across] > at) == (b[across] > at) ? nil : a[along] + (b[along] - a[along]) * (
                    at - a[across]
                ) /
                    (b[across] - a[across])
            }.sorted()
            // (a ring with a corner that is nowhere hangs over no edge)
            return hits.allSatisfy(\.isFinite) ? stride(from: 0, to: hits.count - 1, by: 2).map { Gap(
                from: hits[$0],
                to: hits[$0 + 1],
                tops: (tube.top(at: place(hits[$0])), tube.top(at: place(hits[$0 + 1])))
            ) } : []
        }.filter { $0.tops.0.isFinite && $0.tops.1.isFinite }
    }
    private static func between(_ p: Point, _ q: Point, _ t: Double) -> Point {
        func mix(_ a: Double, _ b: Double) -> Double {
            (a + (b - a) * t).rounded()
        }
        return Point(
            x: UInt16(mix(Double(p.x), Double(q.x))),
            y: UInt16(mix(Double(p.y), Double(q.y))),
            h: UInt16(mix(Double(p.h), Double(q.h))),
            lean: Point.lean(
                (SIMD2<Float>(p.lean) + (SIMD2<Float>(q.lean) - SIMD2<Float>(p.lean)) * Float(t)) / 127,
                wall: Int(mix(Double(p.wall), Double(q.wall)))
            )
        )
    }

    /// At most one million grid-cell checks when smoothing normals for a tile (real tiles stay well below 200,000).
    static let maxCalmWork = 1_000_000

    /// The ways up on walls, evened out. There swisstopo's points stand in a zigzag of the wall's upper and its lower edge, and each looks another way: drawn so, a cliff
    /// is a comb. So where the land is steeper than 50° the way up is that of its heights, smoothed over some 8 m. Less steep land takes a good half of it near by, so that
    /// ridges and edges are rounded by the light and slopes are quiet. Short, low slopes in otherwise even land (quays, ramps, dams of up to some 5 m) have next to no light of
    /// their own: they are a few rough triangles, and drew bright streaks along every river in a town. The shape stays as it is. Points at the tile's edge go by those along that edge alone (`Walls.even`), which the neighbour has too.
    ///
    /// Near by it also says what is a wall (`Point.wall`): there the ground's picture, which is from above, is not drawn. That is land with more height within 2.5 m to each side than the slope round it gives, from 1.6 m on. The upper edge is
    /// none of it, or the street there would have the zigzag that edge has in swisstopo's mesh.
    static func calm(_ points: inout [Point], _ triangles: [UInt32], range: Float, wide: Double, tall: Double) {
        let side = 96, n = side + 1, isNear = max(wide, tall) / Double(side) < 7
        guard Double(range) > (isNear ? 1.5 : min(wide, tall) / 40) else { return }
        let step = full / Float(side), scale = range / 65535
        // The heights on an even grid…
        var field = [Float](repeating: .nan, count: n * n)
        var aborted = false
        field.withUnsafeMutableBufferPointer { f in points.withUnsafeBufferPointer { p in
            var work = 0
            for t in stride(from: 0, to: triangles.count - 2, by: 3) {
                let (a, b, c) = (p[Int(triangles[t])], p[Int(triangles[t + 1])], p[Int(triangles[t + 2])])
                let (ax, ay, bx, by, cx, cy) = (
                    Float(a.x) / step,
                    Float(a.y) / step,
                    Float(b.x) / step,
                    Float(b.y) / step,
                    Float(c.x) / step,
                    Float(c.y) / step
                )
                let area = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
                guard abs(area) > 1e-9 else { continue }
                let x0 = max(0, Int(min(ax, bx, cx).rounded(.up))), x1 = min(side, Int(max(ax, bx, cx).rounded(.down)))
                let y0 = max(0, Int(min(ay, by, cy).rounded(.up))), y1 = min(side, Int(max(ay, by, cy).rounded(.down)))
                guard x0 <= x1, y0 <= y1 else { continue }
                work += (x1 - x0 + 1) * (y1 - y0 + 1)
                if work > Self.maxCalmWork { aborted = true; return }
                for y in y0 ... y1 { for x in x0 ... x1 {
                    let (u, v) = (Float(x), Float(y))
                    let j = ((u - ax) * (cy - ay) - (cx - ax) * (v - ay)) / area,
                        k = ((bx - ax) * (v - ay) - (u - ax) * (by - ay)) / area
                    if j >= -1e-3, k >= -1e-3,
                       j + k <=
                       1.002 { f[y * n + x] = (Float(a.h) * (1 - j - k) + Float(b.h) * j + Float(c.h) * k) * scale }
                } }
            }
        } }
        guard !aborted else { return }
        for i in 1 ..< n * n where field[i].isNaN { field[i] = field[i - 1] }
        guard !field[0].isNaN else { return }
        let heights = isNear ? field : []
        // …smoothed, twice each way…
        let (dx, dy) = (Float(wide) / Float(side), Float(tall) / Float(side))
        func smooth(_ field: inout [Float], _ stride: Int, _ across: Int, _ cell: Float, _ metres: Float) {
            let reach = max(1, min(8, Int((metres / cell).rounded())))
            var line = [Float](repeating: 0, count: n)
            for l in 0 ..< n { for _ in 0 ..< 2 {
                for i in 0 ..< n {
                    var sum: Float = 0
                    for d in -reach ... reach { sum += field[l * across + max(0, min(n - 1, i + d)) * stride] }
                    line[i] = sum / Float(2 * reach + 1)
                }
                for i in 0 ..< n { field[l * across + i * stride] = line[i] }
            } }
        }
        // (near by also how high the land is within some 25 m of a place, and its lie there without what is small)
        var height = [Float](), even = [Float]()
        if isNear {
            var (low, high) = (field, field)
            func spread(_ stride: Int, _ across: Int, _ cell: Float) {
                let reach = max(1, min(16, Int((25 / cell).rounded())))
                var (a, b) = ([Float](repeating: 0, count: n), [Float](repeating: 0, count: n))
                for l in 0 ..< n {
                    for i in 0 ..< n {
                        var (x, y) = (Float.infinity, -Float.infinity)
                        for j in Swift.stride(from: max(0, i - reach), through: min(n - 1, i + reach), by: 2) { x = min(
                            x,
                            low[l * across + j * stride]
                        ); y = max(y, high[l * across + j * stride]) }
                        (a[i], b[i]) = (x, y)
                    }
                    for i in 0 ..< n { low[l * across + i * stride] = a[i]; high[l * across + i * stride] = b[i] }
                }
            }
            spread(1, n, dx)
            spread(n, 1, dy)
            height = zip(low, high).map { $1 - $0 }
        }
        smooth(&field, 1, n, dx, 6)
        smooth(&field, n, 1, dy, 6)
        if isNear {
            even = field
            smooth(&even, 1, n, dx, 20)
            smooth(&even, n, 1, dy, 20)
        }
        // (from afar a cell is a whole flank: there the relief stays as crisp as it was measured)
        let soft = 0.6 * max(0, min(1, (12 - max(dx, dy)) / 8))
        // …and how they lean there.
        func slope(_ field: [Float], _ x: Int, _ y: Int) -> SIMD2<Float> {
            let (w, e, o, s) = (max(0, x - 1), min(side, x + 1), max(0, y - 1), min(side, y + 1))
            return SIMD2(
                (field[y * n + e] - field[y * n + w]) / (Float(e - w) * dx),
                (field[o * n + x] - field[s * n + x]) / (Float(s - o) * dy)
            )
        }
        // (for walls also the land smoothed over some 2 m, and how far round a place they are looked for)
        let hasWalls = isNear && height.contains { $0 > Walls.from }, round = max(2.5, dx, dy)
        var crisp = hasWalls ? heights : []
        if hasWalls { smooth(&crisp, 1, n, dx, 1); smooth(&crisp, n, 1, dy, 1) }
        /// Of a place in cells, as high as that, with the slope round it, and its own.
        func wall(_ u: Float, _ v: Float, _ own: Float, _ g: SIMD2<Float>, _ steep: Float) -> Int {
            var (low, high) = (own, own)
            for y in max(0, Int((v - round / dy).rounded(.up))) ... min(side, Int(v + round / dy)) {
                let away = (Float(y) - v) * dy, wide = max(0, round * round - away * away).squareRoot() / dx,
                    from = max(
                        0,
                        Int((u - wide).rounded(.up))
                    ), to = min(side, Int(u + wide))
                if from <=
                    to { for x in from ... to { let h = heights[y * n + x]; low = min(low, h); high = max(high, h) } }
            }
            return Walls.share(high - low, given: 2 * round * min(3, simd_length(g)), below: high - own, steep: steep)
        }
        for i in points.indices where points[i].x > 0 && points[i].x < 32767 && points[i].y > 0 && points[i].y < 32767 {
            let (u, v) = (Float(points[i].x) / step, Float(points[i].y) / step), x = min(side - 1, Int(u)), y = min(
                side - 1,
                Int(v)
            ), (fx, fy) = (u - Float(x), v - Float(y))
            func lie(_ f: [Float]) -> SIMD2<Float> {
                (slope(f, x, y) * (1 - fx) + slope(f, x + 1, y) * fx) * (1 - fy) +
                    (slope(
                        f,
                        x,
                        y + 1
                    ) * (1 - fx) + slope(f, x + 1, y + 1) * fx) * fy
            }
            var g = lie(field), way = SIMD2<Float>(points[i].lean) / 127, part = 0
            if hasWalls, height[y * n + x] > Walls.from, case let steep = simd_length(lie(crisp)),
               steep > Walls.steep
            { part = wall(
                u,
                v,
                Float(points[i].h) * scale,
                g,
                steep
            ) }
            if isNear {
                let k = max(0, min(1, (10 - height[y * n + x]) / 5))
                if k > 0 {
                    g += (lie(even) - g) * k
                    way = way * (1 - k) - g / (1 + simd_length_squared(g)).squareRoot() * k
                }
            }
            let up = 1 / (1 + simd_length_squared(g)).squareRoot(), t = max(0, min(1, (0.643 - up) / 0.18)), s = max(
                0,
                min(1, (0.998 - up) / 0.03)
            ), much = max(t * t * (3 - 2 * t), soft * s)
            if much > 0 { way = way * (1 - much) - g * up * much }
            let l = simd_length(way)
            points[i].lean = Point.lean(l > 1 ? way / l : way, wall: part)
        }
        guard isNear else { return }
        // The points at the tile's edges go by the heights along that edge alone, which the neighbour has too; and what lies in a corner, in four tiles, is no wall.
        for edge in 0 ..< 4 {
            let line = points.indices
                .filter { edge < 2 ? points[$0].y == (edge == 0 ? 0 : 32767) : points[$0].x == (edge == 2 ? 0 : 32767) }
                .map { (
                    i: $0,
                    at: Float(edge < 2 ? points[$0].x : points[$0].y) / full,
                    height: Float(points[$0].h) * scale
                ) }.sorted { $0.at < $1.at }
            let long = Float(edge < 2 ? wide : tall), ways = Walls.even(
                line.map { ($0.at, SIMD2<Float>(points[$0.i].lean) / 127) },
                long
            )
            for ((p, wall), way) in zip(zip(line, Walls.along(line.map { ($0.at, $0.height) }, long)), ways)
                where p.at > 0 && p.at < 1
            { points[p.i].lean = Point.lean(
                way,
                wall: wall
            ) }
        }
    }

    /// How much of a wall a place is a part of, by the land round it.
    nonisolated enum Walls {
        /// Metres a wall is higher than the slope it stands in, at least; and from where on it is one in full.
        static let from: Float = 1.6, full: Float = 3
        /// Metres down for each metre at least (32°).
        static let steep: Float = 0.62

        static func ease(_ a: Float, _ b: Float, _ x: Float) -> Float {
            let t = max(
                0,
                min(1, (x - a) / (b - a))
            ); return t * t * (3 - 2 * t)
        }

        /// - Parameters:
        ///   - drop: metres from the lowest to the highest place within 2.5 m
        ///   - given: how many of them the slope round it gives anyway (of a cliff not all, or it would be none)
        ///   - below: how far the place itself is below the highest: the upper edge is no part of the wall
        ///   - steep: metres down for each metre there, over some 2 m
        /// - Returns: thirds
        static func share(_ drop: Float, given: Float, below: Float, steep: Float) -> Int {
            drop <= from ? 0 : Int((ease(from, full, drop - given) * ease(0.05, 0.25, below / drop) * (1 - ease(
                0.55,
                0.85,
                1 / (1 + steep * steep).squareRoot()
            )) * 3).rounded())
        }

        /// The ways up along one edge of a tile, `long` metres, in order. On a cliff each goes by those within 6 m of it, the nearer the more: a single ledge between two rocks was a light notch there, one above the other as if the
        /// rock had a crack from tile to tile, while beside the edge all is even. What is less steep than 50° there keeps its own.
        static func even(_ line: [(at: Float, way: SIMD2<Float>)], _ long: Float) -> [SIMD2<Float>] {
            let reach = 6 / max(1, long)
            var first = 0
            return line.indices.map { i in
                while line[i].at - line[first].at > reach { first += 1 }
                var sum = SIMD2<Float>.zero, all: Float = 0, j = first
                while j < line.count, line[j].at - line[i].at < reach {
                    // (each stands for the stretch to half way to the next ones, however close they are)
                    let share = (1 - abs(line[j].at - line[i].at) / reach) *
                        (line[min(line.count - 1, j + 1)].at - line[max(
                            0,
                            j - 1
                        )].at)
                    sum += line[j].way * share
                    all += share
                    j += 1
                }
                guard all > 0 else { return line[i].way }
                let way = sum / all, up = max(0, 1 - simd_length_squared(way)).squareRoot(), t = max(
                    0,
                    min(1, (0.643 - up) / 0.18)
                )
                return line[i].way + (way - line[i].way) * (t * t * (3 - 2 * t))
            }
        }

        /// How much of a wall the places along one edge of a tile are, `long` metres, in order.
        static func along(_ line: [(at: Float, height: Float)], _ long: Float) -> [Int] {
            let none = [Int](repeating: 0, count: line.count), count = 192, step = long / Float(count)
            guard line.count > 1, let low = line.map(\.height).min(), let high = line.map(\.height).max(),
                  high - low > from else { return none }
            var even: [Float] = [], k = 0
            for i in 0 ... count {
                let t = Float(i) / Float(count)
                while k < line.count - 2, line[k + 1].at < t { k += 1 }
                let (a, b) = (line[k], line[k + 1])
                even.append(a.height + (b.height - a.height) * max(0, min(1, (t - a.at) / max(1e-9, b.at - a.at))))
            }
            func window(_ i: Int, _ reach: Int) -> ClosedRange<Int> {
                max(0, i - reach) ... min(count, i + reach)
            }
            func cells(_ metres: Float) -> Int {
                max(1, Int((metres / step).rounded()))
            }
            /// Metres up for each metre, of the heights smoothed over so many to each side.
            func slope(_ i: Int, _ reach: Int) -> Float {
                func mean(_ i: Int) -> Float {
                    var sum: Float = 0; for j in i - reach ... i + reach
                    { sum += even[max(
                        0,
                        min(count, j)
                    )] }; return sum / Float(2 * reach + 1)
                }
                let (a, b) = (max(0, i - 1), min(count, i + 1))
                return (mean(b) - mean(a)) / (Float(b - a) * step)
            }
            let reach = cells(2.5)
            return line.map { p in
                let t = max(0, min(1, p.at)) * Float(count), i = min(count - 1, Int(t)), f = t - Float(i)
                func between(_ v: (Int) -> Float) -> Float {
                    v(i) * (1 - f) + v(i + 1) * f
                }
                let top = between { even[window($0, reach)].max()! },
                    drop = top - between { even[window($0, reach)].min()! }
                return share(
                    drop,
                    given: 2 * Float(reach) * step * min(3, abs(between { slope($0, cells(6)) })),
                    below: top - p.height,
                    steep: abs(between { slope($0, cells(1)) })
                )
            }
        }
    }

    // MARK: On the disk

    /// Points at most for indices of 2 bytes: the last number there is means "begin anew" to the graphics chip.
    static let narrow = 65535

    init?(_ blob: TileBlob) {
        let head = blob.array(0, as: Float.self)
        parts = blob.array(1, as: Part.self)
        guard head.count == 4, parts.count == 17, head.allSatisfy(\.isFinite), (0 ... 1e7).contains(head[2]),
              (0 ... 1e8).contains(head[3]) else { return nil }
        (low, range, points, quays) = (head[0], head[1], blob.array(2, as: Point.self), blob.array(4, as: UInt32.self))
        let n = points.count, count = Int(head[3])
        // Whole triangles, the parts one after the other from the first corner on, and behind what is not drawn the skirt. (`LandCut` goes by that, and by none of the surface's points being beside the tile or one of the skirt's. It reads the points a triangle names without asking again: whoever loosens a check here lets it read beside them.)
        var at = 0
        for p in parts[..<16] {
            guard Int(p.first) == at, p.count % 3 == 0,
                  [p.west, p.north, p.east, p.south].allSatisfy({ (0 ... Self.full).contains($0) }) else { return nil }
            at += Int(p.count)
        }
        let first = Int(parts[16].first), short = n <= Self.narrow
        guard n == Int(head[2]), blob.size(3) == count * (short ? 2 : 4), at <= first, first % 3 == 0,
              case let end = first + Int(parts[16].count), end <= count, (count - end) % 3 == 0 else { return nil }
        // (no more than that is asked of each number, all of it in one go: thousands of tiles are read)
        func corners<T: FixedWidthInteger & UnsignedInteger & BitwiseCopyable>(_ type: T
            .Type) -> (all: [UInt32], surface: UInt32, skirt: UInt32)
        {
            blob.read(3, as: type) { t in
                var all = [UInt32](repeating: 0, count: count), surface: UInt32 = 0, skirt: UInt32 = 0
                for i in 0 ..< first { let c = UInt32(truncatingIfNeeded: t[i]); all[i] = c; surface = max(surface, c) }
                for i in first ..< count { let c = UInt32(truncatingIfNeeded: t[i]); all[i] = c; skirt = max(skirt, c) }
                return (all, surface, skirt)
            }
        }
        let c = short ? corners(UInt16.self) : corners(UInt32.self), own = points,
            surface = points.firstIndex { $0.x >= Self.hang } ?? n
        // (nothing of a lid hangs)
        guard c.surface < surface, c.skirt < n, points[..<surface].allSatisfy({ $0.y <= 32767 }),
              c.all[end...].allSatisfy({ own[Int($0)].x < Self.hang }) else { return nil }
        triangles = c.all
    }

    func blob() throws -> TileBlob {
        var w = TileBlob.Writer()
        w.add([low, range, Float(points.count), Float(triangles.count)])
        w.add(parts)
        w.add(points)
        if points.count <= Self.narrow { w.add(triangles.map { UInt16(truncatingIfNeeded: $0) }) }
        else { w.add(triangles) }
        if !quays.isEmpty { w.add(quays) }
        return try w.blob()
    }

    /// Builds downward skirt triangles (`x |= LandMesh.hang` on bottom vertices) along an interior cut of a tile so a
    /// clipped parent sub-rectangle seals seamlessly against any finer neighbour. Over a tube they end at its ceiling, as the skirt round the tile does, and from
    /// what a tile leaves out for a tunnel's front nothing hangs: only while that is closed, and drawn like the rest.
    /// - Parameters:
    ///   - vertices: tile's `LandVertex` buffer (surface + outer skirt)
    ///   - indices: raw bytes of the tile's index buffer (`UInt16` when `short`, `UInt32` otherwise)
    ///   - short: `true` for 2-byte indices, `false` for 4-byte indices
    ///   - indexCount: exact valid index count in `indices`
    ///   - parts: tile's 17 `Part` entries (first 16 are the 4×4 surface grid)
    ///   - isVertical: `true` for a vertical line `x == cut` spanning `y in span0...span1`; `false` for horizontal `y == cut` spanning `x in span0...span1`
    ///   - cut: quantized cut coordinate in `1...32766` (strictly inside the clipped sub-rectangle's kept side)
    ///   - span0, span1: quantized span endpoints (`span0 < span1`) covering the clipped sub-rectangle's range along the cut
    ///   - low, range: the tile's heights, metres: only asked for with `tubes`
    ///   - tubes: x and y as of the points
    ///   - isClosed: what lies in the tile's openings is drawn, too (`LandTree.choose`, `isOpen`): it hangs from that and from the lids as well
    static func innerSkirt(
        vertices: UnsafeBufferPointer<LandVertex>,
        indices: UnsafeRawBufferPointer,
        short: Bool,
        indexCount: Int,
        parts: [Part],
        isVertical: Bool,
        cut: UInt16,
        span0: UInt16,
        span1: UInt16,
        low: Float = 0,
        range: Float = 1,
        tubes: [LandTube] = [],
        isClosed: Bool = false
    ) -> [LandVertex] {
        guard parts.count > 16, vertices.count >= 3, indexCount >= 3, indices.count >= indexCount * (short ? 2 : 4),
              span0 < span1, cut >= 1, cut <= 32766 else { return [] }
        let gaps = tubes.isEmpty ? [] : Self.gaps(tubes, isVertical: isVertical, at: Double(cut)), cutF = Float(cut),
            s0F = Float(span0), s1F = Float(span1)
        func hung(_ some: [Range<Int>]) -> [LandVertex] {
            Self.innerSkirt(
                vertices,
                indices,
                short,
                some.map { $0.clamped(to: 0 ..< indexCount) },
                isVertical,
                cut,
                span0,
                span1,
                gaps.map { g -> Gap in
                    let up = { (v: Double) -> Double in (v - Double(low)) / Double(max(range, 1e-6)) * 65535 }
                    return Gap(from: g.from, to: g.to, tops: (up(g.tops.0), up(g.tops.1)))
                }
            )
        }
        var some = parts[..<16].filter { p -> Bool in
            guard p.count >= 3 else { return false }
            return isVertical ? p.west <= cutF && p.east >= cutF && p.north <= s1F && p.south >= s0F : p
                .north <= cutF && p.south >= cutF && p.west <= s1F && p.east >= s0F
        }.map { Int($0.first) ..< Int($0.first) + Int($0.count) }
        guard isClosed else { return hung(some) }
        let drawn = Int(parts[15].first) + Int(parts[15].count), skirt = Int(parts[16].first),
            end = skirt + Int(parts[16].count)
        if drawn < skirt { some.append(drawn ..< skirt) }
        // (the lids lie over the land: along the line there are two heights, one after the other)
        return hung(some) + (end < indexCount ? hung([end ..< indexCount]) : [])
    }

    /// - Parameters:
    ///   - some: the corners of the triangles it hangs from: no two of them lie over each other
    ///   - gaps: where it ends at a tube's ceiling, whose height is as of the points
    private static func innerSkirt(
        _ vertices: UnsafeBufferPointer<LandVertex>,
        _ indices: UnsafeRawBufferPointer,
        _ short: Bool,
        _ some: [Range<Int>],
        _ isVertical: Bool,
        _ cut: UInt16,
        _ span0: UInt16,
        _ span1: UInt16,
        _ gaps: [Gap]
    ) -> [LandVertex] {
        let vertexCount = vertices.count, cutF = Float(cut), s0F = Float(span0), s1F = Float(span1)

        struct Sample {
            var s: Float, h: Float, step: Float
            var lx: Float, ly: Float, ax: Float, ay: Float
            /// How much of a wall the two are (`Point.wall`).
            var part: Float, partAbove: Float
        }
        struct Segment { var a: Sample, b: Sample }

        @inline(__always) func sampleOf(_ v: LandVertex) -> Sample {
            Sample(
                s: isVertical ? Float(v.south) : Float(v.x & 0x7fff),
                h: Float(v.h),
                step: Float(v.step),
                lx: Float(v.lean.x), ly: Float(v.lean.y),
                ax: Float(v.leanAbove.x), ay: Float(v.leanAbove.y),
                part: Float(Point.wall(v.lean)), partAbove: Float(Point.wall(v.leanAbove))
            )
        }
        @inline(__always) func lerp(_ a: Sample, _ b: Sample, _ t: Float) -> Sample {
            let u = 1 - t
            return Sample(
                s: a.s * u + b.s * t,
                h: a.h * u + b.h * t,
                step: a.step * u + b.step * t,
                lx: a.lx * u + b.lx * t, ly: a.ly * u + b.ly * t,
                ax: a.ax * u + b.ax * t, ay: a.ay * u + b.ay * t,
                part: a.part * u + b.part * t, partAbove: a.partAbove * u + b.partAbove * t
            )
        }
        /// (the two lowest bits say how much of a wall it is: they are not mixed with the rest)
        @inline(__always) func way(_ x: Float, _ y: Float, _ part: Float) -> SIMD2<Int8> {
            Point.lean(
                SIMD2(x, y) / 127,
                wall: max(0, min(3, Int(part.rounded())))
            )
        }
        @inline(__always) func makeVertex(_ q: UInt16, _ sample: Sample) -> LandVertex {
            LandVertex(
                x: isVertical ? cut : q,
                y: isVertical ? q : cut,
                h: UInt16(max(0, min(65535, Int((sample.h - 1e-4).rounded(.up))))),
                lean: way(sample.lx, sample.ly, sample.part),
                step: Float16(sample.step),
                leanAbove: way(sample.ax, sample.ay, sample.partAbove)
            )
        }
        /// What hangs from a vertex: as deep as the skirt, or down to a tube's ceiling, and there it stays when the land goes over into the coarser one.
        @inline(__always) func hanging(_ top: LandVertex, _ q: UInt16, over: [Gap]) -> LandVertex {
            var v = top
            if over.isEmpty { v.x |= Self.hang; return v }
            let ceiling = over.reduce(0) { max($0, $1.top(Double(q))) }
            v.h = UInt16(max(0, min(Double(top.h), ceiling.rounded())))
            (v.step, v.leanAbove) = (0, top.lean)
            return v
        }

        var segs: [Segment] = []
        segs.reserveCapacity(64)
        for corners in some {
            var idx = corners.lowerBound
            let end = corners.upperBound
            while idx + 2 < end {
                let i0: Int, i1: Int, i2: Int
                if short {
                    i0 = Int(indices.loadUnaligned(fromByteOffset: idx * 2, as: UInt16.self))
                    i1 = Int(indices.loadUnaligned(fromByteOffset: (idx + 1) * 2, as: UInt16.self))
                    i2 = Int(indices.loadUnaligned(fromByteOffset: (idx + 2) * 2, as: UInt16.self))
                } else {
                    i0 = Int(indices.loadUnaligned(fromByteOffset: idx * 4, as: UInt32.self))
                    i1 = Int(indices.loadUnaligned(fromByteOffset: (idx + 1) * 4, as: UInt32.self))
                    i2 = Int(indices.loadUnaligned(fromByteOffset: (idx + 2) * 4, as: UInt32.self))
                }
                idx += 3
                guard i0 < vertexCount, i1 < vertexCount, i2 < vertexCount else { continue }
                let v0 = vertices[i0], v1 = vertices[i1], v2 = vertices[i2]
                let d0 = (isVertical ? Float(v0.x & 0x7fff) : Float(v0.south)) - cutF
                let d1 = (isVertical ? Float(v1.x & 0x7fff) : Float(v1.south)) - cutF
                let d2 = (isVertical ? Float(v2.x & 0x7fff) : Float(v2.south)) - cutF
                if (d0 < 0 && d1 < 0 && d2 < 0) || (d0 > 0 && d1 > 0 && d2 > 0) { continue }
                if d0 == 0 && d1 == 0 && d2 == 0 { continue }

                var h0: Sample?, h1: Sample?
                @inline(__always) func push(_ s: Sample) {
                    if h0 == nil { h0 = s } else if h1 == nil { h1 = s }
                }
                if d0 == 0 && d1 == 0 {
                    h0 = sampleOf(v0); h1 = sampleOf(v1)
                } else if d1 == 0 && d2 == 0 {
                    h0 = sampleOf(v1); h1 = sampleOf(v2)
                } else if d2 == 0 && d0 == 0 {
                    h0 = sampleOf(v2); h1 = sampleOf(v0)
                } else {
                    if d0 == 0 { push(sampleOf(v0)) }
                    if d1 == 0 { push(sampleOf(v1)) }
                    if d2 == 0 { push(sampleOf(v2)) }
                    @inline(__always) func cross(_ a: LandVertex, _ da: Float, _ b: LandVertex, _ db: Float) {
                        guard (da < 0 && db > 0) || (da > 0 && db < 0) else { return }
                        // Canonicalize edge order so shared edges produce bit-identical intersections.
                        let (lo, dlo, hi, dhi) = da < db ? (a, da, b, db) : (b, db, a, da)
                        let t = -dlo / (dhi - dlo)
                        push(lerp(sampleOf(lo), sampleOf(hi), t))
                    }
                    cross(v0, d0, v1, d1)
                    cross(v1, d1, v2, d2)
                    cross(v2, d2, v0, d0)
                }
                guard var a = h0, var b = h1 else { continue }
                if a.s > b.s { swap(&a, &b) }
                guard b.s > a.s + 1e-5, b.s > s0F, a.s < s1F else { continue }
                if a.s < s0F {
                    let t = (s0F - a.s) / (b.s - a.s)
                    a = lerp(a, b, t); a.s = s0F
                }
                if b.s > s1F {
                    let t = (s1F - a.s) / (b.s - a.s)
                    b = lerp(a, b, t); b.s = s1F
                }
                guard b.s > a.s + 1e-5 else { continue }
                segs.append(Segment(a: a, b: b))
            }
        }
        guard !segs.isEmpty else { return [] }

        segs.sort { $0.a.s == $1.a.s ? $0.b.s > $1.b.s : $0.a.s < $1.a.s }
        var clean: [Segment] = []
        clean.reserveCapacity(segs.count)
        for seg in segs {
            if let prev = clean.last, seg.b.s <= prev.b.s + 1e-4 { continue }
            if let prev = clean.last, seg.a.s < prev.b.s - 1e-4 {
                let t = (prev.b.s - seg.a.s) / (seg.b.s - seg.a.s)
                var trimmed = seg
                trimmed.a = lerp(seg.a, seg.b, t)
                trimmed.a.s = prev.b.s
                if trimmed.b.s > trimmed.a.s + 1e-4 { clean.append(trimmed) }
            } else {
                clean.append(seg)
            }
        }
        guard !clean.isEmpty else { return [] }

        var out: [LandVertex] = []
        out.reserveCapacity(clean.count * 12)
        var runStart = 0
        while runStart < clean.count {
            var runEnd = runStart + 1
            while runEnd < clean.count, clean[runEnd].a.s <= clean[runEnd - 1].b.s + 1.5 { runEnd += 1 }
            let loBound = Int(max(s0F, floor(clean[runStart].a.s)))
            let hiBound = Int(min(s1F, ceil(clean[runEnd - 1].b.s)))
            var qs: [UInt16] = []
            qs.reserveCapacity((runEnd - runStart) * 2 + 4)
            @inline(__always) func addQ(_ v: Float) {
                let f = UInt16(max(loBound, min(hiBound, Int(floor(v)))))
                let c = UInt16(max(loBound, min(hiBound, Int(ceil(v)))))
                qs.append(f)
                if c != f { qs.append(c) }
            }
            for k in runStart ..< runEnd {
                addQ(clean[k].a.s)
                addQ(clean[k].b.s)
            }
            // (where a tube begins or ends there is a point of its own)
            for g in gaps { for v in [g.from, g.to] where v > Double(loBound) && v < Double(hiBound) { addQ(Float(v)) }
            }
            qs.sort()
            var unique: [UInt16] = []
            unique.reserveCapacity(qs.count)
            for q in qs where unique.last != q { unique.append(q) }
            if unique.count >= 2 {
                var c = runStart
                var prevTop = LandVertex(x: 0, y: 0, h: 0, lean: .zero, step: 0, leanAbove: .zero)
                for i in 0 ..< unique.count {
                    let q = unique[i], qF = Float(q)
                    while c + 1 < runEnd, clean[c].b.s < qF { c += 1 }
                    let seg = clean[c]
                    let t = max(0, min(1, (qF - seg.a.s) / max(1e-6, seg.b.s - seg.a.s)))
                    let top = makeVertex(q, lerp(seg.a, seg.b, t))
                    if i > 0 {
                        let last = unique[i - 1], middle = (Double(last) + Double(q)) / 2,
                            over = gaps.isEmpty ? [] : gaps.filter { $0.from < middle && $0.to > middle }
                        let (prevBot, bot) = (hanging(prevTop, last, over: over), hanging(top, q, over: over))
                        out.append(prevTop)
                        out.append(prevBot)
                        out.append(top)
                        out.append(top)
                        out.append(prevBot)
                        out.append(bot)
                    }
                    prevTop = top
                }
            }
            runStart = runEnd
        }
        return out
    }
}

/// A tile of the land in memory, mapped from the disk: its heights can be asked for, on the mesh itself.
nonisolated final class LandSheet: Sendable {
    let key: TileKey, blob: TileBlob, rect: MercatorRect
    let low: Float, range: Float, parts: [LandMesh.Part]
    let points: Int, corners: Int
    /// Whether an index is of 2 bytes.
    let short: Bool
    /// True when backed directly by a validated `land-gpu` blob (block 2 = `LandVertex`, blocks 4 to 7 = mapped grids, block 8 = quays, zero heap grid).
    let isBaked: Bool
    /// Which triangles touch which square of a grid over the tile: for square i those from `starts[i]` to `starts[i + 1]`.
    struct Net: Sendable { var squares = 0, starts: [UInt32] = [], touching: [UInt32] = [] }
    /// Of the surface; and of what lies over it as it was (`LandMesh.lids`). Both are empty when they lie in the file (`isBaked`: blocks 4 and 5, and 6 and 7).
    private let net: Net, lids: Net
    /// How many squares a side the two have; 0: the tile has no lids.
    let squares: Int, lidSquares: Int
    /// The first of the lids' points: they are the last ones.
    let lidPoint: Int
    /// The points that are a quay's (`LandMesh.quays`); most tiles have none. (Where a tile that was just cut has them, a kept one has its grid.)
    var quays: [UInt32] { blob.array(isBaked ? Self.keptQuays : 4) }
    var hasQuays: Bool { blob.size(isBaked ? Self.keptQuays : 4) > 0 }
    static let keptQuays = 8
    /// As many entries as that grid may have, 16 MB. (The app's own tiles have 33,000 at most, for 18,500 triangles; only triangles that lie on each other need this many.)
    static let most = 4_000_000

    init?(_ key: TileKey, _ blob: TileBlob) {
        let head = blob.array(0, as: Float.self), parts = blob.array(1, as: LandMesh.Part.self)
        guard head.count == 4, parts.count == 17, head.allSatisfy(\.isFinite), (0 ... 1e7).contains(head[2]),
              (0 ... 1e8).contains(head[3]) else { return nil }
        let n = Int(head[2]), t = Int(head[3]), short = n <= LandMesh.narrow
        guard n > 2, t >= 3, blob.size(2) == n * MemoryLayout<LandMesh.Point>.stride,
              blob.size(3) == t * (short ? 2 : 4),
              parts.allSatisfy({ Int($0.first) + Int($0.count) <= t }) else { return nil }
        // (a corner that is not there, or one beside the tile, would be read and written outside of what is ours)
        var isWhole = true
        blob.read(2, as: LandMesh.Point.self) { p in
            Self.read(blob, short) { corner in
                for i in 0 ..<
                    t
                {
                    let c = corner(i); if c >= n || i < Int(parts[16].first) &&
                        (p[c].x > 32767 || p[c].y > 32767) { isWhole = false; return }
                }
            }
        }
        guard isWhole else { return nil }
        (self.key, self.blob, rect, low, range, self.parts, points, corners, self.short, isBaked) = (
            key,
            blob,
            LandGrid.rect(key),
            head[0],
            head[1],
            parts,
            n,
            t,
            short,
            false
        )
        let end = Int(parts[16].first) + Int(parts[16].count)
        guard let net = Self.net(blob, short, 0 ..< Int(parts[16].first) / 3) else { return nil }
        (self.net, squares) = (net, net.squares)
        guard end < t else { (lids, lidSquares, lidPoint) = (Net(), 0, n); return }
        guard let own = Self.net(blob, short, end / 3 ..< t / 3) else { return nil }
        var least = n
        Self.read(blob, short) { corner in for i in end ..< t { least = min(least, corner(i)) } }
        (lids, lidSquares, lidPoint) = (own, own.squares, least)
    }

    /// The grid of some of a tile's triangles; nil: it would have too many entries.
    private static func net(_ blob: TileBlob, _ short: Bool, _ some: Range<Int>) -> Net? {
        let side = max(4, min(64, Int(Double(some.count).squareRoot() / 3)))
        var entries = 0
        func each(isFirst: Bool = false, _ body: (Int, Int) -> Void) {
            blob.read(2, as: LandMesh.Point.self) { p in
                Self.read(blob, short) { corner in
                    for i in some {
                        let (a, b, c) = (p[corner(i * 3)], p[corner(i * 3 + 1)], p[corner(i * 3 + 2)])
                        let x0 = (Int(min(a.x, b.x, c.x)) * side) >> 15, x1 = (Int(max(a.x, b.x, c.x)) * side) >> 15
                        let y0 = (Int(min(a.y, b.y, c.y)) * side) >> 15, y1 = (Int(max(a.y, b.y, c.y)) * side) >> 15
                        if isFirst {
                            entries += (x1 - x0 + 1) * (y1 - y0 + 1)
                            if entries > Self.most { return }
                        }
                        for y in min(y0, side - 1) ... min(y1, side - 1) { for x in min(x0, side - 1) ... min(
                            x1,
                            side - 1
                        ) { body(y * side + x, i) } }
                    }
                }
            }
        }
        var starts = [UInt32](repeating: 0, count: side * side + 1)
        each(isFirst: true) { s, _ in starts[s + 1] += 1 }
        guard entries <= Self.most else { return nil }
        for i in 0 ..< side * side { starts[i + 1] += starts[i] }
        var at = starts, touching = [UInt32](repeating: 0, count: Int(starts[side * side]))
        each { s, i in touching[Int(at[s])] = UInt32(i); at[s] += 1 }
        return Net(squares: side, starts: starts, touching: touching)
    }

    /// Zero-copy initializer backed directly by a validated `land-gpu` blob (vertices in block 2, indices in 3, `starts` in 4, `touching` in 5, the lids' two in 6 and 7).
    init(
        baked key: TileKey,
        blob: TileBlob,
        low: Float,
        range: Float,
        parts: [LandMesh.Part],
        points: Int,
        corners: Int,
        short: Bool,
        squares: Int,
        lidSquares: Int,
        lidPoint: Int
    ) {
        (self.key, self.blob, rect, self.low, self.range, self.parts, self.points, self.corners, self.short,
         isBaked) = (
            key,
            blob,
            LandGrid.rect(key),
            low,
            range,
            parts,
            points,
            corners,
            short,
            true
        )
        (net, lids, self.squares, self.lidSquares, self.lidPoint) = (Net(), Net(), squares, lidSquares, lidPoint)
    }

    /// Bytes of its own, beside the file's: the grids' (0 for zero-copy mapped `land-gpu` sheets).
    var bytes: Int { [net, lids].reduce(0) { $0 + ($1.starts.count + $1.touching.count) * 4 } }

    /// The two grids, wherever they are.
    var grid: Net { isBaked ? Net(squares: squares, starts: blob.array(4), touching: blob.array(5)) : net }
    var lidGrid: Net { isBaked ? Net(squares: lidSquares, starts: blob.array(6), touching: blob.array(7)) : lids }

    @inline(__always) private static func read(_ blob: TileBlob, _ short: Bool, _ body: ((Int) -> Int) -> Void) {
        if short { blob.read(3, as: UInt16.self) { t in body { Int(t[$0]) } } }
        else { blob.read(3, as: UInt32.self) { t in body { Int(t[$0]) } } }
    }

    struct Spot {
        var height: Float, lean: SIMD2<Float>
        /// How much of a wall it is a part of, thirds.
        var wall: Float = 0
    }

    /// The land at a point of the tile, 0…1 from the west and from the north (beyond that its nearest edge).
    func spot(_ x: Double, _ y: Double) -> Spot? {
        finding { $0(x, y, false) } ?? nil
    }

    /// A `Net` as plain pointers.
    private struct Grid { let squares: Int, starts: UnsafePointer<UInt32>, touching: UnsafePointer<UInt32> }

    /// One of the two grids, for as long as `body` runs; nil: there is none.
    private func withGrid<R>(isLid: Bool, _ body: (Grid?) -> R) -> R {
        let squares = isLid ? lidSquares : self.squares
        func of(_ starts: UnsafeBufferPointer<UInt32>, _ touching: UnsafeBufferPointer<UInt32>) -> R {
            guard squares > 0, let starts = starts.baseAddress,
                  let touching = touching.baseAddress else { return body(nil) }
            return body(Grid(squares: squares, starts: starts, touching: touching))
        }
        if isBaked { return blob.read(isLid ? 6 : 4, as: UInt32.self) { s in
            blob.read(isLid ? 7 : 5, as: UInt32.self) { of(
                s,
                $0
            ) }
        } }
        let net = isLid ? lids : self.net
        return net.starts.withUnsafeBufferPointer { s in net.touching.withUnsafeBufferPointer { of(s, $0) } }
    }

    /// Gives `body` what finds a place on the mesh (x and y as for `spot`; whether on the lids, where there is nothing beside them); nil: the tile cannot be read.
    private func finding<R>(withLids: Bool = false, _ body: ((Double, Double, Bool) -> Spot?) -> R) -> R? {
        withGrid(isLid: false) { net -> R? in
            guard let net else { return nil }
            func on(_ lids: Grid?) -> R? {
                if isBaked {
                    return blob.read(2, as: LandVertex.self) { p -> R? in
                        guard let p = p.baseAddress else { return nil }
                        if short { return blob.read(3, as: UInt16.self) { t in body { x, y, isLid in
                            guard let g = isLid ? lids : net else { return nil }; return findBaked(
                                x,
                                y,
                                p,
                                t.baseAddress,
                                nil,
                                g,
                                isLid
                            )
                        } } }
                        return blob
                            .read(3, as: UInt32.self) { t in body { x, y, isLid in
                                guard let g = isLid ? lids : net else { return nil }; return findBaked(
                                    x,
                                    y,
                                    p,
                                    nil,
                                    t.baseAddress,
                                    g,
                                    isLid
                                )
                            } }
                    }
                }
                return blob.read(2, as: LandMesh.Point.self) { p -> R? in
                    guard let p = p.baseAddress else { return nil }
                    if short { return blob.read(3, as: UInt16.self) { t in body { x, y, isLid in
                        guard let g = isLid ? lids : net else { return nil }; return find(
                            x,
                            y,
                            p,
                            t.baseAddress,
                            nil,
                            g,
                            isLid
                        )
                    } } }
                    return blob
                        .read(3, as: UInt32.self) { t in body { x, y, isLid in
                            guard let g = isLid ? lids : net else { return nil }; return find(
                                x,
                                y,
                                p,
                                nil,
                                t.baseAddress,
                                g,
                                isLid
                            )
                        } }
                }
            }
            return withLids && lidSquares > 0 ? withGrid(isLid: true) { on($0) } : on(nil)
        }
    }

    /// (Plain numbers and pointers: it is asked for each point of a tile, and has to be quick in a build that is not optimised too. So there are two of them, and nothing generic.)
    /// - Parameter isLid: on the land as it was; nil where there is no lid
    private func find(
        _ x: Double,
        _ y: Double,
        _ p: UnsafePointer<LandMesh.Point>,
        _ small: UnsafePointer<UInt16>?,
        _ big: UnsafePointer<UInt32>?,
        _ grid: Grid,
        _ isLid: Bool
    ) -> Spot? {
        let squares = grid.squares, starts = grid.starts, touching = grid.touching
        let px = Float(x < 0 ? 0 : x > 1 ? 1 : x) * 32767, py = Float(y < 0 ? 0 : y > 1 ? 1 : y) * 32767
        var column = (Int(px) * squares) >> 15, row = (Int(py) * squares) >> 15
        if column >= squares { column = squares - 1 }
        if row >= squares { row = squares - 1 }
        let s = row * squares + column
        var nearest: Float = -1, a = p, b = p, c = p, ku: Float = 0, kv: Float = 0
        var i = Int(starts[s])
        let end = Int(starts[s + 1])
        while i < end {
            let t = Int(touching[i]) * 3
            i += 1
            let a1: UnsafePointer<LandMesh.Point>, b1: UnsafePointer<LandMesh.Point>, c1: UnsafePointer<LandMesh.Point>
            if let small { a1 = p + Int(small[t]); b1 = p + Int(small[t + 1]); c1 = p + Int(small[t + 2]) }
            else if let big { a1 = p + Int(big[t]); b1 = p + Int(big[t + 1]); c1 = p + Int(big[t + 2]) }
            else { return nil }
            let xc = Float(c1.pointee.x), yc = Float(c1.pointee.y), xa = Float(a1.pointee.x) - xc,
                ya = Float(a1.pointee.y) - yc, xb = Float(b1.pointee.x) - xc, yb = Float(b1.pointee.y) - yc
            let area = yb * xa - xb * ya
            if area == 0 { continue }
            let dx = px - xc, dy = py - yc, u = (yb * dx - xb * dy) / area, v = (xa * dy - ya * dx) / area,
                w = 1 - u - v
            var inside = u
            if v < inside { inside = v }
            if w < inside { inside = w }
            // (between two triangles, where a number was rounded, the one it is nearest to)
            if inside > nearest {
                nearest = inside
                (a, b, c, ku, kv) = (a1, b1, c1, u, v)
                if inside >= 0 { break }
            }
        }
        guard nearest > (isLid ? -0.01 : -1) else { return nil }
        let kw = 1 - ku - kv
        let h = ku * Float(a.pointee.h) + kv * Float(b.pointee.h) + kw * Float(c.pointee.h)
        let east = ku * Float(a.pointee.lean.x) + kv * Float(b.pointee.lean.x) + kw * Float(c.pointee.lean.x),
            up = ku * Float(a.pointee.lean.y) + kv * Float(b.pointee.lean.y) + kw * Float(c.pointee.lean.y)
        return Spot(
            height: low + h / 65535 * range,
            lean: SIMD2(east / 127, up / 127),
            wall: ku * Float(a.pointee.wall) + kv * Float(b.pointee.wall) + kw * Float(c.pointee.wall)
        )
    }
    /// The same in a baked tile.
    private func findBaked(
        _ x: Double,
        _ y: Double,
        _ p: UnsafePointer<LandVertex>,
        _ small: UnsafePointer<UInt16>?,
        _ big: UnsafePointer<UInt32>?,
        _ grid: Grid,
        _ isLid: Bool
    ) -> Spot? {
        let squares = grid.squares, starts = grid.starts, touching = grid.touching
        let px = Float(x < 0 ? 0 : x > 1 ? 1 : x) * 32767, py = Float(y < 0 ? 0 : y > 1 ? 1 : y) * 32767
        var column = (Int(px) * squares) >> 15, row = (Int(py) * squares) >> 15
        if column >= squares { column = squares - 1 }
        if row >= squares { row = squares - 1 }
        let s = row * squares + column
        var nearest: Float = -1, a = p, b = p, c = p, ku: Float = 0, kv: Float = 0
        var i = Int(starts[s])
        let end = Int(starts[s + 1])
        while i < end {
            let t = Int(touching[i]) * 3
            i += 1
            let a1: UnsafePointer<LandVertex>, b1: UnsafePointer<LandVertex>, c1: UnsafePointer<LandVertex>
            if let small { a1 = p + Int(small[t]); b1 = p + Int(small[t + 1]); c1 = p + Int(small[t + 2]) }
            else if let big { a1 = p + Int(big[t]); b1 = p + Int(big[t + 1]); c1 = p + Int(big[t + 2]) }
            else { return nil }
            let xc = Float(c1.pointee.x), yc = Float(c1.pointee.south), xa = Float(a1.pointee.x) - xc,
                ya = Float(a1.pointee.south) - yc, xb = Float(b1.pointee.x) - xc, yb = Float(b1.pointee.south) - yc
            let area = yb * xa - xb * ya
            if area == 0 { continue }
            let dx = px - xc, dy = py - yc, u = (yb * dx - xb * dy) / area, v = (xa * dy - ya * dx) / area,
                w = 1 - u - v
            var inside = u
            if v < inside { inside = v }
            if w < inside { inside = w }
            // (between two triangles, where a number was rounded, the one it is nearest to)
            if inside > nearest {
                nearest = inside
                (a, b, c, ku, kv) = (a1, b1, c1, u, v)
                if inside >= 0 { break }
            }
        }
        guard nearest > (isLid ? -0.01 : -1) else { return nil }
        let kw = 1 - ku - kv
        let h = ku * Float(a.pointee.h) + kv * Float(b.pointee.h) + kw * Float(c.pointee.h)
        let east = ku * Float(a.pointee.lean.x) + kv * Float(b.pointee.lean.x) + kw * Float(c.pointee.lean.x),
            up = ku * Float(a.pointee.lean.y) + kv * Float(b.pointee.lean.y) + kw * Float(c.pointee.lean.y)
        return Spot(
            height: low + h / 65535 * range,
            lean: SIMD2(east / 127, up / 127),
            wall: ku * Float(a.pointee.wall) + kv * Float(b.pointee.wall) + kw * Float(c.pointee.wall)
        )
    }

    /// A point of Mercator's square on this tile.
    func spot(mercator x: Double, _ y: Double) -> Spot? {
        spot(
            (x - rect.west) / rect.width,
            (y - rect.north) / rect.height
        )
    }

    /// The lowest and the highest of the land in a part of the tile (0…1 from the west and from the north), also between any points one would look at: on a plane these are at its corners,
    /// so of each triangle the ends of its edges count, cut where the part ends, and the land at the part's own corners. Nil: the tile cannot be read.
    func heights(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> (low: Float, high: Float)? {
        guard x0 < x1, y0 < y1, let a = spot(x0, y0), let b = spot(x1, y0), let c = spot(x0, y1),
              let d = spot(x1, y1) else { return nil }
        var least = min(a.height, b.height, c.height, d.height), most = max(a.height, b.height, c.height, d.height)
        let from = SIMD2(Float(x0), Float(y0)) * 32767, to = SIMD2(Float(x1), Float(y1)) * 32767
        /// - Parameter p, q: an edge's ends, x, y and height
        func add(_ p: SIMD3<Float>, _ q: SIMD3<Float>) {
            var t0: Float = 0, t1: Float = 1
            for i in 0 ..< 2 {
                let way = q[i] - p[i]
                if way == 0 { if p[i] < from[i] || p[i] > to[i] { return } else { continue } }
                let s = (from[i] - p[i]) / way, e = (to[i] - p[i]) / way
                (t0, t1) = (max(t0, min(s, e)), min(t1, max(s, e)))
            }
            guard t0 <= t1 else { return }
            let s = low + (p.z + (q.z - p.z) * t0) / 65535 * range, e = low + (p.z + (q.z - p.z) * t1) / 65535 * range
            (least, most) = (min(least, s, e), max(most, s, e))
        }
        func read(_ point: (Int) -> SIMD3<Float>) {
            withGrid(isLid: false) { net in
                guard let net else { return }
                func square(_ v: Float) -> Int {
                    min(net.squares - 1, max(0, (Int(v) * net.squares) >> 15))
                }
                Self.read(blob, short) { corner in
                    for row in square(from.y) ... square(to.y) { for column in square(from.x) ... square(to.x) {
                        let s = row * net.squares + column
                        for i in Int(net.starts[s]) ..< Int(net.starts[s + 1]) {
                            let t = Int(net.touching[i]) * 3, (a, b, c) = (
                                point(corner(t)),
                                point(corner(t + 1)),
                                point(corner(t + 2))
                            )
                            add(a, b); add(b, c); add(c, a)
                        }
                    } }
                }
            }
        }
        if isBaked {
            blob
                .read(2, as: LandVertex.self) { p in
                    read { SIMD3(Float(p[$0].x), Float(p[$0].south), Float(p[$0].h)) }
                }
        } else {
            blob
                .read(2, as: LandMesh.Point.self) { p in
                    read { SIMD3(Float(p[$0].x), Float(p[$0].y), Float(p[$0].h)) }
                }
        }
        return (least, most)
    }
}

/// A point of the land on the graphics chip, 12 bytes: `LandMesh.Point`, and the same place on the next coarser level. `LandShader` reads it.
nonisolated struct LandVertex: BitwiseCopyable, Sendable {
    /// The highest bit of y says that it is one of a quay's face: that is masonry, and has no strokes of rock.
    var x: UInt16, y: UInt16, h: UInt16
    static let masonry: UInt16 = 0x8000
    /// y without that: where it is, from the north.
    var south: UInt16 { y & 0x7fff }
    /// With `LandMesh.Point.wall` in its lowest bits, as the one below.
    var lean: SIMD2<Int8>
    /// Metres the coarser level is above this one here.
    var step: Float16
    var leanAbove: SIMD2<Int8>

    var wall: Int { LandMesh.Point.wall(lean) }
}

nonisolated extension LandSheet {
    /// How far a tile is from the one above it, metres: at the worst twentieth of its points, at most, and at most along its edges.
    struct Steps: Sendable {
        var usual: Float = 0, most: Float = 0, edge: Float = 0
        /// There is a tile above, but no place could be found on it: this one stands by itself for now.
        var isAlone = false
    }

    /// Writes the vertices for the graphics chip and measures.
    func write(to out: UnsafeMutablePointer<LandVertex>, above: LandSheet?) -> Steps {
        defer { masonry(out) }
        if let above,
           let steps = above.finding(withLids: lidPoint < points, { write(out, above, find: $0) }) { return steps }
        // (there is none, or no place can be found on it: whoever asked has memory to fill, and gets the tile as it is)
        if isBaked {
            blob.read(2, as: LandVertex.self) { p in for i in 0 ..< points { let q = p[i]; out[i] = LandVertex(
                x: q.x,
                y: q.south,
                h: q.h,
                lean: q.lean,
                step: 0,
                leanAbove: q.lean
            ) } }
        } else {
            blob.read(2, as: LandMesh.Point.self) { p in for i in 0 ..< points { let q = p[i]; out[i] = LandVertex(
                x: q.x,
                y: q.y,
                h: q.h,
                lean: q.lean,
                step: 0,
                leanAbove: q.lean
            ) } }
        }
        return Steps(isAlone: above != nil)
    }

    /// Marks the points of the quays' faces.
    private func masonry(_ out: UnsafeMutablePointer<LandVertex>) {
        for i in quays
            where i < points && out[Int(i)].lean.x & 1 == 1 && out[Int(i)].lean
            .y & 1 == 0 { out[Int(i)].y |= LandVertex.masonry }
    }

    /// The coarser tile's way up at a spot, with how much of a wall it is there.
    @inline(__always) private static func lean(_ s: LandSheet.Spot) -> SIMD2<Int8> {
        LandMesh.Point.lean(
            s.lean,
            wall: s.wall > 0 ? s.wall < 3 ? Int(s.wall + 0.5) : 3 : 0
        )
    }

    /// - Parameter find: a place on the coarser tile, or on its lids
    private func write(
        _ out: UnsafeMutablePointer<LandVertex>,
        _ above: LandSheet,
        find: (Double, Double, Bool) -> Spot?
    ) -> Steps {
        var steps = Steps(), all: [Float] = []
        all.reserveCapacity(points / 4 + 1)
        // (from this tile's numbers to the other's 0…1)
        let ax = rect.width / 32767 / above.rect.width, bx = (rect.west - above.rect.west) / above.rect.width,
            ay = rect.height / 32767 / above.rect.height, by = (rect.north - above.rect.north) / above.rect.height
        let toMetres = range / 65535
        // The foot of a step (`LandCut`) lies on the line between the flat way and the step, on the coarser tile too, and there it was chance which of the two was found: white teeth stood in the rock behind a gallery. What counts is the step,
        // so it is also asked a little further up the slope, eight of the coarser tile's smallest steps: 10 cm on level 16. And the way before it is no step: where one was found for that, it is asked as far down from it, or a dark seam lay along the foot.
        func sure(_ s: Spot, _ lean: SIMD2<Int8>, _ u: Double, _ w: Double) -> Spot {
            let wall = LandMesh.Point.wall(lean), isStep = wall == 2
            guard isStep || wall == 0 && s.wall > 1 else { return s }
            let down = isStep ? SIMD2(Double(lean.x), Double(lean.y)) : SIMD2(Double(s.lean.x), Double(s.lean.y)) * 127,
                long = (down.x * down.x + down.y * down.y).squareRoot(), far = (isStep ? -8.0 : 8) / 32767
            guard long > 13 else { return s }
            func steep(_ s: Spot) -> Float {
                s.lean.x * s.lean.x + s.lean.y * s.lean.y
            }
            var best = s
            if let t = find(u + down.x / long * far, w - down.y / long * far, false),
               (steep(t) > steep(s)) == isStep { best = t }
            // (at the head of a step beside a gallery the step is the other way)
            if isStep, steep(best) < 0.5, let t = find(u - down.x / long * far, w + down.y / long * far, false),
               steep(t) > steep(best) { best = t }
            return best
        }
        // (only from quay to quay: any other step, a cliff or a gallery's, has the coarser tile's light when that takes over)
        let quays = above.hasQuays ? self.quays : []
        var next = 0
        // (whether the skirt has begun, and the point before)
        var isBehind = false, lastX: UInt16 = 0, lastY: UInt16 = 0, lastIsEnd = false
        @inline(__always) func emit(_ i: Int, x rawX: UInt16, y: UInt16, h: UInt16, lean: SIMD2<Int8>) {
            let x = rawX & 0x7fff, u = bx + Double(x) * ax, w = by + Double(y) * ay
            var v = LandVertex(x: rawX, y: y, h: h, lean: lean, step: 0, leanAbove: lean)
            let isQuay = next < quays.count && quays[next] == i
            if isQuay { next += 1 }
            if rawX >= LandMesh.hang { isBehind = true }
            var isEnd = false
            if isBehind, rawX < LandMesh.hang {
                // Of the skirt over a tube the lower end, which comes right after the upper one, stays at the tube's ceiling. A lid goes to the lid of the coarser tile, or to its land where that has none. (Neither says how well the two tiles fit.)
                // (after a lower end at the same place comes the upper one of the next piece)
                isEnd = i < lidPoint && !lastIsEnd && lastX == rawX && lastY == y
                if !isEnd, let s = (i < lidPoint ? nil : find(u, w, true)) ?? find(u, w, false) {
                    v.step = Float16(s.height - (low + Float(h) * toMetres))
                    v.leanAbove = Self.lean(s)
                }
            } else if let s = find(u, w, false) {
                let step = s.height - (low + Float(h) * toMetres), away = step < 0 ? -step : step
                v.step = Float16(step)
                // (between three points: beside them it goes on without end)
                let to = sure(s, lean, u, w)
                // (where the coarser tile has the same quay up to a hand beside this one, its face stays as light as it is, and the land at its edge, too: in the blend a quay had pale spots, and dark ones behind them)
                let isSteep = to.lean.x * to.lean.x + to.lean.y * to.lean.y > 0.25,
                    isSame = isQuay &&
                    (LandMesh.Point.wall(lean) == 2 ? !isSteep && away <= 0.3 : isSteep && to.wall > 1)
                if !isSame { v.leanAbove = Self.lean(to) }
                if away > steps.most { steps.most = away }
                if x == 0 || x == 32767 || y == 0 || y == 32767, away > steps.edge { steps.edge = away }
                if i & 3 == 0 { all.append(away) }
            }
            (lastX, lastY, lastIsEnd) = (rawX, y, isEnd)
            out[i] = v
        }
        if isBaked {
            blob.read(2, as: LandVertex.self) { p in var i = 0; while i < points { let q = p[i]; emit(
                i,
                x: q.x,
                y: q.south,
                h: q.h,
                lean: q.lean
            ); i += 1 } }
        } else {
            blob.read(2, as: LandMesh.Point.self) { p in var i = 0; while i < points { let q = p[i]; emit(
                i,
                x: q.x,
                y: q.y,
                h: q.h,
                lean: q.lean
            ); i += 1 } }
        }
        all.sort()
        steps.usual = all.isEmpty ? 0 : all[all.count * 19 / 20]
        return steps
    }
}
