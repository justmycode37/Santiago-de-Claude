import Compression
import CoreLocation
import Foundation
import simd

/// A corner of a landmark's model as it lies in the file's middle and on the graphics chip: 12 bytes.
nonisolated struct LandmarkVertex: BitwiseCopyable, Equatable, Sendable {
    /// Of `LandmarkFile.step` metres, from `LandmarkFile.middle`; x to the east, y to the north, z up.
    var x: Int16, y: Int16, z: Int16
    /// Which of the index's materials.
    var material: UInt8
    /// How open to the sky it is, 255 = fully: `ambient *= 0.5 + 0.5 · shade`.
    var shade: UInt8
    /// Where the face looks, 127 = 1.
    var nx: Int8, ny: Int8, nz: Int8
    /// 128: the material as it is; a step up or down is 1/250 of its brightness.
    var tone: UInt8
}

/// A landmark modelled by hand (`ios/scripts/landmarks`), with three levels of detail. The format is in `ios/docs/landmarks.md`.
///
/// Reading the head costs nothing; a level is unpacked by `level(_:)`, off the main thread.
nonisolated struct LandmarkFile: Sendable {
    enum Failure: Error { case notALandmark, damaged }

    struct Level: Sendable, Equatable {
        /// Corners and numbers of corners (three a triangle).
        let vertices: Int, indices: Int
        /// How far the level strays from the building, metres: drawn while that is under a pixel or so.
        let error: Float
        fileprivate let place: Range<Int>, raw: Int, wide: Bool
    }

    let origin: CLLocationCoordinate2D
    /// Metres above the sea: the ground at the origin, and the highest point.
    let foot: Float, top: Float
    /// How far the model reaches from its origin over the ground, metres.
    let reach: Float
    /// Metres from the origin (z above the sea): `middle + step · (x, y, z)`.
    let middle: SIMD3<Float>, step: Float
    let low: SIMD3<Float>, high: SIMD3<Float>
    /// The surveyed buildings (their `gml:id`) that are not drawn where this stands.
    let replaces: [String]
    /// From near to far.
    let levels: [Level]
    private let data: Data

    private static let head = 80, row = 28

    init(_ data: Data) throws {
        let total = data.count
        guard total >= Self.head else { throw Failure.notALandmark }
        let parsed = try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) throws -> (CLLocationCoordinate2D, Float, Float, Float, SIMD3<Float>, Float, SIMD3<Float>, SIMD3<Float>, [Level], [String]) in
            guard let base = raw.baseAddress else { throw Failure.notALandmark }
            @inline(__always) func at<T: BitwiseCopyable>(_ i: Int, _: T.Type = T.self) -> T {
                base.loadUnaligned(fromByteOffset: i, as: T.self)
            }
            @inline(__always) func three(_ i: Int) -> SIMD3<Float> { SIMD3(at(i), at(i + 4), at(i + 8)) }
            guard at(0, UInt32.self) == 0x314d_4c53, at(4, UInt16.self) == 1 else { throw Failure.notALandmark }
            let count = Int(at(6, UInt16.self)), ids = Int(at(76, UInt16.self)), idsAt = Self.head + count * Self.row
            guard (1...8).contains(count), total >= idsAt + ids * 16 else { throw Failure.damaged }
            let origin = CLLocationCoordinate2D(latitude: at(16), longitude: at(8))
            let foot: Float = at(24), top: Float = at(28), reach: Float = at(32)
            let middle = three(36), step: Float = at(48), low = three(52), high = three(64)
            guard step.isFinite, step > 0, CLLocationCoordinate2DIsValid(origin) else { throw Failure.damaged }
            var levels: [Level] = []
            levels.reserveCapacity(count)
            for k in 0..<count {
                let r = Self.head + k * Self.row
                let n = Int(at(r, UInt32.self)), m = Int(at(r + 4, UInt32.self))
                let place = Int(at(r + 12, UInt32.self)), packed = Int(at(r + 16, UInt32.self)), rawLen = Int(at(r + 20, UInt32.self))
                guard n <= 1 << 20, m <= 1 << 22, m % 3 == 0, rawLen == n * 12 + m * 4, place <= total, packed <= total - place else { throw Failure.damaged }
                levels.append(Level(vertices: n, indices: m, error: at(r + 8), place: place..<(place + packed), raw: rawLen, wide: at(r + 24, UInt32.self) == 4))
            }
            var replaces: [String] = []
            replaces.reserveCapacity(ids)
            for i in 0..<ids { replaces.append("ID_" + UUID(uuid: at(idsAt + i * 16)).uuidString) }
            return (origin, foot, top, reach, middle, step, low, high, levels, replaces)
        }
        (origin, foot, top, reach, middle, step, low, high, levels, replaces) = parsed
        self.data = data
    }

    /// The corners and triangles of one level. In the file they are differences, byte by byte, and packed.
    func level(_ i: Int) throws -> (vertices: [LandmarkVertex], indices: [UInt32]) {
        guard levels.indices.contains(i) else { throw Failure.damaged }
        let l = levels[i], n = l.vertices, m = l.indices
        let raw = try [UInt8](unsafeUninitializedCapacity: l.raw) { out, filled in
            filled = data.withUnsafeBytes { all in
                guard let to = out.baseAddress, let base = all.baseAddress else { return 0 }
                return compression_decode_buffer(to, l.raw, base.assumingMemoryBound(to: UInt8.self) + l.place.lowerBound, l.place.count, nil, COMPRESSION_ZLIB)
            }
            guard filled == l.raw else { throw Failure.damaged }
        }
        let vertices = [LandmarkVertex](unsafeUninitializedCapacity: n) { out, filled in
            if n > 0 {
                let dst = out.baseAddress!
                raw.withUnsafeBufferPointer { rBuf in
                    let r = rBuf.baseAddress!
                    let p0 = r, p1 = r + n, p2 = r + n * 2, p3 = r + n * 3
                    let p4 = r + n * 4, p5 = r + n * 5, p6 = r + n * 6, p7 = r + n * 7
                    let p8 = r + n * 8, p9 = r + n * 9, p10 = r + n * 10, p11 = r + n * 11
                    var x: UInt16 = 0, y: UInt16 = 0, z: UInt16 = 0
                    var mat: UInt8 = 0, sh: UInt8 = 0, nx: UInt8 = 0, ny: UInt8 = 0, nz: UInt8 = 0, tone: UInt8 = 0
                    for k in 0..<n {
                        x &+= UInt16(p0[k]) | (UInt16(p1[k]) << 8)
                        y &+= UInt16(p2[k]) | (UInt16(p3[k]) << 8)
                        z &+= UInt16(p4[k]) | (UInt16(p5[k]) << 8)
                        mat &+= p6[k]; sh &+= p7[k]
                        nx &+= p8[k]; ny &+= p9[k]; nz &+= p10[k]; tone &+= p11[k]
                        dst[k] = LandmarkVertex(
                            x: Int16(bitPattern: x), y: Int16(bitPattern: y), z: Int16(bitPattern: z),
                            material: mat, shade: sh,
                            nx: Int8(bitPattern: nx), ny: Int8(bitPattern: ny), nz: Int8(bitPattern: nz),
                            tone: tone
                        )
                    }
                }
            }
            filled = n
        }
        var wrong = false
        let nU64 = UInt64(n)
        let indices = [UInt32](unsafeUninitializedCapacity: m) { out, filled in
            if m > 0 {
                let dst = out.baseAddress!
                raw.withUnsafeBufferPointer { rBuf in
                    let b = rBuf.baseAddress! + n * 12
                    let b0 = b, b1 = b + m, b2 = b + m * 2, b3 = b + m * 3
                    var last: Int64 = 0
                    for k in 0..<m {
                        let z = UInt32(b0[k]) | (UInt32(b1[k]) << 8) | (UInt32(b2[k]) << 16) | (UInt32(b3[k]) << 24)
                        last &+= Int64(z >> 1) ^ -Int64(z & 1)
                        if UInt64(bitPattern: last) >= nU64 { wrong = true; last = 0 }
                        dst[k] = UInt32(truncatingIfNeeded: last)
                    }
                }
            }
            filled = m
        }
        guard !wrong else { throw Failure.damaged }
        return (vertices, indices)
    }

    /// What a level covers, seen from above.
    func footprint(_ v: [LandmarkVertex], _ i: [UInt32]) -> Footprint? {
        let s = Self.stretch(latitude: origin.latitude)
        func at(_ k: Int) -> SIMD2<Double> { let c = v[Int(i[k])]; return SIMD2(Double(middle.x + step * Float(c.x)), Double(middle.y + step * Float(c.y))) * s }
        return Footprint(LocalFrame(origin), stride(from: 0, to: i.count - 2, by: 3).lazy.map { (at($0), at($0 + 1), at($0 + 2)) })
    }

    /// Whether 16 bits are enough for a level's corners.
    func isNarrow(_ i: Int) -> Bool { levels.indices.contains(i) && !levels[i].wide }

    /// The model is in true metres; the world's metres are those of Mercator's map, which takes the earth for a ball: 2 ‰ less to the east here
    /// and 1 ‰ more to the north. Models and the surveyed buildings round them only fit when both are stretched the same way.
    static func stretch(latitude: Double) -> SIMD2<Double> {
        let e2 = 0.0066943799901413165, s = sin(latitude * .pi / 180), w = 1 - e2 * s * s
        return SIMD2(w.squareRoot(), w * w.squareRoot() / (1 - e2))
    }
}

