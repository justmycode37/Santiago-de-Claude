import Foundation
import simd

/// How high the roofs of a cell are, on a grid of half a metre: what tells which walls nobody can see, those between two houses side by side and
/// those inside one. They end exactly in the roofs and the fronts, and would draw a dotted line through both. Lengths in metres.
nonisolated struct BuildingRoofs {
    private let fromX: Double, fromY: Double, step: Double, invStep: Double
    private let wide: Int, deep: Int
    private var tops: [Float]

    init(_ triangles: some Collection<(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)>) {
        var lowX = Double.infinity, lowY = Double.infinity, highX = -Double.infinity, highY = -Double.infinity
        for t in triangles {
            let p0 = t.0, p1 = t.1, p2 = t.2
            lowX = min(lowX, min(p0.x, min(p1.x, p2.x)))
            lowY = min(lowY, min(p0.y, min(p1.y, p2.y)))
            highX = max(highX, max(p0.x, max(p1.x, p2.x)))
            highY = max(highY, max(p0.y, max(p1.y, p2.y)))
        }
        let isEmpty = triangles.isEmpty
        let sizeX = isEmpty ? 0.0 : highX - lowX
        let sizeY = isEmpty ? 0.0 : highY - lowY
        fromX = isEmpty ? 0.0 : lowX
        fromY = isEmpty ? 0.0 : lowY
        step = max(0.5, max(sizeX, sizeY) / 1000)
        invStep = 1.0 / step
        wide = Int(sizeX / step) + 1
        deep = Int(sizeY / step) + 1
        tops = [Float](repeating: -.infinity, count: wide * deep)
        let fx = fromX, fy = fromY, inv = invStep, w = wide, dH = deep
        tops.withUnsafeMutableBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            for t in triangles {
                Self.rasterize(t.0, t.1, t.2, fromX: fx, fromY: fy, invStep: inv, wide: w, deep: dH, into: ptr)
            }
        }
    }

    /// Zero-copy initializer directly from `BuildingMesh`'s vertex and corner arrays.
    init(xyz: UnsafeBufferPointer<SIMD3<Double>>, corners: UnsafeBufferPointer<Int32>) {
        let cornerCount = corners.count
        var lowX = Double.infinity, lowY = Double.infinity, highX = -Double.infinity, highY = -Double.infinity
        if let xp = xyz.baseAddress, let cp = corners.baseAddress {
            for i in 0..<cornerCount {
                let p = xp[Int(cp[i])]
                if p.x < lowX { lowX = p.x }
                if p.x > highX { highX = p.x }
                if p.y < lowY { lowY = p.y }
                if p.y > highY { highY = p.y }
            }
        }
        let isEmpty = cornerCount < 3
        let sizeX = isEmpty ? 0.0 : highX - lowX
        let sizeY = isEmpty ? 0.0 : highY - lowY
        fromX = isEmpty ? 0.0 : lowX
        fromY = isEmpty ? 0.0 : lowY
        step = max(0.5, max(sizeX, sizeY) / 1000)
        invStep = 1.0 / step
        wide = Int(sizeX / step) + 1
        deep = Int(sizeY / step) + 1
        tops = [Float](repeating: -.infinity, count: wide * deep)
        guard !isEmpty, let xp = xyz.baseAddress, let cp = corners.baseAddress else { return }
        let fx = fromX, fy = fromY, inv = invStep, w = wide, dH = deep
        tops.withUnsafeMutableBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            var i = 0
            while i + 2 < cornerCount {
                Self.rasterize(xp[Int(cp[i])], xp[Int(cp[i + 1])], xp[Int(cp[i + 2])], fromX: fx, fromY: fy, invStep: inv, wide: w, deep: dH, into: ptr)
                i += 3
            }
        }
    }

    @inline(__always)
    private static func rasterize(
        _ p0: SIMD3<Double>, _ p1: SIMD3<Double>, _ p2: SIMD3<Double>,
        fromX: Double, fromY: Double, invStep: Double, wide: Int, deep: Int,
        into ptr: UnsafeMutablePointer<Float>
    ) {
        let e1 = p1 - p0, e2 = p2 - p0
        let n = simd_cross(e1, e2)
        let nz = abs(n.z)
        // nz > 0.25 * |n| <=> nz^2 > 0.0625 * (nx^2 + ny^2 + nz^2) <=> 15 * nz^2 > nx^2 + ny^2
        guard nz > 1e-9, 15.0 * (n.z * n.z) > (n.x * n.x + n.y * n.y) else { return }

        let ax = Float((p0.x - fromX) * invStep), ay = Float((p0.y - fromY) * invStep), az = Float(p0.z)
        let bx = Float((p1.x - fromX) * invStep), by = Float((p1.y - fromY) * invStep), bz = Float(p1.z)
        let cx = Float((p2.x - fromX) * invStep), cy = Float((p2.y - fromY) * invStep), cz = Float(p2.z)

        let bax = bx - ax, bay = by - ay
        let cax = cx - ax, cay = cy - ay
        let det = bax * cay - bay * cax
        guard abs(det) > 1e-8 else { return }

        let minX = min(ax, min(bx, cx)), maxX = max(ax, max(bx, cx))
        let minY = min(ay, min(by, cy)), maxY = max(ay, max(by, cy))
        let x0 = max(0, Int(minX)), x1 = min(wide - 1, Int(maxX))
        let y0 = max(0, Int(minY)), y1 = min(deep - 1, Int(maxY))
        guard x0 <= x1, y0 <= y1 else { return }

        let invDet: Float = 1.0 / det
        let duDx = cay * invDet, duDy = -cax * invDet
        let dvDx = -bay * invDet, dvDy = bax * invDet
        let dzB = bz - az, dzC = cz - az

        let startX = Float(x0) + 0.5 - ax
        let startY = Float(y0) + 0.5 - ay
        var uRow = startX * duDx + startY * duDy
        var vRow = startX * dvDx + startY * dvDy

        for y in y0...y1 {
            let rowPtr = ptr + y * wide
            var u = uRow
            var v = vRow
            for x in x0...x1 {
                if u >= 0 && v >= 0 && u + v <= 1 {
                    let z = az + u * dzB + v * dzC
                    if z > rowPtr[x] { rowPtr[x] = z }
                }
                u += duDx
                v += dvDx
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
    private static func sampleGrid(_ gx: Double, _ gy: Double, _ wide: Int, _ deep: Int, _ ptr: UnsafePointer<Float>) -> Float {
        if gx < 0 || gy < 0 { return -.infinity }
        let ix = Int(gx), iy = Int(gy)
        if ix >= wide || iy >= deep { return -.infinity }
        return ptr[iy * wide + ix]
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
    func withPointer<R>(_ body: (UnsafePointer<Float>) -> R) -> R {
        tops.withUnsafeBufferPointer { body($0.baseAddress!) }
    }

    @inline(__always)
    func sightUnchecked(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ ptr: UnsafePointer<Float>) -> Sight {
        let n = simd_cross(b - a, c - a)
        let l2 = n.x * n.x + n.y * n.y
        guard l2 > 1e-18 else { return .open }
        let nz = abs(n.z)
        guard nz * nz < 0.0625 * l2 else { return .open }
        let invL = 1.0 / l2.squareRoot()
        let ox = n.x * invL, oy = n.y * invL
        let ax = -oy, ay = ox

        // A narrow one, the side of a pillar under the eaves, has to be indoors 2 m to its left and right too.
        let r0 = a.x * ax + a.y * ay, r1 = b.x * ax + b.y * ay, r2 = c.x * ax + c.y * ay
        let isNarrow = (max(r0, max(r1, r2)) - min(r0, min(r1, r2))) < 3.0

        let fx = fromX, fy = fromY, inv = invStep, w = wide, dH = deep
        let o07x = ox * (0.7 * inv), o07y = oy * (0.7 * inv)
        let o20x = ox * (2.0 * inv), o20y = oy * (2.0 * inv)
        let o35x = ox * (3.5 * inv), o35y = oy * (3.5 * inv)
        let a2x = ax * (2.0 * inv), a2y = ay * (2.0 * inv)

        @inline(__always) func coveredAtGrid(_ gx: Double, _ gy: Double, _ zNeed: Float) -> Bool {
            if Self.sampleGrid(gx + o07x, gy + o07y, w, dH, ptr) <= zNeed { return false }
            if Self.sampleGrid(gx - o07x, gy - o07y, w, dH, ptr) <= zNeed { return false }
            if Self.sampleGrid(gx + o20x, gy + o20y, w, dH, ptr) <= zNeed { return false }
            if Self.sampleGrid(gx - o20x, gy - o20y, w, dH, ptr) <= zNeed { return false }
            if Self.sampleGrid(gx + o35x, gy + o35y, w, dH, ptr) <= zNeed { return false }
            if Self.sampleGrid(gx - o35x, gy - o35y, w, dH, ptr) <= zNeed { return false }
            return true
        }

        @inline(__always) func isPointInside(_ px: Double, _ py: Double, _ pz: Double) -> Bool {
            let gx = (px - fx) * inv, gy = (py - fy) * inv
            let zNeed = Float(pz + 0.05)
            if !coveredAtGrid(gx, gy, zNeed) { return false }
            if isNarrow {
                if !coveredAtGrid(gx - a2x, gy - a2y, zNeed) { return false }
                if !coveredAtGrid(gx + a2x, gy + a2y, zNeed) { return false }
            }
            return true
        }

        let mid = (a + b + c) * (1.0 / 3.0)
        var anyIn = false, anyOut = false

        if isPointInside(mid.x, mid.y, mid.z) { anyIn = true } else { anyOut = true }
        let p1 = a + (mid - a) * 0.15
        if isPointInside(p1.x, p1.y, p1.z) { anyIn = true } else { anyOut = true }
        if anyIn && anyOut { return .partly }
        let p2 = b + (mid - b) * 0.15
        if isPointInside(p2.x, p2.y, p2.z) { anyIn = true } else { anyOut = true }
        if anyIn && anyOut { return .partly }
        let p3 = c + (mid - c) * 0.15
        if isPointInside(p3.x, p3.y, p3.z) { anyIn = true } else { anyOut = true }
        if anyIn && anyOut { return .partly }
        return anyIn ? .hidden : .open
    }
}
