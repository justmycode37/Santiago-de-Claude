import CoreLocation
import Foundation
import simd

/// Where the tiles of the land lie: swisstopo's terrain is cut in degrees (two tiles at level 0, rows counted from the south).
nonisolated enum LandGrid {
    /// Squares a tile is wide, and points of its picture of slopes (twice as fine).
    static let cells = 128, side = cells + 1, fine = cells * 2 + 1
    /// Metres the land of a level is off by, at most in nearly all places (what swisstopo cut it to, measured to be so).
    static func error(_ level: Int) -> Double { 77067 / Double(1 << level) }

    /// The tile a place is in.
    static func key(_ level: Int, _ p: CLLocationCoordinate2D) -> TileKey {
        let n = Double(1 << level)
        return TileKey(level, Int((p.longitude + 180) / 180 * n), Int((p.latitude + 90) / 180 * n))
    }
    static func parent(_ k: TileKey, up: Int = 1) -> TileKey { TileKey(Int(k.level) - up, Int(k.x) >> up, Int(k.y) >> up) }

    /// On Mercator's square, 0…1, y to the south.
    static func rect(_ k: TileKey) -> MercatorRect {
        let n = Double(1 << Int(k.level))
        return MercatorRect(west: Double(k.x) / (2 * n), north: LocalFrame.y(Double(k.y + 1) / n * 180 - 90),
                            east: Double(k.x + 1) / (2 * n), south: LocalFrame.y(Double(k.y) / n * 180 - 90))
    }

    /// The tiles of a level there may be any of: swisstopo's land reaches some 40 km beyond the borders.
    static func bounds(_ level: Int) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        let up = 10 - level
        func at(_ v: Int) -> Int { up >= 0 ? v >> up : v << -up }
        return (at(1055)...(up >= 0 ? at(1086) : (1087 << -up) - 1), at(770)...(up >= 0 ? at(785) : (786 << -up) - 1))
    }
    static func exists(_ k: TileKey) -> Bool {
        let b = bounds(Int(k.level))
        return k.level <= 18 && b.x.contains(Int(k.x)) && b.y.contains(Int(k.y))
    }
}

nonisolated struct MercatorRect: Sendable, Equatable {
    var west: Double, north: Double, east: Double, south: Double
    var width: Double { east - west }
    var height: Double { south - north }
    func contains(_ x: Double, _ y: Double) -> Bool { x >= west && x < east && y >= north && y < south }
}

