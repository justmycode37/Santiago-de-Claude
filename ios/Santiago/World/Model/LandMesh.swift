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
        /// How far the way up leans to the east and to the north, −127…127.
        var lean: SIMD2<Int8>
    }

    /// A sixteenth of the tile: its triangles, and the box round them (as in `Point`, heights in metres).
    struct Part: BitwiseCopyable, Sendable {
        var first: UInt32 = 0, count: UInt32 = 0
        var west: Float = 0, north: Float = 0, east: Float = 0, south: Float = 0
        var low: Float = 0, high: Float = 0
    }

    static let version = 7
    static let side = 4, full: Float = 32767, hang: UInt16 = 0x8000

    var low: Float, range: Float
    var points: [Point]
    var triangles: [UInt32]
    /// Row by row from the north-west, and after them the skirt.
    var parts: [Part]

    init(_ mesh: QuantizedMesh, _ key: TileKey) {
        let n = mesh.u.count, rect = LandGrid.rect(key)
        let count = Double(1 << Int(key.level)), south = Double(key.y) / count * 180 - 90, west = Double(key.x) / count * 180 - 180, degrees = 180 / count
        let low = mesh.low, range = max(0.01, mesh.high - mesh.low)
        // The points' rows are even in degrees; on the map they are not. (Exact at 65 rows, between them the curve through three.)
        let steps = 64
        let rows = (0...steps).map { (LocalFrame.y(south + degrees * Double($0) / Double(steps)) - rect.north) / rect.height * Double(Self.full) }
        // The earth's axes, east and north. (One pair is enough for a tile, but at the coarsest levels.)
        func axes(_ lon: Double, _ lat: Double) -> (SIMD3<Float>, SIMD3<Float>) {
            let (o, a) = (lon * .pi / 180, lat * .pi / 180)
            return (SIMD3(Float(-sin(o)), Float(cos(o)), 0), SIMD3(Float(-sin(a) * cos(o)), Float(-sin(a) * sin(o)), Float(cos(a))))
        }
        let middle = axes(west + degrees / 2, south + degrees / 2)
        var points: [Point] = []
        points.reserveCapacity(n + 1024)
        let ups = mesh.normals
        for i in 0..<n {
            let t = Double(mesh.v[i]) / Double(Self.full) * Double(steps), k = min(Int(t), steps - 1), f = t - Double(k)
            let bend = k + 2 <= steps ? (rows[k + 2] - 2 * rows[k + 1] + rows[k]) / 2 : (rows[k + 1] - 2 * rows[k] + rows[k - 1]) / 2
            let y = rows[k] + (rows[k + 1] - rows[k]) * f + bend * f * (f - 1)
            var lean = SIMD2<Float>.zero
            if !ups.isEmpty {
                let (e, o) = key.level > 8 ? middle : axes(west + degrees * Double(mesh.u[i]) / 32767, south + degrees * Double(mesh.v[i]) / 32767)
                lean = SIMD2(simd_dot(ups[i], e), simd_dot(ups[i], o))
            }
            points.append(Point(x: mesh.u[i], y: UInt16(max(0, min(32767, y.rounded()))), h: UInt16((Float(mesh.h[i]) / 32767 * 65535).rounded()),
                                lean: SIMD2(Int8((lean.x * 127).rounded()), Int8((lean.y * 127).rounded()))))
        }

        if !ups.isEmpty, key.level >= 10 {
            let metre = LocalFrame(CLLocationCoordinate2D(latitude: south + degrees / 2, longitude: west + degrees / 2)).metre
            Self.calm(&points, mesh.triangles, range: range, wide: rect.width / metre, tall: rect.height / metre)
        }

        self.init(low: low, range: range, points, mesh.triangles)
    }

    /// Of the surface's points and triangles: sorts them into parts and hangs the skirt round it.
    init(low: Float, range: Float, _ surface: [Point], _ corners: [UInt32]) {
        var points = surface
        let n = points.count
        (self.low, self.range) = (low, range)
        // Each triangle goes to the part its middle is in, the parts one after the other.
        let t = corners.count / 3, cell = 3 * 32768 / Self.side
        var home = [UInt8](repeating: 0, count: t), sizes = [Int](repeating: 0, count: 16)
        for i in 0..<t {
            let (a, b, c) = (points[Int(corners[i * 3])], points[Int(corners[i * 3 + 1])], points[Int(corners[i * 3 + 2])])
            let p = (Int(a.y) + Int(b.y) + Int(c.y)) / cell * Self.side + (Int(a.x) + Int(b.x) + Int(c.x)) / cell
            home[i] = UInt8(p)
            sizes[p] += 1
        }
        var at = [Int](repeating: 0, count: 16), parts = [Part](repeating: Part(), count: 17)
        for p in 0..<16 { at[p] = p == 0 ? 0 : at[p - 1] + sizes[p - 1]; parts[p] = Part(first: UInt32(at[p] * 3), count: UInt32(sizes[p] * 3), west: 32767, north: 32767, east: 0, south: 0, low: .infinity, high: -.infinity) }
        var triangles = [UInt32](repeating: 0, count: t * 3)
        let toMetres = range / 65535
        for i in 0..<t {
            let p = Int(home[i]), o = at[p] * 3
            at[p] += 1
            for k in 0..<3 {
                let v = corners[i * 3 + k], q = points[Int(v)], h = low + Float(q.h) * toMetres
                triangles[o + k] = v
                parts[p].west = min(parts[p].west, Float(q.x)); parts[p].east = max(parts[p].east, Float(q.x))
                parts[p].north = min(parts[p].north, Float(q.y)); parts[p].south = max(parts[p].south, Float(q.y))
                parts[p].low = min(parts[p].low, h); parts[p].high = max(parts[p].high, h)
            }
        }

        // The skirt: the points of each edge once more, hanging (how deep, the frame says), and two triangles between two of them.
        let first = triangles.count
        for edge in 0..<4 {
            let line = (0..<n).filter { let p = points[$0]; return edge == 0 ? p.y == 0 : edge == 1 ? p.y == 32767 : edge == 2 ? p.x == 0 : p.x == 32767 }
                .sorted { edge < 2 ? points[$0].x < points[$1].x : points[$0].y < points[$1].y }
            guard line.count > 1 else { continue }
            let from = points.count
            for i in line { var p = points[i]; p.x |= Self.hang; points.append(p) }
            for i in 0..<line.count - 1 {
                let (a, b, c, d) = (UInt32(line[i]), UInt32(line[i + 1]), UInt32(from + i), UInt32(from + i + 1))
                triangles += [a, c, b, b, c, d]
            }
        }
        parts[16] = Part(first: UInt32(first), count: UInt32(triangles.count - first), west: 0, north: 0, east: Self.full, south: Self.full, low: low, high: low + range)
        (self.points, self.triangles, self.parts) = (points, triangles, parts)
    }

    /// The ways up on walls, evened out. There swisstopo's points stand in a zigzag of the wall's upper and its lower edge, and each looks another way: drawn so, a cliff
    /// is a comb. So where the land is steeper than 50° the way up is that of its heights, smoothed over some 8 m. Less steep land takes a good half of it near by, so that
    /// ridges and edges are rounded by the light and slopes are quiet. Short, low slopes in otherwise even land (quays, ramps, dams of up to some 5 m) have next to no light of
    /// their own: they are a few rough triangles, and drew bright streaks along every river in a town. The shape stays as it is. Points at the tile's edge keep theirs, which the neighbour has too.
    /// At most one million grid-cell checks when smoothing normals for a tile (real tiles stay well below 200,000).
    static let maxCalmWork = 1_000_000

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
                let (ax, ay, bx, by, cx, cy) = (Float(a.x) / step, Float(a.y) / step, Float(b.x) / step, Float(b.y) / step, Float(c.x) / step, Float(c.y) / step)
                let area = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
                guard abs(area) > 1e-9 else { continue }
                let x0 = max(0, Int(min(ax, bx, cx).rounded(.up))), x1 = min(side, Int(max(ax, bx, cx).rounded(.down)))
                let y0 = max(0, Int(min(ay, by, cy).rounded(.up))), y1 = min(side, Int(max(ay, by, cy).rounded(.down)))
                guard x0 <= x1, y0 <= y1 else { continue }
                work += (x1 - x0 + 1) * (y1 - y0 + 1)
                if work > Self.maxCalmWork { aborted = true; return }
                for y in y0...y1 { for x in x0...x1 {
                    let (u, v) = (Float(x), Float(y))
                    let j = ((u - ax) * (cy - ay) - (cx - ax) * (v - ay)) / area, k = ((bx - ax) * (v - ay) - (u - ax) * (by - ay)) / area
                    if j >= -1e-3, k >= -1e-3, j + k <= 1.002 { f[y * n + x] = (Float(a.h) * (1 - j - k) + Float(b.h) * j + Float(c.h) * k) * scale }
                } }
            }
        } }
        guard !aborted else { return }
        for i in 1..<n * n where field[i].isNaN { field[i] = field[i - 1] }
        guard !field[0].isNaN else { return }
        // …smoothed, twice each way…
        let (dx, dy) = (Float(wide) / Float(side), Float(tall) / Float(side))
        func smooth(_ field: inout [Float], _ stride: Int, _ across: Int, _ cell: Float, _ metres: Float) {
            let reach = max(1, min(8, Int((metres / cell).rounded())))
            var line = [Float](repeating: 0, count: n)
            for l in 0..<n { for _ in 0..<2 {
                for i in 0..<n {
                    var sum: Float = 0
                    for d in -reach...reach { sum += field[l * across + max(0, min(n - 1, i + d)) * stride] }
                    line[i] = sum / Float(2 * reach + 1)
                }
                for i in 0..<n { field[l * across + i * stride] = line[i] }
            } }
        }
        // (near by also how high the land is within some 25 m of a place, and its lie there without what is small)
        var height = [Float](), even = [Float]()
        if isNear {
            var (low, high) = (field, field)
            func spread(_ stride: Int, _ across: Int, _ cell: Float) {
                let reach = max(1, min(16, Int((25 / cell).rounded())))
                var (a, b) = ([Float](repeating: 0, count: n), [Float](repeating: 0, count: n))
                for l in 0..<n {
                    for i in 0..<n {
                        var (x, y) = (Float.infinity, -Float.infinity)
                        for j in Swift.stride(from: max(0, i - reach), through: min(n - 1, i + reach), by: 2) { x = min(x, low[l * across + j * stride]); y = max(y, high[l * across + j * stride]) }
                        (a[i], b[i]) = (x, y)
                    }
                    for i in 0..<n { low[l * across + i * stride] = a[i]; high[l * across + i * stride] = b[i] }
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
            return SIMD2((field[y * n + e] - field[y * n + w]) / (Float(e - w) * dx), (field[o * n + x] - field[s * n + x]) / (Float(s - o) * dy))
        }
        for i in points.indices where points[i].x > 0 && points[i].x < 32767 && points[i].y > 0 && points[i].y < 32767 {
            let (u, v) = (Float(points[i].x) / step, Float(points[i].y) / step), x = min(side - 1, Int(u)), y = min(side - 1, Int(v)), (fx, fy) = (u - Float(x), v - Float(y))
            func lie(_ f: [Float]) -> SIMD2<Float> { (slope(f, x, y) * (1 - fx) + slope(f, x + 1, y) * fx) * (1 - fy) + (slope(f, x, y + 1) * (1 - fx) + slope(f, x + 1, y + 1) * fx) * fy }
            var g = lie(field)
            if isNear {
                let k = max(0, min(1, (10 - height[y * n + x]) / 5))
                if k > 0 {
                    g += (lie(even) - g) * k
                    let up = 1 / (1 + simd_length_squared(g)).squareRoot(), new = SIMD2<Float>(Float(points[i].lean.x), Float(points[i].lean.y)) / 127 * (1 - k) - g * up * k
                    points[i].lean = SIMD2(Int8((new.x * 127).rounded()), Int8((new.y * 127).rounded()))
                }
            }
            let up = 1 / (1 + simd_length_squared(g)).squareRoot(), t = max(0, min(1, (0.643 - up) / 0.18)), s = max(0, min(1, (0.998 - up) / 0.03)), much = max(t * t * (3 - 2 * t), soft * s)
            guard much > 0 else { continue }
            let old = SIMD2<Float>(Float(points[i].lean.x), Float(points[i].lean.y)) / 127
            var new = old * (1 - much) - g * up * much
            let l = simd_length(new)
            if l > 1 { new /= l }
            points[i].lean = SIMD2(Int8((new.x * 127).rounded()), Int8((new.y * 127).rounded()))
        }
    }

    // MARK: On the disk

    /// Points at most for indices of 2 bytes: the last number there is means "begin anew" to the graphics chip.
    static let narrow = 65535

    init?(_ blob: TileBlob) {
        let head = blob.array(0, as: Float.self)
        parts = blob.array(1, as: Part.self)
        guard head.count == 4, parts.count == 17, head.allSatisfy(\.isFinite), (0...1e7).contains(head[2]), (0...1e8).contains(head[3]) else { return nil }
        (low, range, points) = (head[0], head[1], blob.array(2, as: Point.self))
        let n = points.count
        triangles = n <= Self.narrow ? blob.array(3, as: UInt16.self).map { UInt32($0) } : blob.array(3, as: UInt32.self)
        guard n == Int(head[2]), triangles.count == Int(head[3]), Int(parts[16].first) <= triangles.count, triangles.allSatisfy({ $0 < n }) else { return nil }
    }

    func blob() throws -> TileBlob {
        var w = TileBlob.Writer()
        w.add([low, range, Float(points.count), Float(triangles.count)])
        w.add(parts)
        w.add(points)
        if points.count <= Self.narrow { w.add(triangles.map { UInt16($0) }) } else { w.add(triangles) }
        return try w.blob()
    }

    /// Builds downward skirt triangles (`x |= LandMesh.hang` on bottom vertices) along an interior cut of a tile so a
    /// clipped parent sub-rectangle seals seamlessly against any finer neighbour.
    /// - Parameters:
    ///   - vertices: tile's `LandVertex` buffer (surface + outer skirt)
    ///   - indices: raw bytes of the tile's index buffer (`UInt16` when `short`, `UInt32` otherwise)
    ///   - short: `true` for 2-byte indices, `false` for 4-byte indices
    ///   - indexCount: exact valid index count in `indices`
    ///   - parts: tile's 17 `Part` entries (first 16 are the 4×4 surface grid)
    ///   - isVertical: `true` for a vertical line `x == cut` spanning `y in span0...span1`; `false` for horizontal `y == cut` spanning `x in span0...span1`
    ///   - cut: quantized cut coordinate in `1...32766` (strictly inside the clipped sub-rectangle's kept side)
    ///   - span0, span1: quantized span endpoints (`span0 < span1`) covering the clipped sub-rectangle's range along the cut
    static func innerSkirt(
        vertices: UnsafeBufferPointer<LandVertex>,
        indices: UnsafeRawBufferPointer,
        short: Bool,
        indexCount: Int,
        parts: [Part],
        isVertical: Bool,
        cut: UInt16,
        span0: UInt16,
        span1: UInt16
    ) -> [LandVertex] {
        let vertexCount = vertices.count
        let stride = short ? 2 : 4
        guard vertexCount >= 3, indexCount >= 3, indices.count >= indexCount * stride,
              span0 < span1, cut >= 1, cut <= 32766 else { return [] }
        let cutF = Float(cut), s0F = Float(span0), s1F = Float(span1)

        struct Sample {
            var s: Float, h: Float, step: Float
            var lx: Float, ly: Float, ax: Float, ay: Float
        }
        struct Segment { var a: Sample, b: Sample }

        @inline(__always) func sampleOf(_ v: LandVertex) -> Sample {
            Sample(
                s: isVertical ? Float(v.y) : Float(v.x & 0x7fff),
                h: Float(v.h),
                step: Float(v.step),
                lx: Float(v.lean.x), ly: Float(v.lean.y),
                ax: Float(v.leanAbove.x), ay: Float(v.leanAbove.y)
            )
        }
        @inline(__always) func lerp(_ a: Sample, _ b: Sample, _ t: Float) -> Sample {
            let u = 1 - t
            return Sample(
                s: a.s * u + b.s * t,
                h: a.h * u + b.h * t,
                step: a.step * u + b.step * t,
                lx: a.lx * u + b.lx * t, ly: a.ly * u + b.ly * t,
                ax: a.ax * u + b.ax * t, ay: a.ay * u + b.ay * t
            )
        }
        @inline(__always) func clampByte(_ v: Float) -> Int8 {
            v > -127 ? (v < 127 ? Int8(v.rounded()) : 127) : (v.isNaN ? 0 : -127)
        }
        @inline(__always) func makeVertex(_ q: UInt16, _ sample: Sample, hanging: Bool) -> LandVertex {
            let rawX = isVertical ? cut : q
            let rawY = isVertical ? q : cut
            let h = UInt16(max(0, min(65535, Int((sample.h - 1e-4).rounded(.up)))))
            return LandVertex(
                x: hanging ? (rawX | Self.hang) : rawX,
                y: rawY,
                h: h,
                lean: SIMD2(clampByte(sample.lx), clampByte(sample.ly)),
                step: Float16(sample.step),
                leanAbove: SIMD2(clampByte(sample.ax), clampByte(sample.ay))
            )
        }

        var segs: [Segment] = []
        segs.reserveCapacity(64)
        let surfaceParts = min(16, parts.count)
        for pIdx in 0..<surfaceParts {
            let part = parts[pIdx]
            guard part.count >= 3 else { continue }
            if isVertical {
                guard part.west <= cutF && part.east >= cutF && part.north <= s1F && part.south >= s0F else { continue }
            } else {
                guard part.north <= cutF && part.south >= cutF && part.west <= s1F && part.east >= s0F else { continue }
            }
            let first = Int(part.first), end = min(indexCount, first + Int(part.count))
            guard first >= 0, first + 2 < end else { continue }
            var idx = first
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
                let d0 = (isVertical ? Float(v0.x & 0x7fff) : Float(v0.y)) - cutF
                let d1 = (isVertical ? Float(v1.x & 0x7fff) : Float(v1.y)) - cutF
                let d2 = (isVertical ? Float(v2.x & 0x7fff) : Float(v2.y)) - cutF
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
            for k in runStart..<runEnd {
                addQ(clean[k].a.s)
                addQ(clean[k].b.s)
            }
            qs.sort()
            var unique: [UInt16] = []
            unique.reserveCapacity(qs.count)
            for q in qs where unique.last != q { unique.append(q) }
            if unique.count >= 2 {
                var c = runStart
                var prevTop = LandVertex(x: 0, y: 0, h: 0, lean: .zero, step: 0, leanAbove: .zero)
                var prevBot = prevTop
                for i in 0..<unique.count {
                    let q = unique[i], qF = Float(q)
                    while c + 1 < runEnd, clean[c].b.s < qF { c += 1 }
                    let seg = clean[c]
                    let t = max(0, min(1, (qF - seg.a.s) / max(1e-6, seg.b.s - seg.a.s)))
                    let sample = lerp(seg.a, seg.b, t)
                    let top = makeVertex(q, sample, hanging: false)
                    let bot = makeVertex(q, sample, hanging: true)
                    if i > 0 {
                        out.append(prevTop)
                        out.append(prevBot)
                        out.append(top)
                        out.append(top)
                        out.append(prevBot)
                        out.append(bot)
                    }
                    (prevTop, prevBot) = (top, bot)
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
    /// True when backed directly by a validated `land-gpu` blob (block 2 = `LandVertex`, blocks 4/5 = mapped `starts`/`touching`, zero heap grid).
    let isBaked: Bool
    /// Which triangles touch which square of a grid over the tile: for square i those from `starts[i]` to `starts[i + 1]`.
    let squares: Int
    let starts: [UInt32], touching: [UInt32]
    /// As many entries as that grid may have, 16 MB. (The app's own tiles have 33,000 at most, for 18,500 triangles; only triangles that lie on each other need this many.)
    static let most = 4_000_000

    init?(_ key: TileKey, _ blob: TileBlob) {
        let head = blob.array(0, as: Float.self), parts = blob.array(1, as: LandMesh.Part.self)
        guard head.count == 4, parts.count == 17, head.allSatisfy(\.isFinite), (0...1e7).contains(head[2]), (0...1e8).contains(head[3]) else { return nil }
        let n = Int(head[2]), t = Int(head[3]), short = n <= LandMesh.narrow
        guard n > 2, t >= 3, blob.size(2) == n * MemoryLayout<LandMesh.Point>.stride, blob.size(3) == t * (short ? 2 : 4), parts.allSatisfy({ Int($0.first) + Int($0.count) <= t }) else { return nil }
        // (a corner that is not there, or one beside the tile, would be read and written outside of what is ours)
        var isWhole = true
        blob.read(2, as: LandMesh.Point.self) { p in
            Self.read(blob, short) { corner in
                for i in 0..<t { let c = corner(i); if c >= n || i < Int(parts[16].first) && (p[c].x > 32767 || p[c].y > 32767) { isWhole = false; return } }
            }
        }
        guard isWhole else { return nil }
        (self.key, self.blob, rect, low, range, self.parts, points, corners, self.short, isBaked) = (key, blob, LandGrid.rect(key), head[0], head[1], parts, n, t, short, false)

        let surface = Int(parts[16].first) / 3, side = max(4, min(64, Int(Double(surface).squareRoot() / 3)))
        squares = side
        var entries = 0
        func each(isFirst: Bool = false, _ body: (Int, Int) -> Void) {
            blob.read(2, as: LandMesh.Point.self) { p in
                Self.read(blob, short) { corner in
                    for i in 0..<surface {
                        let (a, b, c) = (p[corner(i * 3)], p[corner(i * 3 + 1)], p[corner(i * 3 + 2)])
                        let x0 = (Int(min(a.x, b.x, c.x)) * side) >> 15, x1 = (Int(max(a.x, b.x, c.x)) * side) >> 15
                        let y0 = (Int(min(a.y, b.y, c.y)) * side) >> 15, y1 = (Int(max(a.y, b.y, c.y)) * side) >> 15
                        if isFirst {
                            entries += (x1 - x0 + 1) * (y1 - y0 + 1)
                            if entries > Self.most { return }
                        }
                        for y in min(y0, side - 1)...min(y1, side - 1) { for x in min(x0, side - 1)...min(x1, side - 1) { body(y * side + x, i) } }
                    }
                }
            }
        }
        var starts = [UInt32](repeating: 0, count: side * side + 1)
        each(isFirst: true) { s, _ in starts[s + 1] += 1 }
        guard entries <= Self.most else { return nil }
        for i in 0..<side * side { starts[i + 1] += starts[i] }
        var at = starts, touching = [UInt32](repeating: 0, count: Int(starts[side * side]))
        each { s, i in touching[Int(at[s])] = UInt32(i); at[s] += 1 }
        (self.starts, self.touching) = (starts, touching)
    }

    /// Zero-copy initializer backed directly by a validated `land-gpu` blob (vertices in block 2, indices in 3, `starts` in 4, `touching` in 5).
    init(baked key: TileKey, blob: TileBlob, low: Float, range: Float, parts: [LandMesh.Part], points: Int, corners: Int, short: Bool, squares: Int) {
        (self.key, self.blob, rect, self.low, self.range, self.parts, self.points, self.corners, self.short, isBaked, self.squares, starts, touching) =
            (key, blob, LandGrid.rect(key), low, range, parts, points, corners, short, true, squares, [], [])
    }

    /// Bytes of its own, beside the file's: the grid's (0 for zero-copy mapped `land-gpu` sheets).
    var bytes: Int { (starts.count + touching.count) * 4 }

    @inline(__always) private static func read(_ blob: TileBlob, _ short: Bool, _ body: ((Int) -> Int) -> Void) {
        if short { blob.read(3, as: UInt16.self) { t in body { Int(t[$0]) } } } else { blob.read(3, as: UInt32.self) { t in body { Int(t[$0]) } } }
    }

    struct Spot { var height: Float, lean: SIMD2<Float> }

    /// The land at a point of the tile, 0…1 from the west and from the north (beyond that its nearest edge).
    func spot(_ x: Double, _ y: Double) -> Spot? {
        if isBaked {
            return blob.read(2, as: LandVertex.self) { v in
                guard let verts = v.baseAddress else { return nil }
                return blob.read(4, as: UInt32.self) { st in
                    guard let stP = st.baseAddress else { return nil }
                    return blob.read(5, as: UInt32.self) { to in
                        guard let toP = to.baseAddress else { return nil }
                        if short { return blob.read(3, as: UInt16.self) { findBaked(x, y, verts, $0.baseAddress, nil, stP, toP) } }
                        return blob.read(3, as: UInt32.self) { findBaked(x, y, verts, nil, $0.baseAddress, stP, toP) }
                    }
                }
            }
        }
        return blob.read(2, as: LandMesh.Point.self) { p in
            guard let points = p.baseAddress else { return nil }
            if short { return blob.read(3, as: UInt16.self) { find(x, y, points, $0.baseAddress, nil) } }
            return blob.read(3, as: UInt32.self) { find(x, y, points, nil, $0.baseAddress) }
        }
    }

    /// (Plain numbers and pointers: it is asked for each point of a tile, and has to be quick in a build that is not optimised too.)
    fileprivate func find(_ x: Double, _ y: Double, _ p: UnsafePointer<LandMesh.Point>, _ small: UnsafePointer<UInt16>?, _ big: UnsafePointer<UInt32>?) -> Spot? {
        let px = Float(x < 0 ? 0 : x > 1 ? 1 : x) * 32767, py = Float(y < 0 ? 0 : y > 1 ? 1 : y) * 32767
        var column = (Int(px) * squares) >> 15, row = (Int(py) * squares) >> 15
        if column >= squares { column = squares - 1 }
        if row >= squares { row = squares - 1 }
        let s = row * squares + column
        return starts.withUnsafeBufferPointer { starts in
            touching.withUnsafeBufferPointer { touching in
                var nearest: Float = -1, a = p, b = p, c = p, ku: Float = 0, kv: Float = 0
                var i = Int(starts[s])
                let end = Int(starts[s + 1])
                while i < end {
                    let t = Int(touching[i]) * 3
                    i += 1
                    let a1: UnsafePointer<LandMesh.Point>, b1: UnsafePointer<LandMesh.Point>, c1: UnsafePointer<LandMesh.Point>
                    if let small { a1 = p + Int(small[t]); b1 = p + Int(small[t + 1]); c1 = p + Int(small[t + 2]) } else if let big { a1 = p + Int(big[t]); b1 = p + Int(big[t + 1]); c1 = p + Int(big[t + 2]) } else { return nil }
                    let xc = Float(c1.pointee.x), yc = Float(c1.pointee.y), xa = Float(a1.pointee.x) - xc, ya = Float(a1.pointee.y) - yc, xb = Float(b1.pointee.x) - xc, yb = Float(b1.pointee.y) - yc
                    let area = yb * xa - xb * ya
                    if area == 0 { continue }
                    let dx = px - xc, dy = py - yc, u = (yb * dx - xb * dy) / area, v = (xa * dy - ya * dx) / area, w = 1 - u - v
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
                guard nearest > -1 else { return nil }
                let kw = 1 - ku - kv
                let h = ku * Float(a.pointee.h) + kv * Float(b.pointee.h) + kw * Float(c.pointee.h)
                let east = ku * Float(a.pointee.lean.x) + kv * Float(b.pointee.lean.x) + kw * Float(c.pointee.lean.x), up = ku * Float(a.pointee.lean.y) + kv * Float(b.pointee.lean.y) + kw * Float(c.pointee.lean.y)
                return Spot(height: low + h / 65535 * range, lean: SIMD2(east / 127, up / 127))
            }
        }
    }

    fileprivate func findBaked(
        _ x: Double, _ y: Double, _ p: UnsafePointer<LandVertex>,
        _ small: UnsafePointer<UInt16>?, _ big: UnsafePointer<UInt32>?,
        _ starts: UnsafePointer<UInt32>, _ touching: UnsafePointer<UInt32>
    ) -> Spot? {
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
            if let small { a1 = p + Int(small[t]); b1 = p + Int(small[t + 1]); c1 = p + Int(small[t + 2]) } else if let big { a1 = p + Int(big[t]); b1 = p + Int(big[t + 1]); c1 = p + Int(big[t + 2]) } else { return nil }
            let xc = Float(c1.pointee.x), yc = Float(c1.pointee.y), xa = Float(a1.pointee.x) - xc, ya = Float(a1.pointee.y) - yc, xb = Float(b1.pointee.x) - xc, yb = Float(b1.pointee.y) - yc
            let area = yb * xa - xb * ya
            if area == 0 { continue }
            let dx = px - xc, dy = py - yc, u = (yb * dx - xb * dy) / area, v = (xa * dy - ya * dx) / area, w = 1 - u - v
            var inside = u
            if v < inside { inside = v }
            if w < inside { inside = w }
            if inside > nearest {
                nearest = inside
                (a, b, c, ku, kv) = (a1, b1, c1, u, v)
                if inside >= 0 { break }
            }
        }
        guard nearest > -1 else { return nil }
        let kw = 1 - ku - kv
        let h = ku * Float(a.pointee.h) + kv * Float(b.pointee.h) + kw * Float(c.pointee.h)
        let east = ku * Float(a.pointee.lean.x) + kv * Float(b.pointee.lean.x) + kw * Float(c.pointee.lean.x), up = ku * Float(a.pointee.lean.y) + kv * Float(b.pointee.lean.y) + kw * Float(c.pointee.lean.y)
        return Spot(height: low + h / 65535 * range, lean: SIMD2(east / 127, up / 127))
    }

    /// A point of Mercator's square on this tile.
    func spot(mercator x: Double, _ y: Double) -> Spot? { spot((x - rect.west) / rect.width, (y - rect.north) / rect.height) }
}

/// A point of the land on the graphics chip, 12 bytes: `LandMesh.Point`, and the same place on the next coarser level. `LandShader` reads it.
nonisolated struct LandVertex: BitwiseCopyable, Sendable {
    var x: UInt16, y: UInt16, h: UInt16
    var lean: SIMD2<Int8>
    /// Metres the coarser level is above this one here.
    var step: Float16
    var leanAbove: SIMD2<Int8>
}

nonisolated extension LandSheet {
    /// How far a tile is from the one above it, metres: at the worst twentieth of its points, at most, and at most along its edges.
    struct Steps: Sendable { var usual: Float = 0, most: Float = 0, edge: Float = 0 }

    /// Writes the vertices for the graphics chip and measures.
    func write(to out: UnsafeMutablePointer<LandVertex>, above: LandSheet?) -> Steps {
        guard let above else {
            if isBaked {
                blob.read(2, as: LandVertex.self) { p in for i in 0..<points { let q = p[i]; out[i] = LandVertex(x: q.x, y: q.y, h: q.h, lean: q.lean, step: 0, leanAbove: q.lean) } }
            } else {
                blob.read(2, as: LandMesh.Point.self) { p in for i in 0..<points { let q = p[i]; out[i] = LandVertex(x: q.x, y: q.y, h: q.h, lean: q.lean, step: 0, leanAbove: q.lean) } }
            }
            return Steps()
        }
        if above.isBaked {
            return above.blob.read(2, as: LandVertex.self) { over in
                guard let overP = over.baseAddress else { return Steps() }
                return above.blob.read(4, as: UInt32.self) { st in
                    guard let stP = st.baseAddress else { return Steps() }
                    return above.blob.read(5, as: UInt32.self) { to in
                        guard let toP = to.baseAddress else { return Steps() }
                        if above.short {
                            return above.blob.read(3, as: UInt16.self) { idx in
                                write(out, above) { above.findBaked($0, $1, overP, idx.baseAddress, nil, stP, toP) }
                            }
                        }
                        return above.blob.read(3, as: UInt32.self) { idx in
                            write(out, above) { above.findBaked($0, $1, overP, nil, idx.baseAddress, stP, toP) }
                        }
                    }
                }
            }
        }
        return above.blob.read(2, as: LandMesh.Point.self) { over in
            guard let overP = over.baseAddress else { return Steps() }
            if above.short {
                return above.blob.read(3, as: UInt16.self) { idx in
                    write(out, above) { above.find($0, $1, overP, idx.baseAddress, nil) }
                }
            }
            return above.blob.read(3, as: UInt32.self) { idx in
                write(out, above) { above.find($0, $1, overP, nil, idx.baseAddress) }
            }
        }
    }

    /// (beside its triangles a tile's lean goes on beyond all measure, where they do not cover it)
    @inline(__always) private static func byte(_ v: Float) -> Int8 { v > -127 ? v < 127 ? Int8(v.rounded()) : 127 : v.isNaN ? 0 : -127 }

    private func write(_ out: UnsafeMutablePointer<LandVertex>, _ above: LandSheet, sample: (Double, Double) -> Spot?) -> Steps {
        var steps = Steps(), all: [Float] = []
        all.reserveCapacity(points / 4 + 1)
        // (from this tile's numbers to the other's 0…1)
        let ax = rect.width / 32767 / above.rect.width, bx = (rect.west - above.rect.west) / above.rect.width, ay = rect.height / 32767 / above.rect.height, by = (rect.north - above.rect.north) / above.rect.height
        let toMetres = range / 65535
        @inline(__always) func emit(_ i: Int, x rawX: UInt16, y: UInt16, h: UInt16, lean: SIMD2<Int8>) {
            let x = rawX & 0x7fff
            var v = LandVertex(x: rawX, y: y, h: h, lean: lean, step: 0, leanAbove: lean)
            if let s = sample(bx + Double(x) * ax, by + Double(y) * ay) {
                let step = s.height - (low + Float(h) * toMetres), away = step < 0 ? -step : step
                v.step = Float16(step)
                v.leanAbove = SIMD2(Self.byte(s.lean.x * 127), Self.byte(s.lean.y * 127))
                if away > steps.most { steps.most = away }
                if x == 0 || x == 32767 || y == 0 || y == 32767, away > steps.edge { steps.edge = away }
                if i & 3 == 0 { all.append(away) }
            }
            out[i] = v
        }
        if isBaked {
            blob.read(2, as: LandVertex.self) { allVerts in
                guard let p = allVerts.baseAddress else { return }
                var i = 0
                while i < points {
                    let q = p[i]
                    emit(i, x: q.x, y: q.y, h: q.h, lean: q.lean)
                    i += 1
                }
            }
        } else {
            blob.read(2, as: LandMesh.Point.self) { all16 in
                guard let p = all16.baseAddress else { return }
                var i = 0
                while i < points {
                    let q = p[i]
                    emit(i, x: q.x, y: q.y, h: q.h, lean: q.lean)
                    i += 1
                }
            }
        }
        all.sort()
        steps.usual = all.isEmpty ? 0 : all[all.count * 19 / 20]
        return steps
    }
}
