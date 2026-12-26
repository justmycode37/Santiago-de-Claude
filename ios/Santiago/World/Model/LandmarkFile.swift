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
        guard data.count >= Self.head else { throw Failure.notALandmark }
        func at<T: BitwiseCopyable>(_ i: Int, _: T.Type = T.self) -> T { data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: T.self) } }
        func three(_ i: Int) -> SIMD3<Float> { SIMD3(at(i), at(i + 4), at(i + 8)) }
        guard at(0, UInt32.self) == 0x314d_4c53, at(4, UInt16.self) == 1 else { throw Failure.notALandmark }
        let count = Int(at(6, UInt16.self)), ids = Int(at(76, UInt16.self)), idsAt = Self.head + count * Self.row
        guard (1...8).contains(count), data.count >= idsAt + ids * 16 else { throw Failure.damaged }
        origin = CLLocationCoordinate2D(latitude: at(16), longitude: at(8))
        (foot, top, reach) = (at(24), at(28), at(32))
        (middle, step, low, high) = (three(36), at(48), three(52), three(64))
        guard step.isFinite, step > 0, CLLocationCoordinate2DIsValid(origin) else { throw Failure.damaged }
        levels = try (0..<count).map { k in
            let r = Self.head + k * Self.row, n = Int(at(r, UInt32.self)), m = Int(at(r + 4, UInt32.self)), place = Int(at(r + 12, UInt32.self)), packed = Int(at(r + 16, UInt32.self)), raw = Int(at(r + 20, UInt32.self))
            guard n <= 1 << 20, m <= 1 << 22, m % 3 == 0, raw == n * 12 + m * 4, place + packed <= data.count else { throw Failure.damaged }
            return Level(vertices: n, indices: m, error: at(r + 8), place: place..<place + packed, raw: raw, wide: at(r + 24, UInt32.self) == 4)
        }
        replaces = (0..<ids).map { i in "ID_" + UUID(uuid: at(idsAt + i * 16)).uuidString }
        self.data = data
    }

    /// The corners and triangles of one level. In the file they are differences, byte by byte, and packed.
    func level(_ i: Int) throws -> (vertices: [LandmarkVertex], indices: [UInt32]) {
        guard levels.indices.contains(i) else { throw Failure.damaged }
        let l = levels[i], n = l.vertices, m = l.indices
        let raw = try [UInt8](unsafeUninitializedCapacity: l.raw) { out, filled in
            filled = data.withUnsafeBytes { all in
                let from = UnsafeRawBufferPointer(rebasing: all[l.place])
                guard let to = out.baseAddress, let p = from.baseAddress else { return 0 }
                return compression_decode_buffer(to, l.raw, p.assumingMemoryBound(to: UInt8.self), from.count, nil, COMPRESSION_ZLIB)
            }
            guard filled == l.raw else { throw Failure.damaged }
        }
        let vertices = [LandmarkVertex](unsafeUninitializedCapacity: n) { out, filled in
            var v = LandmarkVertex(x: 0, y: 0, z: 0, material: 0, shade: 0, nx: 0, ny: 0, nz: 0, tone: 0)
            raw.withUnsafeBufferPointer { r in
                func step(_ plane: Int, _ k: Int) -> Int16 { Int16(bitPattern: UInt16(r[plane * n + k]) | UInt16(r[(plane + 1) * n + k]) << 8) }
                func turn(_ a: Int8, _ plane: Int, _ k: Int) -> Int8 { Int8(bitPattern: UInt8(bitPattern: a) &+ r[plane * n + k]) }
                for k in 0..<n {
                    v.x &+= step(0, k); v.y &+= step(2, k); v.z &+= step(4, k)
                    v.material &+= r[6 * n + k]; v.shade &+= r[7 * n + k]; v.tone &+= r[11 * n + k]
                    v.nx = turn(v.nx, 8, k); v.ny = turn(v.ny, 9, k); v.nz = turn(v.nz, 10, k)
                    out.initializeElement(at: k, to: v)
                }
            }
            filled = n
        }
        var last: Int64 = 0, wrong = false
        let indices = [UInt32](unsafeUninitializedCapacity: m) { out, filled in
            raw.withUnsafeBufferPointer { r in
                let b = n * 12
                for k in 0..<m {
                    let z = UInt32(r[b + k]) | UInt32(r[b + m + k]) << 8 | UInt32(r[b + 2 * m + k]) << 16 | UInt32(r[b + 3 * m + k]) << 24
                    last += z & 1 == 0 ? Int64(z >> 1) : -Int64(z >> 1) - 1
                    if last < 0 || last >= Int64(n) { wrong = true; last = 0 }
                    out.initializeElement(at: k, to: UInt32(last))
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
        /// A bridge that has its rails itself: metres they go from the origin. A station leaves its own out there.
        let rails: Float?
        /// Where the drawn land is lowered or raised for it.
        let ground: [Ground]?
        /// It stands for bridges of the survey: the houses under it are there as well, and none of them is the one it stands for.
        let bridge: Bool?
        /// Where its deck ends on the land.
        let ends: [End]?
        /// Where the plain buildings go by their place, too, if the survey has other numbers today.
        func covers(_ place: Footprint?) -> Footprint? { bridge == true ? nil : place }
        var origin: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }

        /// The box the whole model stands in, metres from its origin, z above the sea. How deep it goes its file says: a castle's walls reach
        /// far below the ground at its origin, a bridge's piers too. Until the file is read, the box ends a little under the foot.
        func box(_ file: LandmarkFile?) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
            let r = Double(reach) * 1.002       // (drawn, it is up to 1.6 ‰ longer: `LandmarkFile.stretch`)
            return (SIMD3(-r, -r, Double(file?.low.z ?? foot - 15)), SIMD3(r, r, Double(top)))
        }
    }

    /// The end of a bridge's deck on the land, read from the model (`scripts/landmarks/kit/ends.py`): metres from the survey's line there, to the left and to the right of one who walks off the bridge.
    struct End: Decodable, Sendable, Equatable {
        /// The first eight digits of the piece's id; whether it is the beginning of its line (0) or its end.
        let piece: String, end: Int
        /// To the edges of the deck, and to those of the street or the track on it (0: a path is as wide as its deck).
        let deck: SIMD2<Double>, way: SIMD2<Double>
        /// How much higher than the end of the survey's line it is at its left edge, at the way's, in the middle, at the way's right edge, and at its own.
        var rise: [Double]? = nil
        /// That in the middle 8 m before the end, if it is another there.
        var back: Double? = nil
        /// Metres the deck goes on beyond the line; how much the way behind it turns to the left in a metre (nil: as the line does).
        var on: Double? = nil, bend: Double? = nil
        /// By this it is found: the piece, and which of its ends.
        static func key(_ piece: UInt32, _ end: Int) -> UInt64 { UInt64(piece) << 1 | UInt64(end) }
        var key: UInt64? { UInt32(piece, radix: 16).map { Self.key($0, end) } }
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

    /// The materials of what runs over a bridge, in the order of `wayTone` in the shaders: drawn, they have its colours, not their own.
    static let ways = ["ballast", "rail", "road", "road-edge", "motorway", "motorway-edge", "rail-in-road"]

    let version: Int
    let materials: [Material]
    let landmarks: [Entry]

    init(_ data: Data) throws { self = try JSONDecoder().decode(Self.self, from: data) }

    /// Where the decks of its bridges end, by `End.key`.
    var ends: [UInt64: End] { Dictionary(landmarks.flatMap { $0.ends ?? [] }.compactMap { e in e.key.map { ($0, e) } }) { a, _ in a } }
    var cuts: [LandCut] { landmarks.flatMap { $0.ground ?? [] }.compactMap { LandCut(most: $0.max, least: $0.min, polygon: $0.polygon) } }
}
