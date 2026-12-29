import Foundation
import simd

/// How high the roofs of a cell are, on a grid of half a metre: what tells which walls nobody can see, those between two houses side by side and
/// those inside one. They end exactly in the roofs and the fronts, and would draw a dotted line through both. Lengths in metres.
nonisolated struct BuildingRoofs {
    private let fromX: Double, fromY: Double, step: Double, invStep: Double
    private let wide: Int, deep: Int
    private var tops: [Float]

    /// At most one hundred million rasterized grid-cell checks per tile.
    static let maxRasterWork = 100_000_000

    /// Zero-copy initializer directly from `BuildingMesh`'s vertex and corner arrays.
    init(xyz: UnsafeBufferPointer<SIMD3<Double>>, corners: UnsafeBufferPointer<Int32>) throws {
        let cornerCount = corners.count
        let xyzCount = xyz.count
        var lowX = Double.infinity, lowY = Double.infinity, highX = -Double.infinity, highY = -Double.infinity
        if let xp = xyz.baseAddress, let cp = corners.baseAddress {
            for i in 0 ..< cornerCount {
                let idx = Int(cp[i])
                guard idx >= 0 && idx < xyzCount else { continue }
                let p = xp[idx]
                if p.x < lowX { lowX = p.x }
                if p.x > highX { highX = p.x }
                if p.y < lowY { lowY = p.y }
                if p.y > highY { highY = p.y }
            }
        }
        let hasValid = cornerCount >= 3 && lowX.isFinite && lowY.isFinite && highX.isFinite && highY.isFinite
        let rawSizeX = hasValid ? highX - lowX : 0.0
        let rawSizeY = hasValid ? highY - lowY : 0.0
        let validSizes = hasValid && rawSizeX.isFinite && rawSizeY.isFinite && rawSizeX >= 0 && rawSizeY >= 0
        let sizeX = validSizes ? rawSizeX : 0.0
        let sizeY = validSizes ? rawSizeY : 0.0
        fromX = validSizes ? lowX : 0.0
        fromY = validSizes ? lowY : 0.0
        step = max(0.5, max(sizeX, sizeY) / 1000)
        invStep = 1.0 / step
        let wD = sizeX / step, dD = sizeY / step
        wide = (wD.isFinite && wD >= 0 && wD <= 2000) ? Int(wD) + 1 : 1
        deep = (dD.isFinite && dD >= 0 && dD <= 2000) ? Int(dD) + 1 : 1
        tops = [Float](repeating: -.infinity, count: wide * deep)
        guard validSizes, let xp = xyz.baseAddress, let cp = corners.baseAddress else { return }
        let fx = fromX, fy = fromY, inv = invStep, w = wide, dH = deep
        var rasterWork = 0
        try tops.withUnsafeMutableBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            var i = 0
            while i + 2 < cornerCount {
                let i0 = Int(cp[i]), i1 = Int(cp[i + 1]), i2 = Int(cp[i + 2])
                if i0 >= 0 && i0 < xyzCount && i1 >= 0 && i1 < xyzCount && i2 >= 0 && i2 < xyzCount {
                    try Self.rasterize(
                        xp[i0],
                        xp[i1],
                        xp[i2],
                        fromX: fx,
                        fromY: fy,
                        invStep: inv,
                        wide: w,
                        deep: dH,
                        into: ptr,
                        work: &rasterWork
                    )
                }
                i += 3
            }
        }
    }

    @inline(__always)
    private static func rasterize(
        _ p0: SIMD3<Double>, _ p1: SIMD3<Double>, _ p2: SIMD3<Double>,
        fromX: Double, fromY: Double, invStep: Double, wide: Int, deep: Int,
        into ptr: UnsafeMutablePointer<Float>, work: inout Int
    ) throws {
        let e1 = p1 - p0, e2 = p2 - p0
        let n = simd_cross(e1, e2)
        let nz = abs(n.z)
        // nz > 0.25 * |n| <=> nz^2 > 0.0625 * (nx^2 + ny^2 + nz^2) <=> 15 * nz^2 > nx^2 + ny^2
        guard nz > 1e-9, 15.0 * (n.z * n.z) > (n.x * n.x + n.y * n.y) else { return }

        let ax = (p0.x - fromX) * invStep, ay = (p0.y - fromY) * invStep, az = p0.z
        let bx = (p1.x - fromX) * invStep, by = (p1.y - fromY) * invStep, bz = p1.z
        let cx = (p2.x - fromX) * invStep, cy = (p2.y - fromY) * invStep, cz = p2.z
        guard ax.isFinite && ay.isFinite && az.isFinite && bx.isFinite && by.isFinite && bz.isFinite && cx
            .isFinite && cy.isFinite && cz.isFinite else { return }

        let bax = bx - ax, bay = by - ay
        let cax = cx - ax, cay = cy - ay
        let det = bax * cay - bay * cax
        guard det != 0 && det.isFinite else { return }

        let minX = min(ax, min(bx, cx)), maxX = max(ax, max(bx, cx))
        let minY = min(ay, min(by, cy)), maxY = max(ay, max(by, cy))
        guard minX < Double(wide) && maxX >= 0 && minY < Double(deep) && maxY >= 0 else { return }
        let x0 = minX <= 0 ? 0 : Int(minX), x1 = maxX >= Double(wide - 1) ? wide - 1 : Int(maxX)
        let y0 = minY <= 0 ? 0 : Int(minY), y1 = maxY >= Double(deep - 1) ? deep - 1 : Int(maxY)
        guard x0 <= x1, y0 <= y1 else { return }
        let (triCells, mulOver) = (y1 - y0 + 1).multipliedReportingOverflow(by: x1 - x0 + 1)
        let (nextWork, addOver) = work.addingReportingOverflow(triCells)
        guard !mulOver, !addOver, nextWork <= Self.maxRasterWork else { throw BuildingFile.Failure.damaged }
        work = nextWork

        let invDet = 1.0 / det
        guard invDet.isFinite else { return }
        let duDx = cay * invDet, duDy = -cax * invDet
        let dvDx = -bay * invDet, dvDy = bax * invDet
        let dzB = bz - az, dzC = cz - az

        let startX = Double(x0) + 0.5 - ax
        let startY = Double(y0) + 0.5 - ay
        var uRow = startX * duDx + startY * duDy
        var vRow = startX * dvDx + startY * dvDy

        let span = x1 - x0
        if span <= 4 {
            for y in y0 ... y1 {
                let rowPtr = ptr + y * wide
                var u = uRow
                var v = vRow
                for x in x0 ... x1 {
                    if u >= 0 && v >= 0 && u + v <= 1 {
                        let z = Float(az + u * dzB + v * dzC)
                        if z > rowPtr[x] { rowPtr[x] = z }
                    }
                    u += duDx
                    v += dvDx
                }
                uRow += duDy
                vRow += dvDy
            }
            return
        }

        let dwDx = -duDx - dvDx
        let invDuDx = duDx != 0 ? 1.0 / duDx : 0
        let invDvDx = dvDx != 0 ? 1.0 / dvDx : 0
        let invDwDx = dwDx != 0 ? 1.0 / dwDx : 0
        let dzDx = duDx * dzB + dvDx * dzC

        for y in y0 ... y1 {
            let wRow = 1.0 - uRow - vRow
            var k0 = 0
            var k1 = span

            // Clip [k0, k1] against u >= 0, v >= 0, w >= 0 with a 1-pixel safety margin.
            if duDx > 0 {
                let raw = -uRow * invDuDx
                if raw > Double(k1) + 1.0 { uRow += duDy; vRow += dvDy; continue }
                if raw > Double(k0) + 1.0 { let c = Int(raw) - 1; if c > k0 { k0 = c } }
            } else if duDx < 0 {
                let raw = -uRow * invDuDx
                if raw < Double(k0) - 1.0 { uRow += duDy; vRow += dvDy; continue }
                if raw < Double(k1) - 1.0 {
                    let c = raw >= 0 ? Int(raw) + 2 : 1
                    if c < k1 { k1 = c }
                }
            } else if uRow < 0 {
                uRow += duDy; vRow += dvDy; continue
            }

            if dvDx > 0 {
                let raw = -vRow * invDvDx
                if raw > Double(k1) + 1.0 { uRow += duDy; vRow += dvDy; continue }
                if raw > Double(k0) + 1.0 { let c = Int(raw) - 1; if c > k0 { k0 = c } }
            } else if dvDx < 0 {
                let raw = -vRow * invDvDx
                if raw < Double(k0) - 1.0 { uRow += duDy; vRow += dvDy; continue }
                if raw < Double(k1) - 1.0 {
                    let c = raw >= 0 ? Int(raw) + 2 : 1
                    if c < k1 { k1 = c }
                }
            } else if vRow < 0 {
                uRow += duDy; vRow += dvDy; continue
            }

            if dwDx > 0 {
                let raw = -wRow * invDwDx
                if raw > Double(k1) + 1.0 { uRow += duDy; vRow += dvDy; continue }
                if raw > Double(k0) + 1.0 { let c = Int(raw) - 1; if c > k0 { k0 = c } }
            } else if dwDx < 0 {
                let raw = -wRow * invDwDx
                if raw < Double(k0) - 1.0 { uRow += duDy; vRow += dvDy; continue }
                if raw < Double(k1) - 1.0 {
                    let c = raw >= 0 ? Int(raw) + 2 : 1
                    if c < k1 { k1 = c }
                }
            } else if wRow < 0 {
                uRow += duDy; vRow += dvDy; continue
            }

            // Trim boundary pixels against u>=0, v>=0, u+v<=1 (stepwise sums can differ by 1 ULP on borderline cells).
            var uL = uRow + Double(k0) * duDx
            var vL = vRow + Double(k0) * dvDx
            while k0 <= k1 && !(uL >= 0 && vL >= 0 && uL + vL <= 1) {
                k0 &+= 1
                uL += duDx
                vL += dvDx
            }
            if k0 <= k1 {
                var uR = uRow + Double(k1) * duDx
                var vR = vRow + Double(k1) * dvDx
                while k1 >= k0 && !(uR >= 0 && vR >= 0 && uR + vR <= 1) {
                    k1 &-= 1
                    uR -= duDx
                    vR -= dvDx
                }
                if k0 <= k1 {
                    let rowPtr = ptr + y * wide
                    var z = az + uL * dzB + vL * dzC
                    var x = x0 &+ k0
                    let xEnd = x0 &+ k1
                    while x <= xEnd {
                        let zf = Float(z)
                        if zf > rowPtr[x] { rowPtr[x] = zf }
                        z += dzDx
                        x &+= 1
                    }
                }
            }

            uRow += duDy
            vRow += dvDy
        }
    }

    @inline(__always)
    func top(_ p: SIMD2<Double>) -> Double {
        let qx = (p.x - fromX) * invStep, qy = (p.y - fromY) * invStep
        guard qx >= 0, qy >= 0, qx < Double(wide), qy < Double(deep) else { return -.infinity }
        return Double(tops[Int(qy) * wide + Int(qx)])
    }

    @inline(__always)
    private static func sampleGrid(_ gx: Double, _ gy: Double, _ wide: Int, _ deep: Int,
                                   _ ptr: UnsafePointer<Float>) -> Double
    {
        guard gx >= 0, gy >= 0, gx < Double(wide), gy < Double(deep) else { return -.infinity }
        return Double(ptr[Int(gy) &* wide &+ Int(gx)])
    }

    enum Sight { case open, partly, hidden }

    /// Whether a wall can be seen: `hidden` when it is indoors on both sides all over, `partly` when some of it is.
    @inline(__always)
    func sight(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Sight {
        tops.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return .open }
            return sightUnchecked(a, b, c, ptr)
        }
    }

    /// Batch helper for `BuildingMesh`: binds `tops` pointer once across an entire building.
    func withPointer<R>(_ body: (UnsafePointer<Float>) throws -> R) rethrows -> R {
        try tops.withUnsafeBufferPointer { try body($0.baseAddress!) }
    }

    @inline(__always)
    private static func coveredAtGrid(
        _ gx: Double, _ gy: Double, _ zNeed: Double,
        _ o07x: Double, _ o07y: Double,
        _ o20x: Double, _ o20y: Double,
        _ o35x: Double, _ o35y: Double,
        _ w: Int, _ dH: Int,
        _ margin35: Double, _ maxGx35: Double, _ maxGy35: Double,
        _ ptr: UnsafePointer<Float>
    ) -> Bool {
        if gx >= margin35 && gx < maxGx35 && gy >= margin35 && gy < maxGy35 {
            if Double(ptr[Int(gy + o07y) &* w &+ Int(gx + o07x)]) <= zNeed { return false }
            if Double(ptr[Int(gy - o07y) &* w &+ Int(gx - o07x)]) <= zNeed { return false }
            if Double(ptr[Int(gy + o20y) &* w &+ Int(gx + o20x)]) <= zNeed { return false }
            if Double(ptr[Int(gy - o20y) &* w &+ Int(gx - o20x)]) <= zNeed { return false }
            if Double(ptr[Int(gy + o35y) &* w &+ Int(gx + o35x)]) <= zNeed { return false }
            if Double(ptr[Int(gy - o35y) &* w &+ Int(gx - o35x)]) <= zNeed { return false }
            return true
        }
        if sampleGrid(gx + o07x, gy + o07y, w, dH, ptr) <= zNeed { return false }
        if sampleGrid(gx - o07x, gy - o07y, w, dH, ptr) <= zNeed { return false }
        if sampleGrid(gx + o20x, gy + o20y, w, dH, ptr) <= zNeed { return false }
        if sampleGrid(gx - o20x, gy - o20y, w, dH, ptr) <= zNeed { return false }
        if sampleGrid(gx + o35x, gy + o35y, w, dH, ptr) <= zNeed { return false }
        if sampleGrid(gx - o35x, gy - o35y, w, dH, ptr) <= zNeed { return false }
        return true
    }

    @inline(__always)
    func sightUnchecked(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>,
                        _ ptr: UnsafePointer<Float>) -> Sight
    {
        guard a.x.isFinite && a.y.isFinite && a.z.isFinite && b.x.isFinite && b.y.isFinite && b.z.isFinite && c.x
            .isFinite && c.y.isFinite && c.z.isFinite else { return .open }
        let n = simd_cross(b - a, c - a)
        let l2 = n.x * n.x + n.y * n.y
        guard l2 > 1e-18 && l2.isFinite else { return .open }
        let nz = abs(n.z)
        guard nz * nz < 0.0625 * l2 else { return .open }
        let invL = 1.0 / l2.squareRoot()
        let ox = n.x * invL, oy = n.y * invL

        let fx = fromX, fy = fromY, inv = invStep, w = wide, dH = deep
        var o07x = ox * (0.7 * inv), o07y = oy * (0.7 * inv)
        var o20x = ox * (2.0 * inv), o20y = oy * (2.0 * inv)
        var o35x = ox * (3.5 * inv), o35y = oy * (3.5 * inv)
        let margin35 = 3.5 * inv + 0.01
        let maxGx35 = Double(w) - margin35
        let maxGy35 = Double(dH) - margin35

        // Lazily computed only when a center probe passes (interior walls, ~15-25% of walls).
        var narrowState: Int8 = -1 // -1: unknown, 0: wide, 1: narrow
        var a2x = 0.0, a2y = 0.0

        let mid = (a + b + c) / 3
        var anyIn = false, anyOut = false

        // Probe mid first; if the negative side fails while the positive side passed, flip offsets
        // (symmetric test) so exterior walls reject p1/p2/p3 on the very first lookup!
        let midGx = (mid.x - fx) * inv, midGy = (mid.y - fy) * inv, midZ = mid.z + 0.05
        if Self.sampleGrid(midGx + o07x, midGy + o07y, w, dH, ptr) <= midZ {
            anyOut = true
        } else if Self.sampleGrid(midGx - o07x, midGy - o07y, w, dH, ptr) <= midZ {
            o07x = -o07x; o07y = -o07y
            o20x = -o20x; o20y = -o20y
            o35x = -o35x; o35y = -o35y
            anyOut = true
        } else {
            var inside = Self.coveredAtGrid(
                midGx,
                midGy,
                midZ,
                o07x,
                o07y,
                o20x,
                o20y,
                o35x,
                o35y,
                w,
                dH,
                margin35,
                maxGx35,
                maxGy35,
                ptr
            )
            if inside {
                let ax = -oy, ay = ox
                let r0 = a.x * ax + a.y * ay, r1 = b.x * ax + b.y * ay, r2 = c.x * ax + c.y * ay
                if (max(r0, max(r1, r2)) - min(r0, min(r1, r2))) < 3.0 {
                    narrowState = 1
                    a2x = ax * (2.0 * inv); a2y = ay * (2.0 * inv)
                    inside = Self.coveredAtGrid(
                        midGx - a2x,
                        midGy - a2y,
                        midZ,
                        o07x,
                        o07y,
                        o20x,
                        o20y,
                        o35x,
                        o35y,
                        w,
                        dH,
                        margin35,
                        maxGx35,
                        maxGy35,
                        ptr
                    )
                        && Self.coveredAtGrid(
                            midGx + a2x,
                            midGy + a2y,
                            midZ,
                            o07x,
                            o07y,
                            o20x,
                            o20y,
                            o35x,
                            o35y,
                            w,
                            dH,
                            margin35,
                            maxGx35,
                            maxGy35,
                            ptr
                        )
                } else {
                    narrowState = 0
                }
            }
            if inside { anyIn = true } else { anyOut = true }
        }

        for k in 0 ..< 3 {
            let corner = k == 0 ? a : (k == 1 ? b : c)
            let p = corner + (mid - corner) * 0.15
            let gx = (p.x - fx) * inv, gy = (p.y - fy) * inv, zNeed = p.z + 0.05
            var inside = Self.coveredAtGrid(
                gx,
                gy,
                zNeed,
                o07x,
                o07y,
                o20x,
                o20y,
                o35x,
                o35y,
                w,
                dH,
                margin35,
                maxGx35,
                maxGy35,
                ptr
            )
            if inside {
                if narrowState < 0 {
                    let ax = -oy, ay = ox
                    let r0 = a.x * ax + a.y * ay, r1 = b.x * ax + b.y * ay, r2 = c.x * ax + c.y * ay
                    if (max(r0, max(r1, r2)) - min(r0, min(r1, r2))) < 3.0 {
                        narrowState = 1
                        a2x = ax * (2.0 * inv); a2y = ay * (2.0 * inv)
                    } else {
                        narrowState = 0
                    }
                }
                if narrowState == 1 {
                    inside = Self.coveredAtGrid(
                        gx - a2x,
                        gy - a2y,
                        zNeed,
                        o07x,
                        o07y,
                        o20x,
                        o20y,
                        o35x,
                        o35y,
                        w,
                        dH,
                        margin35,
                        maxGx35,
                        maxGy35,
                        ptr
                    )
                        && Self.coveredAtGrid(
                            gx + a2x,
                            gy + a2y,
                            zNeed,
                            o07x,
                            o07y,
                            o20x,
                            o20y,
                            o35x,
                            o35y,
                            w,
                            dH,
                            margin35,
                            maxGx35,
                            maxGy35,
                            ptr
                        )
                }
            }
            if inside { anyIn = true } else { anyOut = true }
            if anyIn && anyOut { return .partly }
        }
        return anyIn ? .hidden : .open
    }
}
