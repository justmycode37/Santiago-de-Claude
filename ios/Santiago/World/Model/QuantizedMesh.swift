import Foundation
import simd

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

    /// Precomputed byte -> [-1, 1] table for branchless SIMD octahedral normal unfolding.
    private static let octLUT: [Float] = (0..<256).map { Float($0) * (2.0 / 255.0) - 1.0 }

    init(_ data: Data) throws {
        // (the head: the middle of the tile, low, high, a sphere round it, a point for the horizon)
        guard data.count >= 92 else { throw Failure.damaged }
        let bytes = data.count
        var at = 88

        let (low, high, u, v, h, triangles, normals, sky) = try data.withUnsafeBytes {
            (b: UnsafeRawBufferPointer) throws -> (Float, Float, [UInt16], [UInt16], [UInt16], [UInt32], [SIMD3<Float>], SIMD3<Float>) in
            guard let base = b.baseAddress else { throw Failure.damaged }

            @inline(__always) func u32() throws -> Int {
                guard at + 4 <= bytes else { throw Failure.damaged }
                let val = Int(UInt32(littleEndian: base.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
                at += 4
                return val
            }
            @inline(__always) func f32(_ o: Int) -> Float {
                Float(bitPattern: UInt32(littleEndian: base.loadUnaligned(fromByteOffset: o, as: UInt32.self)))
            }
            @inline(__always) func f64(_ o: Int) -> Double {
                Double(bitPattern: UInt64(littleEndian: base.loadUnaligned(fromByteOffset: o, as: UInt64.self)))
            }

            let low = f32(24), high = f32(28), n = try u32()
            // (broken heights would be slopes of no number)
            guard low >= -1000, high <= 10_000, high >= low, n > 2, n < 1 << 20, at + n * 6 <= bytes else { throw Failure.damaged }

            func deltas() throws -> [UInt16] {
                var value: Int32 = 0
                var badBits: UInt32 = 0
                let src = base + at
                let list = [UInt16](unsafeUninitializedCapacity: n) { dst, count in
                    let dstP = dst.baseAddress!
                    for i in 0..<n {
                        let d = Int32(UInt16(littleEndian: src.loadUnaligned(fromByteOffset: i &* 2, as: UInt16.self)))
                        value &+= (d >> 1) ^ -(d & 1)
                        badBits |= UInt32(bitPattern: value) & ~32767
                        dstP[i] = UInt16(truncatingIfNeeded: value)
                    }
                    count = n
                }
                guard badBits == 0 else { throw Failure.damaged }
                at += n * 2
                return list
            }

            let u = try deltas(), v = try deltas(), h = try deltas()
            let wide = n > 65536
            if wide { at = (at + 3) & ~3 }
            let triCount = try u32()
            guard triCount >= 1, triCount <= (bytes - at) / (wide ? 12 : 6) else { throw Failure.damaged }
            let count = triCount * 3
            let size = wide ? 4 : 2
            guard at + count * size <= bytes else { throw Failure.damaged }

            // (each index is counted back from the highest so far: "high water mark")
            var bad = false
            let srcTri = base + at
            let nU32 = UInt32(n)
            let triangles: [UInt32]
            if !wide {
                triangles = [UInt32](unsafeUninitializedCapacity: count) { dst, used in
                    let dstP = dst.baseAddress!
                    var next: Int32 = 0
                    for i in 0..<count {
                        let code = Int32(UInt16(littleEndian: srcTri.loadUnaligned(fromByteOffset: i &* 2, as: UInt16.self)))
                        let k = next &- code
                        if code == 0 { next &+= 1 }
                        let ku = UInt32(bitPattern: k)
                        if ku >= nU32 { bad = true }
                        dstP[i] = ku
                    }
                    used = count
                }
            } else {
                triangles = [UInt32](unsafeUninitializedCapacity: count) { dst, used in
                    let dstP = dst.baseAddress!
                    var next: Int64 = 0
                    for i in 0..<count {
                        let code = Int64(UInt32(littleEndian: srcTri.loadUnaligned(fromByteOffset: i &* 4, as: UInt32.self)))
                        let k = next &- code
                        if code == 0 { next &+= 1 }
                        if k < 0 || k >= Int64(n) { bad = true }
                        dstP[i] = UInt32(truncatingIfNeeded: k)
                    }
                    used = count
                }
            }
            guard !bad else { throw Failure.damaged }
            at += count * size

            for _ in 0..<4 {
                let ec = try u32()
                guard ec <= (bytes - at) / size else { throw Failure.damaged }
                at += ec * size
            }

            var normals: [SIMD3<Float>] = []
            let u8 = base.assumingMemoryBound(to: UInt8.self)
            while at + 5 <= bytes {
                let kind = u8[at]
                at += 1
                let length = try u32()
                guard length >= 0, length <= bytes - at else { break }
                if kind == 1, length == n * 2 {
                    let normSrc = u8 + at
                    normals = Self.unfoldBatch(normSrc, count: n)
                }
                at += length
            }

            let mx = f64(0), my = f64(8), mz = f64(16)
            let far = (mx * mx + my * my + mz * mz).squareRoot()
            let sky: SIMD3<Float> = (far.isFinite && far > 1)
                ? SIMD3(Float(mx / far), Float(my / far), Float(mz / far))
                : SIMD3(0, 0, 1)
            return (low, high, u, v, h, triangles, normals, sky)
        }
        (self.low, self.high, self.u, self.v, self.h, self.triangles, self.normals, self.sky) = (low, high, u, v, h, triangles, normals, sky)
    }

    /// 4-wide branchless SIMD octahedral normal decoding.
    private static func unfoldBatch(_ src: UnsafePointer<UInt8>, count n: Int) -> [SIMD3<Float>] {
        [SIMD3<Float>](unsafeUninitializedCapacity: n) { dst, used in
            let dstP = dst.baseAddress!
            octLUT.withUnsafeBufferPointer { lutBuf in
                let lut = lutBuf.baseAddress!
                let one = SIMD4<Float>(repeating: 1)
                let zero = SIMD4<Float>.zero
                let eps = SIMD4<Float>(repeating: 1e-6)
                var i = 0
                while i + 3 < n {
                    let o = i &* 2
                    var x = SIMD4<Float>(lut[Int(src[o])], lut[Int(src[o + 2])], lut[Int(src[o + 4])], lut[Int(src[o + 6])])
                    var y = SIMD4<Float>(lut[Int(src[o + 1])], lut[Int(src[o + 3])], lut[Int(src[o + 5])], lut[Int(src[o + 7])])
                    let z = one - simd_abs(x) - simd_abs(y)
                    let t = simd_max(-z, zero)
                    x += t.replacing(with: -t, where: x .>= zero)
                    y += t.replacing(with: -t, where: y .>= zero)
                    let inv = one / simd_max(eps, (x * x + y * y + z * z).squareRoot())
                    let nx = x * inv, ny = y * inv, nz = z * inv
                    dstP[i] = SIMD3(nx[0], ny[0], nz[0])
                    dstP[i + 1] = SIMD3(nx[1], ny[1], nz[1])
                    dstP[i + 2] = SIMD3(nx[2], ny[2], nz[2])
                    dstP[i + 3] = SIMD3(nx[3], ny[3], nz[3])
                    i += 4
                }
                while i < n {
                    dstP[i] = Self.unfold(src[i &* 2], src[i &* 2 + 1])
                    i += 1
                }
            }
            used = n
        }
    }

    /// A direction from two bytes: a point on an octahedron laid flat.
    @inline(__always) static func unfold(_ a: UInt8, _ b: UInt8) -> SIMD3<Float> {
        var x = Float(a) * (2.0 / 255.0) - 1, y = Float(b) * (2.0 / 255.0) - 1
        let z = 1 - abs(x) - abs(y)
        if z < 0 {
            let t = -z
            x += x >= 0 ? -t : t
            y += y >= 0 ? -t : t
        }
        let v = SIMD3(x, y, z)
        return v / max(1e-6, (v * v).sum().squareRoot())
    }
}