/// The list of the landmarks in the app (`landmarks.json`): where each stands and what it takes the place of, without opening its file.
nonisolated struct LandmarkIndex: Decodable, Sendable {
    struct Entry: Decodable, Sendable, Identifiable {
        let id: String, name: String, place: String
        let lat: Double, lon: Double
        let foot: Float, top: Float, reach: Float
        let bytes: Int
        let replaces: [String]
        /// Where the drawn land is lowered or raised for it.
        let ground: [Ground]?
        var origin: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    }

    /// Inside the polygon (longitude, latitude) the land is never higher than `max` and never lower than `min`, metres above the sea.
    struct Ground: Decodable, Sendable { let max: Double?, min: Double?, polygon: [[Double]] }

    /// A material's tones as `#RRGGBB`, how much of the sky it mirrors, and every how many metres of height a joint runs through it (0: none).
    struct Material: Decodable, Sendable {
        let name: String, light: String, dark: String, satellite: String
        let gloss: Float, course: Float

        /// Red, green and blue from 0 to 1, as written (sRGB).
        static func rgb(_ tone: String) -> SIMD3<Float>? {
            guard tone.count == 7, tone.first == "#", let v = UInt32(tone.dropFirst(), radix: 16) else { return nil }
            return SIMD3(Float(v >> 16 & 255), Float(v >> 8 & 255), Float(v & 255)) / 255
        }
    }

    let version: Int
    let materials: [Material]
    let landmarks: [Entry]

    init(_ data: Data) throws { self = try JSONDecoder().decode(Self.self, from: data) }

    var cuts: [LandCut] { landmarks.flatMap { $0.ground ?? [] }.compactMap { LandCut(most: $0.max, least: $0.min, polygon: $0.polygon) } }
}
