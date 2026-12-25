import Foundation
import simd

/// Conservative 1D screen-space mountain horizon occluder (128 vertical columns, zero per-frame allocations).
/// Built front-to-back from opaque, uncut terrain tiles using their conservative lower-bound elevation (`slot.low`
/// minus curvature drop) and a gap-free bottom-up connectivity rule (`yLo <= horizon[b]`). Any terrain tile,
/// building cell, or tree grove whose entire top face lies strictly below the horizon AND strictly farther from
/// the eye than the occluding mountain across every covered screen column is provably hidden and culled on CPU.
nonisolated struct HorizonCull: Sendable {
    static let bins = 128

    /// Guaranteed-opaque terrain NDC Y (`-1` bottom .. `+1` top) per column.
    private var y: [Double]
    /// Maximum eye distance (metres) of the occluder that raised `y[b]` (a candidate must be strictly farther).
    private var depth: [Double]
    private(set) var isActive = false

    init() {
        y = Array(repeating: -1.0, count: Self.bins)
        depth = Array(repeating: 0.0, count: Self.bins)
    }

    mutating func reset() {
        for i in 0..<Self.bins {
            y[i] = -1.0
            depth[i] = 0.0
        }
        isActive = false
    }

    /// Inserts an opaque, uncut terrain quad spanning `[west, west+wide] × [north-tall, north]` at its conservative
    /// floor height `zLow` (already in world-up metres minus Earth curvature drop). Must be called front-to-back.
    mutating func insertQuad(
        _ frame: WorldFrame,
        west: Double, north: Double, wide: Double, tall: Double,
        zLow: Double, maxAway: Double
    ) {
        // Clip the 4-corner quad against the near plane `w >= WorldFrame.near` into a stack-allocated 5-point buffer.
        let c0 = frame.clipCoords(SIMD3(west, north, zLow))
        let c1 = frame.clipCoords(SIMD3(west + wide, north, zLow))
        let c2 = frame.clipCoords(SIMD3(west + wide, north - tall, zLow))
        let c3 = frame.clipCoords(SIMD3(west, north - tall, zLow))
        let near = WorldFrame.near

        var poly: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) = (.zero, .zero, .zero, .zero, .zero)
        var n = 0
        @inline(__always) func append(_ v: SIMD3<Double>) {
            switch n {
            case 0: poly.0 = v
            case 1: poly.1 = v
            case 2: poly.2 = v
            case 3: poly.3 = v
            case 4: poly.4 = v
            default: return
            }
            n += 1
        }
        @inline(__always) func vertex(_ i: Int) -> SIMD3<Double> {
            switch i {
            case 0: poly.0
            case 1: poly.1
            case 2: poly.2
            case 3: poly.3
            default: poly.4
            }
        }
        @inline(__always) func src(_ i: Int) -> SIMD3<Double> {
            switch i { case 0: c0; case 1: c1; case 2: c2; default: c3 }
        }

        for i in 0..<4 {
            let a = src(i), b = src((i + 1) & 3)
            let aIn = a.z >= near, bIn = b.z >= near
            if aIn { append(a) }
            if aIn != bIn {
                let t = (near - a.z) / (b.z - a.z)
                append(a + (b - a) * t)
            }
        }
        guard n >= 3 else { return }

        // Project clipped vertices to NDC (x, y).
        var ndc: (SIMD2<Double>, SIMD2<Double>, SIMD2<Double>, SIMD2<Double>, SIMD2<Double>) = (.zero, .zero, .zero, .zero, .zero)
        var minX = Double.infinity, maxX = -Double.infinity
        for i in 0..<n {
            let v = vertex(i)
            let p = SIMD2(v.x / v.z, v.y / v.z)
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            switch i {
            case 0: ndc.0 = p
            case 1: ndc.1 = p
            case 2: ndc.2 = p
            case 3: ndc.3 = p
            default: ndc.4 = p
            }
        }
        guard maxX > -1.0 && minX < 1.0 else { return }
        @inline(__always) func pt(_ i: Int) -> SIMD2<Double> {
            switch i { case 0: ndc.0; case 1: ndc.1; case 2: ndc.2; case 3: ndc.3; default: ndc.4 }
        }

        let b0 = max(0, Int(((minX + 1.0) * 0.5 * Double(Self.bins)).rounded(.up)))
        let b1 = min(Self.bins - 1, Int(((maxX + 1.0) * 0.5 * Double(Self.bins)).rounded(.down)) - 1)
        guard b0 <= b1 else { return }

        let invBins = 2.0 / Double(Self.bins)
        for b in b0...b1 {
            let bx = -1.0 + (Double(b) + 0.5) * invBins
            var yLo = Double.infinity, yHi = -Double.infinity
            var hits = 0
            for i in 0..<n {
                let a = pt(i), c = pt((i + 1) % n)
                if (a.x <= bx && c.x >= bx) || (c.x <= bx && a.x >= bx) {
                    let dx = c.x - a.x
                    let yi = abs(dx) > 1e-12 ? a.y + (c.y - a.y) * ((bx - a.x) / dx) : min(a.y, c.y)
                    if yi < yLo { yLo = yi }
                    if yi > yHi { yHi = yi }
                    hits += 1
                }
            }
            guard hits >= 2 else { continue }
            // Gap-free connectivity rule: only raise the horizon when this quad connects seamlessly with opaque terrain below it.
            let clampedHi = min(1.0, yHi)
            if yLo <= y[b] + 1e-4 && clampedHi > y[b] {
                y[b] = clampedHi
                if maxAway > depth[b] { depth[b] = maxAway }
                isActive = true
            }
        }
    }

    /// Returns true ONLY when the box's entire top face lies strictly below the conservative foreground mountain horizon
    /// AND strictly farther from the eye than the occluding mountain across every covered screen column.
    func isHidden(_ frame: WorldFrame, low: SIMD3<Double>, high: SIMD3<Double>, minAway: Double) -> Bool {
        guard isActive else { return false }
        let c0 = frame.clipCoords(SIMD3(low.x, low.y, high.z))
        let c1 = frame.clipCoords(SIMD3(high.x, low.y, high.z))
        let c2 = frame.clipCoords(SIMD3(low.x, high.y, high.z))
        let c3 = frame.clipCoords(SIMD3(high.x, high.y, high.z))
        let near = WorldFrame.near
        guard c0.z > near && c1.z > near && c2.z > near && c3.z > near else { return false }

        let x0 = c0.x / c0.z, y0 = c0.y / c0.z
        let x1 = c1.x / c1.z, y1 = c1.y / c1.z
        let x2 = c2.x / c2.z, y2 = c2.y / c2.z
        let x3 = c3.x / c3.z, y3 = c3.y / c3.z

        // Generous ~6 pt vertical safety slack so silhouette pixels are never clipped.
        let topY = max(max(y0, y1), max(y2, y3)) + 0.015
        if topY >= 1.0 { return false }
        let minX = min(min(x0, x1), min(x2, x3))
        let maxX = max(max(x0, x1), max(x2, x3))
        if maxX < -1.0 || minX > 1.0 { return false }

        let b0 = max(0, Int(((minX + 1.0) * 0.5 * Double(Self.bins)).rounded(.down)) - 1)
        let b1 = min(Self.bins - 1, Int(((maxX + 1.0) * 0.5 * Double(Self.bins)).rounded(.up)) + 1)
        for b in b0...b1 {
            if topY >= y[b] || minAway <= depth[b] { return false }
        }
        return true
    }
}
