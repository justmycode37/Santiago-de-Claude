import Foundation

/// The survey files start with a four-byte tag, version and unpacked byte count. In the payload,
/// a fixed number of counts precedes the columns, each with its length in bytes. The caller keeps
/// the payload alive through withUnsafeBytes and must check isAtTheEnd before using the result.
nonisolated struct WorldColumns {
    static func unpack(
        _ file: Data, tag: String, version: Int, header: Int, limit: Int,
        using algorithm: NSData.CompressionAlgorithm = .zlib
    ) -> Data? {
        guard file.count > 12, file.starts(with: tag.utf8) else { return nil }
        let (v, size) = file.withUnsafeBytes { (
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))),
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        ) }
        guard v == version, size > header, size < limit,
              let raw = try? (file.subdata(in: file.startIndex + 12 ..< file.endIndex) as NSData)
                  .decompressed(using: algorithm) as Data, raw.count == size else { return nil }
        return raw
    }

    private let all: UnsafeRawBufferPointer
    private var at = 0, end: Int
    private(set) var isBroken = false
    var columnComplete: Bool { !isBroken && at == end }
    var isAtTheEnd: Bool { columnComplete && end == all.count }

    init(_ all: UnsafeRawBufferPointer, header: Int) {
        self.all = all
        end = min(header, all.count)
    }

    mutating func next() {
        guard columnComplete, at + 4 <= all.count else { isBroken = true; return }
        end += 4
        let length = Int(word())
        guard length <= all.count - at else { isBroken = true; return }
        end += length
    }

    @inline(__always) mutating func word() -> UInt32 {
        guard at + 4 <= end else { isBroken = true; return 0 }
        defer { at += 4 }
        return UInt32(littleEndian: all.loadUnaligned(fromByteOffset: at, as: UInt32.self))
    }

    @inline(__always) mutating func byte() -> UInt8 {
        guard at < end else { isBroken = true; return 0 }
        defer { at += 1 }
        return all[at]
    }

    mutating func rest() -> UnsafeRawBufferPointer {
        defer { at = end }
        return UnsafeRawBufferPointer(rebasing: all[at ..< end])
    }

    @inline(__always) mutating func number() -> Int {
        var out = 0, shift = 0
        while at < end, shift <= 28 {
            let b = all[at]
            at += 1
            out |= Int(b & 127) << shift
            if b < 128 { return out }
            shift += 7
        }
        isBroken = true
        return 0
    }

    @inline(__always) mutating func signed() -> Int {
        let v = number()
        return v >> 1 ^ -(v & 1)
    }

    /// Each number takes at least one byte. Check the count before allocating the result.
    mutating func next(_ n: Int, folded: Bool = false) -> [Int] {
        next()
        guard !isBroken, n <= end - at else { isBroken = true; return [] }
        var out = [Int](repeating: 0, count: n)
        for i in 0 ..< n { out[i] = folded ? signed() : number() }
        isBroken = isBroken || at != end
        return isBroken ? [] : out
    }
}
