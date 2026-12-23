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
        var rows = [Double](repeating: 0, count: steps + 1)
        let invH = Double(Self.full) / rect.height
        for s in 0...steps {
            rows[s] = (LocalFrame.y(south + degrees * Double(s) / Double(steps)) - rect.north) * invH
        }
        // Precompute quadratic interpolation coefficients in Float (precision < 0.003 of 32767) for zero-branch SIMD vertex loop.
        var segR0 = [Float](repeating: 0, count: steps)
        var segD1 = [Float](repeating: 0, count: steps)
        var segBend = [Float](repeating: 0, count: steps)
        for k in 0..<steps {
            segR0[k] = Float(rows[k])
            segD1[k] = Float(rows[k + 1] - rows[k])
            segBend[k] = Float(k + 2 <= steps ? (rows[k + 2] - 2 * rows[k + 1] + rows[k]) * 0.5 : (rows[k + 1] - 2 * rows[k] + rows[k - 1]) * 0.5)
        }

        @inline(__always) func axes(_ lon: Double, _ lat: Double) -> (SIMD3<Float>, SIMD3<Float>) {
            let (o, a) = (lon * .pi / 180, lat * .pi / 180)
            let so = sin(o), co = cos(o), sa = sin(a), ca = cos(a)
            return (SIMD3(Float(-so), Float(co), 0), SIMD3(Float(-sa * co), Float(-sa * so), Float(ca)))
        }
        let middle = axes(west + degrees * 0.5, south + degrees * 0.5)
        let ups = mesh.normals
        let hasUps = !ups.isEmpty
        let vScale = Float(steps) / Self.full
        let degScale = degrees / 32767.0

        var points = [Point](unsafeUninitializedCapacity: n) { dst, used in
            let dstP = dst.baseAddress!
            mesh.u.withUnsafeBufferPointer { uP in
                mesh.v.withUnsafeBufferPointer { vP in
                    mesh.h.withUnsafeBufferPointer { hP in
                        ups.withUnsafeBufferPointer { upP in
                            segR0.withUnsafeBufferPointer { r0P in
                                segD1.withUnsafeBufferPointer { d1P in
                                    segBend.withUnsafeBufferPointer { bP in
                                        if hasUps && key.level > 8 {
                                            let e = middle.0, o = middle.1
                                            for i in 0..<n {
                                                let t = Float(vP[i]) * vScale
                                                let ki = Int(t)
                                                let k = ki < steps ? ki : steps - 1
                                                let f = t - Float(k)
                                                let y = r0P[k] + d1P[k] * f + bP[k] * (f * (f - 1))
                                                let yc = y < 0 ? Float(0) : (y > 32767 ? Float(32767) : y)
                                                let hRaw = hP[i]
                                                let up = upP[i]
                                                let lx = simd_dot(up, e), ly = simd_dot(up, o)
                                                dstP[i] = Point(
                                                    x: uP[i],
                                                    y: UInt16(yc.rounded()),
                                                    h: (hRaw &<< 1) &+ (hRaw >> 14),
                                                    lean: SIMD2(Int8((lx * 127).rounded()), Int8((ly * 127).rounded()))
                                                )
                                            }
                                        } else if hasUps {
                                            for i in 0..<n {
                                                let t = Float(vP[i]) * vScale
                                                let ki = Int(t)
                                                let k = ki < steps ? ki : steps - 1
                                                let f = t - Float(k)
                                                let y = r0P[k] + d1P[k] * f + bP[k] * (f * (f - 1))
                                                let yc = y < 0 ? Float(0) : (y > 32767 ? Float(32767) : y)
                                                let hRaw = hP[i]
                                                let (e, o) = axes(west + degScale * Double(uP[i]), south + degScale * Double(vP[i]))
                                                let up = upP[i]
                                                let lx = simd_dot(up, e), ly = simd_dot(up, o)
                                                dstP[i] = Point(
                                                    x: uP[i],
                                                    y: UInt16(yc.rounded()),
                                                    h: (hRaw &<< 1) &+ (hRaw >> 14),
                                                    lean: SIMD2(Int8((lx * 127).rounded()), Int8((ly * 127).rounded()))
                                                )
                                            }
                                        } else {
                                            for i in 0..<n {
                                                let t = Float(vP[i]) * vScale
                                                let ki = Int(t)
                                                let k = ki < steps ? ki : steps - 1
                                                let f = t - Float(k)
                                                let y = r0P[k] + d1P[k] * f + bP[k] * (f * (f - 1))
                                                let yc = y < 0 ? Float(0) : (y > 32767 ? Float(32767) : y)
                                                let hRaw = hP[i]
                                                dstP[i] = Point(
                                                    x: uP[i],
                                                    y: UInt16(yc.rounded()),
                                                    h: (hRaw &<< 1) &+ (hRaw >> 14),
                                                    lean: .zero
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            used = n
        }

        if hasUps, key.level >= 10 {
            let metre = LocalFrame(CLLocationCoordinate2D(latitude: south + degrees * 0.5, longitude: west + degrees * 0.5)).metre
            Self.calm(&points, mesh.triangles, range: range, wide: rect.width / metre, tall: rect.height / metre)
        }

        self.init(low: low, range: range, points, mesh.triangles)
    }

    /// Of the surface's points and triangles: sorts them into parts and hangs the skirt round it.
    init(low: Float, range: Float, _ surface: [Point], _ corners: [UInt32]) {
        var points = surface
        let n = points.count
        (self.low, self.range) = (low, range)
        let t = corners.count / 3
        let invCell = 1.0 / Double(3 * 32768 / Self.side) // cell = 24576
        var sizes = [Int](repeating: 0, count: 16)

        // Single pass computes part index per triangle + bucket sizes (division-free: 24576 = 3 * 8192)
        let home = [UInt8](unsafeUninitializedCapacity: t) { hDst, hUsed in
            let hP = hDst.baseAddress!
            points.withUnsafeBufferPointer { ptsP in
                corners.withUnsafeBufferPointer { cP in
                    sizes.withUnsafeMutableBufferPointer { szP in
                        for i in 0..<t {
                            let o = i &* 3
                            let a = ptsP[Int(cP[o])], b = ptsP[Int(cP[o + 1])], c = ptsP[Int(cP[o + 2])]
                            let qx = (Int(a.x) &+ Int(b.x) &+ Int(c.x)) >> 13
                            let qy = (Int(a.y) &+ Int(b.y) &+ Int(c.y)) >> 13
                            let px = (qx &* 11) >> 5 // exact floor(qx / 3) for 0...11
                            let py = (qy &* 11) >> 5
                            let p = py &* 4 &+ px
                            hP[i] = UInt8(p)
                            szP[p] &+= 1
                        }
                    }
                }
            }
            hUsed = t
        }
        _ = invCell

        // Track part bounds in a single packed struct buffer (eliminates 6 bounds-checked arrays in hot loop)
        struct PartBounds { var minX: UInt16 = 32767, maxX: UInt16 = 0, minY: UInt16 = 32767, maxY: UInt16 = 0, minH: UInt16 = 65535, maxH: UInt16 = 0 }
        var at = [Int](repeating: 0, count: 16)
        var parts = [Part](repeating: Part(), count: 17)
        var pBounds = [PartBounds](repeating: PartBounds(), count: 16)
        for p in 0..<16 {
            at[p] = p == 0 ? 0 : at[p - 1] + sizes[p - 1]
            parts[p] = Part(first: UInt32(at[p] * 3), count: UInt32(sizes[p] * 3), west: 32767, north: 32767, east: 0, south: 0, low: .infinity, high: -.infinity)
        }

        // Collect all 4 skirt edges in a SINGLE scan over `0..<n`!
        var e0: [Int] = [], e1: [Int] = [], e2: [Int] = [], e3: [Int] = []
        points.withUnsafeBufferPointer { ptsP in
            for i in 0..<n {
                let p = ptsP[i]
                if p.y == 0 { e0.append(i) }
                else if p.y == 32767 { e1.append(i) }
                if p.x == 0 { e2.append(i) }
                else if p.x == 32767 { e3.append(i) }
            }
        }
        e0.sort { points[$0].x < points[$1].x }
        e1.sort { points[$0].x < points[$1].x }
        e2.sort { points[$0].y < points[$1].y }
        e3.sort { points[$0].y < points[$1].y }

        let skirtPts = (e0.count > 1 ? e0.count : 0) + (e1.count > 1 ? e1.count : 0) + (e2.count > 1 ? e2.count : 0) + (e3.count > 1 ? e3.count : 0)
        let skirtTris = (e0.count > 1 ? (e0.count - 1) * 6 : 0) + (e1.count > 1 ? (e1.count - 1) * 6 : 0) + (e2.count > 1 ? (e2.count - 1) * 6 : 0) + (e3.count > 1 ? (e3.count - 1) * 6 : 0)
        let totalIndices = t * 3 + skirtTris

        var triangles = [UInt32](unsafeUninitializedCapacity: totalIndices) { tDst, tUsed in
            let tP = tDst.baseAddress!
            points.withUnsafeBufferPointer { ptsP in
                corners.withUnsafeBufferPointer { cP in
                    home.withUnsafeBufferPointer { hP in
                        at.withUnsafeMutableBufferPointer { atP in
                            pBounds.withUnsafeMutableBufferPointer { pbP in
                                for i in 0..<t {
                                    let p = Int(hP[i])
                                    let o = atP[p] &* 3
                                    atP[p] &+= 1
                                    let src = i &* 3
                                    let v0 = cP[src], v1 = cP[src + 1], v2 = cP[src + 2]
                                    tP[o] = v0; tP[o + 1] = v1; tP[o + 2] = v2
                                    let q0 = ptsP[Int(v0)], q1 = ptsP[Int(v1)], q2 = ptsP[Int(v2)]
                                    let lx = min(q0.x, min(q1.x, q2.x)), hx = max(q0.x, max(q1.x, q2.x))
                                    let ly = min(q0.y, min(q1.y, q2.y)), hy = max(q0.y, max(q1.y, q2.y))
                                    let lh = min(q0.h, min(q1.h, q2.h)), hh = max(q0.h, max(q1.h, q2.h))
                                    if lx < pbP[p].minX { pbP[p].minX = lx }; if hx > pbP[p].maxX { pbP[p].maxX = hx }
                                    if ly < pbP[p].minY { pbP[p].minY = ly }; if hy > pbP[p].maxY { pbP[p].maxY = hy }
                                    if lh < pbP[p].minH { pbP[p].minH = lh }; if hh > pbP[p].maxH { pbP[p].maxH = hh }
                                }
                            }
                        }
                    }
                }
            }
            tUsed = t * 3
        }

        let toMetres = range / 65535
        for p in 0..<16 where sizes[p] > 0 {
            let pb = pBounds[p]
            parts[p].west = Float(pb.minX); parts[p].east = Float(pb.maxX)
            parts[p].north = Float(pb.minY); parts[p].south = Float(pb.maxY)
            parts[p].low = low + Float(pb.minH) * toMetres; parts[p].high = low + Float(pb.maxH) * toMetres
        }

        // Append skirt points & indices without temporary array allocations
        let first = triangles.count
        if skirtPts > 0 {
            points.reserveCapacity(n + skirtPts)
            triangles.reserveCapacity(totalIndices)
            @inline(__always) func appendEdge(_ line: [Int]) {
                guard line.count > 1 else { return }
                let from = points.count
                for i in line {
                    var p = points[i]
                    p.x |= Self.hang
                    points.append(p)
                }
                for i in 0..<(line.count - 1) {
                    let a = UInt32(line[i]), b = UInt32(line[i + 1]), c = UInt32(from + i), d = UInt32(from + i + 1)
                    triangles.append(a); triangles.append(c); triangles.append(b)
                    triangles.append(b); triangles.append(c); triangles.append(d)
                }
            }
            appendEdge(e0); appendEdge(e1); appendEdge(e2); appendEdge(e3)
        }
        parts[16] = Part(first: UInt32(first), count: UInt32(triangles.count - first), west: 0, north: 0, east: Self.full, south: Self.full, low: low, high: low + range)
        (self.points, self.triangles, self.parts) = (points, triangles, parts)
    }

    /// The ways up on walls, evened out. There swisstopo's points stand in a zigzag of the wall's upper and its lower edge, and each looks another way: drawn so, a cliff
    /// is a comb. So where the land is steeper than 50° the way up is that of its heights, smoothed over some 8 m. Less steep land takes a good half of it near by, so that
    /// ridges and edges are rounded by the light and slopes are quiet. Short, low slopes in otherwise even land (quays, ramps, dams of up to some 5 m) have next to no light of
    /// their own: they are a few rough triangles, and drew bright streaks along every river in a town. The shape stays as it is. Points at the tile's edge keep theirs, which the neighbour has too.
    static func calm(_ points: inout [Point], _ triangles: [UInt32], range: Float, wide: Double, tall: Double) {
        let side = 96, n = side + 1, nn = n * n, isNear = max(wide, tall) / Double(side) < 7
        guard Double(range) > (isNear ? 1.5 : min(wide, tall) / 40) else { return }
        let invStep = Float(side) / full, scale = range / 65535
        // The heights on an even grid…
        var field = [Float](repeating: .nan, count: nn)
        let triCount = triangles.count
        field.withUnsafeMutableBufferPointer { fBuf in
            let f = fBuf.baseAddress!
            points.withUnsafeBufferPointer { pBuf in
                let p = pBuf.baseAddress!
                triangles.withUnsafeBufferPointer { tBuf in
                    let tP = tBuf.baseAddress!
                    var t = 0
                    while t + 2 < triCount {
                        let a = p[Int(tP[t])], b = p[Int(tP[t + 1])], c = p[Int(tP[t + 2])]
                        t += 3
                        let ax = Float(a.x) * invStep, ay = Float(a.y) * invStep
                        let bx = Float(b.x) * invStep, by = Float(b.y) * invStep
                        let cx = Float(c.x) * invStep, cy = Float(c.y) * invStep
                        let x0 = max(0, Int(min(ax, min(bx, cx)).rounded(.up)))
                        let x1 = min(side, Int(max(ax, max(bx, cx)).rounded(.down)))
                        if x0 > x1 { continue }
                        let y0 = max(0, Int(min(ay, min(by, cy)).rounded(.up)))
                        let y1 = min(side, Int(max(ay, max(by, cy)).rounded(.down)))
                        if y0 > y1 { continue }
                        let bax = bx - ax, bay = by - ay, cax = cx - ax, cay = cy - ay
                        let area = bax * cay - cax * bay
                        guard abs(area) > 1e-9 else { continue }
                        let invArea = 1.0 / area
                        let ah = Float(a.h) * scale, bh = Float(b.h) * scale, ch = Float(c.h) * scale
                        let djDx = cay * invArea, djDy = -cax * invArea
                        let dkDx = -bay * invArea, dkDy = bax * invArea
                        let startX = Float(x0) - ax, startY = Float(y0) - ay
                        var jRow = startX * djDx + startY * djDy
                        var kRow = startX * dkDx + startY * dkDy
                        for y in y0...y1 {
                            let row = f + y * n
                            var j = jRow, k = kRow
                            for x in x0...x1 {
                                if j >= -1e-3 && k >= -1e-3 && j + k <= 1.002 {
                                    row[x] = ah * (1 - j - k) + bh * j + ch * k
                                }
                                j += djDx
                                k += dkDx
                            }
                            jRow += djDy
                            kRow += dkDy
                        }
                    }
                }
            }
            for i in 1..<nn where f[i].isNaN { f[i] = f[i - 1] }
        }
        guard !field[0].isNaN else { return }

        let dx = Float(wide) / Float(side), dy = Float(tall) / Float(side)
        var tmp = [Float](repeating: 0, count: nn)
        var sums = [Float](repeating: 0, count: n)

        // (near by also how high the land is within some 25 m of a place, and its lie there without what is small)
        var height: [Float] = []
        if isNear {
            var lowH = [Float](unsafeUninitializedCapacity: nn) { _, used in used = nn }
            var highH = [Float](unsafeUninitializedCapacity: nn) { _, used in used = nn }
            let reachX = max(1, min(16, Int((25 / dx).rounded())))
            let reachY = max(1, min(16, Int((25 / dy).rounded())))
            field.withUnsafeBufferPointer { fBuf in
                lowH.withUnsafeMutableBufferPointer { lBuf in
                    highH.withUnsafeMutableBufferPointer { hBuf in
                        let f = fBuf.baseAddress!, lo = lBuf.baseAddress!, hi = hBuf.baseAddress!
                        // Horizontal spread: contiguous rows
                        for l in 0..<n {
                            let row = f + l * n, outLo = lo + l * n, outHi = hi + l * n
                            for i in 0..<n {
                                var x = Float.infinity, y = -Float.infinity
                                var j = max(0, i - reachX)
                                let jEnd = min(n - 1, i + reachX)
                                while j <= jEnd {
                                    let v = row[j]
                                    if v < x { x = v }
                                    if v > y { y = v }
                                    j += 2
                                }
                                outLo[i] = x
                                outHi[i] = y
                            }
                        }
                    }
                }
            }
            height = [Float](unsafeUninitializedCapacity: nn) { dstBuf, used in
                let dst = dstBuf.baseAddress!
                var loRow = [Float](repeating: 0, count: n)
                var hiRow = [Float](repeating: 0, count: n)
                lowH.withUnsafeBufferPointer { lBuf in
                    highH.withUnsafeBufferPointer { hBuf in
                        loRow.withUnsafeMutableBufferPointer { lrBuf in
                            hiRow.withUnsafeMutableBufferPointer { hrBuf in
                                let lo = lBuf.baseAddress!, hi = hBuf.baseAddress!
                                let lr = lrBuf.baseAddress!, hr = hrBuf.baseAddress!
                                // Vertical spread: row-major so inner loop over x is contiguous!
                                for y in 0..<n {
                                    let j0 = max(0, y - reachY)
                                    let jEnd = min(n - 1, y + reachY)
                                    let r0Lo = lo + j0 * n, r0Hi = hi + j0 * n
                                    lr.update(from: r0Lo, count: n)
                                    hr.update(from: r0Hi, count: n)
                                    var j = j0 + 2
                                    while j <= jEnd {
                                        let rLo = lo + j * n, rHi = hi + j * n
                                        for x in 0..<n {
                                            if rLo[x] < lr[x] { lr[x] = rLo[x] }
                                            if rHi[x] > hr[x] { hr[x] = rHi[x] }
                                        }
                                        j += 2
                                    }
                                    let outRow = dst + y * n
                                    for x in 0..<n { outRow[x] = hr[x] - lr[x] }
                                }
                            }
                        }
                    }
                }
                used = nn
            }
        }

        // …smoothed, twice each way, using O(N) sliding-window box filter!
        func smoothField(_ arr: inout [Float], metres: Float) {
            let reachX = max(1, min(8, Int((metres / dx).rounded())))
            let invWX: Float = 1.0 / Float(2 * reachX + 1)
            let reachY = max(1, min(8, Int((metres / dy).rounded())))
            let invWY: Float = 1.0 / Float(2 * reachY + 1)
            arr.withUnsafeMutableBufferPointer { fBuf in
                tmp.withUnsafeMutableBufferPointer { tBuf in
                    sums.withUnsafeMutableBufferPointer { sBuf in
                        let f = fBuf.baseAddress!, dst = tBuf.baseAddress!, s = sBuf.baseAddress!
                        // Horizontal pass (rows contiguous in memory)
                        for l in 0..<n {
                            let row = f + l * n
                            for _ in 0..<2 {
                                var sum = row[0] * Float(reachX + 1)
                                for d in 1...reachX { sum += row[d] }
                                dst[0] = sum * invWX
                                for i in 1..<n {
                                    let addIdx = i + reachX < n ? i + reachX : n - 1
                                    let subIdx = i - 1 - reachX >= 0 ? i - 1 - reachX : 0
                                    sum += row[addIdx] - row[subIdx]
                                    dst[i] = sum * invWX
                                }
                                row.update(from: dst, count: n)
                            }
                        }
                        // Vertical pass (row-major running sums across all n columns)
                        let w0 = Float(reachY + 1)
                        for _ in 0..<2 {
                            for x in 0..<n { s[x] = f[x] * w0 }
                            for d in 1...reachY {
                                let rd = f + d * n
                                for x in 0..<n { s[x] += rd[x] }
                            }
                            for x in 0..<n { dst[x] = s[x] * invWY }
                            for y in 1..<n {
                                let addRow = f + (y + reachY < n ? y + reachY : n - 1) * n
                                let subRow = f + (y - 1 - reachY >= 0 ? y - 1 - reachY : 0) * n
                                let outRow = dst + y * n
                                for x in 0..<n {
                                    let v = s[x] + addRow[x] - subRow[x]
                                    s[x] = v
                                    outRow[x] = v * invWY
                                }
                            }
                            f.update(from: dst, count: nn)
                        }
                    }
                }
            }
        }

        smoothField(&field, metres: 6)
        var even: [Float] = []
        if isNear {
            even = field
            smoothField(&even, metres: 20)
        }

        // (from afar a cell is a whole flank: there the relief stays as crisp as it was measured)
        let soft = 0.6 * max(0, min(1, (12 - max(dx, dy)) / 8))

        // Precompute the 97×97 slope grid once (instead of 4 finite differences per vertex!)
        let invDx = 1.0 / dx, inv2Dx = 0.5 / dx
        let invDy = 1.0 / dy, inv2Dy = 0.5 / dy
        func computeSlopes(_ src: [Float]) -> [SIMD2<Float>] {
            [SIMD2<Float>](unsafeUninitializedCapacity: nn) { sDst, sUsed in
                let sP = sDst.baseAddress!
                src.withUnsafeBufferPointer { fBuf in
                    let f = fBuf.baseAddress!
                    for y in 0..<n {
                        let row = f + y * n
                        let oRow = f + (y > 0 ? y - 1 : 0) * n
                        let sRow = f + (y < side ? y + 1 : side) * n
                        let yScale = (y > 0 && y < side) ? inv2Dy : invDy
                        let outRow = sP + y * n
                        outRow[0] = SIMD2((row[1] - row[0]) * invDx, (oRow[0] - sRow[0]) * yScale)
                        for x in 1..<side {
                            outRow[x] = SIMD2((row[x + 1] - row[x - 1]) * inv2Dx, (oRow[x] - sRow[x]) * yScale)
                        }
                        outRow[side] = SIMD2((row[side] - row[side - 1]) * invDx, (oRow[side] - sRow[side]) * yScale)
                    }
                }
                sUsed = nn
            }
        }
        let slopes = computeSlopes(field)
        let minG2: Float = soft > 0 ? 0.004 : 1.418

        if !isNear {
            // Fast skip if no grid cell exceeds slope threshold
            var maxG2: Float = 0
            slopes.withUnsafeBufferPointer { sBuf in
                let sP = sBuf.baseAddress!
                for i in 0..<nn {
                    let g = sP[i], g2 = g.x * g.x + g.y * g.y
                    if g2 > maxG2 { maxG2 = g2 }
                }
            }
            guard maxG2 > minG2 else { return }

            let pCount = points.count
            points.withUnsafeMutableBufferPointer { pBuf in
                let p = pBuf.baseAddress!
                slopes.withUnsafeBufferPointer { sBuf in
                    let sP = sBuf.baseAddress!
                    for i in 0..<pCount {
                        let px = p[i].x, py = p[i].y
                        if px == 0 || px == 32767 || py == 0 || py == 32767 { continue }
                        let u = Float(px) * invStep, v = Float(py) * invStep
                        let xi = Int(u), yi = Int(v)
                        let x = xi < side ? xi : side - 1
                        let y = yi < side ? yi : side - 1
                        let fx = u - Float(x), fy = v - Float(y)
                        let row0 = sP + y * n + x
                        let row1 = row0 + n
                        let g0 = row0[0] + (row0[1] - row0[0]) * fx
                        let g1 = row1[0] + (row1[1] - row1[0]) * fx
                        let g = g0 + (g1 - g0) * fy
                        let g2 = g.x * g.x + g.y * g.y
                        if g2 <= minG2 { continue }
                        let up = 1.0 / (1.0 + g2).squareRoot()
                        let t = max(0, min(1, (0.643 - up) / 0.18))
                        let s = max(0, min(1, (0.998 - up) / 0.03))
                        let much = max(t * t * (3 - 2 * t), soft * s)
                        if much <= 0 { continue }
                        let old = SIMD2<Float>(Float(p[i].lean.x), Float(p[i].lean.y)) * (1.0 / 127.0)
                        var new = old * (1 - much) - g * (up * much)
                        let l2 = new.x * new.x + new.y * new.y
                        if l2 > 1 { new /= l2.squareRoot() }
                        p[i].lean = SIMD2(Int8((new.x * 127).rounded()), Int8((new.y * 127).rounded()))
                    }
                }
            }
        } else {
            let evenSlopes = computeSlopes(even)
            let pCount = points.count
            points.withUnsafeMutableBufferPointer { pBuf in
                let p = pBuf.baseAddress!
                slopes.withUnsafeBufferPointer { sBuf in
                    evenSlopes.withUnsafeBufferPointer { esBuf in
                        height.withUnsafeBufferPointer { hBuf in
                            let sP = sBuf.baseAddress!, esP = esBuf.baseAddress!, hP = hBuf.baseAddress!
                            for i in 0..<pCount {
                                let px = p[i].x, py = p[i].y
                                if px == 0 || px == 32767 || py == 0 || py == 32767 { continue }
                                let u = Float(px) * invStep, v = Float(py) * invStep
                                let xi = Int(u), yi = Int(v)
                                let x = xi < side ? xi : side - 1
                                let y = yi < side ? yi : side - 1
                                let fx = u - Float(x), fy = v - Float(y)
                                let cellOff = y * n + x
                                let row0 = sP + cellOff
                                let row1 = row0 + n
                                let g0 = row0[0] + (row0[1] - row0[0]) * fx
                                let g1 = row1[0] + (row1[1] - row1[0]) * fx
                                var g = g0 + (g1 - g0) * fy
                                let k = max(0, min(1, (10 - hP[cellOff]) * 0.2))
                                if k > 0 {
                                    let eRow0 = esP + cellOff
                                    let eRow1 = eRow0 + n
                                    let e0 = eRow0[0] + (eRow0[1] - eRow0[0]) * fx
                                    let e1 = eRow1[0] + (eRow1[1] - eRow1[0]) * fx
                                    g += (e0 + (e1 - e0) * fy - g) * k
                                    let upK = 1.0 / (1.0 + g.x * g.x + g.y * g.y).squareRoot()
                                    let oldK = SIMD2<Float>(Float(p[i].lean.x), Float(p[i].lean.y)) * (1.0 / 127.0)
                                    let newK = oldK * (1 - k) - g * (upK * k)
                                    p[i].lean = SIMD2(Int8((newK.x * 127).rounded()), Int8((newK.y * 127).rounded()))
                                }
                                let g2 = g.x * g.x + g.y * g.y
                                if g2 <= minG2 { continue }
                                let up = 1.0 / (1.0 + g2).squareRoot()
                                let t = max(0, min(1, (0.643 - up) / 0.18))
                                let s = max(0, min(1, (0.998 - up) / 0.03))
                                let much = max(t * t * (3 - 2 * t), soft * s)
                                if much <= 0 { continue }
                                let old = SIMD2<Float>(Float(p[i].lean.x), Float(p[i].lean.y)) * (1.0 / 127.0)
                                var new = old * (1 - much) - g * (up * much)
                                let l2 = new.x * new.x + new.y * new.y
                                if l2 > 1 { new /= l2.squareRoot() }
                                p[i].lean = SIMD2(Int8((new.x * 127).rounded()), Int8((new.y * 127).rounded()))
                            }
                        }
                    }
                }
            }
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
        if n <= Self.narrow {
            triangles = blob.read(3, as: UInt16.self) { src in
                [UInt32](unsafeUninitializedCapacity: src.count) { dst, used in
                    for i in 0..<src.count { dst[i] = UInt32(src[i]) }
                    used = src.count
                }
            }
        } else {
            triangles = blob.array(3, as: UInt32.self)
        }
        guard n == Int(head[2]), triangles.count == Int(head[3]), Int(parts[16].first) <= triangles.count else { return nil }
        for idx in triangles where idx >= n { return nil }
    }

    func blob() throws -> TileBlob {
        var w = TileBlob.Writer()
        w.add([low, range, Float(points.count), Float(triangles.count)])
        w.add(parts)
        w.add(points)
        if points.count <= Self.narrow {
            let tCount = triangles.count
            let shortTris = [UInt16](unsafeUninitializedCapacity: tCount) { dst, used in
                let d = dst.baseAddress!
                triangles.withUnsafeBufferPointer { src in
                    let s = src.baseAddress!
                    for i in 0..<tCount { d[i] = UInt16(truncatingIfNeeded: s[i]) }
                }
                used = tCount
            }
            w.add(shortTris)
        } else {
            w.add(triangles)
        }
        return try w.blob()
    }
}

/// A tile of the land in memory, mapped from the disk: its heights can be asked for, on the mesh itself.
nonisolated final class LandSheet: Sendable {
    let key: TileKey, blob: TileBlob, rect: MercatorRect
    let low: Float, range: Float, parts: [LandMesh.Part]
    let points: Int, corners: Int
    /// Whether an index is of 2 bytes.
    let short: Bool
    /// Which triangles touch which square of a grid over the tile: for square i those from `starts[i]` to `starts[i + 1]`.
    private let squares: Int, starts: [UInt32], touching: [UInt32]

    init?(_ key: TileKey, _ blob: TileBlob) {
        let head = blob.array(0, as: Float.self), parts = blob.array(1, as: LandMesh.Part.self)
        guard head.count == 4, parts.count == 17, head.allSatisfy(\.isFinite), (0...1e7).contains(head[2]), (0...1e8).contains(head[3]) else { return nil }
        let n = Int(head[2]), t = Int(head[3]), short = n <= LandMesh.narrow
        guard n > 2, t >= 3, blob.size(2) == n * MemoryLayout<LandMesh.Point>.stride, blob.size(3) == t * (short ? 2 : 4), parts.allSatisfy({ Int($0.first) + Int($0.count) <= t }) else { return nil }

        let surfCorners = Int(parts[16].first)
        let surface = surfCorners / 3
        let side = max(4, min(64, Int(Double(surface).squareRoot() / 3)))
        let cellCount = side * side
        var starts = [UInt32](repeating: 0, count: cellCount + 1)

        // Fused validation + grid bucket count (specialized for UInt16 vs UInt32, zero closures!)
        var isWhole = true
        blob.read(2, as: LandMesh.Point.self) { pBuf in
            guard let p = pBuf.baseAddress else { isWhole = false; return }
            starts.withUnsafeMutableBufferPointer { stBuf in
                let st = stBuf.baseAddress!
                if short {
                    blob.read(3, as: UInt16.self) { cBuf in
                        guard let c = cBuf.baseAddress else { isWhole = false; return }
                        for i in 0..<surface {
                            let o = i &* 3
                            let i0 = Int(c[o]), i1 = Int(c[o + 1]), i2 = Int(c[o + 2])
                            if i0 >= n || i1 >= n || i2 >= n { isWhole = false; return }
                            let a = p[i0], b = p[i1], d = p[i2]
                            if (a.x | a.y | b.x | b.y | d.x | d.y) >= 0x8000 { isWhole = false; return }
                            let x0 = (Int(min(a.x, min(b.x, d.x))) &* side) >> 15
                            let x1 = (Int(max(a.x, max(b.x, d.x))) &* side) >> 15
                            let y0 = (Int(min(a.y, min(b.y, d.y))) &* side) >> 15
                            let y1 = (Int(max(a.y, max(b.y, d.y))) &* side) >> 15
                            if x0 == x1 && y0 == y1 {
                                st[y0 &* side &+ x0 &+ 1] &+= 1
                            } else {
                                for y in y0...y1 {
                                    let row = y &* side &+ 1
                                    for x in x0...x1 { st[row &+ x] &+= 1 }
                                }
                            }
                        }
                        for i in surfCorners..<t { if Int(c[i]) >= n { isWhole = false; return } }
                    }
                } else {
                    blob.read(3, as: UInt32.self) { cBuf in
                        guard let c = cBuf.baseAddress else { isWhole = false; return }
                        for i in 0..<surface {
                            let o = i &* 3
                            let i0 = Int(c[o]), i1 = Int(c[o + 1]), i2 = Int(c[o + 2])
                            if i0 >= n || i1 >= n || i2 >= n { isWhole = false; return }
                            let a = p[i0], b = p[i1], d = p[i2]
                            if (a.x | a.y | b.x | b.y | d.x | d.y) >= 0x8000 { isWhole = false; return }
                            let x0 = (Int(min(a.x, min(b.x, d.x))) &* side) >> 15
                            let x1 = (Int(max(a.x, max(b.x, d.x))) &* side) >> 15
                            let y0 = (Int(min(a.y, min(b.y, d.y))) &* side) >> 15
                            let y1 = (Int(max(a.y, max(b.y, d.y))) &* side) >> 15
                            if x0 == x1 && y0 == y1 {
                                st[y0 &* side &+ x0 &+ 1] &+= 1
                            } else {
                                for y in y0...y1 {
                                    let row = y &* side &+ 1
                                    for x in x0...x1 { st[row &+ x] &+= 1 }
                                }
                            }
                        }
                        for i in surfCorners..<t { if Int(c[i]) >= n { isWhole = false; return } }
                    }
                }
            }
        }
        guard isWhole else { return nil }

        for i in 0..<cellCount { starts[i + 1] &+= starts[i] }
        var at = starts
        let totalTouch = Int(starts[cellCount])
        let touching = [UInt32](unsafeUninitializedCapacity: totalTouch) { dstBuf, dstUsed in
            let dst = dstBuf.baseAddress!
            at.withUnsafeMutableBufferPointer { atBuf in
                let atP = atBuf.baseAddress!
                blob.read(2, as: LandMesh.Point.self) { pBuf in
                    let p = pBuf.baseAddress!
                    if short {
                        blob.read(3, as: UInt16.self) { cBuf in
                            let c = cBuf.baseAddress!
                            for i in 0..<surface {
                                let o = i &* 3
                                let a = p[Int(c[o])], b = p[Int(c[o + 1])], d = p[Int(c[o + 2])]
                                let x0 = (Int(min(a.x, min(b.x, d.x))) &* side) >> 15
                                let x1 = (Int(max(a.x, max(b.x, d.x))) &* side) >> 15
                                let y0 = (Int(min(a.y, min(b.y, d.y))) &* side) >> 15
                                let y1 = (Int(max(a.y, max(b.y, d.y))) &* side) >> 15
                                let ti = UInt32(i)
                                if x0 == x1 && y0 == y1 {
                                    let s = y0 &* side &+ x0
                                    let pos = Int(atP[s]); atP[s] = UInt32(pos &+ 1); dst[pos] = ti
                                } else {
                                    for y in y0...y1 {
                                        let row = y &* side
                                        for x in x0...x1 {
                                            let s = row &+ x
                                            let pos = Int(atP[s]); atP[s] = UInt32(pos &+ 1); dst[pos] = ti
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        blob.read(3, as: UInt32.self) { cBuf in
                            let c = cBuf.baseAddress!
                            for i in 0..<surface {
                                let o = i &* 3
                                let a = p[Int(c[o])], b = p[Int(c[o + 1])], d = p[Int(c[o + 2])]
                                let x0 = (Int(min(a.x, min(b.x, d.x))) &* side) >> 15
                                let x1 = (Int(max(a.x, max(b.x, d.x))) &* side) >> 15
                                let y0 = (Int(min(a.y, min(b.y, d.y))) &* side) >> 15
                                let y1 = (Int(max(a.y, max(b.y, d.y))) &* side) >> 15
                                let ti = UInt32(i)
                                if x0 == x1 && y0 == y1 {
                                    let s = y0 &* side &+ x0
                                    let pos = Int(atP[s]); atP[s] = UInt32(pos &+ 1); dst[pos] = ti
                                } else {
                                    for y in y0...y1 {
                                        let row = y &* side
                                        for x in x0...x1 {
                                            let s = row &+ x
                                            let pos = Int(atP[s]); atP[s] = UInt32(pos &+ 1); dst[pos] = ti
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            dstUsed = totalTouch
        }

        (self.key, self.blob, rect, low, range, self.parts, points, corners, self.short) = (key, blob, LandGrid.rect(key), head[0], head[1], parts, n, t, short)
        (squares, self.starts, self.touching) = (side, starts, touching)
    }

    /// Bytes of its own, beside the file's: the grid's.
    var bytes: Int { (starts.count + touching.count) * 4 }

    struct Spot { var height: Float, lean: SIMD2<Float> }

    /// Raw pointer context so callers like `TreeStand` and `LandSheet.write` bind buffers once across thousands of queries.
    struct Sampler {
        let p: UnsafePointer<LandMesh.Point>
        let small: UnsafePointer<UInt16>?
        let big: UnsafePointer<UInt32>?
        let starts: UnsafePointer<UInt32>
        let touching: UnsafePointer<UInt32>
        let squares: Int
        let low: Float
        let hScale: Float
        let rect: MercatorRect
        let invW: Double
        let invH: Double
        var lastTri: Int = -1

        @inline(__always) mutating func spot(_ x: Double, _ y: Double) -> Spot? {
            let cx = x < 0 ? 0.0 : (x > 1 ? 1.0 : x)
            let cy = y < 0 ? 0.0 : (y > 1 ? 1.0 : y)
            let px = Float(cx) * 32767, py = Float(cy) * 32767

            // Spatial coherence fast path: test last matched triangle first, division-free!
            if lastTri >= 0 {
                let t = lastTri &* 3
                let a1: LandMesh.Point, b1: LandMesh.Point, c1: LandMesh.Point
                if let small { a1 = p[Int(small[t])]; b1 = p[Int(small[t + 1])]; c1 = p[Int(small[t + 2])] }
                else { a1 = p[Int(big![t])]; b1 = p[Int(big![t + 1])]; c1 = p[Int(big![t + 2])] }
                let xc = Float(c1.x), yc = Float(c1.y)
                let xa = Float(a1.x) - xc, ya = Float(a1.y) - yc
                let xb = Float(b1.x) - xc, yb = Float(b1.y) - yc
                let area = yb * xa - xb * ya
                let dx = px - xc, dy = py - yc
                let uNum = yb * dx - xb * dy
                let vNum = xa * dy - ya * dx
                let hit = area > 0 ? (uNum >= 0 && vNum >= 0 && uNum + vNum <= area) : (area < 0 && uNum <= 0 && vNum <= 0 && uNum + vNum >= area)
                if hit {
                    let invA = 1.0 / area
                    let u = uNum * invA, v = vNum * invA, w = 1 - u - v
                    let h = u * Float(a1.h) + v * Float(b1.h) + w * Float(c1.h)
                    let east = u * Float(a1.lean.x) + v * Float(b1.lean.x) + w * Float(c1.lean.x)
                    let up = u * Float(a1.lean.y) + v * Float(b1.lean.y) + w * Float(c1.lean.y)
                    return Spot(height: low + h * hScale, lean: SIMD2(east * (1.0 / 127.0), up * (1.0 / 127.0)))
                }
            }

            var column = (Int(px) &* squares) >> 15
            var row = (Int(py) &* squares) >> 15
            if column >= squares { column = squares - 1 }
            if row >= squares { row = squares - 1 }
            let s = row &* squares &+ column
            let start = Int(starts[s]), end = Int(starts[s + 1])

            // Fast division-free interior search (succeeds on 99.9% of queries without a single float divide until hit!)
            var i = start
            while i < end {
                let tri = Int(touching[i])
                i += 1
                let t = tri &* 3
                let a1: LandMesh.Point, b1: LandMesh.Point, c1: LandMesh.Point
                if let small { a1 = p[Int(small[t])]; b1 = p[Int(small[t + 1])]; c1 = p[Int(small[t + 2])] }
                else { a1 = p[Int(big![t])]; b1 = p[Int(big![t + 1])]; c1 = p[Int(big![t + 2])] }
                let xc = Float(c1.x), yc = Float(c1.y)
                let xa = Float(a1.x) - xc, ya = Float(a1.y) - yc
                let xb = Float(b1.x) - xc, yb = Float(b1.y) - yc
                let area = yb * xa - xb * ya
                let dx = px - xc, dy = py - yc
                let uNum = yb * dx - xb * dy
                let vNum = xa * dy - ya * dx
                let hit = area > 0 ? (uNum >= 0 && vNum >= 0 && uNum + vNum <= area) : (area < 0 && uNum <= 0 && vNum <= 0 && uNum + vNum >= area)
                if hit {
                    lastTri = tri
                    let invA = 1.0 / area
                    let u = uNum * invA, v = vNum * invA, w = 1 - u - v
                    let h = u * Float(a1.h) + v * Float(b1.h) + w * Float(c1.h)
                    let east = u * Float(a1.lean.x) + v * Float(b1.lean.x) + w * Float(c1.lean.x)
                    let up = u * Float(a1.lean.y) + v * Float(b1.lean.y) + w * Float(c1.lean.y)
                    return Spot(height: low + h * hScale, lean: SIMD2(east * (1.0 / 127.0), up * (1.0 / 127.0)))
                }
            }

            // Rare boundary fallback: pick triangle with largest min barycentric coord > -1
            var nearest: Float = -1
            var ba = p.pointee, bb = ba, bc = ba
            var ku: Float = 0, kv: Float = 0
            i = start
            while i < end {
                let tri = Int(touching[i])
                i += 1
                let t = tri &* 3
                let a1: LandMesh.Point, b1: LandMesh.Point, c1: LandMesh.Point
                if let small { a1 = p[Int(small[t])]; b1 = p[Int(small[t + 1])]; c1 = p[Int(small[t + 2])] }
                else { a1 = p[Int(big![t])]; b1 = p[Int(big![t + 1])]; c1 = p[Int(big![t + 2])] }
                let xc = Float(c1.x), yc = Float(c1.y)
                let xa = Float(a1.x) - xc, ya = Float(a1.y) - yc
                let xb = Float(b1.x) - xc, yb = Float(b1.y) - yc
                let area = yb * xa - xb * ya
                if area == 0 { continue }
                let invA = 1.0 / area
                let dx = px - xc, dy = py - yc
                let u = (yb * dx - xb * dy) * invA
                let v = (xa * dy - ya * dx) * invA
                let w = 1 - u - v
                var inside = u
                if v < inside { inside = v }
                if w < inside { inside = w }
                if inside > nearest {
                    nearest = inside
                    ba = a1; bb = b1; bc = c1; ku = u; kv = v
                }
            }
            guard nearest > -1 else { return nil }
            let kw = 1 - ku - kv
            let h = ku * Float(ba.h) + kv * Float(bb.h) + kw * Float(bc.h)
            let east = ku * Float(ba.lean.x) + kv * Float(bb.lean.x) + kw * Float(bc.lean.x)
            let up = ku * Float(ba.lean.y) + kv * Float(bb.lean.y) + kw * Float(bc.lean.y)
            return Spot(height: low + h * hScale, lean: SIMD2(east * (1.0 / 127.0), up * (1.0 / 127.0)))
        }

        @inline(__always) mutating func spot(mercator x: Double, _ y: Double) -> Spot? {
            spot((x - rect.west) * invW, (y - rect.north) * invH)
        }
    }

    func withSampler<R>(_ body: (inout Sampler) -> R) -> R? {
        blob.read(2, as: LandMesh.Point.self) { pBuf in
            guard let p = pBuf.baseAddress else { return nil }
            return starts.withUnsafeBufferPointer { stBuf in
                guard let st = stBuf.baseAddress else { return nil }
                return touching.withUnsafeBufferPointer { toBuf in
                    guard let to = toBuf.baseAddress else { return nil }
                    if short {
                        return blob.read(3, as: UInt16.self) { cBuf in
                            guard let c = cBuf.baseAddress else { return nil }
                            var s = Sampler(p: p, small: c, big: nil, starts: st, touching: to, squares: squares, low: low, hScale: range / 65535, rect: rect, invW: 1.0 / rect.width, invH: 1.0 / rect.height)
                            return body(&s)
                        }
                    } else {
                        return blob.read(3, as: UInt32.self) { cBuf in
                            guard let c = cBuf.baseAddress else { return nil }
                            var s = Sampler(p: p, small: nil, big: c, starts: st, touching: to, squares: squares, low: low, hScale: range / 65535, rect: rect, invW: 1.0 / rect.width, invH: 1.0 / rect.height)
                            return body(&s)
                        }
                    }
                }
            }
        }
    }

    /// The land at a point of the tile, 0…1 from the west and from the north (beyond that its nearest edge).
    func spot(_ x: Double, _ y: Double) -> Spot? {
        withSampler { $0.spot(x, y) } ?? nil
    }

    /// A point of Mercator's square on this tile.
    func spot(mercator x: Double, _ y: Double) -> Spot? {
        spot((x - rect.west) / rect.width, (y - rect.north) / rect.height)
    }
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
            blob.read(2, as: LandMesh.Point.self) { pBuf in
                guard let p = pBuf.baseAddress else { return }
                for i in 0..<points {
                    let q = p[i]
                    out[i] = LandVertex(x: q.x, y: q.y, h: q.h, lean: q.lean, step: 0, leanAbove: q.lean)
                }
            }
            return Steps()
        }
        return above.withSampler { sampler in
            var steps = Steps()
            let sampleCap = points / 4 + 1
            var all = [Float](unsafeUninitializedCapacity: sampleCap) { _, n in n = 0 }
            let ax = rect.width / 32767 / above.rect.width
            let bx = (rect.west - above.rect.west) / above.rect.width
            let ay = rect.height / 32767 / above.rect.height
            let by = (rect.north - above.rect.north) / above.rect.height
            let toMetres = range / 65535
            blob.read(2, as: LandMesh.Point.self) { pBuf in
                guard let p = pBuf.baseAddress else { return }
                for i in 0..<points {
                    let q = p[i], x = q.x & 0x7fff
                    var v = LandVertex(x: q.x, y: q.y, h: q.h, lean: q.lean, step: 0, leanAbove: q.lean)
                    if let s = sampler.spot(bx + Double(x) * ax, by + Double(q.y) * ay) {
                        let step = s.height - (low + Float(q.h) * toMetres)
                        let away = step < 0 ? -step : step
                        v.step = Float16(step)
                        v.leanAbove = SIMD2(Int8((s.lean.x * 127).rounded()), Int8((s.lean.y * 127).rounded()))
                        if away > steps.most { steps.most = away }
                        if x == 0 || x == 32767 || q.y == 0 || q.y == 32767, away > steps.edge { steps.edge = away }
                        if i & 3 == 0 { all.append(away) }
                    }
                    out[i] = v
                }
            }
            steps.usual = all.isEmpty ? 0 : Self.nthElement(&all, all.count * 19 / 20)
            return steps
        } ?? Steps()
    }

    /// O(N) quickselect to find the k-th smallest element without sorting the entire array.
    private static func nthElement(_ a: inout [Float], _ k: Int) -> Float {
        var lo = 0, hi = a.count - 1
        a.withUnsafeMutableBufferPointer { buf in
            let p = buf.baseAddress!
            while lo < hi {
                let mid = (lo + hi) >> 1
                if p[mid] < p[lo] { let t = p[mid]; p[mid] = p[lo]; p[lo] = t }
                if p[hi] < p[lo] { let t = p[hi]; p[hi] = p[lo]; p[lo] = t }
                if p[mid] < p[hi] { let t = p[mid]; p[mid] = p[hi]; p[hi] = t }
                let pivot = p[hi]
                var i = lo
                for j in lo..<hi {
                    if p[j] <= pivot {
                        let t = p[i]; p[i] = p[j]; p[j] = t
                        i += 1
                    }
                }
                let t = p[i]; p[i] = p[hi]; p[hi] = t
                if k == i { return }
                if k < i { hi = i - 1 } else { lo = i + 1 }
            }
        }
        return a[k]
    }
}
