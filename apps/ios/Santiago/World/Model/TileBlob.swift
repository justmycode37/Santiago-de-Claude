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

    init(_ data: Data) throws {
        func word(_ i: Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(
                fromByteOffset: i * 4,
                as: UInt32.self
            ))) }
        }
        guard data.count >= 16, word(0) == Self.magic, word(2) == data.count, word(1) <= 64,
              data.count >= 16 + word(1) * 8 else { throw Failure.damaged }
        blocks = try (0 ..< word(1)).map { i in
            let at = word(4 + i * 2), n = word(5 + i * 2)
            guard at % 16 == 0, at + n <= data.count else { throw Failure.damaged }
            return at ..< at + n
        }
        self.data = data
    }

    /// The numbers of one block, for as long as `body` runs. An array of another kind than was written is the caller's mistake.
    func read<T: BitwiseCopyable, R>(_ i: Int, as type: T.Type = T.self,
                                     _ body: (UnsafeBufferPointer<T>) throws -> R) rethrows -> R
    {
        try data.withUnsafeBytes { all in
            guard blocks.indices.contains(i), !blocks[i].isEmpty else { return try body(UnsafeBufferPointer(
                start: nil,
                count: 0
            )) }
            return try UnsafeRawBufferPointer(rebasing: all[blocks[i]]).withMemoryRebound(to: T.self, body)
        }
    }

    func array<T: BitwiseCopyable>(_ i: Int, as type: T.Type = T.self) -> [T] {
        read(i, as: type) { Array($0) }
    }
    /// The one value a block was written of; nil when it holds something else.
    func value<T: BitwiseCopyable>(_ i: Int,
                                   as type: T.Type = T.self) -> T?
    {
        read(i, as: type) { $0.count == 1 ? $0[0] : nil }
    }
    /// Where a block begins, bytes: the same on the graphics chip, where the whole tile is copied to.
    func offset(_ i: Int) -> Int {
        blocks.indices.contains(i) ? blocks[i].lowerBound : 0
    }
    func size(_ i: Int) -> Int {
        blocks.indices.contains(i) ? blocks[i].count : 0
    }

    struct Writer {
        private var blocks: [Data] = []
        init() {}
        mutating func add<T: BitwiseCopyable>(_ values: [T]) {
            blocks.append(values.withUnsafeBytes { Data($0) })
        }
        mutating func add<T: BitwiseCopyable>(value: T) {
            add([value])
        }

        func blob() throws -> TileBlob {
            var head: [UInt32] = [TileBlob.magic, UInt32(blocks.count), 0, 0],
                at = (16 + blocks.count * 8 + 15) / 16 * 16
            let first = at
            for b in blocks {
                head += [UInt32(at), UInt32(b.count)]
                at = (at + b.count + 15) / 16 * 16
            }
            head[2] = UInt32(at)
            var out = Data(capacity: at)
            head.withUnsafeBytes { out.append(contentsOf: $0) }
            out.append(Data(count: first - out.count))
            for b in blocks {
                out.append(b)
                out.append(Data(count: (16 - b.count % 16) % 16))
            }
            return try TileBlob(out)
        }
    }
}
