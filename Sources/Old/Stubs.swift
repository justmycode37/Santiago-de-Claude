import CoreLocation
import CZlib
import Foundation
import simd
nonisolated enum GroundPages {
    static func rect(_ k: TileKey) -> MercatorRect { let n = Double(1 << Int(k.level)); return MercatorRect(west: Double(k.x) / n, north: Double(k.y) / n, east: Double(k.x + 1) / n, south: Double(k.y + 1) / n) }
}
nonisolated enum WorldWay: Sendable { case rail, road, path, rope }
nonisolated enum BridgeIndex {
    static func key(_ p: CLLocationCoordinate2D, _ level: Int) -> TileKey { let n = Double(1 << level); return TileKey(level, Int(LocalFrame.x(p.longitude) * n), Int(LocalFrame.y(p.latitude) * n)) }
}
nonisolated enum LandTree { static let share = 0.7, fade = 0.25 }
nonisolated struct TileKey: Hashable, Sendable { var level: Int32, x: Int32, y: Int32; init(_ level: Int, _ x: Int, _ y: Int) { (self.level, self.x, self.y) = (Int32(level), Int32(x), Int32(y)) } }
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
