import Compression
import Foundation
import simd

/// A corner of a vehicle's model as it lies in the file and on the graphics chip: 16 bytes.
nonisolated struct VehicleCorner: BitwiseCopyable, Equatable, Sendable {
    /// Millimetres from the car's middle to its front and to its left, and above the rail.
    var x: Int16, y: Int16, z: Int16
    /// 0 the painted picture, 1 one plain colour, 2 a lamp at the front, 3 one at the rear.
    var material: UInt8
    /// How open to the sky it is, 255 = fully.
    var open: UInt8
    /// Where the face looks, 127 = 1.
    var nx: Int8, ny: Int8, nz: Int8
    /// 0: it goes with the car; else it stays level however steep the way is, and turns about that one of the car's axles (`Head.Car.turns`).
    var turns: UInt8
    /// Its place in the page, 65535 = 1; for a plain colour red and green, blue and gloss.
    var u: UInt16, v: UInt16
}

/// A kind of vehicle with its cars, modelled by hand (`apps/ios/scripts/vehicles`): shapes in two levels, and what is painted on them. The format is in
/// `apps/ios/docs/vehicles.md`. Reading the head costs little; the rest is unpacked by `page` and `levels`, off the main thread.
nonisolated struct VehicleModel: Sendable {
    enum Failure: Error { case notAVehicle, damaged }

    struct Head: Decodable, Sendable {
        struct Page: Decodable, Sendable { let data: [Int], levels: [Int] }
        struct Level: Decodable, Sendable { let corners: Int, numbers: Int }
        struct Faces: Decodable,
            Sendable { let side: [Float], roof: [Float], left: [Float]?, front: [Float]?, rear: [Float]? }
        struct Turns: Decodable, Sendable { let x: [Float], z: Float }
        struct Car: Decodable, Sendable {
            let name: String, length: Float, width: Float, height: Float, floor: Float
            /// How far the front leans back up to the roof, metres.
            let lean: Float
            let page: Int
            /// What joins it to the next car: half of a rubber gangway's … width, and from which height to which; 0: nothing.
            let join: [Float], faces: Faces, lods: [Level]
            /// What turns to stay level, four at most: how far before the car's middle each axle is, and how high all of them are.
            let turns: Turns?
            /// The car from straight above, a PNG with its front to the right: `VehicleModel.room` metres of nothing all round it.
            let top: [Int]
        }
        /// All shapes: every car’s levels, one after the other.
        let id: String, pages: [Page], shapes: [Int], cars: [Car]
    }

    /// Pixels of a page each way, and of a block of its (ASTC).
    static let page = 1024, block = 6
    /// How many levels a page has, each half as large as the one before.
    static let levels = 8
    static let room = 0.45
    /// Pages lie on the graphics chip in pieces of so many (3.8 MB each), and there are so many pieces at most. One page holds a whole tram, or some coaches of a train.
    static let layers = 6, pieces = 10

    let head: Head
    private let data: Data, start: Int

    init(_ data: Data) throws {
        guard data.count > 8, data.prefix(4).elementsEqual("SVM2".utf8) else { throw Failure.notAVehicle }
        let n = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) })
        guard n > 0, 8 + n <= data.count else { throw Failure.damaged }
        let head = try JSONDecoder().decode(
            Head.self,
            from: data.subdata(in: data.startIndex + 8 ..< data.startIndex + 8 + n)
        )
        guard head.cars.flatMap(\.lods)
            .allSatisfy({
                (1 ..< 1 << 16).contains($0.corners) && (0 ..< 1 << 20).contains($0.numbers) && $0.numbers % 3 == 0 })
        else { throw Failure.damaged }
        guard head.cars
            .allSatisfy({
                $0.lods.count == 2 && $0.join.count == 3 && head.pages.indices
                    .contains($0.page) && ($0.turns?.x.count ?? 0) <= 4 && $0.length > 0 && $0.width > 0 && $0
                    .floor >= 0 && $0
                    .height > $0.floor
                    &&
                    ([$0.faces.side, $0.faces.roof] + [$0.faces.left, $0.faces.front, $0.faces.rear]
                        .compactMap { $0 })
                    .allSatisfy { $0.count == 4 } }) else { throw Failure.damaged }
        guard head.pages.allSatisfy({ $0.levels.count == Self.levels }) else { throw Failure.damaged }
        (self.head, self.data, start) = (head, data, 8 + n)
    }

    /// Bytes a page has with all its smaller levels.
    static func bytes(_ p: Head.Page) -> Int {
        p.levels.reduce(0, +)
    }

    /// All levels of a page, one after the other.
    func page(_ i: Int) throws -> [UInt8] {
        let p = head.pages[i], raw = try unpack(p.data, COMPRESSION_LZMA)
        guard p.levels.enumerated()
            .allSatisfy({ k, n in
                let side = (Self.page >> k + Self.block - 1) / Self.block; return n == side * side * 16 }),
            raw.count == Self.bytes(p) else { throw Failure.damaged }
        return raw
    }

    /// Of each car both levels: the corners and, after them, the numbers of the corners (three a triangle, 2 bytes each).
    func levels() throws -> [[[UInt8]]] {
        let raw = try unpack(head.shapes, COMPRESSION_ZLIB)
        func size(_ l: Head.Level) -> Int {
            l.corners * MemoryLayout<VehicleCorner>.stride + l.numbers * 2
        }
        guard raw.count == head.cars.flatMap(\.lods).reduce(0, { $0 + size($1) }) else { throw Failure.damaged }
        return try raw.withUnsafeBufferPointer { r in
            var at = 0
            return try head.cars.map { try $0.lods.map { l in
                defer { at += size(l) }
                return try Self.level(r.baseAddress! + at, l)
            } }
        }
    }

    /// In the file a level lies in columns, which packs to half: the first bytes of all corners, their second bytes, … (each of a corner's eight 16-bit words is what it adds to the
    /// corner before), then those of the numbers (how far each is below the highest so far).
    private static func level(_ r: UnsafePointer<UInt8>, _ l: Head.Level) throws -> [UInt8] {
        let n = l.corners, m = l.numbers, all = n * MemoryLayout<VehicleCorner>.stride, low = r + all, high = low + m
        return try [UInt8](unsafeUninitializedCapacity: all + m * 2) { out, filled in
            let o = UnsafeMutableRawPointer(out.baseAddress!)
            for w in 0 ..< 8 {
                let a = r + 2 * w * n, b = a + n
                var was: UInt16 = 0
                for i in 0 ..< n {
                    was &+= UInt16(a[i]) | UInt16(b[i]) << 8
                    o.storeBytes(of: was, toByteOffset: i * 16 + w * 2, as: UInt16.self)
                }
            }
            var top = 0
            for i in 0 ..< m {
                let k = (top - (Int(low[i]) | Int(high[i]) << 8)) & 0xFFFF
                guard k < n else { throw Failure.damaged }
                o.storeBytes(of: UInt16(k), toByteOffset: all + i * 2, as: UInt16.self)
                top = max(top, k)
            }
            filled = all + m * 2
        }
    }

    func top(_ car: Int) throws -> Data {
        let place = try checked(head.cars[car].top), at = data.startIndex + start + place[0]
        return data.subdata(in: at ..< at + place[1])
    }

    /// Where a part lies, how long it is, and how long unpacked; what is not in the file is refused.
    private func checked(_ place: [Int]) throws -> [Int] {
        guard place.count == 3, place[0] >= 0, place[1] > 0, place[2] > 0, place[2] <= 8 << 20,
              place[1] <= data.count - start, place[0] <= data.count - start - place[1] else { throw Failure.damaged }
        return place
    }

    private func unpack(_ part: [Int], _ way: compression_algorithm) throws -> [UInt8] {
        let place = try checked(part)
        return try [UInt8](unsafeUninitializedCapacity: place[2]) { out, filled in
            filled = data.withUnsafeBytes { all in
                compression_decode_buffer(
                    out.baseAddress!,
                    place[2],
                    all.baseAddress!.assumingMemoryBound(to: UInt8.self) + start + place[0],
                    place[1],
                    nil,
                    way
                )
            }
            guard filled == place[2] else { throw Failure.damaged }
        }
    }
}
