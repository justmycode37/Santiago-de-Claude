import CoreLocation
import CZlib
import Foundation
import simd
nonisolated enum GroundPages {
    static func rect(_ k: TileKey) -> MercatorRect { let n = Double(1 << Int(k.level)); return MercatorRect(west: Double(k.x) / n, north: Double(k.y) / n, east: Double(k.x + 1) / n, south: Double(k.y + 1) / n) }
}
nonisolated enum WorldWay: Sendable { case rail, road, path, rope }
nonisolated enum LandmarkIndex {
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
}
nonisolated extension NSData {
    enum Packing { case zlib }
    func decompressed(using: Packing) throws -> NSData {
        var z = z_stream(), out = Data(), room = [UInt8](repeating: 0, count: 1 << 18)
        guard inflateInit2_(&z, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw CocoaError(.fileReadCorruptFile) }
        defer { inflateEnd(&z) }
        var bytes = [UInt8](self as Data), end = Z_OK
        let n = bytes.count
        try bytes.withUnsafeMutableBufferPointer { b in
            z.next_in = b.baseAddress; z.avail_in = UInt32(n)
            while end == Z_OK {
                let size = room.count
                let got = room.withUnsafeMutableBufferPointer { r -> Int in z.next_out = r.baseAddress; z.avail_out = UInt32(size); end = inflate(&z, Z_NO_FLUSH); return size - Int(z.avail_out) }
                out.append(contentsOf: room[..<got])
                if got == 0 { break }
            }
        }
        guard end == Z_STREAM_END else { throw CocoaError(.fileReadCorruptFile) }
        return out as NSData
    }
    func compressed(using: Packing) throws -> NSData {
        var z = z_stream(), bytes = [UInt8](self as Data)
        guard deflateInit2_(&z, 1, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { deflateEnd(&z) }
        let n = bytes.count
        var room = [UInt8](repeating: 0, count: n + n / 100 + 1000)
        let size = room.count
        bytes.withUnsafeMutableBufferPointer { b in room.withUnsafeMutableBufferPointer { r in z.next_in = b.baseAddress; z.avail_in = UInt32(n); z.next_out = r.baseAddress; z.avail_out = UInt32(size); _ = deflate(&z, Z_FINISH) } }
        return Data(room[..<(size - Int(z.avail_out))]) as NSData
    }
}

nonisolated enum WorldAnchor { static let clearance = 15.0, roomBehind = 40.0 }
nonisolated enum LandSource { static let inside = 9 }
nonisolated struct DatedSet: Sendable { struct Now: Sendable { let day = 0, version = "" }; let now = Now(); static let land = DatedSet() }
nonisolated final class WorldIndex: Sendable { static let app: WorldIndex? = nil; func landTable(day: Int, version: String) -> Set<TileKey>? { nil } }
nonisolated enum StationLevel: Int, CaseIterable, Sendable { case near, middle, far }
