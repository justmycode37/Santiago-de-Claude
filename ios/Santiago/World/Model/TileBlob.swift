import Foundation

/// A decoded tile as it lies on the disk: a few blocks of plain numbers behind a short head, mapped into memory and copied
/// to the graphics chip as they are. A tile is decoded once; from then on it is only read.
///
/// "SNTW", the number of blocks, the length of the whole, 0, then of each block where it begins and how long it is (all
/// 32 bits, little-endian). Each block begins at a multiple of 16.
nonisolated struct TileBlob: Sendable {
    enum Failure: Error { case damaged }

    let data: Data
    private let blocks: [Range<Int>]
    private static let magic: UInt32 = 0x5754_4e53

    var count: Int { blocks.count }
    var bytes: Int { data.count }

    private init(data: Data, blocks: [Range<Int>]) {
        (self.data, self.blocks) = (data, blocks)
    }

    init(_ data: Data) throws {
        let total = data.count
        guard total >= 16 else { throw Failure.damaged }
        let blocks: [Range<Int>] = try data.withUnsafeBytes { raw in
            let magic = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            let n = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
            let size = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
            guard magic == Self.magic, size == total, n <= 64, total >= 16 + n * 8 else { throw Failure.damaged }
            var out: [Range<Int>] = []
            out.reserveCapacity(n)
            for i in 0..<n {
                let off = 16 + i * 8
                let at = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
                let len = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: off + 4, as: UInt32.self)))
                guard (at & 15) == 0, at <= total, len <= total - at else { throw Failure.damaged }
                out.append(at..<(at + len))
            }
            return out
        }
        self.data = data
        self.blocks = blocks
    }

    /// The numbers of one block, for as long as `body` runs. An array of another kind than was written is the caller's mistake.
    @inline(__always)
    func read<T: BitwiseCopyable, R>(_ i: Int, as type: T.Type = T.self, _ body: (UnsafeBufferPointer<T>) throws -> R) rethrows -> R {
        try data.withUnsafeBytes { all in
            guard i >= 0, i < blocks.count else { return try body(UnsafeBufferPointer(start: nil, count: 0)) }
            let r = blocks[i]
            guard !r.isEmpty else { return try body(UnsafeBufferPointer(start: nil, count: 0)) }
            return try UnsafeRawBufferPointer(rebasing: all[r]).withMemoryRebound(to: T.self, body)
        }
    }

    func array<T: BitwiseCopyable>(_ i: Int, as type: T.Type = T.self) -> [T] { read(i, as: type) { Array($0) } }
    /// The one value a block was written of; nil when it holds something else.
    func value<T: BitwiseCopyable>(_ i: Int, as type: T.Type = T.self) -> T? { read(i, as: type) { $0.count == 1 ? $0[0] : nil } }
    /// Where a block begins, bytes: the same on the graphics chip, where the whole tile is copied to.
    @inline(__always) func offset(_ i: Int) -> Int { i >= 0 && i < blocks.count ? blocks[i].lowerBound : 0 }
    @inline(__always) func size(_ i: Int) -> Int { i >= 0 && i < blocks.count ? blocks[i].count : 0 }

    struct Writer {
        private struct Entry {
            let count: Int
            let write: (UnsafeMutableRawPointer) -> Void
        }
        private var entries: [Entry] = []
        init() { entries.reserveCapacity(8) }

        mutating func add<T: BitwiseCopyable>(_ values: [T]) {
            let byteCount = values.count * MemoryLayout<T>.stride
            entries.append(Entry(count: byteCount) { dst in
                guard byteCount > 0 else { return }
                values.withUnsafeBytes { src in
                    if let base = src.baseAddress { dst.copyMemory(from: base, byteCount: byteCount) }
                }
            })
        }

        mutating func add<T: BitwiseCopyable>(value: T) {
            let byteCount = MemoryLayout<T>.stride
            entries.append(Entry(count: byteCount) { dst in
                withUnsafeBytes(of: value) { src in
                    if let base = src.baseAddress { dst.copyMemory(from: base, byteCount: byteCount) }
                }
            })
        }

        func blob() throws -> TileBlob {
            let n = entries.count
            guard n <= 64 else { throw Failure.damaged }
            let headerBytes = 16 + n * 8
            let first = (headerBytes + 15) & ~15
            var at = first
            var ranges: [Range<Int>] = []
            ranges.reserveCapacity(n)
            for e in entries {
                ranges.append(at..<(at + e.count))
                at = (at + e.count + 15) & ~15
            }
            guard at <= Int(UInt32.max), let raw = malloc(max(1, at)) else { throw Failure.damaged }
            raw.storeBytes(of: TileBlob.magic.littleEndian, toByteOffset: 0, as: UInt32.self)
            raw.storeBytes(of: UInt32(n).littleEndian, toByteOffset: 4, as: UInt32.self)
            raw.storeBytes(of: UInt32(at).littleEndian, toByteOffset: 8, as: UInt32.self)
            raw.storeBytes(of: UInt32(0), toByteOffset: 12, as: UInt32.self)
            for i in 0..<n {
                let r = ranges[i]
                raw.storeBytes(of: UInt32(r.lowerBound).littleEndian, toByteOffset: 16 + i * 8, as: UInt32.self)
                raw.storeBytes(of: UInt32(r.count).littleEndian, toByteOffset: 20 + i * 8, as: UInt32.self)
            }
            if first > headerBytes { memset(raw + headerBytes, 0, first - headerBytes) }
            for i in 0..<n {
                let r = ranges[i]
                if r.count > 0 { entries[i].write(raw + r.lowerBound) }
                let pad = (16 - (r.count & 15)) & 15
                if pad > 0 { memset(raw + r.upperBound, 0, pad) }
            }
            let data = Data(bytesNoCopy: raw, count: at, deallocator: .free)
            return TileBlob(data: data, blocks: ranges)
        }
    }
}
