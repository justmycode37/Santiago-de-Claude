import Foundation

/// One of swisstopo's terrain tiles as it comes: a mesh of triangles in the format "quantized-mesh 1.0" (Cesium's), already unpacked
/// from gzip by the network.
nonisolated struct QuantizedMesh: Sendable {
    enum Failure: Error { case damaged }

    /// Metres above the sea.
    var low: Float, high: Float
    /// 0…32767 from west to east, from south to north, and from `low` to `high`.
    var u: [UInt16], v: [UInt16], h: [UInt16]
    var triangles: [UInt32]
    /// The way up of the land at each point, in the earth's own axes (x to Greenwich, z to the north pole); none when the tile has none.
    var normals: [SIMD3<Float>]
    /// Straight up in the middle of the tile, in the same axes.
    var sky = SIMD3<Float>(0, 0, 1)

    static let full: Float = 32767
    /// Triangles at most: seven times as many as the largest tile has.
    static let most = 500_000

    init(_ data: Data) throws {
        // (the head: the middle of the tile, low, high, a sphere round it, a point for the horizon)
        guard data.count >= 92 else { throw Failure.damaged }
        var at = 88
        let bytes = data.count
        let out = try data.withUnsafeBytes { (b: UnsafeRawBufferPointer) throws -> (
            Float,
            Float,
            [UInt16],
            [UInt16],
            [UInt16],
            [UInt32],
            [SIMD3<Float>]
        ) in
            func u32() throws -> Int {
                guard at + 4 <= bytes else { throw Failure.damaged }
                defer { at += 4 }
                return Int(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
            }
            func float(_ o: Int) -> Float {
                Float(bitPattern: UInt32(littleEndian: b.loadUnaligned(
                    fromByteOffset: o,
                    as: UInt32.self
                )))
            }
            let low = float(24), high = float(28), n = try u32()
            // (broken heights would be slopes of no number)
            guard low >= -1000, high <= 10_000, high >= low, n > 2, n < 1 << 20,
                  at + n * 6 <= bytes else { throw Failure.damaged }
            func deltas() throws -> [UInt16] {
                var value = 0, bad = false
                let from = at
                let list = [UInt16](unsafeUninitializedCapacity: n) { p, count in
                    for i in 0 ..< n {
                        let d = Int(UInt16(littleEndian: b.loadUnaligned(
                            fromByteOffset: from + i * 2,
                            as: UInt16.self
                        )))
                        value += (d >> 1) ^ -(d & 1)
                        if value < 0 || value > 32767 { bad = true }
                        p.initializeElement(at: i, to: UInt16(truncatingIfNeeded: value))
                    }
                    count = n
                }
                guard !bad else { throw Failure.damaged }
                at += n * 2
                return list
            }
            let u = try deltas(), v = try deltas(), h = try deltas()
            let wide = n > 65536
            if wide { at = (at + 3) & ~3 }
            let count = try u32() * 3, size = wide ? 4 : 2
            guard count >= 3, count <= Self.most * 3, at + count * size <= bytes else { throw Failure.damaged }
            // (each index is counted back from the highest so far: "high water mark")
            var next = 0, bad = false
            let from = at
            let triangles = [UInt32](unsafeUninitializedCapacity: count) { p, used in
                for i in 0 ..< count {
                    let code = wide ? Int(UInt32(littleEndian: b.loadUnaligned(
                        fromByteOffset: from + i * 4,
                        as: UInt32.self
                    )))
                        : Int(UInt16(littleEndian: b.loadUnaligned(fromByteOffset: from + i * 2, as: UInt16.self)))
                    let k = next - code
                    if code == 0 { next += 1 }
                    if k < 0 || k >= n { bad = true }
                    p.initializeElement(at: i, to: UInt32(truncatingIfNeeded: k))
                }
                used = count
            }
            guard !bad else { throw Failure.damaged }
            at += count * size
            for _ in 0 ..< 4 { at += try u32() * size } // (the points at the four edges)
            var normals: [SIMD3<Float>] = []
            while at + 5 <= bytes { // extensions: a number, a length, what it is
                let kind = b[at]
                at += 1
                let length = try u32()
                guard at + length <= bytes else { break }
                if kind == 1, length == n * 2 {
                    normals = (0 ..< n).map { Self.unfold(b[at + $0 * 2], b[at + $0 * 2 + 1]) }
                }
                at += length
            }
            return (low, high, u, v, h, triangles, normals)
        }
        (low, high, u, v, h, triangles, normals) = out
        // (the tile's middle, metres from the earth's: near enough the way up, the earth is only a little flat)
        let middle = data
            .withUnsafeBytes { b in (0 ..< 3).map { Double(bitPattern: UInt64(littleEndian: b.loadUnaligned(
                fromByteOffset: $0 * 8,
                as: UInt64.self
            ))) } }
        let far = (middle[0] * middle[0] + middle[1] * middle[1] + middle[2] * middle[2]).squareRoot()
        if far.isFinite, far > 1 { sky = SIMD3(Float(middle[0] / far), Float(middle[1] / far), Float(middle[2] / far)) }
    }

    /// A direction from two bytes: a point on an octahedron laid flat.
    static func unfold(_ a: UInt8, _ b: UInt8) -> SIMD3<Float> {
        var x = Float(a) / 255 * 2 - 1, y = Float(b) / 255 * 2 - 1
        let z = 1 - abs(x) - abs(y)
        if z < 0 { (x, y) = ((1 - abs(y)) * (x >= 0 ? 1 : -1), (1 - abs(x)) * (y >= 0 ? 1 : -1)) }
        let v = SIMD3(x, y, z)
        return v / max(1e-6, (v * v).sum().squareRoot())
    }
}
