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

/// A landmark modelled by hand (`apps/ios/scripts/landmarks`), with three levels of detail. The format is in `apps/ios/docs/landmarks.md`.
///
/// Reading the head costs nothing; a level is unpacked by `level(_:)`, off the main thread, with those that are coarser: they lie before it.
nonisolated struct LandmarkFile: Sendable {
    enum Failure: Error { case notALandmark, damaged }

    struct Level: Sendable, Equatable {
        /// Corners and numbers of corners (three a triangle).
        let vertices: Int, indices: Int
        /// How far the level strays from the building, metres: drawn while that is under a pixel or so.
        let error: Float
        /// How many places its corners stand at, how many looks (material, tone, normal) they have, and how often the look changes from one to the next.
        fileprivate let places: Int, changes: Int, looks: Int
        /// Where its columns lie once all is unpacked.
        fileprivate let columns: Range<Int>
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
    private let data: Data, packed: Range<Int>

    private static let head = 84, row = 24
    /// The most a file may unpack to, bytes: some four times the largest. No head can make the reader take more memory than that for it.
    static let limit = 1 << 22

    init(_ data: Data) throws {
        guard data.count >= Self.head else { throw Failure.notALandmark }
        func at<T: BitwiseCopyable>(_ i: Int, _: T.Type = T.self) -> T {
            data.withUnsafeBytes { $0.loadUnaligned(
                fromByteOffset: i,
                as: T.self
            ) }
        }
        func three(_ i: Int) -> SIMD3<Float> {
            SIMD3(at(i), at(i + 4), at(i + 8))
        }
        guard at(0, UInt32.self) == 0x314d_4c53, at(4, UInt16.self) == 2 else { throw Failure.notALandmark }
        let count = Int(at(6, UInt16.self)), ids = Int(at(76, UInt16.self)), idsAt = Self.head + count * Self.row,
            from = idsAt + ids * 16
        packed = from ..< from + Int(at(80, UInt32.self))
        guard (1 ... 8).contains(count), data.count >= packed.upperBound else { throw Failure.damaged }
        origin = CLLocationCoordinate2D(latitude: at(16), longitude: at(8))
        (foot, top, reach) = (at(24), at(28), at(32))
        (middle, step, low, high) = (three(36), at(48), three(52), three(64))
        guard step.isFinite, step > 0, CLLocationCoordinate2DIsValid(origin) else { throw Failure.damaged }
        var end = 0
        levels = try (0 ..< count).reversed().map { k -> Level in
            func number(_ i: Int) -> Int {
                Int(at(Self.head + k * Self.row + i, UInt32.self))
            }
            let n = number(0), m = number(4), places = number(12), changes = number(16), looks = number(20)
            guard m % 3 == 0, places <= n, changes <= n, looks <= changes else { throw Failure.damaged }
            let from = end
            end += 5 * n + 6 * places + 3 * changes + 5 * looks + 3 * m
            return Level(
                vertices: n,
                indices: m,
                error: at(Self.head + k * Self.row + 8),
                places: places,
                changes: changes,
                looks: looks,
                columns: from ..< end
            )
        }.reversed()
        guard end <= Self.limit else { throw Failure.damaged }
        replaces = (0 ..< ids).map { i in "ID_" + UUID(uuid: at(idsAt + i * 16)).uuidString }
        self.data = data
    }

    /// The corners and triangles of one level.
    func level(_ i: Int) throws -> (vertices: [LandmarkVertex], indices: [UInt32]) {
        guard levels.indices.contains(i) else { throw Failure.damaged }
        let l = levels[i], n = l.vertices, all = l.columns.upperBound
        let raw = try [UInt8](unsafeUninitializedCapacity: all) { out, filled in
            filled = data.withUnsafeBytes { bytes in
                let from = UnsafeRawBufferPointer(rebasing: bytes[packed])
                guard let to = out.baseAddress, let p = from.baseAddress else { return 0 }
                // (as a stream, for it may stop before the end: the finer levels come last)
                var s = compression_stream(
                    dst_ptr: to,
                    dst_size: 0,
                    src_ptr: p.assumingMemoryBound(to: UInt8.self),
                    src_size: 0,
                    state: nil
                )
                guard compression_stream_init(&s, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK
                else { return 0 }
                defer { compression_stream_destroy(&s) }
                (s.dst_ptr, s.dst_size, s.src_ptr, s.src_size) = (
                    to,
                    all,
                    p.assumingMemoryBound(to: UInt8.self),
                    from.count
                )
                return compression_stream_process(&s, 0) == COMPRESSION_STATUS_ERROR ? 0 : all - s.dst_size
            }
            guard filled == all else { throw Failure.damaged }
        }
        return try raw.withUnsafeBufferPointer { all in
            var columns = Columns(all: UnsafeBufferPointer(rebasing: all[l.columns]))
            let place = try columns.numbers(n, under: l.places), xyz = columns.places(l.places)
            let change = columns.next(n), look = try columns.numbers(l.changes, under: l.looks),
                looks = columns.looks(l.looks), light = columns.next(n)
            var turn = -1, shade: UInt8 = 0
            let vertices = try [LandmarkVertex](unsafeUninitializedCapacity: n) { out, filled in
                for k in 0 ..< n {
                    if change[k] != 0 { turn += 1 }
                    guard look.indices.contains(turn) else { throw Failure.damaged }
                    var v = looks[Int(look[turn])]
                    shade &+= light[k]
                    (v.x, v.y, v.z) = xyz[Int(place[k])]
                    v.shade = UInt8(Int(shade & 63) * 255 / 63)
                    out.initializeElement(at: k, to: v)
                }
                filled = n
            }
            return (vertices, try columns.numbers(l.indices, under: n))
        }
    }

    /// A level as it lies in the file: column by column, each place and each look once, both in the order in which the corners use them.
    private struct Columns {
        let all: UnsafeBufferPointer<UInt8>
        private var at = 0

        init(all: UnsafeBufferPointer<UInt8>) {
            self.all = all
        }

        mutating func next(_ n: Int) -> UnsafeBufferPointer<UInt8> {
            defer { at += n }
            return UnsafeBufferPointer(rebasing: all[at ..< at + n])
        }

        /// Three bytes each, the low ones of all first: 0 for a new number, one more than the highest so far, else how far below that it is.
        mutating func numbers(_ n: Int, under limit: Int) throws -> [UInt32] {
            let low = next(n), middle = next(n), high = next(n)
            var new = 0, wrong = false
            let a = [UInt32](unsafeUninitializedCapacity: n) { out, filled in
                for k in 0 ..< n {
                    let below = Int(low[k]) | Int(middle[k]) << 8 | Int(high[k]) << 16
                    var v = new - below
                    if below == 0 { new += 1 }
                    if v < 0 || v >= limit { wrong = true; v = 0 }
                    out.initializeElement(at: k, to: UInt32(v))
                }
                filled = n
            }
            guard !wrong else { throw Failure.damaged }
            return a
        }

        /// Differences to the one before, as is what follows here.
        mutating func places(_ n: Int) -> [(Int16, Int16, Int16)] {
            let p = (0 ..< 6).map { _ in next(n) }
            var x: Int16 = 0, y: Int16 = 0, z: Int16 = 0
            return (0 ..< n).map { k in
                func step(_ i: Int) -> Int16 {
                    Int16(bitPattern: UInt16(p[i][k]) | UInt16(p[i + 1][k]) << 8)
                }
                x &+= step(0); y &+= step(2); z &+= step(4)
                return (x, y, z)
            }
        }

        mutating func looks(_ n: Int) -> [LandmarkVertex] {
            let material = next(n), tone = next(n), nx = next(n), ny = next(n), nz = next(n)
            var v = LandmarkVertex(x: 0, y: 0, z: 0, material: 0, shade: 0, nx: 0, ny: 0, nz: 0, tone: 0)
            func turn(_ a: Int8, _ by: UInt8) -> Int8 {
                Int8(bitPattern: UInt8(bitPattern: a) &+ by)
            }
            return (0 ..< n).map { k in
                v.material &+= material[k]; v.tone &+= tone[k]
                (v.nx, v.ny, v.nz) = (turn(v.nx, nx[k]), turn(v.ny, ny[k]), turn(v.nz, nz[k]))
                return v
            }
        }
    }

    /// What a level covers, seen from above.
    func footprint(_ v: [LandmarkVertex], _ i: [UInt32]) -> Footprint? {
        let s = Self.stretch(latitude: origin.latitude)
        func at(_ k: Int) -> SIMD2<Double> {
            let c = v[Int(i[k])]; return SIMD2(
                Double(middle.x + step * Float(c.x)),
                Double(middle.y + step * Float(c.y))
            ) * s
        }
        return Footprint(
            LocalFrame(origin),
            stride(from: 0, to: i.count - 2, by: 3).lazy.map { (at($0), at($0 + 1), at($0 + 2)) }
        )
    }

    /// Whether 16 bits are enough for a level's corners. The last of their numbers, 0xffff, names none: Metal begins a new strip there.
    func isNarrow(_ i: Int) -> Bool {
        levels.indices.contains(i) && levels[i].vertices < 1 << 16
    }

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
        func covers(_ place: Footprint?) -> Footprint? {
            bridge == true ? nil : place
        }
        var origin: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }

        /// The box the whole model stands in, metres from its origin, z above the sea. How deep it goes its file says: a castle's walls reach
        /// far below the ground at its origin, a bridge's piers too. Until the file is read, the box ends a little under the foot.
        func box(_ file: LandmarkFile?) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
            let r = Double(reach) * 1.002 // (drawn, it is up to 1.6 ‰ longer: `LandmarkFile.stretch`)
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
        static func key(_ piece: UInt32, _ end: Int) -> UInt64 {
            UInt64(piece) << 1 | UInt64(end)
        }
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

    init(_ data: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: data)
    }

    /// Where the decks of its bridges end, by `End.key`.
    var ends: [UInt64: End] { Dictionary(landmarks.flatMap { $0.ends ?? [] }.compactMap { e in
        e.key.map { ($0, e) }
    }) { a, _ in a } }
    var cuts: [LandCut] { landmarks.flatMap { $0.ground ?? [] }.compactMap { LandCut(
        most: $0.max,
        least: $0.min,
        polygon: $0.polygon
    ) } }
}