/// One tile of the land as the app keeps and draws it: heights on an even grid of 129 × 129 points (rows from the north, even on Mercator's
/// map), and the slopes on one twice as fine. All tiles are of one size, so they fill the slices of one texture, and none can bring a
/// hole or another memory's worth than the one before.
nonisolated struct LandTile: Sendable {
    /// What a quarter of the tile is like (north-west, north-east, south-west, south-east).
    struct Quarter: BitwiseCopyable, Sendable {
        var low: Float = 0, high: Float = 0
        /// Metres that are lost when only each 2nd, 4th, 8th, 16th point is drawn.
        var loss = SIMD4<Float>.zero
    }

    var low: Float, range: Float
    /// Of `range`, 65535 parts.
    var heights: [UInt16]
    /// Two bytes each: how far the way up leans to the east and to the north.
    var slopes: [SIMD2<Int8>]
    var quarters: [Quarter]

    static let version = 1

    // MARK: From a mesh

    init(_ mesh: QuantizedMesh, _ key: TileKey) {
        let fine = LandGrid.fine, n = mesh.u.count
        var high = [Float](repeating: .nan, count: fine * fine)
        var up = [SIMD2<Float>](repeating: .zero, count: fine * fine)
        // Each point of the mesh on the grid. Its rows are even in degrees, the grid's on the map.
        let rect = LandGrid.rect(key), count = Double(1 << Int(key.level)), south = Double(key.y) / count * 180 - 90, degrees = 180 / count
        let steps = 64
        // (how far down the map each 64th of the tile is; between them along the curve through three)
        let rows = (0...steps).map { (LocalFrame.y(south + degrees * Double($0) / Double(steps)) - rect.north) / rect.height * Double(fine - 1) }
        let toGrid = Float(fine - 1) / QuantizedMesh.full, toHeight = (mesh.high - mesh.low) / QuantizedMesh.full
        var x = [Float](repeating: 0, count: n), y = x, z = x
        var lean = [SIMD2<Float>](repeating: .zero, count: mesh.normals.isEmpty ? 0 : n)
        let west = Double(key.x) / count * 180 - 180
        // The earth's axes there: east, north. (The tile is small enough for one pair, but at the coarsest levels.)
        func axes(_ lon: Double, _ lat: Double) -> (SIMD3<Float>, SIMD3<Float>) {
            let (o, a) = (lon * .pi / 180, lat * .pi / 180)
            return (SIMD3(Float(-sin(o)), Float(cos(o)), 0), SIMD3(Float(-sin(a) * cos(o)), Float(-sin(a) * sin(o)), Float(cos(a))))
        }
        let middle = axes(west + degrees / 2, south + degrees / 2)
        for i in 0..<n {
            x[i] = Float(mesh.u[i]) * toGrid
            let t = Double(mesh.v[i]) / Double(QuantizedMesh.full) * Double(steps), k = min(Int(t), steps - 1), f = t - Double(k)
            let bend = k + 2 <= steps ? (rows[k + 2] - 2 * rows[k + 1] + rows[k]) / 2 : (rows[k + 1] - 2 * rows[k] + rows[k - 1]) / 2
            y[i] = Float(rows[k] + (rows[k + 1] - rows[k]) * f + bend * f * (f - 1))
            z[i] = mesh.low + Float(mesh.h[i]) * toHeight
            if !lean.isEmpty {
                let (e, o) = key.level > 8 ? middle : axes(west + degrees * Double(mesh.u[i]) / 32767, south + degrees * Double(mesh.v[i]) / 32767)
                lean[i] = SIMD2(simd_dot(mesh.normals[i], e), simd_dot(mesh.normals[i], o))
            }
        }
        // Each triangle gives its heights to the points of the grid it covers.
        let last = fine - 1, eps: Float = 1e-3
        high.withUnsafeMutableBufferPointer { high in up.withUnsafeMutableBufferPointer { up in x.withUnsafeBufferPointer { x in y.withUnsafeBufferPointer { y in z.withUnsafeBufferPointer { z in
            mesh.triangles.withUnsafeBufferPointer { t in lean.withUnsafeBufferPointer { lean in
                var i = 0
                while i + 2 < t.count {
                    let a = Int(t[i]), b = Int(t[i + 1]), c = Int(t[i + 2])
                    i += 3
                    let (xa, xb, xc, ya, yb, yc) = (x[a], x[b], x[c], y[a], y[b], y[c])
                    let left = max(0, Int((min(xa, xb, xc) - eps).rounded(.up))), right = min(last, Int(max(xa, xb, xc) + eps))
                    let top = max(0, Int((min(ya, yb, yc) - eps).rounded(.up))), bottom = min(last, Int(max(ya, yb, yc) + eps))
                    guard left <= right, top <= bottom else { continue }
                    let area = (yb - yc) * (xa - xc) + (xc - xb) * (ya - yc)
                    guard abs(area) > 1e-9 else { continue }
                    let inverse = 1 / area, slack = -eps * max(1, abs(inverse))
                    for row in top...bottom {
                        for column in left...right {
                            let dx = Float(column) - xc, dy = Float(row) - yc
                            let p = ((yb - yc) * dx + (xc - xb) * dy) * inverse, q = ((yc - ya) * dx + (xa - xc) * dy) * inverse, r = 1 - p - q
                            guard p >= slack, q >= slack, r >= slack else { continue }
                            let k = row * fine + column
                            // (slivers reach a little beyond themselves: what a whole triangle said stays)
                            if !high[k].isNaN, min(p, q, r) < 0 { continue }
                            high[k] = p * z[a] + q * z[b] + r * z[c]
                            if !lean.isEmpty { up[k] = p * lean[a] + q * lean[b] + r * lean[c] }
                        }
                    }
                }
            } }
        } } } } }
        Self.fill(&high, fine)
        if lean.isEmpty { up = Self.slopes(high, fine, cell: rect.width / Double(fine - 1) / LocalFrame(CLLocationCoordinate2D(latitude: south + degrees / 2, longitude: west)).metre) }
        self.init(fine: high, up: up)
    }

    /// - Parameters:
    ///   - fine: heights, 257 × 257
    ///   - up: how far the way up leans to the east and to the north there
    init(fine high: [Float], up: [SIMD2<Float>]) {
        let fine = LandGrid.fine, side = LandGrid.side
        var lowest = Float.infinity, highest = -Float.infinity
        for h in high { lowest = min(lowest, h); highest = max(highest, h) }
        low = lowest
        range = max(0.01, highest - lowest)
        var coarse = [Float](repeating: 0, count: side * side)
        for r in 0..<side { for c in 0..<side { coarse[r * side + c] = high[r * 2 * fine + c * 2] } }
        let scale = 65535 / range, from = lowest
        heights = coarse.map { UInt16(max(0, min(65535, (($0 - from) * scale).rounded()))) }
        slopes = up.map { SIMD2(Int8(max(-127, min(127, ($0.x * 127).rounded()))), Int8(max(-127, min(127, ($0.y * 127).rounded())))) }
        quarters = Self.quarters(coarse)
    }

    /// (a point no triangle covers, at the edge of a sliver: what is beside it)
    private static func fill(_ h: inout [Float], _ n: Int) {
        var before: Float = h.first { !$0.isNaN } ?? 0
        for i in 0..<n * n { if h[i].isNaN { h[i] = i >= n && i % n == 0 ? h[i - n] : before }; before = h[i] }
    }

    /// The way up from heights alone.
    static func slopes(_ h: [Float], _ n: Int, cell: Double) -> [SIMD2<Float>] {
        var out = [SIMD2<Float>](repeating: .zero, count: n * n)
        for r in 0..<n { for c in 0..<n {
            let (w, e, a, b) = (max(0, c - 1), min(n - 1, c + 1), max(0, r - 1), min(n - 1, r + 1))
            let east = (h[r * n + e] - h[r * n + w]) / Float(Double(e - w) * cell), north = (h[a * n + c] - h[b * n + c]) / Float(Double(b - a) * cell)
            let v = simd_normalize(SIMD3(-east, -north, 1))
            out[r * n + c] = SIMD2(v.x, v.y)
        } }
        return out
    }

    private static func quarters(_ h: [Float]) -> [Quarter] {
        let side = LandGrid.side, half = LandGrid.cells / 2
        return (0..<4).map { q in
            let r0 = q / 2 * half, c0 = q % 2 * half
            var out = Quarter(low: .infinity, high: -.infinity)
            for r in r0...r0 + half { for c in c0...c0 + half { let v = h[r * side + c]; out.low = min(out.low, v); out.high = max(out.high, v) } }
            for (k, step) in [2, 4, 8, 16].enumerated() {
                var worst: Float = 0
                for r in stride(from: r0, to: r0 + half, by: step) { for c in stride(from: c0, to: c0 + half, by: step) {
                    let nw = h[r * side + c], ne = h[r * side + c + step], sw = h[(r + step) * side + c], se = h[(r + step) * side + c + step]
                    for y in 0...step { for x in 0...step {
                        let u = Float(x) / Float(step), v = Float(y) / Float(step)
                        worst = max(worst, abs(Self.between(nw, ne, sw, se, u, v) - h[(r + y) * side + c + x]))
                    } }
                } }
                out.loss[k] = worst
            }
            return out
        }
    }

    /// The height inside a square of the grid as its two triangles have it (cut from north-west to south-east, as they are drawn).
    @inline(__always) static func between(_ nw: Float, _ ne: Float, _ sw: Float, _ se: Float, _ u: Float, _ v: Float) -> Float {
        u >= v ? nw + u * (ne - nw) + v * (se - ne) : nw + v * (sw - nw) + u * (se - sw)
    }

    // MARK: On the disk

    func blob() throws -> TileBlob {
        var w = TileBlob.Writer()
        w.add([low, range])
        w.add(quarters)
        w.add(heights)
        w.add(slopes)
        return try w.blob()
    }

    init?(_ blob: TileBlob) {
        let head = blob.array(0, as: Float.self), side = LandGrid.side, fine = LandGrid.fine
        guard head.count == 2, blob.size(1) == 4 * MemoryLayout<Quarter>.stride, blob.size(2) == side * side * 2, blob.size(3) == fine * fine * 2 else { return nil }
        (low, range) = (head[0], head[1])
        quarters = blob.array(1)
        heights = blob.array(2)
        slopes = blob.array(3)
    }

    /// The height at a point of the tile, 0…1 from the west and from the north.
    func height(_ x: Double, _ y: Double) -> Float { heights.withUnsafeBufferPointer { Self.height($0, low, range, x, y) } }

    @inline(__always) static func height(_ h: UnsafeBufferPointer<UInt16>, _ low: Float, _ range: Float, _ x: Double, _ y: Double) -> Float {
        let n = LandGrid.cells, side = LandGrid.side
        let gx = max(0, min(Double(n), x * Double(n))), gy = max(0, min(Double(n), y * Double(n)))
        let c = min(n - 1, Int(gx)), r = min(n - 1, Int(gy)), i = r * side + c
        let v = between(Float(h[i]), Float(h[i + 1]), Float(h[i + side]), Float(h[i + side + 1]), Float(gx - Double(c)), Float(gy - Double(r)))
        return low + v / 65535 * range
    }
}
