// LOGIC_TEST
// Baseline snapshot of the unmodified decoders (from origin/ios2/map-3d-review @ e768b3188)
// kept in tests only for alternating A/B benchmarking and output-equivalence verification.
import Compression
import CoreGraphics
import CoreLocation
import Foundation
import ImageIO
import simd
@testable import Santiago

nonisolated enum OldDecode {
    static func vectorTileFromBlob(_ blob: TileBlob, names: Set<String>) -> VectorTile? {
        let packed = blob.read(0, as: UInt8.self) { Data($0) }
        return (try? (packed as NSData).decompressed(using: .lzfse) as Data).flatMap { try? VectorTile($0, names: names) }
    }

    static func vectorOnlyBlob(_ data: Data, names: Set<String>) throws -> TileBlob? {
        guard !data.isEmpty else { return nil }
        let filtered = try VectorTile.only(names, of: data)
        var w = TileBlob.Writer()
        w.add([UInt8](try (filtered as NSData).compressed(using: .lzfse) as Data))
        return try w.blob()
    }
    // MARK: - TileBlob (baseline snapshot)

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
            func word(_ i: Int) -> Int { data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))) } }
            guard data.count >= 16, word(0) == Self.magic, word(2) == data.count, word(1) <= 64, data.count >= 16 + word(1) * 8 else { throw Failure.damaged }
            blocks = try (0..<word(1)).map { i in
                let at = word(4 + i * 2), n = word(5 + i * 2)
                guard at % 16 == 0, at + n <= data.count else { throw Failure.damaged }
                return at..<at + n
            }
            self.data = data
        }

        /// The numbers of one block, for as long as `body` runs. An array of another kind than was written is the caller's mistake.
        func read<T: BitwiseCopyable, R>(_ i: Int, as type: T.Type = T.self, _ body: (UnsafeBufferPointer<T>) throws -> R) rethrows -> R {
            try data.withUnsafeBytes { all in
                guard blocks.indices.contains(i), !blocks[i].isEmpty else { return try body(UnsafeBufferPointer(start: nil, count: 0)) }
                return try UnsafeRawBufferPointer(rebasing: all[blocks[i]]).withMemoryRebound(to: T.self, body)
            }
        }

        func array<T: BitwiseCopyable>(_ i: Int, as type: T.Type = T.self) -> [T] { read(i, as: type) { Array($0) } }
        /// The one value a block was written of; nil when it holds something else.
        func value<T: BitwiseCopyable>(_ i: Int, as type: T.Type = T.self) -> T? { read(i, as: type) { $0.count == 1 ? $0[0] : nil } }
        /// Where a block begins, bytes: the same on the graphics chip, where the whole tile is copied to.
        func offset(_ i: Int) -> Int { blocks.indices.contains(i) ? blocks[i].lowerBound : 0 }
        func size(_ i: Int) -> Int { blocks.indices.contains(i) ? blocks[i].count : 0 }

        struct Writer {
            private var blocks: [Data] = []
            init() {}
            mutating func add<T: BitwiseCopyable>(_ values: [T]) { blocks.append(values.withUnsafeBytes { Data($0) }) }
            mutating func add<T: BitwiseCopyable>(value: T) { add([value]) }

            func blob() throws -> TileBlob {
                var head: [UInt32] = [TileBlob.magic, UInt32(blocks.count), 0, 0], at = (16 + blocks.count * 8 + 15) / 16 * 16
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

    // MARK: - DracoMesh (baseline snapshot)

    /// The triangles of one compressed mesh of swisstopo's buildings: where its corners are and which building each is of.
    ///
    /// A decoder of just what those tiles use of Google's Draco format (the bitstream 2.2: triangle meshes, the "edgebreaker"
    /// way of writing them down, whole numbers and quantised positions), after the format's description and Google's own
    /// decoder (Apache 2.0), which it was compared with bit by bit (docs/map-3d.md). Normals are skipped: the buildings are
    /// lit by the way their faces look.
    ///
    /// What it reads comes from the network and from the disk, so nothing is taken for granted: a damaged mesh throws, and
    /// can neither read nor write outside its own memory (`DracoCells`).
    nonisolated struct DracoMesh {
        enum Failure: Error { case notDraco, unsupported(String), damaged }

        /// x, y, z of each point.
        var positions: [Float]
        /// Three points a triangle.
        var corners: [Int32]
        /// The number of the building at each of `corners`; empty when the mesh has none.
        var batches: [Int32]

        /// - Parameters:
        ///   - position: the number the glTF gives the positions
        ///   - batch: the one it gives the buildings' numbers
        init(_ data: UnsafeRawBufferPointer, position: Int, batch: Int?) throws {
            let decoder = DracoDecoder(DracoBytes(data), position: position, batch: batch)
            try decoder.run()
            guard decoder.memory.isSound, !decoder.positions.isEmpty else { throw Failure.damaged }
            (positions, corners, batches) = (decoder.positions, decoder.corners, decoder.batches)
        }
    }

    // MARK: Memory

    /// The memory of one decoding: it goes with it, and remembers when something asked for a place that is not there.
    fileprivate nonisolated final class DracoMemory {
        private var blocks: [UnsafeMutableRawPointer] = []
        private var used = 0
        let bad = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
        var isSound: Bool { !bad.pointee }

        init() { bad.initialize(to: false) }
        deinit {
            blocks.forEach { $0.deallocate() }
            bad.deallocate()
        }

        func cells<T: BitwiseCopyable & ExpressibleByIntegerLiteral>(_ count: Int, _ value: T = 0) throws -> DracoCells<T> {
            // (no tile has a mesh of more than a few megabytes: a damaged number must not ask for gigabytes)
            used += count * MemoryLayout<T>.stride
            guard count >= 0, used <= 400_000_000 else { throw DracoMesh.Failure.damaged }
            let raw = UnsafeMutableRawPointer.allocate(byteCount: max(1, count * MemoryLayout<T>.stride), alignment: 16)
            blocks.append(raw)
            let p = raw.bindMemory(to: T.self, capacity: count)
            p.initialize(repeating: value, count: count)
            return DracoCells(p: p, count: count, bad: bad)
        }
    }

    /// An array whose places are all checked: one outside reads 0, writes nothing and is remembered.
    fileprivate nonisolated struct DracoCells<T: ExpressibleByIntegerLiteral> {
        let p: UnsafeMutablePointer<T>
        let count: Int
        let bad: UnsafeMutablePointer<Bool>

        subscript(_ i: Int) -> T {
            @inline(__always) get {
                guard i >= 0, i < count else { bad.pointee = true; return 0 }
                return p[i]
            }
            @inline(__always) nonmutating set {
                guard i >= 0, i < count else { bad.pointee = true; return }
                p[i] = newValue
            }
        }
        subscript(_ i: Int32) -> T {
            @inline(__always) get { self[Int(i)] }
            @inline(__always) nonmutating set { self[Int(i)] = newValue }
        }
    }

    // MARK: Reading

    fileprivate nonisolated struct DracoBytes {
        let p: UnsafePointer<UInt8>, count: Int
        var at = 0

        init(_ data: UnsafeRawBufferPointer) {
            count = data.count
            p = data.baseAddress?.assumingMemoryBound(to: UInt8.self) ?? UnsafePointer(bitPattern: 1)!
        }

        var left: Int { count - at }

        mutating func byte() throws -> Int {
            guard at < count else { throw DracoMesh.Failure.damaged }
            at += 1
            return Int(p[at - 1])
        }
        mutating func skip(_ n: Int) throws {
            guard n >= 0, n <= left else { throw DracoMesh.Failure.damaged }
            at += n
        }
        mutating func signedByte() throws -> Int { Int(Int8(truncatingIfNeeded: try byte())) }
        mutating func word() throws -> UInt32 {
            guard left >= 4 else { throw DracoMesh.Failure.damaged }
            at += 4
            return UInt32(p[at - 4]) | UInt32(p[at - 3]) << 8 | UInt32(p[at - 2]) << 16 | UInt32(p[at - 1]) << 24
        }
        mutating func number() throws -> Int32 { Int32(bitPattern: try word()) }
        mutating func float() throws -> Float { Float(bitPattern: try word()) }
        /// A number of up to 32 bits, seven of them a byte.
        mutating func varint() throws -> Int {
            var out = 0, shift = 0
            while true {
                let b = try byte()
                out |= (b & 0x7f) << shift
                if b < 0x80 { break }
                shift += 7
                guard shift < 35 else { throw DracoMesh.Failure.damaged }
            }
            guard out <= Int(UInt32.max) else { throw DracoMesh.Failure.damaged }
            return out
        }
    }

    /// Bits, the lowest of each byte first; 0 behind the end.
    fileprivate nonisolated struct DracoBits {
        let p: UnsafePointer<UInt8>, end: Int
        var at = 0

        init(_ b: DracoBytes) { p = b.p + b.at; end = b.left * 8 }

        @inline(__always) mutating func read(_ n: Int) -> UInt32 {
            var v: UInt32 = 0, k = 0
            while k < n, at < end {
                let shift = at & 7, take = min(8 - shift, n - k, end - at)
                v |= (UInt32(p[at >> 3]) >> UInt32(shift) & ((1 << UInt32(take)) - 1)) << UInt32(k)
                at += take
                k += take
            }
            return v
        }
        var bytes: Int { (at + 7) / 8 }
    }

    /// Yes or no, each written in less than a bit (rANS with one probability).
    fileprivate nonisolated struct DracoFlags {
        private let p: UnsafePointer<UInt8>, zero: UInt32
        private var at: Int, state: UInt32

        init(_ b: inout DracoBytes) throws {
            zero = UInt32(try b.byte())
            let n = try b.varint(), head = b.p + b.at
            try b.skip(n)
            p = head
            (at, state) = try Self.start(head, n, base: 4096, wide: false)
        }

        static func start(_ p: UnsafePointer<UInt8>, _ n: Int, base: UInt32, wide: Bool) throws -> (Int, UInt32) {
            guard n >= 1 else { throw DracoMesh.Failure.damaged }
            let kind = Int(p[n - 1] >> 6)
            guard kind < 3 || wide, n > kind else { throw DracoMesh.Failure.damaged }
            var v: UInt32 = 0
            for k in 0...kind { v |= UInt32(p[n - 1 - kind + k]) << UInt32(8 * k) }
            v &= (1 << UInt32(8 * kind + 6)) - 1
            guard UInt64(v) + UInt64(base) < UInt64(base) * 256 else { throw DracoMesh.Failure.damaged }
            return (n - 1 - kind, v + base)
        }

        @inline(__always) mutating func next() -> Bool {
            let one = 256 - zero
            if state < 4096, at > 0 {
                at -= 1
                state = state &* 256 &+ UInt32(p[at])
            }
            let rest = state & 255, part = (state >> 8) &* one
            if rest < one { state = part &+ rest; return true }
            state = state &- part &- one
            return false
        }
    }

    /// Symbols with a probability each (rANS).
    fileprivate nonisolated struct DracoSymbols {
        private let p: UnsafePointer<UInt8>, bits: UInt32, base: UInt32
        private var at: Int, state: UInt32
        private let table: DracoCells<UInt32>, chance: DracoCells<UInt32>, before: DracoCells<UInt32>

        /// - Parameter length: the bits of the largest symbol
        init(_ b: inout DracoBytes, length: Int, _ memory: DracoMemory) throws {
            bits = UInt32(min(20, max(12, 3 * length / 2)))
            base = 4 << bits
            let n = try b.varint(), whole: UInt32 = 1 << bits
            guard n > 0, n / 64 <= b.left else { throw DracoMesh.Failure.damaged }
            chance = try memory.cells(n)
            before = try memory.cells(n)
            table = try memory.cells(Int(whole))
            var i = 0
            while i < n {
                let v = try b.byte(), kind = v & 3
                if kind == 3 {
                    i += v >> 2 + 1
                    guard i <= n else { throw DracoMesh.Failure.damaged }
                    continue
                }
                var c = UInt32(v >> 2)
                for k in 0..<kind { c |= UInt32(try b.byte()) << UInt32(8 * (k + 1) - 2) }
                chance[i] = c
                i += 1
            }
            var sum: UInt32 = 0
            for i in 0..<n {
                before[i] = sum
                guard chance[i] <= whole - sum else { throw DracoMesh.Failure.damaged }
                for k in sum..<sum + chance[i] { table[Int(k)] = UInt32(i) }
                sum += chance[i]
            }
            guard sum == whole else { throw DracoMesh.Failure.damaged }
            let size = try b.varint(), head = b.p + b.at
            try b.skip(size)
            p = head
            (at, state) = try DracoFlags.start(head, size, base: base, wide: true)
        }

        @inline(__always) mutating func next() -> UInt32 {
            while state < base, at > 0 {
                at -= 1
                state = state &* 256 &+ UInt32(p[at])
            }
            let rest = state & (1 << bits - 1), s = table[Int(rest)]
            state = (state >> bits) &* chance[Int(s)] &+ rest &- before[Int(s)]
            return s
        }
    }

    // MARK: The mesh

    /// Which corner lies across which edge, and which point each is at. Of a triangle t the corners are 3t, 3t+1, 3t+2; -1: none.
    fileprivate nonisolated struct DracoCorners {
        var across: DracoCells<Int32>, point: DracoCells<Int32>, first: DracoCells<Int32>
        var points = 0

        @inline(__always) static func next(_ c: Int32) -> Int32 { c < 0 ? -1 : c % 3 == 2 ? c - 2 : c + 1 }
        @inline(__always) static func before(_ c: Int32) -> Int32 { c < 0 ? -1 : c % 3 == 0 ? c + 2 : c - 1 }
        @inline(__always) func opposite(_ c: Int32) -> Int32 { c < 0 ? -1 : across[c] }
        @inline(__always) func at(_ c: Int32) -> Int32 { c < 0 ? -1 : point[c] }
        /// The next triangle round the same point, one way and the other.
        @inline(__always) func left(_ c: Int32) -> Int32 { Self.next(opposite(Self.next(c))) }
        @inline(__always) func right(_ c: Int32) -> Int32 { Self.before(opposite(Self.before(c))) }
        func join(_ a: Int32, _ b: Int32) { across[a] = b; across[b] = a }
    }

    fileprivate nonisolated final class DracoDecoder {
        typealias Failure = DracoMesh.Failure
        private typealias C = DracoCorners

        let memory = DracoMemory()
        private(set) var positions: [Float] = [], corners: [Int32] = [], batches: [Int32] = []
        private var bytes: DracoBytes
        private let position: Int, batch: Int?
        private var faces = 0
        private var mesh: DracoCorners!
        /// Of each attribute with edges of its own, the corners across from them.
        private var seams: [[Int32]] = []

        init(_ bytes: DracoBytes, position: Int, batch: Int?) {
            (self.bytes, self.position, self.batch) = (bytes, position, batch)
        }

        func run() throws {
            guard bytes.left > 11, String(decoding: UnsafeBufferPointer(start: bytes.p, count: 5), as: UTF8.self) == "DRACO" else { throw Failure.notDraco }
            try bytes.skip(5)
            let version = (try bytes.byte(), try bytes.byte()), kind = try bytes.byte(), method = try bytes.byte(), flags = try bytes.byte() | bytes.byte() << 8
            guard version == (2, 2), kind == 1, method == 1, flags & 0x8000 == 0 else { throw Failure.unsupported("version \(version), kind \(kind), method \(method), flags \(flags)") }
            try connectivity()
            try attributes()
        }

        // MARK: Which triangles touch

        private enum Step { static let c = 0, s = 1, l = 3, r = 5, e = 7 }

        private func connectivity() throws {
            let walk = try bytes.byte()
            guard walk == 0 || walk == 2 else { throw Failure.unsupported("traversal \(walk)") }
            let written = try bytes.varint()
            faces = try bytes.varint()
            let attributes = try bytes.byte(), steps = try bytes.varint(), splits = try bytes.varint()
            // (the densest tile has a triangle to a byte: a damaged number must not ask for the memory of millions)
            guard faces > 0, faces < 10_000_000, faces <= bytes.left * 64, written <= faces * 3, steps <= faces, faces <= steps + steps / 3, splits <= steps, attributes <= 8 else { throw Failure.damaged }
            let most = written + splits
            mesh = DracoCorners(across: try memory.cells(faces * 3, -1), point: try memory.cells(faces * 3, -1), first: try memory.cells(most, -1))

            // Where the walk through the triangles came back to one of its earlier branches.
            struct Split { var from: Int, to: Int, right: Bool }
            var jumps: [Split] = []
            let count = try bytes.varint()
            guard count <= faces else { throw Failure.damaged }
            var last = 0
            for _ in 0..<count {
                last += try bytes.varint()
                let back = try bytes.varint()
                guard back <= last else { throw Failure.damaged }
                jumps.append(Split(from: last, to: last - back, right: false))
            }
            if count > 0 {
                var bits = DracoBits(bytes)
                for i in 0..<count { jumps[i].right = bits.read(1) == 1 }
                try bytes.skip(bits.bytes)
            }

            // The steps: as bits, or as symbols by how many triangles meet at the point ahead.
            var plain: DracoBits?
            if walk == 0 {
                let size = try bytes.varint()
                plain = DracoBits(bytes)
                try bytes.skip(size)
            }
            var starts = try DracoFlags(&bytes)
            var edges: [DracoFlags] = []
            for _ in 0..<attributes { edges.append(try DracoFlags(&bytes)) }
            var known: [DracoCells<UInt32>] = [], remaining = [Int](repeating: 0, count: 6)
            var meeting: DracoCells<Int32> = try memory.cells(0), context = -1
            if walk == 2 {
                meeting = try memory.cells(most)
                for i in 0..<6 {
                    let n = try bytes.varint()
                    guard n <= faces else { throw Failure.damaged }
                    known.append(try memory.cells(n))
                    if n > 0 { try symbols(n, 1, into: known[i]) }
                    remaining[i] = n
                }
            }

            var open: [Int32] = [], waiting: [Int: Int32] = [:], made = 0
            func newPoint() throws -> Int32 {
                guard mesh.points < most else { throw Failure.damaged }
                mesh.points += 1
                return Int32(mesh.points - 1)
            }
            let order = [Step.c, Step.s, Step.l, Step.r, Step.e]
            for id in 0..<steps {
                var step = Step.e
                if plain != nil {
                    step = Int(plain!.read(1))
                    if step != 0 { step |= Int(plain!.read(2)) << 1 }
                } else if context >= 0 {
                    remaining[context] -= 1
                    guard remaining[context] >= 0 else { throw Failure.damaged }
                    let s = Int(known[context][remaining[context]])
                    guard s < 5 else { throw Failure.damaged }
                    step = order[s]
                }
                let c = Int32(3 * made)
                made += 1
                var branches = false
                switch step {
                case Step.c:
                    guard let a = open.last else { throw Failure.damaged }
                    let x = mesh.at(C.next(a)), b = C.next(x < 0 ? -1 : mesh.first[x])
                    guard b >= 0, a != b, mesh.opposite(a) < 0, mesh.opposite(b) < 0 else { throw Failure.damaged }
                    mesh.join(a, c + 1)
                    mesh.join(b, c + 2)
                    let pa = mesh.at(C.before(a)), pb = mesh.at(C.next(b))
                    guard x != pa, x != pb else { throw Failure.damaged }
                    mesh.point[c] = x
                    mesh.point[c + 1] = pb
                    mesh.point[c + 2] = pa
                    mesh.first[pa] = c + 2
                    open[open.count - 1] = c
                case Step.r, Step.l:
                    guard let a = open.last, mesh.opposite(a) < 0 else { throw Failure.damaged }
                    let (tip, l, r) = step == Step.r ? (c + 2, c + 1, c) : (c + 1, c, c + 2)
                    mesh.join(tip, a)
                    let new = try newPoint()
                    mesh.point[tip] = new
                    mesh.first[new] = tip
                    let pr = mesh.at(C.before(a))
                    mesh.point[r] = pr
                    mesh.first[pr] = r
                    mesh.point[l] = mesh.at(C.next(a))
                    open[open.count - 1] = c
                    branches = true
                case Step.s:
                    guard let b = open.popLast() else { throw Failure.damaged }
                    if let w = waiting[id] { open.append(w) }
                    guard let a = open.last, a != b, mesh.opposite(a) < 0, mesh.opposite(b) < 0 else { throw Failure.damaged }
                    mesh.join(a, c + 2)
                    mesh.join(b, c + 1)
                    let p = mesh.at(C.before(a)), pb = mesh.at(C.before(b))
                    mesh.point[c] = p
                    mesh.point[c + 1] = mesh.at(C.next(a))
                    mesh.point[c + 2] = pb
                    mesh.first[pb] = c + 2
                    var n = C.next(b)
                    let start = n, old = mesh.at(n)
                    if walk == 2 { meeting[p] = meeting[p] &+ meeting[old] }
                    mesh.first[p] = mesh.first[old]
                    while n >= 0 {
                        mesh.point[n] = p
                        n = mesh.left(n)
                        guard n != start else { throw Failure.damaged }
                    }
                    mesh.first[old] = -1
                    open[open.count - 1] = c
                case Step.e:
                    for k in 0..<3 as Range<Int32> {
                        let new = try newPoint()
                        mesh.point[c + k] = new
                        mesh.first[new] = c + k
                    }
                    open.append(c)
                    branches = true
                default: throw Failure.damaged
                }
                if walk == 2 {
                    let top = open[open.count - 1], p = mesh.at(top), pn = mesh.at(C.next(top)), pb = mesh.at(C.before(top))
                    let add: (Int32, Int32, Int32) = switch step { case Step.c, Step.s: (0, 1, 1); case Step.r: (1, 1, 2); case Step.l: (1, 2, 1); default: (2, 2, 2) }
                    meeting[p] = meeting[p] &+ add.0
                    meeting[pn] = meeting[pn] &+ add.1
                    meeting[pb] = meeting[pb] &+ add.2
                    context = Int(min(7, max(2, meeting[pn]))) - 2
                }
                if branches {
                    let mine = steps - id - 1
                    while let j = jumps.last, j.from >= mine {
                        guard j.from == mine else { throw Failure.damaged }
                        jumps.removeLast()
                        let top = open[open.count - 1]
                        waiting[steps - j.to - 1] = j.right ? C.next(top) : C.before(top)
                    }
                }
            }
            // What is still open closes on itself with one more triangle, or stays an edge.
            while let a = open.popLast() {
                guard starts.next() else { continue }
                guard made < faces else { throw Failure.damaged }
                let n = mesh.at(C.next(a)), b = C.next(n < 0 ? -1 : mesh.first[n]), x = mesh.at(C.next(b)), d = C.next(x < 0 ? -1 : mesh.first[x])
                guard b >= 0, d >= 0, a != b, a != d, b != d, mesh.opposite(a) < 0, mesh.opposite(b) < 0, mesh.opposite(d) < 0 else { throw Failure.damaged }
                let c = Int32(3 * made), p = mesh.at(C.next(d))
                made += 1
                mesh.join(c, a)
                mesh.join(c + 1, b)
                mesh.join(c + 2, d)
                mesh.point[c] = x
                mesh.point[c + 1] = p
                mesh.point[c + 2] = n
            }
            guard made == faces, memory.isSound else { throw Failure.damaged }

            seams = Array(repeating: [], count: attributes)
            guard attributes > 0 else { return }
            for c in 0..<Int32(faces * 3) {
                let o = mesh.opposite(c)
                if o >= 0, o / 3 < c / 3 { continue }
                for i in 0..<attributes where o < 0 || edges[i].next() { seams[i].append(c) }
            }
        }

        /// The mesh with its points parted where an attribute has edges.
        private func parted(_ i: Int) throws -> DracoCorners {
            let across: DracoCells<Int32> = try memory.cells(faces * 3), onSeam: DracoCells<UInt8> = try memory.cells(mesh.first.count)
            across.p.update(from: mesh.across.p, count: faces * 3)
            for c in seams[i] {
                for c in [c, mesh.opposite(c)] where c >= 0 {
                    across[c] = -1
                    onSeam[mesh.at(C.next(c))] = 1
                    onSeam[mesh.at(C.before(c))] = 1
                }
            }
            var out = DracoCorners(across: across, point: try memory.cells(faces * 3, -1), first: try memory.cells(faces * 3, -1))
            for v in 0..<mesh.points {
                let c = mesh.first[v]
                if c < 0 { continue }
                var start = c
                if onSeam[v] != 0 {
                    var l = out.left(start)
                    while l >= 0 {
                        start = l
                        l = out.left(l)
                        guard l != c else { throw Failure.damaged }
                    }
                }
                out.point[start] = Int32(out.points)
                out.first[out.points] = start
                var a = mesh.right(start), rounds = 0
                while a >= 0, a != start {
                    if across[C.next(a)] < 0 {
                        out.points += 1
                        out.first[out.points] = a
                    }
                    out.point[a] = Int32(out.points)
                    a = mesh.right(a)
                    rounds += 1
                    guard rounds <= faces * 3 else { throw Failure.damaged }
                }
                out.points += 1
            }
            return out
        }

        // MARK: What is at the points

        /// The order the values are written in: the corner each belongs to, and the value at each point.
        private struct Order { var corner: [Int32], value: DracoCells<Int32> }

        private func order(_ m: DracoCorners, byDegree: Bool) throws -> Order {
            let value: DracoCells<Int32> = try memory.cells(max(m.points, 1), -1), seen: DracoCells<UInt8> = try memory.cells(faces)
            var corner: [Int32] = []
            corner.reserveCapacity(m.points)
            func visit(_ p: Int32, _ c: Int32) {
                guard value[p] < 0 else { return }
                value[p] = Int32(corner.count)
                corner.append(c)
            }
            func done(_ c: Int32) -> Bool { c < 0 || seen[c / 3] != 0 }
            func check(_ c: Int32) throws { if m.at(c) < 0 || !memory.isSound { throw Failure.damaged } }
            if byDegree {
                let degree: DracoCells<Int32> = try memory.cells(m.points)
                var stacks: [[Int32]] = [[], [], []], best = 0
                func priority(_ c: Int32) -> Int {
                    let p = m.at(c)
                    guard value[p] < 0 else { return 0 }
                    degree[p] = degree[p] &+ 1
                    return degree[p] > 1 ? 1 : 2
                }
                func push(_ c: Int32, _ p: Int) { stacks[p].append(c); best = min(best, p) }
                for f in 0..<Int32(faces) {
                    let start = f * 3
                    stacks[0].append(start)
                    best = 0
                    try check(start)
                    visit(m.at(start + 1), start + 1)
                    visit(m.at(start + 2), start + 2)
                    visit(m.at(start), start)
                    while let k = (best..<3).first(where: { !stacks[$0].isEmpty }) {
                        best = k
                        var c = stacks[k].removeLast()
                        if done(c) { continue }
                        while true {
                            seen[c / 3] = 1
                            try check(c)
                            visit(m.at(c), c)
                            let r = m.opposite(C.next(c)), l = m.opposite(C.before(c)), rightDone = done(r)
                            if !done(l) {
                                let p = priority(l)
                                if rightDone, p <= best { c = l; continue }
                                push(l, p)
                            }
                            if !rightDone {
                                let p = priority(r)
                                if p <= best { c = r; continue }
                                push(r, p)
                            }
                            break
                        }
                    }
                }
            } else {
                var stack: [Int32] = []
                for f in 0..<Int32(faces) where seen[f] == 0 {
                    let start = f * 3
                    stack = [start]
                    try check(start)
                    visit(m.at(start + 1), start + 1)
                    visit(m.at(start + 2), start + 2)
                    while var c = stack.last {
                        if done(c) { stack.removeLast(); continue }
                        while true {
                            seen[c / 3] = 1
                            try check(c)
                            let p = m.at(c)
                            if value[p] < 0 {
                                visit(p, c)
                                if m.left(m.first[p]) >= 0 {
                                    c = m.opposite(C.next(c))
                                    if c < 0 { throw Failure.damaged }
                                    continue
                                }
                            }
                            let r = m.opposite(C.next(c)), l = m.opposite(C.before(c))
                            if done(r) {
                                if done(l) { stack.removeLast(); break }
                                c = l
                            } else if done(l) {
                                c = r
                            } else {
                                stack[stack.count - 1] = l
                                stack.append(r)
                                break
                            }
                        }
                    }
                }
            }
            return Order(corner: corner, value: value)
        }

        private struct Attribute { var kind: Int, type: Int, parts: Int, id: Int, coding = 0 }

        private func attributes() throws {
            let decoders = try bytes.byte()
            var plans: [(seams: Int, corner: Bool, byDegree: Bool, list: [Attribute])] = []
            for _ in 0..<decoders {
                let s = try bytes.signedByte(), corner = try bytes.byte(), way = try bytes.byte()
                guard s < seams.count, corner < 2, way < 2, corner == 0 || s >= 0 else { throw Failure.damaged }
                plans.append((s, corner == 1, way == 1, []))
            }
            for i in 0..<decoders {
                let n = try bytes.varint()
                guard n > 0, n <= 16 else { throw Failure.damaged }
                for _ in 0..<n {
                    let kind = try bytes.byte(), type = try bytes.byte(), parts = try bytes.byte()
                    _ = try bytes.byte()
                    guard parts > 0, parts <= 4 else { throw Failure.damaged }
                    plans[i].list.append(Attribute(kind: kind, type: type, parts: parts, id: try bytes.varint()))
                }
                for k in 0..<n { plans[i].list[k].coding = try bytes.byte() }
            }
            // (what comes after the last one that is needed is not read)
            var needed = batch == nil ? 1 : 2
            for plan in plans {
                let m = plan.corner ? try parted(plan.seams) : mesh!
                let wanted = plan.list.contains { $0.id == position || $0.id == batch }
                // (values nobody asks for: only how many there are is needed)
                let o = wanted ? try order(m, byDegree: plan.byDegree) : nil
                let count = o?.corner.count ?? (0..<m.points).reduce(0) { $0 + (m.first[$1] >= 0 ? 1 : 0) }
                var values: [DracoCells<Int32>?] = []
                for a in plan.list { values.append(try numbers(a, count, m, o)) }
                for (a, v) in zip(plan.list, values) {
                    var scale: Float = 1, low = [Float](repeating: 0, count: a.parts)
                    switch a.coding {
                    case 2:
                        for k in 0..<a.parts { low[k] = try bytes.float() }
                        let range = try bytes.float(), bits = try bytes.byte()
                        guard (1...30).contains(bits), range.isFinite, low.allSatisfy(\.isFinite) else { throw Failure.damaged }
                        scale = range / Float((1 << bits) - 1)
                    case 3: _ = try bytes.byte()
                    default: break
                    }
                    guard let v, let o, memory.isSound else { continue }
                    if a.id == position {
                        guard a.parts == 3 else { throw Failure.damaged }
                        positions = (0..<count * 3).map { low[$0 % 3] + Float(v[$0]) * scale }
                        corners = try (0..<faces * 3).map { c in
                            let i = o.value[m.point[c]]
                            guard i >= 0, Int(i) < count else { throw Failure.damaged }
                            return i
                        }
                        needed -= 1
                    } else if a.id == batch {
                        batches = try (0..<faces * 3).map { c in
                            let n = v[Int(o.value[m.point[c]]) * a.parts]
                            guard a.coding == 2 else { return n }
                            guard let whole = Int32(exactly: (low[0] + Float(n) * scale).rounded()) else { throw Failure.damaged }
                            return whole
                        }
                        needed -= 1
                    }
                }
                if needed == 0 { return }
            }
            throw Failure.damaged
        }

        /// The whole numbers written for an attribute; nil for one that is only passed over.
        private func numbers(_ a: Attribute, _ count: Int, _ m: DracoCorners, _ o: Order?) throws -> DracoCells<Int32>? {
            let n = count * a.parts
            if a.coding == 0 { return try plainNumbers(a, count) }
            guard a.coding <= 3 else { throw Failure.unsupported("coding \(a.coding)") }
            let parts = a.coding == 3 ? 2 : a.parts, total = a.coding == 3 ? count * 2 : n
            let method = try bytes.signedByte(), wrap = method == -2 ? 0 : try bytes.signedByte()
            let used = (a.id == position || a.id == batch) && a.coding != 3 ? o : nil
            let out: DracoCells<Int32> = try memory.cells(used == nil ? 0 : total)
            if try bytes.byte() > 0 {
                if used == nil, bytes.left > 0, bytes.p[bytes.at] == 1 {
                    try passSymbols()
                } else {
                    let raw: DracoCells<UInt32> = try memory.cells(total)
                    try symbols(total, parts, into: raw)
                    if used != nil { for i in 0..<total { let s = raw.p[i]; out.p[i] = Int32(bitPattern: s >> 1) ^ -Int32(bitPattern: s & 1) } }
                }
            } else {
                let size = try bytes.byte()
                guard (1...4).contains(size), total * size <= bytes.left else { throw Failure.damaged }
                for i in 0..<total {
                    var s: UInt32 = 0
                    for k in 0..<size { s |= UInt32(try bytes.byte()) << UInt32(8 * k) }
                    if used != nil { out[i] = Int32(bitPattern: s >> 1) ^ -Int32(bitPattern: s & 1) }
                }
            }
            guard let used else {
                try passPrediction(method)
                return nil
            }
            if method == -2 { return out }
            guard wrap == 1 else { throw Failure.unsupported("transform \(wrap)") }
            var creases: [DracoCells<UInt8>] = []
            if method == 4 {
                for _ in 0..<4 {
                    let k = try bytes.varint()
                    guard k <= faces * 3 else { throw Failure.damaged }
                    let flags: DracoCells<UInt8> = try memory.cells(k)
                    if k > 0 {
                        var f = try DracoFlags(&bytes)
                        for i in 0..<k { flags.p[i] = f.next() ? 1 : 0 }
                    }
                    creases.append(flags)
                }
            }
            let low = try bytes.number(), high = try bytes.number()
            guard low <= high, Int(high) - Int(low) < Int(Int32.max) else { throw Failure.damaged }
            guard [0, 1, 4].contains(method) else { throw Failure.unsupported("prediction \(method)") }
            predict(out, method, parts, m, used, creases, low, high)
            return out
        }

        /// Adds to each value what its neighbours say it should be: the last one, or the corner that makes a parallelogram.
        private func predict(_ v: DracoCells<Int32>, _ method: Int, _ parts: Int, _ m: DracoCorners, _ o: Order, _ creases: [DracoCells<UInt8>], _ low: Int32, _ high: Int32) {
            let span = high &- low &+ 1
            @inline(__always) func settle(_ i: Int, _ guess: Int32) {
                var x = min(high, max(low, guess)) &+ v[i]
                if x > high { x = x &- span } else if x < low { x = x &+ span }
                v[i] = x
            }
            for k in 0..<parts { settle(k, 0) }
            /// The three values of the triangle across from corner `c`, when they are all there before value `i`.
            @inline(__always) func across(_ c: Int32, _ i: Int) -> (Int, Int, Int)? {
                let x = m.opposite(c)
                guard x >= 0 else { return nil }
                let far = Int(o.value[m.at(x)]), a = Int(o.value[m.at(C.next(x))]), b = Int(o.value[m.at(C.before(x))])
                return far < i && a < i && b < i ? (far * parts, a * parts, b * parts) : nil
            }
            var used = [0, 0, 0, 0]
            for i in 1..<max(1, o.corner.count) {
                let to = i * parts, start = o.corner[i]
                if method == 1, let (far, a, b) = across(start, i) {
                    for k in 0..<parts { settle(to + k, v[a + k] &+ v[b + k] &- v[far + k]) }
                    continue
                }
                if method == 4 {
                    var found: (Int, (Int, Int, Int), (Int, Int, Int), (Int, Int, Int), (Int, Int, Int)) = (0, (0, 0, 0), (0, 0, 0), (0, 0, 0), (0, 0, 0))
                    var c = start, first = true, rounds = 0
                    while c >= 0, rounds < faces * 6 {
                        rounds += 1
                        if let t = across(c, i) {
                            switch found.0 { case 0: found.1 = t; case 1: found.2 = t; case 2: found.3 = t; default: found.4 = t }
                            found.0 += 1
                            if found.0 == 4 { break }
                        }
                        c = first ? m.left(c) : m.right(c)
                        if c == start { break }
                        if c < 0, first {
                            first = false
                            c = m.right(start)
                        }
                    }
                    var take = 0, sum: (Int32, Int32, Int32, Int32) = (0, 0, 0, 0)
                    for k in 0..<found.0 {
                        let group = found.0 - 1, crease = creases[group][used[group]]
                        used[group] += 1
                        if crease != 0 { continue }
                        take += 1
                        let (far, a, b) = switch k { case 0: found.1; case 1: found.2; case 2: found.3; default: found.4 }
                        sum.0 = sum.0 &+ v[a] &+ v[b] &- v[far]
                        if parts > 1 { sum.1 = sum.1 &+ v[a + 1] &+ v[b + 1] &- v[far + 1] }
                        if parts > 2 { sum.2 = sum.2 &+ v[a + 2] &+ v[b + 2] &- v[far + 2] }
                        if parts > 3 { sum.3 = sum.3 &+ v[a + 3] &+ v[b + 3] &- v[far + 3] }
                    }
                    if take > 0 {
                        let n = Int32(take)
                        settle(to, sum.0 / n)
                        if parts > 1 { settle(to + 1, sum.1 / n) }
                        if parts > 2 { settle(to + 2, sum.2 / n) }
                        if parts > 3 { settle(to + 3, sum.3 / n) }
                        continue
                    }
                }
                for k in 0..<parts { settle(to + k, v[to - parts + k]) }
            }
        }

        private func passPrediction(_ method: Int) throws {
            switch method {
            case -2: return
            case 6:
                try bytes.skip(8)
                _ = try DracoFlags(&bytes)
            case 0, 1: try bytes.skip(8)
            default: throw Failure.unsupported("prediction \(method) of an attribute not needed")
            }
        }

        /// Values written as they are.
        private func plainNumbers(_ a: Attribute, _ count: Int) throws -> DracoCells<Int32> {
            let size = [1: 1, 2: 1, 3: 2, 4: 2, 5: 4, 6: 4, 9: 4][a.type] ?? 0, n = count * a.parts
            guard size > 0, n * size <= bytes.left else { throw Failure.damaged }
            let out: DracoCells<Int32> = try memory.cells(n)
            for i in 0..<n {
                var s: UInt32 = 0
                for k in 0..<size { s |= UInt32(try bytes.byte()) << UInt32(8 * k) }
                out[i] = a.type == 9 ? Int32(clamping: Int(max(-1e9, min(1e9, Float(bitPattern: s))).rounded())) : Int32(bitPattern: s)
            }
            return out
        }

        // MARK: Symbols

        private func symbols(_ n: Int, _ parts: Int, into out: DracoCells<UInt32>) throws {
            guard n > 0 else { return }
            switch try bytes.byte() {
            case 0:
                // How many bits the next few values have, then those bits.
                var tags = try DracoSymbols(&bytes, length: 5, memory), bits = DracoBits(bytes), i = 0
                while i < n {
                    let length = Int(tags.next())
                    guard length <= 32 else { throw Failure.damaged }
                    for _ in 0..<parts { out[i] = bits.read(length); i += 1 }
                }
                try bytes.skip(min(bits.bytes, bytes.left))
            case 1:
                let length = try bytes.byte()
                guard (1...18).contains(length) else { throw Failure.damaged }
                var s = try DracoSymbols(&bytes, length: length, memory)
                for i in 0..<n { out[i] = s.next() }
            default: throw Failure.damaged
            }
        }

        /// Goes past symbols written with a probability each.
        private func passSymbols() throws {
            try bytes.skip(2)
            let n = try bytes.varint()
            var i = 0
            while i < n {
                let v = try bytes.byte(), kind = v & 3
                if kind == 3 { i += v >> 2 } else { try bytes.skip(kind) }
                i += 1
            }
            try bytes.skip(try bytes.varint())
        }
    }

    // MARK: - BuildingFile (baseline snapshot)

    /// One file of swisstopo's buildings (a "b3dm": a glTF with compressed meshes and a table of what is known of each building).
    nonisolated struct BuildingFile {
        enum Failure: Error { case notAFile, noMesh, damaged }

        struct Mesh {
            var mesh: DracoMesh
            /// Column by column: from the mesh's own measure to metres round `middle`.
            var matrix: [Double]
        }

        /// The middle of the file in the earth's own coordinates (ECEF), metres.
        let middle: SIMD3<Double>
        let meshes: [Mesh]
        /// What the table knows of the buildings, by their number.
        let table: Table

        struct Table {
            /// The highest point of the roof and the ground at the building, metres above the sea; nil where not known.
            var top: [Double?] = [], ground: [Double?] = []
            /// Its kind ("Gebaeude Einzelhaus") and its name in swisstopo's data.
            var kind: [String?] = [], name: [String?] = []
        }

        init(_ data: Data) throws {
            self = try data.withUnsafeBytes { try BuildingFile($0) }
        }

        private init(_ b: UnsafeRawBufferPointer) throws {
            func word(_ at: Int) throws -> Int {
                guard at >= 0, at + 4 <= b.count else { throw Failure.notAFile }
                return Int(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
            }
            func part(_ at: Int, _ length: Int) throws -> UnsafeRawBufferPointer {
                guard at >= 0, length >= 0, at + length <= b.count else { throw Failure.notAFile }
                return UnsafeRawBufferPointer(rebasing: b[at..<at + length])
            }
            func json(_ at: Int, _ length: Int) throws -> [String: Any] {
                var text = try part(at, length)
                while let last = text.last, last == 0 || last == 0x20 { text = UnsafeRawBufferPointer(rebasing: text.dropLast()) }
                if text.isEmpty { return [:] }
                guard let out = try JSONSerialization.jsonObject(with: Data(text)) as? [String: Any] else { throw Failure.notAFile }
                return out
            }
            guard b.count >= 28, try word(0) == 0x6d64_3362 else { throw Failure.notAFile }
            let sizes = try [12, 16, 20, 24].map(word), tableAt = 28 + sizes[0] + sizes[1], glb = tableAt + sizes[2] + sizes[3]
            let features = try json(28, sizes[0]), known = try json(tableAt, sizes[2])
            let rtc = Self.numbers(features["RTC_CENTER"]) ?? [0, 0, 0]
            guard rtc.count == 3 else { throw Failure.notAFile }
            middle = SIMD3(rtc[0], rtc[1], rtc[2])
            func column<T>(_ name: String, _ read: (Any) -> T?) -> [T?] { (known[name] as? [Any])?.map(read) ?? [] }
            func metres(_ v: Any) -> Double? { ((v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init)).flatMap { $0 > 0 && $0 < 10_000 ? $0 : nil } }
            table = Table(top: column("DACH_MAX", metres), ground: column("GELAENDEPUNKT", metres), kind: column("OBJEKTART") { $0 as? String }, name: column("gml:id") { $0 as? String })

            guard try word(glb) == 0x4654_6c67 else { throw Failure.notAFile }
            let length = try word(glb + 12), gltf = try json(glb + 20, length), binAt = glb + 20 + length
            let bin = try word(binAt + 4) == 0x004e_4942 ? try part(binAt + 8, try word(binAt)) : try part(0, 0)
            let nodes = gltf["nodes"] as? [[String: Any]] ?? [], shapes = gltf["meshes"] as? [[String: Any]] ?? [], views = gltf["bufferViews"] as? [[String: Any]] ?? []
            var out: [Mesh] = [], visits = 0
            func visit(_ i: Int, _ parent: [Double]?, _ depth: Int) throws {
                // (nodes that name each other in a ring would be gone through for ever)
                visits += 1
                guard visits <= 4096 else { throw Failure.damaged }
                guard nodes.indices.contains(i), depth < 16 else { return }
                let node = nodes[i], own = Self.matrix(node), m = parent.map { Self.times($0, own) } ?? own
                if let k = node["mesh"] as? Int, shapes.indices.contains(k) {
                    for p in shapes[k]["primitives"] as? [[String: Any]] ?? [] where p["mode"] as? Int ?? 4 == 4 {
                        guard let draco = (p["extensions"] as? [String: Any])?["KHR_draco_mesh_compression"] as? [String: Any],
                              let names = draco["attributes"] as? [String: Int], let position = names["POSITION"],
                              let v = draco["bufferView"] as? Int, views.indices.contains(v), let size = views[v]["byteLength"] as? Int
                        else { continue }
                        let at = views[v]["byteOffset"] as? Int ?? 0
                        guard at >= 0, size >= 0, at <= bin.count, size <= bin.count - at else { throw Failure.notAFile }
                        out.append(Mesh(mesh: try DracoMesh(UnsafeRawBufferPointer(rebasing: bin[at..<at + size]), position: position, batch: names["_BATCHID"]), matrix: m))
                    }
                }
                for c in node["children"] as? [Int] ?? [] { try visit(c, m, depth + 1) }
            }
            let scenes = gltf["scenes"] as? [[String: Any]] ?? [], scene = gltf["scene"] as? Int ?? 0
            let children = Set(nodes.flatMap { $0["children"] as? [Int] ?? [] })
            for r in (scenes.indices.contains(scene) ? scenes[scene]["nodes"] as? [Int] : nil) ?? nodes.indices.filter({ !children.contains($0) }) { try visit(r, nil, 0) }
            guard !out.isEmpty else { throw Failure.noMesh }
            meshes = out
        }

        private static func numbers(_ v: Any?) -> [Double]? { (v as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } }

        private static func matrix(_ node: [String: Any]) -> [Double] {
            if let m = numbers(node["matrix"]), m.count == 16 { return m }
            func read(_ name: String, _ other: [Double]) -> [Double] { numbers(node[name]).flatMap { $0.count == other.count ? $0 : nil } ?? other }
            let t = read("translation", [0, 0, 0]), q = read("rotation", [0, 0, 0, 1]), s = read("scale", [1, 1, 1])
            let turn = simd_double3x3(simd_quatd(ix: q[0], iy: q[1], iz: q[2], r: q[3]))
            let x = turn.columns.0 * s[0], y = turn.columns.1 * s[1], z = turn.columns.2 * s[2]
            return [x.x, x.y, x.z, 0, y.x, y.y, y.z, 0, z.x, z.y, z.z, 0, t[0], t[1], t[2], 1]
        }

        private static func times(_ a: [Double], _ b: [Double]) -> [Double] {
            (0..<16).map { k -> Double in
                let row = k & 3, column = k & 12
                var sum = 0.0
                for i in 0..<4 { sum += a[row + 4 * i] * b[column + i] }
                return sum
            }
        }
    }

    // MARK: - BuildingRoofs (baseline snapshot)

    /// How high the roofs of a cell are, on a grid of half a metre: what tells which walls nobody can see, those between two houses side by side and
    /// those inside one. They end exactly in the roofs and the fronts, and would draw a dotted line through both. Lengths in metres.
    nonisolated struct BuildingRoofs {
        private let from: SIMD2<Double>, step: Double, wide: Int, deep: Int
        private var tops: [Float]
        /// Indoors is what is under a roof this far from the wall, on both sides: a roof hangs over by less.
        private static let indoors = [0.7, 2, 3.5]

        init(_ triangles: some Collection<(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)>) {
            var low = SIMD2<Double>(repeating: .infinity), high = -low
            for t in triangles { for p in [t.0, t.1, t.2] { low = simd_min(low, SIMD2(p.x, p.y)); high = simd_max(high, SIMD2(p.x, p.y)) } }
            let size = triangles.isEmpty ? .zero : high - low
            from = triangles.isEmpty ? .zero : low
            step = max(0.5, max(size.x, size.y) / 1000)
            (wide, deep) = (Int(size.x / step) + 1, Int(size.y / step) + 1)
            tops = [Float](repeating: -.infinity, count: wide * deep)
            for t in triangles {
                let n = simd_cross(t.1 - t.0, t.2 - t.0)
                guard abs(n.z) > 0.25 * simd_length(n), abs(n.z) > 1e-9 else { continue }
                let a = (t.0 - SIMD3(from, 0)) / SIMD3(step, step, 1), b = (t.1 - SIMD3(from, 0)) / SIMD3(step, step, 1), c = (t.2 - SIMD3(from, 0)) / SIMD3(step, step, 1)
                let d = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
                let x0 = max(0, Int(min(a.x, b.x, c.x))), x1 = min(wide - 1, Int(max(a.x, b.x, c.x))), y0 = max(0, Int(min(a.y, b.y, c.y))), y1 = min(deep - 1, Int(max(a.y, b.y, c.y)))
                guard x0 <= x1, y0 <= y1 else { continue }
                for y in y0...y1 { for x in x0...x1 {
                    // (by the middle of each square)
                    let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                    let u = ((p.x - a.x) * (c.y - a.y) - (p.y - a.y) * (c.x - a.x)) / d, v = ((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / d
                    guard u >= 0, v >= 0, u + v <= 1 else { continue }
                    tops[y * wide + x] = max(tops[y * wide + x], Float(a.z + u * (b.z - a.z) + v * (c.z - a.z)))
                } }
            }
        }

        func top(_ p: SIMD2<Double>) -> Double {
            let q = (p - from) / step
            guard q.x >= 0, q.y >= 0, q.x < Double(wide), q.y < Double(deep) else { return -.infinity }
            return Double(tops[Int(q.y) * wide + Int(q.x)])
        }

        enum Sight { case open, partly, hidden }

        /// Whether a wall can be seen: `hidden` when it is indoors on both sides all over, `partly` when some of it is.
        func sight(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Sight {
            let n = simd_cross(b - a, c - a), l = simd_length(SIMD2(n.x, n.y)), middle = (a + b + c) / 3
            guard l > 1e-9, abs(n.z) < 0.25 * l else { return .open }
            let out = SIMD2(n.x, n.y) / l, along = SIMD2(-out.y, out.x)
            // A narrow one, the side of a pillar under the eaves, has to be indoors 2 m to its left and right too.
            let reach = [a, b, c].map { simd_dot(SIMD2($0.x, $0.y), along) }, aside = reach.max()! - reach.min()! < 3 ? [-2.0, 0, 2] : [0]
            let inside = [middle, a + (middle - a) * 0.15, b + (middle - b) * 0.15, c + (middle - c) * 0.15].count { p in
                aside.allSatisfy { s in
                    let q = SIMD2(p.x, p.y) + along * s
                    return Self.indoors.allSatisfy { d in top(q + out * d) > p.z + 0.05 && top(q - out * d) > p.z + 0.05 }
                }
            }
            return inside == 4 ? .hidden : inside > 0 ? .partly : .open
        }
    }

    // MARK: - BuildingFaces (baseline snapshot)

    /// Which triangles of a building are one face, and the direction each face looks: so that a wall or a side of a roof has one calm tone,
    /// however many pieces it was measured in. Lengths in tenths of a metre.
    nonisolated struct BuildingFaces {
        typealias Point = SIMD3<Int32>

        private(set) var points: [Point], isFoot: [Bool]
        /// Three points each.
        private(set) var triangles: [SIMD3<Int32>] = []
        /// The face each triangle is of, and where each face looks: roofs up, walls to either side.
        private(set) var faces: [Int32] = [], normals: [SIMD3<Float>] = []
        /// The faces of a curved roof have their neighbours' light in at their edges: by point and face.
        private var bent: [UInt64: SIMD3<Float>] = [:]

        /// What is one: points closer than this; triangles that differ less, as the cosine.
        static let near: Int32 = 3, same: Float = 0.990, alike: Float = 0.996
        /// A face with less than 1.5 m² or 0.7 m across is not seen as one: it has its neighbour's tone.
        static let small: (area: Float, wide: Float) = (150, 7)
        /// So is a strip of up to 1.3 m on something eight times its size: the sides of a pillar, a ledge.
        static let strip: (wide: Float, of: Float) = (13, 8)
        /// A step in a roof is a part of the roof up to this height; above it, it is a wall.
        static let step: Float = 7
        /// A step of up to 35° between two faces narrower than 8 m is a bend, and one of up to 12° between faces narrower than 15 m.
        static let bend: (cosine: Float, wide: Float) = (0.819, 80), slight: (cosine: Float, wide: Float) = (0.978, 150)

        init(_ given: [Point], isFoot foot: [Bool], _ list: [SIMD3<Int32>]) {
            (points, isFoot) = ([], [])
            let to = join(given, foot)
            var seen: Set<UInt64> = []
            seen.reserveCapacity(list.count)
            for t in list {
                let a = to[Int(t.x)], b = to[Int(t.y)], c = to[Int(t.z)]
                // (faces that come twice, each wall has a back, are one)
                if a != b, b != c, a != c, seen.insert(Self.key(a, b, c)).inserted { triangles.append(SIMD3(a, b, c)) }
            }
            if !triangles.isEmpty { group() }
        }

        static func key(_ a: Int32, _ b: Int32, _ c: Int32) -> UInt64 {
            let low = min(a, b, c), high = max(a, b, c), mid = a ^ b ^ c ^ low ^ high
            return UInt64(low) << 42 | UInt64(mid) << 21 | UInt64(high)
        }
        private static func pair(_ a: Int32, _ b: Int32) -> UInt64 { UInt64(UInt32(min(a, b))) << 32 | UInt64(UInt32(max(a, b))) }

        func at(_ i: Int32) -> SIMD3<Float> { SIMD3<Float>(points[Int(i)]) }

        /// Where a face looks at one of its points.
        func normal(_ face: Int32, at point: Int32) -> SIMD3<Float> {
            bent.isEmpty ? normals[Int(face)] : bent[UInt64(UInt32(point)) << 32 | UInt64(UInt32(face))] ?? normals[Int(face)]
        }

        /// Points that are nearly at one place become one: that is what closes hairline gaps and takes the crumbs off the eaves.
        private mutating func join(_ given: [Point], _ foot: [Bool]) -> [Int32] {
            let size = Self.near + 1
            func cell(_ p: Point) -> Point { Point((p.x + 40_000) / size, (p.y + 40_000) / size, (p.z + 80_000) / size) }
            func hash(_ c: Point) -> UInt64 { UInt64(UInt32(c.x)) << 42 | UInt64(UInt32(c.y)) << 21 | UInt64(UInt32(c.z)) }
            var there: [UInt64: Int32] = [:], next: [Int32] = []
            there.reserveCapacity(given.count)
            return given.indices.map { i in
                let p = given[i], c = cell(p)
                for x in -1...1 { for y in -1...1 { for z in -1...1 {
                    var j = there[hash(c &+ Point(Int32(x), Int32(y), Int32(z)))] ?? -1
                    while j >= 0 {
                        let d = points[Int(j)] &- p
                        if isFoot[Int(j)] == foot[i], d.x * d.x + d.y * d.y + d.z * d.z <= Self.near * Self.near { return j }
                        j = next[Int(j)]
                    }
                } } }
                let n = Int32(points.count), h = hash(c)
                points.append(p)
                isFoot.append(foot[i])
                next.append(there[h] ?? -1)
                there[h] = n
                return n
            }
        }

        private mutating func group() {
            let count = triangles.count
            var cross = [SIMD3<Float>](repeating: .zero, count: count), longest = [Float](repeating: 0, count: count), area = longest
            var sides: [(key: UInt64, of: Int32)] = []
            sides.reserveCapacity(count * 3)
            for (i, t) in triangles.enumerated() {
                let a = at(t.x), b = at(t.y), c = at(t.z), n = simd_cross(b - a, c - a)
                (cross[i], area[i], longest[i]) = (n, simd_length(n) / 2, max(simd_distance(a, b), simd_distance(b, c), simd_distance(c, a)))
                for (p, q) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] { sides.append((Self.pair(p, q), Int32(i))) }
            }
            sides.sort { ($0.key, $0.of) < ($1.key, $1.of) }
            // Triangles beside each other, and how long the edge between them is.
            var beside: [(a: Int32, b: Int32, long: Float)] = [], from = 0
            beside.reserveCapacity(count * 2)
            // (edges upright that have nothing beside them: the wall next to it has its points at other heights)
            var upright: [(of: Int32, x: Int32, y: Int32, low: Int32, high: Int32)] = []
            while from < sides.count {
                var to = from + 1
                while to < sides.count, sides[to].key == sides[from].key { to += 1 }
                if to - from > 1 {
                    let k = sides[from].key, long = simd_distance(at(Int32(k >> 32)), at(Int32(k & 0xffff_ffff)))
                    for i in from..<min(to, from + 4) { for j in i + 1..<min(to, from + 4) where i < j { beside.append((sides[i].of, sides[j].of, long)) } }
                } else {
                    let p = points[Int(sides[from].key >> 32)], q = points[Int(sides[from].key & 0xffff_ffff)]
                    if abs(p.x - q.x) < 3, abs(p.y - q.y) < 3, abs(p.z - q.z) > 5 { upright.append((sides[from].of, p.x, p.y, min(p.z, q.z), max(p.z, q.z))) }
                }
                from = to
            }
            var starts = [Int](repeating: 0, count: count + 1), next = [Int32](repeating: 0, count: beside.count * 2)
            for s in beside { starts[Int(s.a) + 1] += 1; starts[Int(s.b) + 1] += 1 }
            for i in 0..<count { starts[i + 1] += starts[i] }
            var fill = starts
            for s in beside { next[fill[Int(s.a)]] = s.b; fill[Int(s.a)] += 1; next[fill[Int(s.b)]] = s.a; fill[Int(s.b)] += 1 }

            // One face: from its largest triangle on, all beside it that look the same way. A sliver has no direction of its own.
            func isSliver(_ i: Int) -> Bool { area[i] * 2 < 2 * longest[i] }
            faces = [Int32](repeating: -1, count: count)
            var sums: [SIMD3<Float>] = [], areas: [Float] = [], long: [Float] = [], stack: [Int32] = []
            for seed in (0..<count).sorted(by: { (area[$0], $1) > (area[$1], $0) }) where faces[seed] < 0 {
                let f = Int32(sums.count)
                var sum = cross[seed], all = area[seed], far = longest[seed]
                faces[seed] = f
                stack.append(Int32(seed))
                while let i = stack.popLast() {
                    for j in next[starts[Int(i)]..<starts[Int(i) + 1]] where faces[Int(j)] < 0 {
                        let g = Int(j), d = simd_dot(sum, cross[g]), thin = isSliver(g)
                        guard thin || abs(d) >= Self.same * simd_length(sum) * area[g] * 2 else { continue }
                        faces[g] = f
                        all += area[g]
                        far = max(far, longest[g])
                        if !thin { sum += d < 0 ? -cross[g] : cross[g]; stack.append(j) }
                    }
                }
                sums.append(sum)
                areas.append(all)
                long.append(far)
            }
            normals = sums.map { n in
                let l = simd_length(n), u = l > 0 ? n / l : SIMD3(0, 0, 1)
                return u.z < 0 ? -u : u
            }
            let n = normals.count
            var low = [Float](repeating: .infinity, count: n), high = [Float](repeating: -.infinity, count: n)
            for (i, t) in triangles.enumerated() {
                let f = Int(faces[i])
                for p in [t.x, t.y, t.z] { let z = Float(points[Int(p)].z); (low[f], high[f]) = (min(low[f], z), max(high[f], z)) }
            }
            let isWall = (0..<n).map { abs(normals[$0].z) < 0.25 && high[$0] - low[$0] > Self.step }

            // The borders between faces.
            var borders: [UInt64: Float] = [:]
            upright.sort { ($0.x, $0.y, $0.of, $0.low) < ($1.x, $1.y, $1.of, $1.low) }
            for i in upright.indices {
                let a = upright[i]
                for b in upright[(i + 1)...] {
                    if b.x > a.x + 3 { break }
                    let long = min(a.high, b.high) - max(a.low, b.low)
                    if abs(b.y - a.y) <= 3, long > 0, faces[Int(a.of)] != faces[Int(b.of)] { borders[Self.pair(faces[Int(a.of)], faces[Int(b.of)]), default: 0] += Float(long) }
                }
            }
            for s in beside where faces[Int(s.a)] != faces[Int(s.b)] { borders[Self.pair(faces[Int(s.a)], faces[Int(s.b)]), default: 0] += s.long }
            func wide(_ f: Int) -> Float { areas[f] / max(long[f], 1) }

            // Walls and roofs that look nearly the same way have one tone, wherever on the building they are.
            var tones: [Int] = []
            for f in 0..<n {
                if let t = tones.first(where: { abs(simd_dot(normals[$0], normals[f])) > Self.alike }) { normals[f] = normals[t] } else if tones.count < 48 { tones.append(f) }
            }

            // What is too small to be a face of its own has the tone of the one it has the longest border with: a wall that of a wall, never of a roof
            // (it would be a white line down the front), a low step that of the roof before that of a wall.
            let given = areas, isStrip = (0..<n).map { wide($0) < Self.strip.wide }
            var isSmall = (0..<n).map { areas[$0] < Self.small.area || wide($0) < Self.small.wide }
            let list = borders.sorted { $0.key < $1.key }
            for _ in 0..<3 where isSmall.contains(true) || isStrip.contains(true) {
                var best: [Int: (isRoof: Int, long: Float, area: Float, from: Int)] = [:]
                for (k, l) in list {
                    let a = Int(k >> 32), b = Int(k & 0xffff_ffff)
                    for (s, g) in [(a, b), (b, a)] where areas[s] > 0 && !isSmall[g] && (isSmall[s] || isStrip[s] && given[s] * Self.strip.of < areas[g]) && (!isWall[s] || isWall[g]) {
                        let isRoof = !isWall[s] && normals[g].z > 0.25 ? 1 : 0
                        if let o = best[s], (o.isRoof, o.long, o.area) >= (isRoof, l, areas[g]) { continue }
                        best[s] = (isRoof, l, areas[g], g)
                    }
                }
                if best.isEmpty { break }
                for (s, o) in best { (normals[s], isSmall[s], areas[s]) = (normals[o.from], false, 0) }
            }
            // (a low step that touches nothing: the tone of the building's largest roof)
            if let roof = (0..<n).filter({ areas[$0] > 0 && normals[$0].z > 0.25 }).max(by: { areas[$0] < areas[$1] }) {
                for f in 0..<n where areas[f] > 0 && !isWall[f] && normals[f].z < 0.25 { (normals[f], areas[f]) = (normals[roof], 0) }
            }

            // Bends: the light goes over from one face to the next.
            var soft: [Int32: [Int32]] = [:]
            for (k, _) in list {
                let a = Int(k >> 32), b = Int(k & 0xffff_ffff), d = abs(simd_dot(normals[a], normals[b]))
                let across = d > Self.slight.cosine ? Self.slight.wide : Self.bend.wide
                guard d > Self.bend.cosine, d < 0.9999, areas[a] > 0, areas[b] > 0, wide(a) < across, wide(b) < across else { continue }
                soft[Int32(a), default: []].append(Int32(b))
                soft[Int32(b), default: []].append(Int32(a))
            }
            guard !soft.isEmpty else { return }
            var touching: [Int32: Set<Int32>] = [:]
            for (i, t) in triangles.enumerated() where soft[faces[i]] != nil { for p in [t.x, t.y, t.z] { touching[p, default: []].insert(faces[i]) } }
            for (p, all) in touching where all.count > 1 {
                for f in all {
                    let own = normals[Int(f)]
                    var sum = own
                    for g in soft[f] ?? [] where all.contains(g) { let o = normals[Int(g)]; sum += simd_dot(o, own) < 0 ? -o : o }
                    bent[UInt64(UInt32(p)) << 32 | UInt64(UInt32(f))] = simd_normalize(sum)
                }
            }
        }

        /// Where a face ends: the way out of it at its points, by `of`.
        /// Each face is drawn a hair wider than it is, so that nothing shines through where houses, or parts of one, only nearly meet.
        func ways(_ list: [(corners: SIMD3<Int32>, face: Int32)]) -> [UInt64: SIMD3<Float>] {
            struct Side { var times = 0, out = SIMD3<Float>.zero, a: Int32 = 0, b: Int32 = 0, face: Int32 = 0 }
            struct Edge: Hashable { var pair: UInt64, face: Int32 }
            var sides: [Edge: Side] = [:]
            sides.reserveCapacity(list.count * 2)
            for (t, f) in list {
                for (a, b, c) in [(t.x, t.y, t.z), (t.y, t.z, t.x), (t.z, t.x, t.y)] {
                    let p = at(a), d = at(b) - p, v = at(c) - p, l = simd_length_squared(d)
                    guard l > 0 else { continue }
                    let away = v - d * (simd_dot(v, d) / l), long = simd_length(away)
                    sides[Edge(pair: Self.pair(a, b), face: f), default: Side(a: a, b: b, face: f)].times += 1
                    if long > 0.5 { sides[Edge(pair: Self.pair(a, b), face: f)]!.out = -away / long }
                }
            }
            var sums: [UInt64: SIMD3<Float>] = [:]
            for s in sides.values where s.times == 1 { for p in [s.a, s.b] { sums[Self.of(p, s.face), default: .zero] += s.out } }
            return sums
        }
        /// The way out as the shader wants it: in 254 steps round the direction the corner has; 255: none.
        static func way(_ out: SIMD3<Float>?, _ normal: SIMD3<Float>) -> UInt8 {
            guard let out else { return 255 }
            let n = simd_normalize((normal * 127).rounded(.toNearestOrAwayFromZero))
            let u = simd_normalize(abs(n.z) < 0.9 ? SIMD3(-n.y, n.x, 0) : SIMD3(0, -n.z, n.y)), v = simd_cross(n, u), x = simd_dot(out, u), y = simd_dot(out, v)
            // (a small face has another one's direction: what lies across that is no way out)
            guard x * x + y * y > 0.1 else { return 255 }
            return UInt8(clamping: Int((atan2(y, x) / (2 * .pi) * 254 + 254).rounded()) % 254)
        }
        /// A point as a face has it.
        static func of(_ point: Int32, _ face: Int32) -> UInt64 { UInt64(UInt32(point)) << 32 | UInt64(UInt32(face)) }

        /// The same building with the points in one small cube made one: triangles that collapse go. - Returns: them, and each one's face
        func coarser(_ grid: Int32) -> [(corners: SIMD3<Int32>, face: Int32)] {
            func hash(_ i: Int) -> UInt64 {
                // (a foot stays a foot)
                let p = points[i], z = isFoot[i] ? 0 : (p.z + 80_000) / grid + 1
                return UInt64(UInt32((p.x + 40_000) / grid)) << 42 | UInt64(UInt32((p.y + 40_000) / grid)) << 21 | UInt64(UInt32(z))
            }
            var stand: [UInt64: Int32] = [:]
            for i in points.indices {
                // The highest one stands for all: roofs keep their height.
                if let s = stand[hash(i)], points[Int(s)].z >= points[i].z { continue }
                stand[hash(i)] = Int32(i)
            }
            let instead = points.indices.map { stand[hash($0)] ?? Int32($0) }
            var out: [(SIMD3<Int32>, Int32)] = [], seen: Set<UInt64> = []
            for (i, t) in triangles.enumerated() {
                let a = instead[Int(t.x)], b = instead[Int(t.y)], c = instead[Int(t.z)]
                if a != b, b != c, a != c, seen.insert(Self.key(a, b, c)).inserted { out.append((SIMD3(a, b, c), faces[i])) }
            }
            return out
        }
    }

    // MARK: - BuildingMesh (baseline snapshot)

    /// A corner of a building's face as the graphics chip gets it: 12 bytes.
    nonisolated struct BuildingVertex: BitwiseCopyable, Equatable, Sendable {
        /// Tenths of a metre: east and north of the cell's middle, up from its `level`.
        var x: Int16, y: Int16, z: Int16
        /// Which building of the part it is of; `foot`: it stands on the ground.
        var building: UInt16
        /// Where its face looks, of 127.
        var nx: Int8 = 0, ny: Int8 = 0, nz: Int8 = 127
        /// The way out of its face, where it is on the border of a roof (`BuildingFaces.way`); 255: none; 254: a wall that is partly indoors.
        var way: UInt8 = 255
        static let indoors: UInt8 = 254
        static let foot: UInt16 = 1 << 15
    }

    /// What is the same for a whole building: 16 bytes.
    nonisolated struct BuildingInfo: BitwiseCopyable, Equatable, Sendable {
        /// Its foot and its highest point, metres above the cell's `level`.
        var foot: Float, top: Float
        /// The first 32 bits of its number in swisstopo's data.
        var key: UInt32
        /// 1: a station's. 2: under the land or a roof on posts, no shade at its foot. 4: left out, a landmark stands there.
        /// 8: a roof without walls, drawn as a thin sheet one sees a little through.
        var flags: UInt32

        static let station: UInt32 = 1, floats: UInt32 = 2, hidden: UInt32 = 4, canopy: UInt32 = 8
    }

    /// The buildings of one cell, ready to be drawn.
    nonisolated struct BuildingMesh: Sendable {
        /// What fits 16-bit numbers together; most cells have one. All ranges are of the mesh's own arrays.
        struct Part: BitwiseCopyable, Sendable {
            var vertices = Span(), infos = Span()
            /// The triangles: every wall and roof; without what is smaller than about 1 m; without what is smaller than 3 m, and without sheds;
            /// and each building in its simplest form, small ones as boxes.
            var near = Span(), middle = Span(), far = Span(), block = Span()
        }
        struct Span: BitwiseCopyable, Sendable {
            var start: UInt32 = 0, count: UInt32 = 0
            var range: Range<Int> { Int(start)..<Int(start + count) }
            init() {}
            init(_ r: Range<Int>) { (start, count) = (UInt32(r.lowerBound), UInt32(r.count)) }
        }
        struct Head: BitwiseCopyable, Sendable {
            /// Metres above the sea of the height 0; the lowest and the highest point above it.
            var level: Double, low: Float, high: Float
            /// The furthest corner from the cell's middle, metres: some buildings reach out of their cell.
            var reach: SIMD2<Float>
        }

        var head: Head
        var parts: [Part] = [], vertices: [BuildingVertex] = [], indices: [UInt16] = [], infos: [BuildingInfo] = []
        /// The number of each building (48 bits) and its middle, in the order of `infos`.
        var keys: [UInt64] = [], middles: [SIMD2<Float>] = []

        /// A new number makes the phone decode its tiles again.
        static let version = 13
        static let foot = 0.3
        /// Walls go on this far under the ground, metres: the land is drawn a little higher or lower than it is.
        static let below = 12.0
        private static let earth = 6_378_137.0
        private static let most = 2000

        // MARK: Made from a file

        /// A corner further from the middle than this is a broken number: metres. The largest cell is 9 km wide.
        private static let furthest = 100_000.0

        /// - Parameter origin: the middle of the cell
        /// - Returns: nil: there is no building in it. One that is damaged throws.
        init?(_ file: BuildingFile, origin: CLLocationCoordinate2D) throws {
            // Every corner in metres round the cell's middle, its height above the sea.
            let frame = EarthFrame(origin), middle = file.middle
            var xyz: [SIMD3<Double>] = [], corners: [Int32] = [], owners: [Int32] = []
            for m in file.meshes {
                let base = Int32(xyz.count), t = m.matrix
                for i in stride(from: 0, to: m.mesh.positions.count, by: 3) {
                    let x = Double(m.mesh.positions[i]), y = Double(m.mesh.positions[i + 1]), z = Double(m.mesh.positions[i + 2])
                    // (glTF has y up: back to the earth's own axes)
                    var p = frame.local(SIMD3(t[0] * x + t[4] * y + t[8] * z + t[12], -(t[2] * x + t[6] * y + t[10] * z + t[14]), t[1] * x + t[5] * y + t[9] * z + t[13]) + middle)
                    guard abs(p.x) < Self.furthest, abs(p.y) < Self.furthest, abs(p.z) < Self.furthest else { throw BuildingFile.Failure.damaged }
                    p.z += (p.x * p.x + p.y * p.y) / (2 * Self.earth)
                    xyz.append(p)
                }
                for c in stride(from: 0, to: m.mesh.corners.count, by: 3) {
                    corners.append(m.mesh.corners[c] + base); corners.append(m.mesh.corners[c + 1] + base); corners.append(m.mesh.corners[c + 2] + base)
                    owners.append(m.mesh.batches.isEmpty ? 0 : m.mesh.batches[c])
                }
            }
            // The triangles of each building together.
            let count = Int(owners.max() ?? -1) + 1
            guard count > 0, count <= 65_536, (owners.min() ?? -1) >= 0 else { return nil }
            var starts = [Int](repeating: 0, count: count + 1)
            for o in owners { starts[Int(o) + 1] += 1 }
            for i in 0..<count { starts[i + 1] += starts[i] }
            var sorted = [Int32](repeating: 0, count: owners.count), at = starts
            for (t, o) in owners.enumerated() { sorted[at[Int(o)]] = Int32(t); at[Int(o)] += 1 }

            var lowest = Double.infinity
            for c in corners { lowest = min(lowest, xyz[Int(c)].z) }
            // (some files have a building far under the land by mistake)
            lowest = max(-100, lowest)
            head = Head(level: (lowest - Self.below).rounded(.down), low: .infinity, high: -.infinity, reach: .zero)

            let grounds = Self.grounds(file.table, count, starts, sorted, corners, xyz)
            var build = BuildingBuilder(level: head.level)
            func triangle(_ t: Int32) -> BuildingBuilder.Triangle { (xyz[Int(corners[Int(t) * 3])], xyz[Int(corners[Int(t) * 3 + 1])], xyz[Int(corners[Int(t) * 3 + 2])]) }
            let roofs = BuildingRoofs(sorted.map(triangle))
            for b in 0..<count where starts[b] < starts[b + 1] {
                let tris = sorted[starts[b]..<starts[b + 1]]
                func known<T>(_ v: [T?]) -> T? { v.indices.contains(b) ? v[b] : nil }
                // (one that is too large to be looked at closely is a block)
                build.add(tris.map(triangle), under: tris.count * 3 < 60_000 ? roofs : nil, key: Self.key(known(file.table.name)), stands: !Self.onPosts.contains(known(file.table.kind) ?? ""), isCanopy: Self.canopies.contains(known(file.table.kind) ?? ""), top: known(file.table.top), ground: grounds(b), into: &self)
            }
            build.close(&self)
            guard !parts.isEmpty else { return nil }
            for v in vertices {
                head.reach = simd_max(head.reach, SIMD2(abs(Float(v.x)), abs(Float(v.y))) / 10)
                head.low = min(head.low, Float(v.z) / 10)
                head.high = max(head.high, Float(v.z) / 10)
            }
        }

        /// Roofs on posts, covered bridges: they do not reach the ground.
        private static let canopies: Set<String> = ["Offenes Gebaeude", "Flugdach"]
        private static let onPosts: Set<String> = ["Offenes Gebaeude", "Flugdach", "Verbindungsbrücke", "Verbindungsbruecke", "Bruecke gedeckt", "Brücke gedeckt"]

        /// The first 48 bits of "ID_XXXXXXXX-XXXX-…"; 0: none.
        static func key(_ name: String?) -> UInt64 {
            guard var s = name.map({ Substring($0) }) else { return 0 }
            if s.hasPrefix("ID_") { s = s.dropFirst(3) }
            if s.hasPrefix("{") { s = s.dropFirst() }
            let p = s.split(separator: "-", maxSplits: 2)
            guard p.count >= 2, p[0].count == 8, p[1].count >= 4, let a = UInt64(p[0], radix: 16), let b = UInt64(p[1].prefix(4), radix: 16) else { return 0 }
            return a << 16 | b
        }

        /// The ground at each building as the table has it: its own, or the nearest known.
        private static func grounds(_ table: BuildingFile.Table, _ count: Int, _ starts: [Int], _ sorted: [Int32], _ corners: [Int32], _ xyz: [SIMD3<Double>]) -> (Int) -> Double? {
            func middle(_ b: Int) -> SIMD2<Double>? {
                guard starts[b] < starts[b + 1] else { return nil }
                let p = xyz[Int(corners[Int(sorted[starts[b]]) * 3])]
                return SIMD2(p.x, p.y)
            }
            let known = (0..<count).compactMap { b in table.ground.indices.contains(b) ? table.ground[b].flatMap { g in middle(b).map { (at: $0, ground: g) } } : nil }
            return { b in
                if table.ground.indices.contains(b), let g = table.ground[b] { return g }
                guard let m = middle(b) else { return nil }
                return known.min { simd_length_squared($0.at - m) < simd_length_squared($1.at - m) }?.ground
            }
        }

        // MARK: On the disk

        func blob() throws -> TileBlob {
            var w = TileBlob.Writer()
            w.add(value: head); w.add(parts); w.add(vertices); w.add(indices); w.add(infos); w.add(keys); w.add(middles)
            return try w.blob()
        }
        /// The blocks of the blob.
        enum Block: Int { case head, parts, vertices, indices, infos, keys, middles }
    }

    /// From the earth's own coordinates to metres round a place, x and y as the map has them there, z above the ellipsoid.
    nonisolated struct EarthFrame: Sendable {
        private let origin: SIMD3<Double>, east: SIMD3<Double>, north: SIMD3<Double>, up: SIMD3<Double>
        private static let a = 6_378_137.0, e2 = (1 / 298.257223563) * (2 - 1 / 298.257223563)

        init(_ p: CLLocationCoordinate2D) {
            let l = p.longitude * .pi / 180, b = p.latitude * .pi / 180, s = sin(b), w = 1 - Self.e2 * s * s, n = Self.a / w.squareRoot()
            origin = SIMD3(n * cos(b) * cos(l), n * cos(b) * sin(l), n * (1 - Self.e2) * s)
            // (the map takes the earth for a ball: a metre is a little more or less of it here)
            east = SIMD3(-sin(l), cos(l), 0) * w.squareRoot()
            north = SIMD3(-s * cos(l), -s * sin(l), cos(b)) * (w * w.squareRoot() / (1 - Self.e2))
            up = SIMD3(cos(b) * cos(l), cos(b) * sin(l), s)
        }

        func local(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let d = p - origin
            return SIMD3(simd_dot(east, d), simd_dot(north, d), simd_dot(up, d))
        }
    }

    /// Puts the buildings of a cell together, one after the other.
    fileprivate nonisolated struct BuildingBuilder {
        let level: Double
        private var near: [UInt16] = [], middle: [UInt16] = [], far: [UInt16] = [], block: [UInt16] = [], open = false
        private var start = (vertices: 0, infos: 0)

        init(level: Double) { self.level = level }

        typealias Triangle = (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)
        private typealias Corner = SIMD3<Int32>

        private static func whole(_ v: Double) -> Int32 { Int32(max(-32_767, min(32_767, (v * 10).rounded()))) }
        private static func key(_ c: Corner) -> UInt64 { UInt64(UInt16(bitPattern: Int16(c.x))) << 32 | UInt64(UInt16(bitPattern: Int16(c.y))) << 16 | UInt64(UInt16(bitPattern: Int16(c.z))) }

        /// The corners of one building: one for each place and each direction a face looks from there.
        private struct Corners {
            private(set) var building: UInt16
            let down: Int32
            private(set) var list: [BuildingVertex] = []
            private var there: [SIMD4<Int32>: UInt32] = [:]

            init(_ building: UInt16, down: Int32) { (self.building, self.down) = (building, down) }

            mutating func at(_ p: SIMD3<Int32>, isFoot: Bool, _ normal: SIMD3<Float>, way: UInt8 = 255) -> UInt32 {
                let n = SIMD3<Int32>((normal * 127).rounded(.toNearestOrAwayFromZero))
                let k = SIMD4(p.x, p.y, p.z * 2 + (isFoot ? 1 : 0), Int32(bitPattern: UInt32(way) << 24 | UInt32(n.x + 128) << 16 | UInt32(n.y + 128) << 8 | UInt32(n.z + 128)))
                if let v = there[k] { return v }
                let v = UInt32(list.count)
                list.append(BuildingVertex(x: Int16(clamping: p.x), y: Int16(clamping: p.y), z: Int16(clamping: isFoot ? p.z - down : p.z), building: building | (isFoot ? BuildingVertex.foot : 0),
                                           nx: Int8(clamping: n.x), ny: Int8(clamping: n.y), nz: Int8(clamping: n.z), way: way))
                there[k] = v
                return v
            }

            /// It is another one of its part.
            mutating func renumber(_ n: UInt16) {
                building = n
                for i in list.indices { list[i].building = list[i].building & BuildingVertex.foot | n }
            }
        }

        /// - Parameter roofs: nil: only the box round it
        mutating func add(_ given: [Triangle], under roofs: BuildingRoofs?, key: UInt64, stands: Bool, isCanopy: Bool, top: Double?, ground: Double?, into m: inout BuildingMesh) {
            var low = SIMD3<Double>(repeating: .infinity), high = -low
            for t in given { for p in [t.0, t.1, t.2] { low = simd_min(low, p); high = simd_max(high, p) } }
            // It begins above the ground where its highest point, less its own height, is above that: a roof on posts, an upper storey.
            let gap = top.flatMap { t in ground.map { t - (high.z - low.z) - $0 } } ?? 0
            let floats = gap > BuildingMesh.foot, foot = floats ? low.z - min(gap, 40) : low.z

            func corner(_ p: SIMD3<Double>) -> Corner { Corner(Self.whole(p.x), Self.whole(p.y), Self.whole(p.z - level)) }
            let tris = given.map { (corner($0.0), corner($0.1), corner($0.2)) }
            let info = BuildingInfo(foot: Float(foot - level), top: Float(high.z - level), key: UInt32(truncatingIfNeeded: key >> 16), flags: (floats || !stands ? BuildingInfo.floats : 0) | (isCanopy ? BuildingInfo.canopy : 0))
            let middle = SIMD2(Float((low.x + high.x) / 2), Float((low.y + high.y) / 2))
            guard let roofs else { boxed(tris, info, key, middle, into: &m); return }
            let footZ = Self.whole(foot + BuildingMesh.foot - level), feet = stands && !floats ? Self.wallFeet(tris) : []

            // Corners at the same place are one.
            var places: [UInt64: Int32] = [:], points: [Corner] = [], isFoot: [Bool] = []
            places.reserveCapacity(given.count)
            func point(_ c: Corner) -> Int32 {
                let k = Self.key(c)
                if let v = places[k] { return v }
                let v = Int32(points.count)
                points.append(c)
                isFoot.append(!floats && (c.z <= footZ || feet.contains(k)))
                places[k] = v
                return v
            }
            // Walls that nobody can see go, and those of which one sees a part stand back a little.
            let sights = given.map { roofs.sight($0.0, $0.1, $0.2) }
            let list = zip(tris, sights).filter { $0.1 != .hidden }.map { SIMD3(point($0.0.0), point($0.0.1), point($0.0.2)) }
            let own = BuildingFaces(points, isFoot: isFoot, list)
            guard !own.triangles.isEmpty else { return }
            var indoors = [Bool](repeating: false, count: own.normals.count)
            if sights.contains(.partly) {
                var areas = [SIMD2<Float>](repeating: .zero, count: own.normals.count)
                func back(_ i: Int32) -> SIMD3<Double> { SIMD3<Double>(own.points[Int(i)]) / 10 + SIMD3(0, 0, level) }
                for (t, f) in zip(own.triangles, own.faces) {
                    let a = simd_length(simd_cross(own.at(t.y) - own.at(t.x), own.at(t.z) - own.at(t.x)))
                    areas[Int(f)] += SIMD2(roofs.sight(back(t.x), back(t.y), back(t.z)) == .open ? 0 : a, a)
                }
                indoors = areas.map { $0.x > 0.3 * $0.y }
            }

            if m.infos.count - start.infos >= 1024 { close(&m) }
            var corners = Corners(UInt16(m.infos.count - start.infos), down: Int32(BuildingMesh.below * 10)), levels = [[UInt32]](repeating: [], count: 4)
            func put(_ l: Int, _ list: [(corners: SIMD3<Int32>, face: Int32)], bent: Bool = false) {
                let ways = own.ways(list)
                for (t, f) in list {
                    for p in [t.x, t.y, t.z] {
                        let n = bent ? own.normal(f, at: p) : own.normals[Int(f)]
                        // (walls are not widened: they would come through the roof)
                        let way = indoors[Int(f)] ? BuildingVertex.indoors : n.z > 0.25 ? BuildingFaces.way(ways[BuildingFaces.of(p, f)], n) : 255
                        levels[l].append(corners.at(own.points[Int(p)], isFoot: own.isFoot[Int(p)], n, way: way))
                    }
                }
            }
            let all = zip(own.triangles, own.faces).map { (corners: $0, face: $1) }
            put(0, all, bent: true)
            guard corners.list.count <= 65_535 else { boxed(tris, info, key, middle, into: &m); return }
            let size = high - low, wide = max(size.x, size.y)
            put(1, own.coarser(12))
            // (a shed is not seen from afar)
            if size.z > 5 || wide > 14 { put(2, own.coarser(35)) }
            // The simplest form: big ones by their outline, small ones as a box along their longest wall.
            if wide > 6 {
                let rough = own.coarser(65)
                if !isCanopy, rough.count < 10 || wide <= 26, let box = Self.box(own.triangles.map { (own.at($0.x), own.at($0.y), own.at($0.z)) }) {
                    levels[3] = Self.sides(box, &corners, stands: !floats)
                } else {
                    put(3, rough)
                }
            }
            // (a palace that would need too many numbers is drawn as it is from afar too)
            if corners.list.count > 65_535 {
                corners = Corners(corners.building, down: corners.down)
                levels = [[], [], [], []]
                put(0, all, bent: true)
                for l in 1...3 { levels[l] = levels[0] }
            }

            close(corners, levels, info, key, middle, into: &m)
        }

        /// A building of too many corners: only the box round it, from near as well.
        private mutating func boxed(_ tris: [(Corner, Corner, Corner)], _ info: BuildingInfo, _ key: UInt64, _ middle: SIMD2<Float>, into m: inout BuildingMesh) {
            guard let box = Self.box(tris.map { (SIMD3<Float>($0.0), SIMD3<Float>($0.1), SIMD3<Float>($0.2)) }) else { return }
            if m.infos.count - start.infos >= 1024 { close(&m) }
            var corners = Corners(UInt16(m.infos.count - start.infos), down: Int32(BuildingMesh.below * 10))
            let sides = Self.sides(box, &corners, stands: info.flags & BuildingInfo.floats == 0)
            close(corners, [sides, sides, sides, sides], info, key, middle, into: &m)
        }

        /// The building is whole: it joins the others of its part, or begins a new one.
        private mutating func close(_ given: Corners, _ levels: [[UInt32]], _ info: BuildingInfo, _ key: UInt64, _ middle: SIMD2<Float>, into m: inout BuildingMesh) {
            var corners = given
            if m.vertices.count - start.vertices + corners.list.count > 65_535 {
                close(&m)
                corners.renumber(0)
            }
            open = true
            m.infos.append(info)
            m.keys.append(key)
            m.middles.append(middle)
            let base = UInt32(m.vertices.count - start.vertices)
            m.vertices += corners.list
            near += levels[0].map { UInt16($0 + base) }
            self.middle += levels[1].map { UInt16($0 + base) }
            far += levels[2].map { UInt16($0 + base) }
            block += levels[3].map { UInt16($0 + base) }
        }

        /// The box round a building that lies along its longest edge: four corners at its foot and four above, tenths of a metre.
        /// Its roof is where the middle of the building's own roofs is, so that it fills as much of the sky.
        private static func box(_ tris: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]) -> [SIMD3<Float>]? {
            var along = SIMD2<Float>(1, 0), longest: Float = 0, low = Float.infinity, area: Float = 0, height: Float = 0
            for (a, b, c) in tris {
                for (p, q) in [(a, b), (b, c), (c, a)] {
                    let d = SIMD2(q.x - p.x, q.y - p.y), l = simd_length_squared(d)
                    if abs(q.z - p.z) < 3, l > longest { (longest, along) = (l, d) }
                }
                low = min(low, a.z, b.z, c.z)
                let flat = abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
                (area, height) = (area + flat, height + flat * (a.z + b.z + c.z) / 3)
            }
            guard longest > 0, area > 0 else { return nil }
            // (the floor counts in that as well where there is one: a mean between it and the roof is put right by its share)
            let e = along / longest.squareRoot(), n = SIMD2(-e.y, e.x)
            var from = SIMD2<Float>(repeating: .infinity), to = -from, roof: Float = 0, over: Float = 0
            for (a, b, c) in tris {
                let z = (a.z + b.z + c.z) / 3
                for p in [a, b, c] {
                    let q = SIMD2(simd_dot(e, SIMD2(p.x, p.y)), simd_dot(n, SIMD2(p.x, p.y)))
                    (from, to) = (simd_min(from, q), simd_max(to, q))
                }
                let flat = abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
                if z > height / area { (roof, over) = (roof + flat * z, over + flat) }
            }
            let top = over > 0 ? roof / over : height / area
            guard top - low > 5 else { return nil }
            let around = [SIMD2(from.x, from.y), SIMD2(to.x, from.y), SIMD2(to.x, to.y), SIMD2(from.x, to.y)].map { e * $0.x + n * $0.y }
            return around.map { SIMD3($0.x, $0.y, low) } + around.map { SIMD3($0.x, $0.y, top) }
        }

        /// The box's walls and roof (0…3 the foot, 4…7 the roof; nobody sees the floor).
        private static func sides(_ box: [SIMD3<Float>], _ corners: inout Corners, stands: Bool) -> [UInt32] {
            var out: [UInt32] = []
            func side(_ i: [Int], _ n: SIMD3<Float>) {
                let c = i.map { corners.at(Corner(Int32(box[$0].x.rounded()), Int32(box[$0].y.rounded()), Int32(box[$0].z.rounded())), isFoot: $0 < 4 && stands, n) }
                out += [c[0], c[1], c[2], c[0], c[2], c[3]]
            }
            for i in 0..<4 {
                let j = (i + 1) % 4, d = box[j] - box[i], l = max(simd_length(SIMD2(d.x, d.y)), 1)
                side([i, j, 4 + j, 4 + i], SIMD3(d.y / l, -d.x / l, 0))
            }
            side([4, 5, 6, 7], SIMD3(0, 0, 1))
            return out
        }

        mutating func close(_ m: inout BuildingMesh) {
            guard open else { return }
            var part = BuildingMesh.Part()
            part.vertices = .init(start.vertices..<m.vertices.count)
            part.infos = .init(start.infos..<m.infos.count)
            func put(_ list: [UInt16]) -> BuildingMesh.Span { let at = m.indices.count; m.indices += list; return .init(at..<m.indices.count) }
            (part.near, part.middle, part.far, part.block) = (put(near), put(middle), put(far), put(block))
            if part.near.count > 0 { m.parts.append(part) }
            (near, middle, far, block, open) = ([], [], [], [], false)
            start = (m.vertices.count, m.infos.count)
        }

        /// The lowest corners of walls that end above the building's lowest point: on a slope the uphill side stands on the ground higher
        /// up. A corner is one when a wall of 2.5 m or more goes up from it and no roof or terrace is there.
        private static func wallFeet(_ tris: [(Corner, Corner, Corner)]) -> Set<UInt64> {
            struct Column { var low: Int32, high: Int32 }
            let over: Int32 = 25
            func column(_ c: Corner) -> UInt64 { key(Corner(c.x, c.y, 0)) }
            var columns: [UInt64: Column] = [:], flat: [Int] = [], across: [Int] = []
            columns.reserveCapacity(tris.count)
            for (i, t) in tris.enumerated() {
                let a = SIMD3<Double>(t.0), n = simd_cross(SIMD3<Double>(t.1) - a, SIMD3<Double>(t.2) - a), l = simd_length(n)
                guard l > 1e-6 else { continue }
                for c in [t.0, t.1, t.2] {
                    let k = column(c)
                    if let r = columns[k] { columns[k] = Column(low: min(r.low, c.z), high: max(r.high, c.z)) } else { columns[k] = Column(low: c.z, high: c.z) }
                }
                if abs(n.z) / l >= 0.2 { flat.append(i) }
                if abs(n.z) / l > 0.01 { across.append(i) }
            }
            func isFoot(_ c: Corner) -> Bool { columns[column(c)].map { $0.low == c.z && $0.high - c.z >= over } ?? false }
            /// Something of the building is over the face: it is a floor, not a terrace.
            func covered(_ i: Int) -> Bool {
                let t = tris[i], p = SIMD3<Double>(t.0) * 0.3141 + SIMD3<Double>(t.1) * 0.3359 + SIMD3<Double>(t.2) * 0.35
                return across.contains { j in
                    let (a, b, c) = (SIMD3<Double>(tris[j].0), SIMD3<Double>(tris[j].1), SIMD3<Double>(tris[j].2))
                    guard p.x >= min(a.x, b.x, c.x), p.x <= max(a.x, b.x, c.x), p.y >= min(a.y, b.y, c.y), p.y <= max(a.y, b.y, c.y) else { return false }
                    let d = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
                    guard abs(d) > 1e-9 else { return false }
                    let l1 = ((b.y - c.y) * (p.x - c.x) + (c.x - b.x) * (p.y - c.y)) / d, l2 = ((c.y - a.y) * (p.x - c.x) + (a.x - c.x) * (p.y - c.y)) / d
                    return l1 >= 0 && l2 >= 0 && l1 + l2 <= 1 && l1 * a.z + l2 * b.z + (1 - l1 - l2) * c.z > p.z + 0.5
                }
            }
            var roofed: Set<UInt64> = [], out: Set<UInt64> = []
            for i in flat {
                let t = tris[i]
                if isFoot(t.0), isFoot(t.1), isFoot(t.2), covered(i) { continue }
                for c in [t.0, t.1, t.2] { roofed.insert(key(c)) }
            }
            for t in tris { for c in [t.0, t.1, t.2] where isFoot(c) && !roofed.contains(key(c)) { out.insert(key(c)) } }
            return out
        }
    }

    // MARK: - BuildingCells (baseline snapshot)

    /// One of swisstopo's two sets of buildings (one is newer and does not cover the whole country yet), cut into equal cells.
    nonisolated struct BuildingSet: Codable, Equatable, Sendable {
        /// Where its files are, with a slash at the end.
        var base: String
        var name: String
        /// Degrees.
        var west: Double, south: Double, east: Double, north: Double
        /// The level of the cells with the buildings in them: the set has 2^level of them each way.
        var level: Int

        static let root = "https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/tileset.json"
        private static let levels = ["sb3_0": 11, "sb2_0": 9]

        /// What the list at `root` names: the sets and where each says more.
        static func lists(_ json: Data, at address: String = root) -> [(name: String, url: String)] {
            guard let tree = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any], let top = tree["root"] as? [String: Any], let from = URL(string: address) else { return [] }
            return (top["children"] as? [[String: Any]] ?? []).compactMap { child in
                guard let uri = (child["content"] as? [String: Any])?["uri"] as? String, uri.hasSuffix("/tileset.json"), let url = URL(string: uri, relativeTo: from) else { return nil }
                return (url.deletingLastPathComponent().lastPathComponent, url.absoluteString)
            }
        }

        /// The set as its own list describes it; nil for one the app does not know.
        init?(name: String, url: String, list: Data) {
            guard let level = Self.levels[name], url.hasSuffix("tileset.json"), let tree = (try? JSONSerialization.jsonObject(with: list)) as? [String: Any],
                  let volume = (tree["root"] as? [String: Any])?["boundingVolume"] as? [String: Any],
                  let r = (volume["region"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), r.count >= 4, r[2] > r[0], r[3] > r[1]
            else { return nil }
            self.init(base: String(url.dropLast("tileset.json".count)), name: name, west: r[0] * 180 / .pi, south: r[1] * 180 / .pi, east: r[2] * 180 / .pi, north: r[3] * 180 / .pi, level: level)
        }

        init(base: String, name: String, west: Double, south: Double, east: Double, north: Double, level: Int) {
            (self.base, self.name, self.west, self.south, self.east, self.north, self.level) = (base, name, west, south, east, north, level)
        }

        var count: Int { 1 << level }
        var width: Double { (east - west) / Double(count) }
        var height: Double { (north - south) / Double(count) }

        func cell(at p: CLLocationCoordinate2D) -> BuildingCell? {
            let x = Int(((p.longitude - west) / width).rounded(.down)), y = Int(((p.latitude - south) / height).rounded(.down))
            return (0..<count).contains(x) && (0..<count).contains(y) ? BuildingCell(self, x, y) : nil
        }

        /// The cells within `radius` metres of a place.
        func cells(round p: CLLocationCoordinate2D, radius: Double) -> [BuildingCell] {
            var out: [BuildingCell] = []
            each(round: p, radius: radius) { let c = BuildingCell(self, $0, $1); if c.distance(to: p) <= radius { out.append(c) } }
            return out
        }

        /// The same for one who knows most of them and need not have them made: the columns and rows of the square round that circle.
        func each(round p: CLLocationCoordinate2D, radius: Double, _ found: (_ x: Int, _ y: Int) -> Void) {
            let north = radius / BuildingCell.degree, east = north / cos(p.latitude * .pi / 180), last = Double(count - 1)
            func index(_ v: Double) -> Int { Int(min(last, max(0, v.rounded(.down)))) }
            guard p.longitude + east > west, p.longitude - east < self.east, p.latitude + north > south, p.latitude - north < self.north else { return }
            for x in index((p.longitude - east - west) / width)...index((p.longitude + east - west) / width) {
                for y in index((p.latitude - north - south) / height)...index((p.latitude + north - south) / height) {
                    found(x, y)
                }
            }
        }

        /// The cells an area with straight edges and no dents touches, given by its corners in turn: row by row, from the area's edge to its edge.
        func cells(in corners: [CLLocationCoordinate2D]) -> [BuildingCell] {
            var out: [BuildingCell] = []
            each(in: corners) { out.append(BuildingCell(self, $0, $1)) }
            return out
        }

        /// The same, only their columns and rows.
        func each(in corners: [CLLocationCoordinate2D], _ found: (_ x: Int, _ y: Int) -> Void) {
            let p = corners.map { SIMD2(($0.longitude - west) / width, ($0.latitude - south) / height) }, last = Double(count)
            guard p.count > 2, let low = p.map(\.y).min(), let high = p.map(\.y).max(), high > 0, low < last else { return }
            for y in Int(max(0, low))...Int(min(last - 1, high)) {
                // Where the area is within this row: its corners there, and where its edges cross the row's two borders.
                var from = Double.infinity, to = -Double.infinity
                for i in p.indices {
                    let a = p[i], b = p[(i + 1) % p.count]
                    if a.y >= Double(y), a.y <= Double(y + 1) { (from, to) = (min(from, a.x), max(to, a.x)) }
                    for border in [Double(y), Double(y + 1)] where (a.y - border) * (b.y - border) < 0 {
                        let x = a.x + (b.x - a.x) * (border - a.y) / (b.y - a.y)
                        (from, to) = (min(from, x), max(to, x))
                    }
                }
                guard to >= 0, from < last, from <= to else { continue }
                for x in Int(max(0, from))...Int(min(last - 1, to)) { found(x, y) }
            }
        }
    }

    /// One cell of a set: a file with the buildings that stand in it, or nothing.
    nonisolated struct BuildingCell: Hashable, Sendable {
        struct Key: Hashable, Sendable, Codable {
            var set: String, x: Int32, y: Int32
            var name: String { "\(set)-\(x)-\(y)" }
        }

        static let degree = 6_378_137 * Double.pi / 180
        let key: Key, level: Int
        private let base: String
        var url: String { "\(base)\(level)/\(key.x)/\(key.y).b3dm" }
        let west: Double, south: Double, east: Double, north: Double
        /// Metres.
        let size: Double

        init(_ set: BuildingSet, _ x: Int, _ y: Int) {
            key = Key(set: set.name, x: Int32(x), y: Int32(y))
            base = set.base
            level = set.level
            west = set.west + Double(x) * set.width
            east = west + set.width
            south = set.south + Double(y) * set.height
            north = south + set.height
            size = max(set.width * Self.degree * cos((south + north) / 2 * .pi / 180), set.height * Self.degree)
        }

        static func == (a: BuildingCell, b: BuildingCell) -> Bool { a.key == b.key }
        func hash(into h: inout Hasher) { h.combine(key) }

        var middle: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2) }

        /// Metres from a place to the nearest point of the cell.
        func distance(to p: CLLocationCoordinate2D) -> Double {
            let x = max(west - p.longitude, 0, p.longitude - east) * cos(p.latitude * .pi / 180), y = max(south - p.latitude, 0, p.latitude - north)
            return (x * x + y * y).squareRoot() * Self.degree
        }
    }

    /// Which cells the picture needs: every one that is seen, so a town has no holes and no edge.
    nonisolated enum BuildingChoice {
        /// The buildings begin at this zoom.
        static let zoom = 13.7
        /// Metres from the eye there are buildings at most: beyond, a house is two points wide.
        static let reach = 7600.0
        /// Cells round the middle that are loaded although they are not seen, metres: the map may turn.
        static let round = 500.0

        struct Limits: Sendable {
            /// `most`: asked for at once. The next ones are asked for as these come.
            var reach = BuildingChoice.reach, most = 300
            /// Little data: a town round the middle, not all the way to the horizon.
            static let lean = Limits(reach: 2500, most: 60)
        }

        /// A set's cells as a frame sees them, without a projection for each: over a few kilometres degrees are metres.
        struct Ground {
            private let corner: SIMD2<Double>, step: SIMD2<Double>, eye: SIMD2<Double>, middle: SIMD2<Double>, down: Double

            /// - Parameter land: the height of the land, metres above the sea: one for all, as it only says what comes first
            init(_ s: BuildingSet, _ f: WorldFrame, land: Double) {
                let p = f.middle, d = 0.01, a = f.anchor.metres(p), b = f.anchor.metres(CLLocationCoordinate2D(latitude: p.latitude + d, longitude: p.longitude + d)), degree = (b - a) / d
                step = SIMD2(s.width, s.height) * degree
                corner = a + SIMD2(s.west - p.longitude, s.south - p.latitude) * degree
                (eye, middle, down) = (SIMD2(f.eye.x, f.eye.y), a, f.eye.z - f.up(land))
            }

            /// Metres to the nearest point of a cell: from the eye, and over the ground from the middle of the map.
            func away(_ x: Int, _ y: Int) -> (eye: Double, middle: Double) {
                let low = corner + step * SIMD2(Double(x), Double(y)), high = low + step
                return ((simd_length_squared(simd_clamp(eye, low, high) - eye) + down * down).squareRoot(), simd_length(simd_clamp(middle, low, high) - middle))
            }
        }

        /// What to ask for, the nearest first: every cell that is seen and not known yet, and those round the middle.
        static func wishes(_ f: WorldFrame, _ sets: [BuildingSet], _ limits: Limits, reach: Double, land: Double, isKnown: (TileKey) -> Bool) -> [TileQueue.Wish] {
            let corners = seen(f, reach: reach, low: 150)
            var out: [TileQueue.Wish] = []
            for s in sets {
                let ground = Ground(s, f, land: land)
                // (a thousand cells are seen, and nearly all of them are there: so first whether it is known. What is just beside the picture comes
                // after what is in it: the map may turn. Of two wishes for one the later counts)
                s.each(round: f.middle, radius: round) { x, y in
                    let key = TileKey(s.level, x, y)
                    guard !isKnown(key) else { return }
                    let away = ground.away(x, y)
                    if away.middle <= round, away.eye <= reach { out.append(.init(key: key, rank: TileQueue.rank(away: away.eye) * 4)) }
                }
                s.each(in: corners) { x, y in
                    let key = TileKey(s.level, x, y)
                    guard !isKnown(key) else { return }
                    let away = ground.away(x, y).eye
                    if away <= reach { out.append(.init(key: key, rank: TileQueue.rank(away: away))) }
                }
            }
            guard out.count > limits.most else { return out }
            out.sort { $0.rank < $1.rank }
            return Array(out.prefix(limits.most))
        }

        /// The ground that is seen, up to `reach` from the eye: its corners in turn, a little wider than the screen.
        /// - Parameter low: how far below the map's plane the lowest ground is, metres: down there more of it is seen
        static func seen(_ f: WorldFrame, reach: Double, low: Double = 0) -> [CLLocationCoordinate2D] {
            let w = Double(f.size.width), h = Double(f.size.height)
            return [(-0.08, 1.04), (1.08, 1.04), (1.08, -0.02), (-0.08, -0.02)].map { x, y in
                let d = f.ray(CGPoint(x: x * w, y: y * h)), down = f.eye.z + low
                // (above the horizon, or beyond the reach: as far as that over the ground)
                let flat = SIMD2(d.x, d.y), most = reach / max(simd_length(flat), 1e-6)
                let t = d.z < 0 ? min(down / -d.z, most) : most
                return f.anchor.place(SIMD2(f.eye.x, f.eye.y) + flat * t)
            }
        }
    }

    // MARK: - QuantizedMesh (baseline snapshot)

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

        init(_ data: Data) throws {
            // (the head: the middle of the tile, low, high, a sphere round it, a point for the horizon)
            guard data.count >= 92 else { throw Failure.damaged }
            var at = 88
            let bytes = data.count
            let out = try data.withUnsafeBytes { (b: UnsafeRawBufferPointer) throws -> (Float, Float, [UInt16], [UInt16], [UInt16], [UInt32], [SIMD3<Float>]) in
                func u32() throws -> Int {
                    guard at + 4 <= bytes else { throw Failure.damaged }
                    defer { at += 4 }
                    return Int(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
                }
                func float(_ o: Int) -> Float { Float(bitPattern: UInt32(littleEndian: b.loadUnaligned(fromByteOffset: o, as: UInt32.self))) }
                let low = float(24), high = float(28), n = try u32()
                // (broken heights would be slopes of no number)
                guard low >= -1000, high <= 10_000, high >= low, n > 2, n < 1 << 20, at + n * 6 <= bytes else { throw Failure.damaged }
                func deltas() throws -> [UInt16] {
                    var value = 0, bad = false
                    let from = at
                    let list = [UInt16](unsafeUninitializedCapacity: n) { p, count in
                        for i in 0..<n {
                            let d = Int(UInt16(littleEndian: b.loadUnaligned(fromByteOffset: from + i * 2, as: UInt16.self)))
                            value += (d >> 1) ^ -(d & 1)
                            if value < 0 || value > 32767 { bad = true }
                            p.initializeElement(at: i, to: UInt16(truncatingIfNeeded: value))
                        }
                        count = n
                    }
                    guard !bad else { throw Failure.damaged }
                    at += n * 2
                    return list
                }
                let u = try deltas(), v = try deltas(), h = try deltas()
                let wide = n > 65536
                if wide { at = (at + 3) & ~3 }
                let count = try u32() * 3, size = wide ? 4 : 2
                guard count >= 3, at + count * size <= bytes else { throw Failure.damaged }
                // (each index is counted back from the highest so far: "high water mark")
                var next = 0, bad = false
                let from = at
                let triangles = [UInt32](unsafeUninitializedCapacity: count) { p, used in
                    for i in 0..<count {
                        let code = wide ? Int(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: from + i * 4, as: UInt32.self)))
                            : Int(UInt16(littleEndian: b.loadUnaligned(fromByteOffset: from + i * 2, as: UInt16.self)))
                        let k = next - code
                        if code == 0 { next += 1 }
                        if k < 0 || k >= n { bad = true }
                        p.initializeElement(at: i, to: UInt32(truncatingIfNeeded: k))
                    }
                    used = count
                }
                guard !bad else { throw Failure.damaged }
                at += count * size
                for _ in 0..<4 { at += try u32() * size } // (the points at the four edges)
                var normals: [SIMD3<Float>] = []
                while at + 5 <= bytes { // extensions: a number, a length, what it is
                    let kind = b[at]
                    at += 1
                    let length = try u32()
                    guard at + length <= bytes else { break }
                    if kind == 1, length == n * 2 {
                        normals = (0..<n).map { Self.unfold(b[at + $0 * 2], b[at + $0 * 2 + 1]) }
                    }
                    at += length
                }
                return (low, high, u, v, h, triangles, normals)
            }
            (low, high, u, v, h, triangles, normals) = out
            // (the tile's middle, metres from the earth's: near enough the way up, the earth is only a little flat)
            let middle = data.withUnsafeBytes { b in (0..<3).map { Double(bitPattern: UInt64(littleEndian: b.loadUnaligned(fromByteOffset: $0 * 8, as: UInt64.self))) } }
            let far = (middle[0] * middle[0] + middle[1] * middle[1] + middle[2] * middle[2]).squareRoot()
            if far.isFinite, far > 1 { sky = SIMD3(Float(middle[0] / far), Float(middle[1] / far), Float(middle[2] / far)) }
        }

        /// A direction from two bytes: a point on an octahedron laid flat.
        static func unfold(_ a: UInt8, _ b: UInt8) -> SIMD3<Float> {
            var x = Float(a) / 255 * 2 - 1, y = Float(b) / 255 * 2 - 1
            let z = 1 - abs(x) - abs(y)
            if z < 0 { (x, y) = ((1 - abs(y)) * (x >= 0 ? 1 : -1), (1 - abs(x)) * (y >= 0 ? 1 : -1)) }
            let v = SIMD3(x, y, z)
            return v / max(1e-6, (v * v).sum().squareRoot())
        }
    }

    // MARK: - LandMesh (baseline snapshot)

    /// One tile of the land as the app keeps it: swisstopo's irregular mesh, its points on Mercator's map, its triangles sorted into 4 × 4 parts so that
    /// what is out of sight need not be drawn, and a skirt round its edge that hides the step to a neighbour of another level.
    ///
    /// The mesh is kept as it comes: an even grid of as many triangles is up to ten times further off at a cliff (Lauterbrunnen, level 13: 91 m
    /// instead of 9 m at the worst percent).
    nonisolated struct LandMesh: Sendable {
        /// 8 bytes. x and y are 0…32767 from the north-west; the highest bit of x says "skirt". h: 0…65535 of `range`.
        struct Point: BitwiseCopyable, Sendable {
            var x: UInt16, y: UInt16, h: UInt16
            /// How far the way up leans to the east and to the north, −127…127.
            var lean: SIMD2<Int8>
        }

        /// A sixteenth of the tile: its triangles, and the box round them (as in `Point`, heights in metres).
        struct Part: BitwiseCopyable, Sendable {
            var first: UInt32 = 0, count: UInt32 = 0
            var west: Float = 0, north: Float = 0, east: Float = 0, south: Float = 0
            var low: Float = 0, high: Float = 0
        }

        static let version = 7
        static let side = 4, full: Float = 32767, hang: UInt16 = 0x8000

        var low: Float, range: Float
        var points: [Point]
        var triangles: [UInt32]
        /// Row by row from the north-west, and after them the skirt.
        var parts: [Part]

        init(_ mesh: QuantizedMesh, _ key: TileKey) {
            let n = mesh.u.count, rect = LandGrid.rect(key)
            let count = Double(1 << Int(key.level)), south = Double(key.y) / count * 180 - 90, west = Double(key.x) / count * 180 - 180, degrees = 180 / count
            let low = mesh.low, range = max(0.01, mesh.high - mesh.low)
            // The points' rows are even in degrees; on the map they are not. (Exact at 65 rows, between them the curve through three.)
            let steps = 64
            let rows = (0...steps).map { (LocalFrame.y(south + degrees * Double($0) / Double(steps)) - rect.north) / rect.height * Double(Self.full) }
            // The earth's axes, east and north. (One pair is enough for a tile, but at the coarsest levels.)
            func axes(_ lon: Double, _ lat: Double) -> (SIMD3<Float>, SIMD3<Float>) {
                let (o, a) = (lon * .pi / 180, lat * .pi / 180)
                return (SIMD3(Float(-sin(o)), Float(cos(o)), 0), SIMD3(Float(-sin(a) * cos(o)), Float(-sin(a) * sin(o)), Float(cos(a))))
            }
            let middle = axes(west + degrees / 2, south + degrees / 2)
            var points: [Point] = []
            points.reserveCapacity(n + 1024)
            let ups = mesh.normals
            for i in 0..<n {
                let t = Double(mesh.v[i]) / Double(Self.full) * Double(steps), k = min(Int(t), steps - 1), f = t - Double(k)
                let bend = k + 2 <= steps ? (rows[k + 2] - 2 * rows[k + 1] + rows[k]) / 2 : (rows[k + 1] - 2 * rows[k] + rows[k - 1]) / 2
                let y = rows[k] + (rows[k + 1] - rows[k]) * f + bend * f * (f - 1)
                var lean = SIMD2<Float>.zero
                if !ups.isEmpty {
                    let (e, o) = key.level > 8 ? middle : axes(west + degrees * Double(mesh.u[i]) / 32767, south + degrees * Double(mesh.v[i]) / 32767)
                    lean = SIMD2(simd_dot(ups[i], e), simd_dot(ups[i], o))
                }
                points.append(Point(x: mesh.u[i], y: UInt16(max(0, min(32767, y.rounded()))), h: UInt16((Float(mesh.h[i]) / 32767 * 65535).rounded()),
                                    lean: SIMD2(Int8((lean.x * 127).rounded()), Int8((lean.y * 127).rounded()))))
            }

            if !ups.isEmpty, key.level >= 10 {
                let metre = LocalFrame(CLLocationCoordinate2D(latitude: south + degrees / 2, longitude: west + degrees / 2)).metre
                Self.calm(&points, mesh.triangles, range: range, wide: rect.width / metre, tall: rect.height / metre)
            }

            self.init(low: low, range: range, points, mesh.triangles)
        }

        /// Of the surface's points and triangles: sorts them into parts and hangs the skirt round it.
        init(low: Float, range: Float, _ surface: [Point], _ corners: [UInt32]) {
            var points = surface
            let n = points.count
            (self.low, self.range) = (low, range)
            // Each triangle goes to the part its middle is in, the parts one after the other.
            let t = corners.count / 3, cell = 3 * 32768 / Self.side
            var home = [UInt8](repeating: 0, count: t), sizes = [Int](repeating: 0, count: 16)
            for i in 0..<t {
                let (a, b, c) = (points[Int(corners[i * 3])], points[Int(corners[i * 3 + 1])], points[Int(corners[i * 3 + 2])])
                let p = (Int(a.y) + Int(b.y) + Int(c.y)) / cell * Self.side + (Int(a.x) + Int(b.x) + Int(c.x)) / cell
                home[i] = UInt8(p)
                sizes[p] += 1
            }
            var at = [Int](repeating: 0, count: 16), parts = [Part](repeating: Part(), count: 17)
            for p in 0..<16 { at[p] = p == 0 ? 0 : at[p - 1] + sizes[p - 1]; parts[p] = Part(first: UInt32(at[p] * 3), count: UInt32(sizes[p] * 3), west: 32767, north: 32767, east: 0, south: 0, low: .infinity, high: -.infinity) }
            var triangles = [UInt32](repeating: 0, count: t * 3)
            let toMetres = range / 65535
            for i in 0..<t {
                let p = Int(home[i]), o = at[p] * 3
                at[p] += 1
                for k in 0..<3 {
                    let v = corners[i * 3 + k], q = points[Int(v)], h = low + Float(q.h) * toMetres
                    triangles[o + k] = v
                    parts[p].west = min(parts[p].west, Float(q.x)); parts[p].east = max(parts[p].east, Float(q.x))
                    parts[p].north = min(parts[p].north, Float(q.y)); parts[p].south = max(parts[p].south, Float(q.y))
                    parts[p].low = min(parts[p].low, h); parts[p].high = max(parts[p].high, h)
                }
            }

            // The skirt: the points of each edge once more, hanging (how deep, the frame says), and two triangles between two of them.
            let first = triangles.count
            for edge in 0..<4 {
                let line = (0..<n).filter { let p = points[$0]; return edge == 0 ? p.y == 0 : edge == 1 ? p.y == 32767 : edge == 2 ? p.x == 0 : p.x == 32767 }
                    .sorted { edge < 2 ? points[$0].x < points[$1].x : points[$0].y < points[$1].y }
                guard line.count > 1 else { continue }
                let from = points.count
                for i in line { var p = points[i]; p.x |= Self.hang; points.append(p) }
                for i in 0..<line.count - 1 {
                    let (a, b, c, d) = (UInt32(line[i]), UInt32(line[i + 1]), UInt32(from + i), UInt32(from + i + 1))
                    triangles += [a, c, b, b, c, d]
                }
            }
            parts[16] = Part(first: UInt32(first), count: UInt32(triangles.count - first), west: 0, north: 0, east: Self.full, south: Self.full, low: low, high: low + range)
            (self.points, self.triangles, self.parts) = (points, triangles, parts)
        }

        /// The ways up on walls, evened out. There swisstopo's points stand in a zigzag of the wall's upper and its lower edge, and each looks another way: drawn so, a cliff
        /// is a comb. So where the land is steeper than 50° the way up is that of its heights, smoothed over some 8 m. Less steep land takes a good half of it near by, so that
        /// ridges and edges are rounded by the light and slopes are quiet. Short, low slopes in otherwise even land (quays, ramps, dams of up to some 5 m) have next to no light of
        /// their own: they are a few rough triangles, and drew bright streaks along every river in a town. The shape stays as it is. Points at the tile's edge keep theirs, which the neighbour has too.
        static func calm(_ points: inout [Point], _ triangles: [UInt32], range: Float, wide: Double, tall: Double) {
            let side = 96, n = side + 1, isNear = max(wide, tall) / Double(side) < 7
            guard Double(range) > (isNear ? 1.5 : min(wide, tall) / 40) else { return }
            let step = full / Float(side), scale = range / 65535
            // The heights on an even grid…
            var field = [Float](repeating: .nan, count: n * n)
            field.withUnsafeMutableBufferPointer { f in points.withUnsafeBufferPointer { p in
                for t in stride(from: 0, to: triangles.count - 2, by: 3) {
                    let (a, b, c) = (p[Int(triangles[t])], p[Int(triangles[t + 1])], p[Int(triangles[t + 2])])
                    let (ax, ay, bx, by, cx, cy) = (Float(a.x) / step, Float(a.y) / step, Float(b.x) / step, Float(b.y) / step, Float(c.x) / step, Float(c.y) / step)
                    let area = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
                    guard abs(area) > 1e-9 else { continue }
                    let x0 = Int(min(ax, bx, cx).rounded(.up)), x1 = Int(max(ax, bx, cx).rounded(.down)), y0 = Int(min(ay, by, cy).rounded(.up)), y1 = Int(max(ay, by, cy).rounded(.down))
                    guard x0 <= x1, y0 <= y1 else { continue }
                    for y in y0...y1 { for x in x0...x1 {
                        let (u, v) = (Float(x), Float(y))
                        let j = ((u - ax) * (cy - ay) - (cx - ax) * (v - ay)) / area, k = ((bx - ax) * (v - ay) - (u - ax) * (by - ay)) / area
                        if j >= -1e-3, k >= -1e-3, j + k <= 1.002 { f[y * n + x] = (Float(a.h) * (1 - j - k) + Float(b.h) * j + Float(c.h) * k) * scale }
                    } }
                }
            } }
            for i in 1..<n * n where field[i].isNaN { field[i] = field[i - 1] }
            guard !field[0].isNaN else { return }
            // …smoothed, twice each way…
            let (dx, dy) = (Float(wide) / Float(side), Float(tall) / Float(side))
            func smooth(_ field: inout [Float], _ stride: Int, _ across: Int, _ cell: Float, _ metres: Float) {
                let reach = max(1, min(8, Int((metres / cell).rounded())))
                var line = [Float](repeating: 0, count: n)
                for l in 0..<n { for _ in 0..<2 {
                    for i in 0..<n {
                        var sum: Float = 0
                        for d in -reach...reach { sum += field[l * across + max(0, min(n - 1, i + d)) * stride] }
                        line[i] = sum / Float(2 * reach + 1)
                    }
                    for i in 0..<n { field[l * across + i * stride] = line[i] }
                } }
            }
            // (near by also how high the land is within some 25 m of a place, and its lie there without what is small)
            var height = [Float](), even = [Float]()
            if isNear {
                var (low, high) = (field, field)
                func spread(_ stride: Int, _ across: Int, _ cell: Float) {
                    let reach = max(1, min(16, Int((25 / cell).rounded())))
                    var (a, b) = ([Float](repeating: 0, count: n), [Float](repeating: 0, count: n))
                    for l in 0..<n {
                        for i in 0..<n {
                            var (x, y) = (Float.infinity, -Float.infinity)
                            for j in Swift.stride(from: max(0, i - reach), through: min(n - 1, i + reach), by: 2) { x = min(x, low[l * across + j * stride]); y = max(y, high[l * across + j * stride]) }
                            (a[i], b[i]) = (x, y)
                        }
                        for i in 0..<n { low[l * across + i * stride] = a[i]; high[l * across + i * stride] = b[i] }
                    }
                }
                spread(1, n, dx)
                spread(n, 1, dy)
                height = zip(low, high).map { $1 - $0 }
            }
            smooth(&field, 1, n, dx, 6)
            smooth(&field, n, 1, dy, 6)
            if isNear {
                even = field
                smooth(&even, 1, n, dx, 20)
                smooth(&even, n, 1, dy, 20)
            }
            // (from afar a cell is a whole flank: there the relief stays as crisp as it was measured)
            let soft = 0.6 * max(0, min(1, (12 - max(dx, dy)) / 8))
            // …and how they lean there.
            func slope(_ field: [Float], _ x: Int, _ y: Int) -> SIMD2<Float> {
                let (w, e, o, s) = (max(0, x - 1), min(side, x + 1), max(0, y - 1), min(side, y + 1))
                return SIMD2((field[y * n + e] - field[y * n + w]) / (Float(e - w) * dx), (field[o * n + x] - field[s * n + x]) / (Float(s - o) * dy))
            }
            for i in points.indices where points[i].x > 0 && points[i].x < 32767 && points[i].y > 0 && points[i].y < 32767 {
                let (u, v) = (Float(points[i].x) / step, Float(points[i].y) / step), x = min(side - 1, Int(u)), y = min(side - 1, Int(v)), (fx, fy) = (u - Float(x), v - Float(y))
                func lie(_ f: [Float]) -> SIMD2<Float> { (slope(f, x, y) * (1 - fx) + slope(f, x + 1, y) * fx) * (1 - fy) + (slope(f, x, y + 1) * (1 - fx) + slope(f, x + 1, y + 1) * fx) * fy }
                var g = lie(field)
                if isNear {
                    let k = max(0, min(1, (10 - height[y * n + x]) / 5))
                    if k > 0 {
                        g += (lie(even) - g) * k
                        let up = 1 / (1 + simd_length_squared(g)).squareRoot(), new = SIMD2<Float>(Float(points[i].lean.x), Float(points[i].lean.y)) / 127 * (1 - k) - g * up * k
                        points[i].lean = SIMD2(Int8((new.x * 127).rounded()), Int8((new.y * 127).rounded()))
                    }
                }
                let up = 1 / (1 + simd_length_squared(g)).squareRoot(), t = max(0, min(1, (0.643 - up) / 0.18)), s = max(0, min(1, (0.998 - up) / 0.03)), much = max(t * t * (3 - 2 * t), soft * s)
                guard much > 0 else { continue }
                let old = SIMD2<Float>(Float(points[i].lean.x), Float(points[i].lean.y)) / 127
                var new = old * (1 - much) - g * up * much
                let l = simd_length(new)
                if l > 1 { new /= l }
                points[i].lean = SIMD2(Int8((new.x * 127).rounded()), Int8((new.y * 127).rounded()))
            }
        }

        // MARK: On the disk

        init?(_ blob: TileBlob) {
            let head = blob.array(0, as: Float.self)
            parts = blob.array(1, as: Part.self)
            guard head.count == 4, parts.count == 17, head.allSatisfy(\.isFinite), (0...1e7).contains(head[2]), (0...1e8).contains(head[3]) else { return nil }
            (low, range, points) = (head[0], head[1], blob.array(2, as: Point.self))
            let n = points.count
            triangles = n <= 65535 ? blob.array(3, as: UInt16.self).map { UInt32($0) } : blob.array(3, as: UInt32.self)
            guard n == Int(head[2]), triangles.count == Int(head[3]), Int(parts[16].first) <= triangles.count, triangles.allSatisfy({ $0 < n }) else { return nil }
        }

        func blob() throws -> TileBlob {
            var w = TileBlob.Writer()
            w.add([low, range, Float(points.count), Float(triangles.count)])
            w.add(parts)
            w.add(points)
            if points.count <= 65535 { w.add(triangles.map { UInt16($0) }) } else { w.add(triangles) }
            return try w.blob()
        }
    }

    /// A tile of the land in memory, mapped from the disk: its heights can be asked for, on the mesh itself.
    nonisolated final class LandSheet: Sendable {
        let key: TileKey, blob: TileBlob, rect: MercatorRect
        let low: Float, range: Float, parts: [LandMesh.Part]
        let points: Int, corners: Int
        /// Whether an index is of 2 bytes.
        let short: Bool
        /// Which triangles touch which square of a grid over the tile: for square i those from `starts[i]` to `starts[i + 1]`.
        private let squares: Int, starts: [UInt32], touching: [UInt32]

        init?(_ key: TileKey, _ blob: TileBlob) {
            let head = blob.array(0, as: Float.self), parts = blob.array(1, as: LandMesh.Part.self)
            guard head.count == 4, parts.count == 17, head.allSatisfy(\.isFinite), (0...1e7).contains(head[2]), (0...1e8).contains(head[3]) else { return nil }
            let n = Int(head[2]), t = Int(head[3]), short = n <= 65535
            guard n > 2, t >= 3, blob.size(2) == n * MemoryLayout<LandMesh.Point>.stride, blob.size(3) == t * (short ? 2 : 4), parts.allSatisfy({ Int($0.first) + Int($0.count) <= t }) else { return nil }
            // (a corner that is not there, or one beside the tile, would be read and written outside of what is ours)
            var isWhole = true
            blob.read(2, as: LandMesh.Point.self) { p in
                Self.read(blob, short) { corner in
                    for i in 0..<t { let c = corner(i); if c >= n || i < Int(parts[16].first) && (p[c].x > 32767 || p[c].y > 32767) { isWhole = false; return } }
                }
            }
            guard isWhole else { return nil }
            (self.key, self.blob, rect, low, range, self.parts, points, corners, self.short) = (key, blob, LandGrid.rect(key), head[0], head[1], parts, n, t, short)

            let surface = Int(parts[16].first) / 3, side = max(4, min(64, Int(Double(surface).squareRoot() / 3)))
            squares = side
            func each(_ body: (Int, Int) -> Void) {
                blob.read(2, as: LandMesh.Point.self) { p in
                    Self.read(blob, short) { corner in
                        for i in 0..<surface {
                            let (a, b, c) = (p[corner(i * 3)], p[corner(i * 3 + 1)], p[corner(i * 3 + 2)])
                            let x0 = (Int(min(a.x, b.x, c.x)) * side) >> 15, x1 = (Int(max(a.x, b.x, c.x)) * side) >> 15
                            let y0 = (Int(min(a.y, b.y, c.y)) * side) >> 15, y1 = (Int(max(a.y, b.y, c.y)) * side) >> 15
                            for y in min(y0, side - 1)...min(y1, side - 1) { for x in min(x0, side - 1)...min(x1, side - 1) { body(y * side + x, i) } }
                        }
                    }
                }
            }
            var starts = [UInt32](repeating: 0, count: side * side + 1)
            each { s, _ in starts[s + 1] += 1 }
            for i in 0..<side * side { starts[i + 1] += starts[i] }
            var at = starts, touching = [UInt32](repeating: 0, count: Int(starts[side * side]))
            each { s, i in touching[Int(at[s])] = UInt32(i); at[s] += 1 }
            (self.starts, self.touching) = (starts, touching)
        }

        @inline(__always) private static func read(_ blob: TileBlob, _ short: Bool, _ body: ((Int) -> Int) -> Void) {
            if short { blob.read(3, as: UInt16.self) { t in body { Int(t[$0]) } } } else { blob.read(3, as: UInt32.self) { t in body { Int(t[$0]) } } }
        }

        struct Spot { var height: Float, lean: SIMD2<Float> }

        /// The land at a point of the tile, 0…1 from the west and from the north (beyond that its nearest edge).
        func spot(_ x: Double, _ y: Double) -> Spot? {
            blob.read(2, as: LandMesh.Point.self) { p in
                guard let points = p.baseAddress else { return nil }
                if short { return blob.read(3, as: UInt16.self) { find(x, y, points, $0.baseAddress, nil) } }
                return blob.read(3, as: UInt32.self) { find(x, y, points, nil, $0.baseAddress) }
            }
        }

        /// (Plain numbers and pointers: it is asked for each point of a tile, and has to be quick in a build that is not optimised too.)
        func find(_ x: Double, _ y: Double, _ p: UnsafePointer<LandMesh.Point>, _ small: UnsafePointer<UInt16>?, _ big: UnsafePointer<UInt32>?) -> Spot? {
            let px = Float(x < 0 ? 0 : x > 1 ? 1 : x) * 32767, py = Float(y < 0 ? 0 : y > 1 ? 1 : y) * 32767
            var column = (Int(px) * squares) >> 15, row = (Int(py) * squares) >> 15
            if column >= squares { column = squares - 1 }
            if row >= squares { row = squares - 1 }
            let s = row * squares + column
            return starts.withUnsafeBufferPointer { starts in
                touching.withUnsafeBufferPointer { touching in
                    var nearest: Float = -1, a = p, b = p, c = p, ku: Float = 0, kv: Float = 0
                    var i = Int(starts[s])
                    let end = Int(starts[s + 1])
                    while i < end {
                        let t = Int(touching[i]) * 3
                        i += 1
                        let a1: UnsafePointer<LandMesh.Point>, b1: UnsafePointer<LandMesh.Point>, c1: UnsafePointer<LandMesh.Point>
                        if let small { a1 = p + Int(small[t]); b1 = p + Int(small[t + 1]); c1 = p + Int(small[t + 2]) } else if let big { a1 = p + Int(big[t]); b1 = p + Int(big[t + 1]); c1 = p + Int(big[t + 2]) } else { return nil }
                        let xc = Float(c1.pointee.x), yc = Float(c1.pointee.y), xa = Float(a1.pointee.x) - xc, ya = Float(a1.pointee.y) - yc, xb = Float(b1.pointee.x) - xc, yb = Float(b1.pointee.y) - yc
                        let area = yb * xa - xb * ya
                        if area == 0 { continue }
                        let dx = px - xc, dy = py - yc, u = (yb * dx - xb * dy) / area, v = (xa * dy - ya * dx) / area, w = 1 - u - v
                        var inside = u
                        if v < inside { inside = v }
                        if w < inside { inside = w }
                        // (between two triangles, where a number was rounded, the one it is nearest to)
                        if inside > nearest {
                            nearest = inside
                            (a, b, c, ku, kv) = (a1, b1, c1, u, v)
                            if inside >= 0 { break }
                        }
                    }
                    guard nearest > -1 else { return nil }
                    let kw = 1 - ku - kv
                    let h = ku * Float(a.pointee.h) + kv * Float(b.pointee.h) + kw * Float(c.pointee.h)
                    let east = ku * Float(a.pointee.lean.x) + kv * Float(b.pointee.lean.x) + kw * Float(c.pointee.lean.x), up = ku * Float(a.pointee.lean.y) + kv * Float(b.pointee.lean.y) + kw * Float(c.pointee.lean.y)
                    return Spot(height: low + h / 65535 * range, lean: SIMD2(east / 127, up / 127))
                }
            }
        }

        /// A point of Mercator's square on this tile.
        func spot(mercator x: Double, _ y: Double) -> Spot? { spot((x - rect.west) / rect.width, (y - rect.north) / rect.height) }
    }

    /// A point of the land on the graphics chip, 12 bytes: `LandMesh.Point`, and the same place on the next coarser level. `LandShader` reads it.
    nonisolated struct LandVertex: BitwiseCopyable, Sendable {
        var x: UInt16, y: UInt16, h: UInt16
        var lean: SIMD2<Int8>
        /// Metres the coarser level is above this one here.
        var step: Float16
        var leanAbove: SIMD2<Int8>
    }

    // MARK: - VectorTile (baseline snapshot)

    /// A value of a map feature or of a style's rule.
    nonisolated enum MapValue: Hashable, Sendable {
        case none, flag(Bool), number(Double), text(String), colour(SIMD4<Float>), list([MapValue])

        var number: Double? { if case let .number(n) = self { n } else { nil } }
        var isTrue: Bool { self == .flag(true) }
    }

    /// One of swisstopo's vector tiles ("Mapbox Vector Tile 2"), read in one go: areas and lines with what they are. Points are left out, there are no names on the ground.
    nonisolated final class VectorTile: Sendable {
        enum Failure: Error { case damaged }
        enum Kind: UInt8, Sendable { case point = 1, line = 2, area = 3 }

        struct Feature: Sendable {
            var kind: Kind
            /// Where its keys and values are in `Layer.tags`, and its lines or rings in `Layer.lines`.
            var tags: Range<Int>, lines: Range<Int>
            /// The box round it, in the tile's numbers.
            var low: SIMD2<Int32>, high: SIMD2<Int32>
        }

        struct Layer: Sendable {
            var name = "", extent = 4096
            var keys: [String: UInt32] = [:], values: [MapValue] = [], tags: [UInt32] = []
            var features: [Feature] = []
            /// Each line or ring: from where to where in `points`. A ring's last point is not its first once more.
            var lines: [Range<Int>] = [], points: [SIMD2<Int32>] = []

            func value(_ f: Feature, _ key: UInt32?) -> MapValue {
                guard let key else { return .none }
                var i = f.tags.lowerBound
                while i + 1 < f.tags.upperBound {
                    if tags[i] == key { let v = Int(tags[i + 1]); return v < values.count ? values[v] : .none }
                    i += 2
                }
                return .none
            }
            func value(_ f: Feature, _ key: String) -> MapValue { value(f, keys[key]) }
        }

        let layers: [String: Layer]

        /// - Parameter names: the layers that are read; nil: all
        init(_ data: Data, names: Set<String>? = nil, points: Bool = false) throws {
            layers = try data.withUnsafeBytes { all in
                var out: [String: Layer] = [:], r = Reader(all[...])
                while let (field, kind) = try r.tag() {
                    guard field == 3, kind == 2 else { try r.skip(kind); continue }
                    if let l = try Self.layer(r.bytes(), names, points) { out[l.name] = l }
                }
                return out
            }
        }

        /// The same tile with only some of its layers.
        static func only(_ names: Set<String>, of data: Data) throws -> Data {
            try data.withUnsafeBytes { all in
                var out = Data(), r = Reader(all[...])
                while let (field, kind) = try r.tag() {
                    guard field == 3, kind == 2 else { try r.skip(kind); continue }
                    let bytes = try r.bytes()
                    guard try layer(bytes, names, false) != nil else { continue }
                    out.append(26)
                    var n = bytes.count
                    while n > 127 { out.append(UInt8(n & 127 | 128)); n >>= 7 }
                    out.append(UInt8(n))
                    out.append(contentsOf: bytes)
                }
                return out
            }
        }

        private static func layer(_ bytes: Slice<UnsafeRawBufferPointer>, _ names: Set<String>?, _ points: Bool) throws -> Layer? {
            var l = Layer(), features: [Slice<UnsafeRawBufferPointer>] = [], r = Reader(bytes), n: UInt32 = 0
            while let (field, kind) = try r.tag() {
                switch (field, kind) {
                case (1, 2):
                    l.name = String(decoding: try r.bytes(), as: UTF8.self)
                    if let names, !names.contains(l.name) { return nil }
                case (2, 2): features.append(try r.bytes())
                case (3, 2): l.keys[String(decoding: try r.bytes(), as: UTF8.self)] = n; n += 1
                case (4, 2): l.values.append(try value(r.bytes()))
                case (5, 0): l.extent = max(1, Int(truncatingIfNeeded: try r.number()))
                default: try r.skip(kind)
                }
            }
            l.features.reserveCapacity(features.count)
            for f in features { try feature(f, &l, points) }
            return l
        }

        private static func value(_ bytes: Slice<UnsafeRawBufferPointer>) throws -> MapValue {
            var r = Reader(bytes), out = MapValue.none
            while let (field, kind) = try r.tag() {
                switch (field, kind) {
                case (1, 2): out = .text(String(decoding: try r.bytes(), as: UTF8.self))
                case (2, 5): out = .number(Double(Float(bitPattern: UInt32(truncatingIfNeeded: try r.fixed(4)))))
                case (3, 1): out = .number(Double(bitPattern: try r.fixed(8)))
                case (4, 0): out = .number(Double(Int64(bitPattern: try r.number())))
                case (5, 0): out = .number(Double(try r.number()))
                case (6, 0): let v = try r.number(); out = .number(Double(Int64(bitPattern: v >> 1) ^ -Int64(bitPattern: v & 1)))
                case (7, 0): out = .flag(try r.number() != 0)
                default: try r.skip(kind)
                }
            }
            return out
        }

        private static func feature(_ bytes: Slice<UnsafeRawBufferPointer>, _ l: inout Layer, _ points: Bool) throws {
            var r = Reader(bytes), kind: UInt64 = 0, shape: Slice<UnsafeRawBufferPointer>?
            let tags = l.tags.count, lines = l.lines.count
            while let (field, wire) = try r.tag() {
                switch (field, wire) {
                case (2, 2): var t = Reader(try r.bytes()); while !t.isDone { l.tags.append(UInt32(truncatingIfNeeded: try t.number())) }
                case (3, 0): kind = try r.number()
                case (4, 2): shape = try r.bytes()
                default: try r.skip(wire)
                }
            }
            guard let kind = Kind(rawValue: UInt8(truncatingIfNeeded: kind)), kind != .point || points, let shape else { l.tags.removeLast(l.tags.count - tags); return }
            var g = Reader(shape), at = SIMD2<Int32>.zero, from = l.points.count, low = SIMD2<Int32>(repeating: .max), high = SIMD2<Int32>(repeating: .min)
            func close() { if l.points.count - from >= kind.rawValue { l.lines.append(from..<l.points.count) }; from = l.points.count }
            func delta() throws -> Int32 { let v = UInt32(truncatingIfNeeded: try g.number()); return Int32(bitPattern: v >> 1) ^ -Int32(bitPattern: v & 1) }
            while !g.isDone {
                let c = try g.number(), command = c & 7
                guard command != 7 else { continue }
                guard command == 1 || command == 2, c >> 3 <= UInt64(shape.count) else { throw Failure.damaged }
                for _ in 0..<c >> 3 {
                    at = at &+ SIMD2(try delta(), try delta())
                    if command == 1 { close() }
                    l.points.append(at)
                    low = pointwiseMin(low, at)
                    high = pointwiseMax(high, at)
                }
            }
            close()
            guard l.lines.count > lines else { l.tags.removeLast(l.tags.count - tags); return }
            l.features.append(Feature(kind: kind, tags: tags..<l.tags.count, lines: lines..<l.lines.count, low: low, high: high))
        }

        /// Reads Google's "protocol buffers".
        private struct Reader {
            private let b: Slice<UnsafeRawBufferPointer>
            private var at: Int
            init(_ b: Slice<UnsafeRawBufferPointer>) { (self.b, at) = (b, b.startIndex) }
            var isDone: Bool { at >= b.endIndex }

            mutating func number() throws -> UInt64 {
                var out: UInt64 = 0, shift: UInt64 = 0
                while at < b.endIndex, shift < 64 {
                    let v = b[at]
                    at += 1
                    out |= UInt64(v & 0x7f) << shift
                    if v < 0x80 { return out }
                    shift += 7
                }
                throw Failure.damaged
            }
            mutating func tag() throws -> (field: UInt64, kind: UInt64)? {
                if isDone { return nil }
                let v = try number()
                return (v >> 3, v & 7)
            }
            mutating func bytes() throws -> Slice<UnsafeRawBufferPointer> {
                let n = try number()
                guard n <= UInt64(b.endIndex - at) else { throw Failure.damaged }
                defer { at += Int(n) }
                return b[at..<at + Int(n)]
            }
            mutating func fixed(_ n: Int) throws -> UInt64 {
                guard n <= b.endIndex - at else { throw Failure.damaged }
                defer { at += n }
                return (0..<n).reduce(0) { $0 | UInt64(b[at + $1]) << UInt64($1 * 8) }
            }
            mutating func skip(_ kind: UInt64) throws {
                switch kind {
                case 0: _ = try number()
                case 1: _ = try fixed(8)
                case 2: _ = try bytes()
                case 5: _ = try fixed(4)
                default: throw Failure.damaged
                }
            }
        }
    }

    // MARK: - GroundStyle (baseline snapshot)

    /// The flat map's own style (`Resources/Data/Map/ground-….json`, in MapLibre's language), read once more for the ground of the world: its areas and
    /// lines, their colours and widths. So the ground looks like the map it grows out of, and there is one place to change either. Names, icons and patterns are left out.
    nonisolated struct GroundStyle: Sendable {
        struct Layer: Sendable {
            var name: String, source: String, from: String, isArea: Bool
            var least: Double, most: Double
            var filter: Rule?
            var colour: Rule, opacity: Rule, width: Rule, blur: Rule, dash: Rule?
            var cap: String, join: String
            /// Metres on the ground it is drawn at most, from close by.
            var widest: Double? = nil
            var metres: Rule? = nil, more = 0.0
            var thinnest = 0.0
            var round: Inside? = nil
            var bend = 0.0
        }
        struct Inside: Sendable {
            let filter: Rule?
            let width: Rule
        }

        /// What a rule may ask for.
        struct Scene { var zoom: Double, layer: VectorTile.Layer, feature: VectorTile.Feature }

        indirect enum Rule: Sendable {
            case value(MapValue), get(String), has(String), type, zoom
            case match(Rule, [MapValue: Rule], Rule), choice([(Rule, Rule)], Rule)
            case steps(Rule, [(Double, Rule)]), curve(Rule, Double, [(Double, Rule)])
            case all([Rule]), any([Rule]), not(Rule), equal(Rule, Rule), greater(Rule, Rule), rest(Rule, Rule)
            case toNumber(Rule), toText(Rule), kind(Rule)
            case join([Rule]), length(Rule), bent(Rule, SIMD4<Double>, [(Double, Rule)])
        }

        enum Failure: Error { case unknown(String) }

        private(set) var layers: [Layer] = []
        private(set) var ground = SIMD4<Float>(1, 1, 1, 1)
        /// What the style asks for and this does not know: those layers are left out.
        private(set) var left: [String] = []

        /// The colour of its lakes.
        var water: SIMD4<Float> { layers.lazy.filter { $0.from == "water" && $0.isArea }.compactMap { if case let .value(.colour(c)) = $0.colour { c } else { nil } }.first ?? .zero }

        /// The layers of the tiles that are drawn.
        var names: Set<String> { Set(layers.map(\.from)) }

        init(_ json: Data) throws {
            guard let d = try JSONSerialization.jsonObject(with: json) as? [String: Any], let list = d["layers"] as? [[String: Any]] else { throw Failure.unknown("json") }
            for l in list {
                let type = l["type"] as? String ?? "", name = l["id"] as? String ?? "", paint = l["paint"] as? [String: Any] ?? [:], layout = l["layout"] as? [String: Any] ?? [:]
                if type == "background", let c = paint["background-color"] as? String, case let .colour(c) = Self.constant(c) { ground = c; continue }
                guard type == "fill" || type == "line", layout["visibility"] as? String != "none", paint["fill-pattern"] == nil,
                      let source = l["source"] as? String, let from = l["source-layer"] as? String else { continue }
                func rule(_ key: String, _ otherwise: MapValue) throws -> Rule { try paint["\(type)-\(key)"].map(Self.rule) ?? .value(otherwise) }
                func word(_ key: String, _ otherwise: String) -> String { layout[key] as? String ?? (layout[key] as? [Any])?.last as? String ?? otherwise }
                do {
                    layers.append(Layer(name: name, source: source.hasPrefix("relief") ? "relief" : "base", from: from, isArea: type == "fill",
                                        least: (l["minzoom"] as? NSNumber)?.doubleValue ?? 0, most: (l["maxzoom"] as? NSNumber)?.doubleValue ?? 99, filter: try l["filter"].map(Self.rule),
                                        colour: try rule("color", .colour(SIMD4(0, 0, 0, 1))), opacity: try rule("opacity", .number(1)), width: try rule("width", .number(1)), blur: try rule("blur", .number(0)),
                                        dash: try paint["line-dasharray"].map(Self.rule), cap: word("line-cap", "butt"), join: word("line-join", "miter")))
                } catch { left.append("\(name): \(error)") }
            }
        }

        // MARK: For the world

        /// The style as the land of the world wears it. Houses stand there themselves: of their
        /// outlines only a breath is left, for where none has come yet. And the mountains get what makes them mountains, a little
        /// clearer than on the flat map, quiet and in its own tones, as the relief does the work: swisstopo's drawing of the rock, scree, glaciers as the lightest there is, and woods.
        func world(dark: Bool) -> GroundStyle {
            var s = self
            func grey(_ light: Float, _ dim: Float) -> MapValue { .colour(SIMD4(SIMD3(repeating: (dark ? dim : light) / 255), 1)) }
            func hex(_ light: UInt32, _ dim: UInt32) -> MapValue { let v = dark ? dim : light; return .colour(SIMD4(Float(v >> 16 & 255), Float(v >> 8 & 255), Float(v & 255), 255) / 255) }
            func curve(_ stops: [(Double, Double)]) -> Rule { .curve(.zoom, 1, stops.map { ($0.0, .value(.number($0.1))) }) }
            func area(_ name: String, _ from: String, _ relief: Bool, _ filter: Rule?, _ colour: MapValue, _ opacity: Rule) -> Layer {
                Layer(name: name, source: relief ? "relief" : "base", from: from, isArea: true, least: 0, most: 99, filter: filter, colour: .value(colour), opacity: opacity,
                      width: .value(.number(0)), blur: .value(.number(0)), dash: nil, cap: "butt", join: "miter")
            }
            s.layers.removeAll { $0.name == "hachure" || $0.name == "building_casing" }
            for i in s.layers.indices where s.layers[i].name == "building" { s.layers[i].opacity = curve([(13, 0), (13.5, 1), (14.2, 1), (14.8, 0.35)]) }
            for i in s.layers.indices where s.layers[i].name.hasPrefix("boundary") { s.layers[i].width = .value(.number(1.4)) }
            // (a width of so many points is a road's when one stands on it: paths, trails and the dashes of tunnels stay as narrow as a path is)
            for i in s.layers.indices where s.layers[i].from == "transportation" && !s.layers[i].isArea && (s.layers[i].dash != nil || s.layers[i].name.hasSuffix("pedestrian")) { s.layers[i].widest = 1.5 }
            s.soften(dark, curve, grey)
            let ice = Rule.match(.get("class"), [.text("ice"): .value(.flag(true))], .value(.flag(false)))
            // (as faint as the flat map has them, or the ground would change its colour as the map tilts; woods and meadows are the flat map's own)
            let more = [
                area("world-scree", "scree", true, nil, grey(224, 40), .choice([(.greater(.get("weight"), .value(.number(12))), curve([(10, 0.15), (13, 0.35)]))], curve([(10, 0.1), (13, 0.2)]))),
                area("world-ice", "landcover", false, ice, hex(0xF6FBFD, 0x1C2428), curve([(6, dark ? 0.5 : 0.9), (16, dark ? 0.5 : 0.9)])),
                area("world-rock", "hachure", true, nil, grey(138, 84), curve(dark ? [(10, 0), (12, 0.1), (15, 0.2)] : [(10, 0.05), (12, 0.15), (14, 0.25)])),
            ]
            let at = (s.layers.firstIndex { $0.name == "landcover" } ?? -1) + 1
            s.layers.insert(contentsOf: more, at: at)
            return s
        }

        private mutating func soften(_ dark: Bool, _ curve: ([(Double, Double)]) -> Rule, _ grey: (Float, Float) -> MapValue) {
            for i in layers.indices { layers[i].bend = Self.bends[layers[i].from] ?? 0 }
            for i in layers.indices where layers[i].name.hasSuffix("road_casing") {
                let fill = layers[i].name.replacingOccurrences(of: "road_casing", with: layers[i].name.hasPrefix("l") ? "fill" : "road_fill")
                layers[i].round = layers.first { $0.name == fill }.map { Inside(filter: $0.filter, width: $0.width) }
                (layers[i].more, layers[i].blur) = (2.4, .value(.number(0)))
                layers[i].colour = .match(.get("class"), Dictionary(uniqueKeysWithValues: ["motorway", "trunk", "primary"].map { (.text($0), .value(grey(188, 16))) }), .value(grey(206, 18)))
                layers[i].opacity = curve([(11, 0.35), (13, 0.5), (15, 0.75), (17, 1)])
            }
            let isRail = Rule.match(.get("class"), [.text("rail"): .value(.flag(true))], .value(.flag(false)))
            for name in ["public_transport", "l1_public_transport", "l2_public_transport_aerialway"] {
                guard let i = layers.firstIndex(where: { $0.name == name }), let filter = layers[i].filter else { continue }
                layers[i].colour = .match(.get("class"), [.text("transit"): .value(grey(180, 84))], .value(grey(156, 112)))
                var far = layers[i], bed = layers[i], other = layers[i]
                far.most = Self.beds
                (other.least, other.filter) = (Self.beds, .all([filter, .not(isRail)]))
                let narrow = Rule.match(.get("subclass"), Dictionary(uniqueKeysWithValues: ["narrow_gauge", "rack_rail", "funicular"].map { (.text($0), .value(.number(1))) }), .value(.number(1.435)))
                (bed.least, bed.filter, bed.opacity, bed.blur) = (Self.beds, .all([filter, isRail]), .value(.number(1)), .value(.number(0)))
                (bed.name, bed.colour, bed.cap, bed.join) = (name + "-bed", .steps(.zoom, [(0, .value(grey(178, 82))), (14.4, .value(grey(190, 62))), (15.4, .value(grey(199, 37)))]), "round", "round")
                bed.thinnest = 2.6
                bed.metres = .match(.get("subclass"), Dictionary(uniqueKeysWithValues: ["narrow_gauge", "rack_rail", "funicular"].map { (.text($0), .value(.number(2.5))) }), .value(.number(3.5)))
                var rails = bed, gap = bed
                (rails.least, gap.least, rails.thinnest) = (15, 15, 0)
                gap.thinnest = 0
                (gap.colour, rails.name, rails.colour, rails.metres, rails.more, rails.cap) = (.value(grey(199, 37)), name + "-rails", .value(grey(163, 140)), narrow, 1.1, "butt")
                rails.opacity = curve([(15, 0), (15.9, 0.5), (17, 0.8), (18, 1)])
                (gap.name, gap.metres, gap.more, gap.cap, gap.opacity) = (name + "-gap", narrow, -1.1, "butt", curve([(15, 0), (15.9, 1)]))
                layers.replaceSubrange(i...i, with: [far, other, bed, rails, gap])
            }
        }
        private static let beds = 13.4
        private static let bends = ["transportation": 12.0, "waterway": 10, "water": 4, "landcover": 4]

        // MARK: Reading

        private static func rule(_ json: Any) throws -> Rule {
            if let o = json as? [String: Any], let stops = o["stops"] as? [[Any]] { // (the old way: by zoom)
                let list = try stops.map { s -> (Double, Rule) in
                    guard s.count == 2, let z = s[0] as? NSNumber else { throw Failure.unknown("stops") }
                    return (z.doubleValue, .value(constant(s[1])))
                }
                if case .value(.list)? = list.first?.1 { return .steps(.zoom, list) }
                return .curve(.zoom, (o["base"] as? NSNumber)?.doubleValue ?? 1, list)
            }
            guard let a = json as? [Any] else { return .value(constant(json)) }
            guard let op = a.first as? String else { return .value(constant(json)) }
            func at(_ i: Int) throws -> Any { guard i < a.count else { throw Failure.unknown(op) }; return a[i] }
            func sub(_ i: Int) throws -> Rule { try rule(at(i)) }
            // In old filters the first word is a property: ["==", "class", "lock"].
            func side() throws -> Rule {
                guard let p = try at(1) as? String else { return try sub(1) }
                return p == "$type" ? .type : .get(p)
            }
            func pairs(_ from: Int) throws -> [(Double, Rule)] {
                try stride(from: from, to: a.count - 1, by: 2).map { i in
                    guard let z = a[i] as? NSNumber else { throw Failure.unknown(op) }
                    return (z.doubleValue, try rule(a[i + 1]))
                }
            }
            switch op {
            case "literal": return .value(constant(try at(1)))
            case "get": return .get(try at(1) as? String ?? "")
            case "has": return .has(try at(1) as? String ?? "")
            case "zoom": return .zoom
            case "geometry-type": return .type
            case "to-number": return .toNumber(try sub(1))
            case "to-string": return .toText(try sub(1))
            case "typeof": return .kind(try sub(1))
            case "all": return .all(try a.dropFirst().map(rule))
            case "!": return .not(try sub(1))
            case "any": return .any(try a.dropFirst().map(rule))
            case "==": return .equal(try side(), try sub(2))
            case "!=": return .not(.equal(try side(), try sub(2)))
            case ">": return .greater(try side(), try sub(2))
            case "<": return .greater(try sub(2), try side())
            case ">=": return .not(.greater(try sub(2), try side()))
            case "<=": return .not(.greater(try side(), try sub(2)))
            case "%": return .rest(try sub(1), try sub(2))
            case "in", "!in":
                let list: [MapValue]
                if try at(1) is String { list = a.dropFirst(2).map(constant) } else if case let .value(.list(l)) = try sub(2) { list = l } else { throw Failure.unknown(op) }
                let found = Rule.match(try side(), Dictionary(list.map { ($0, .value(.flag(true))) }) { a, _ in a }, .value(.flag(false)))
                return op == "in" ? found : .not(found)
            case "match":
                var table: [MapValue: Rule] = [:]
                for i in stride(from: 2, to: a.count - 2, by: 2) {
                    let r = try rule(a[i + 1])
                    for k in (a[i] as? [Any]) ?? [a[i]] where table[constant(k)] == nil { table[constant(k)] = r }
                }
                return .match(try sub(1), table, try sub(a.count - 1))
            case "case":
                return .choice(try stride(from: 1, to: a.count - 2, by: 2).map { (try sub($0), try sub($0 + 1)) }, try sub(a.count - 1))
            case "step": return .steps(try sub(1), [(-.infinity, try sub(2))] + (try pairs(3)))
            case "concat": return .join(try a.dropFirst().map(rule))
            case "format": return .join(try a.dropFirst().filter { !($0 is [String: Any]) }.map(rule))
            case "length": return .length(try sub(1))
            case "interpolate":
                if let how = try at(1) as? [Any], how.first as? String == "cubic-bezier" {
                    let n = how.dropFirst().compactMap { ($0 as? NSNumber)?.doubleValue }
                    guard n.count == 4 else { throw Failure.unknown("cubic-bezier") }
                    return .bent(try sub(2), SIMD4(n[0], n[1], n[2], n[3]), try pairs(3))
                }
                guard let how = try at(1) as? [Any], let kind = how.first as? String, kind == "linear" || kind == "exponential" else { throw Failure.unknown("interpolate") }
                return .curve(try sub(2), kind == "linear" ? 1 : (how.last as? NSNumber)?.doubleValue ?? 1, try pairs(3))
            default: throw Failure.unknown(op)
            }
        }

        static func constant(_ json: Any) -> MapValue {
            switch json {
            case let s as String: return colour(s).map { .colour($0) } ?? .text(s)
            case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? .flag(n.boolValue) : .number(n.doubleValue)
            case let a as [Any]: return .list(a.map(constant))
            default: return .none
            }
        }

        private static func colour(_ s: String) -> SIMD4<Float>? {
            if s.hasPrefix("#"), s.count == 7, let v = UInt32(s.dropFirst(), radix: 16) {
                return SIMD4(Float(v >> 16 & 255) / 255, Float(v >> 8 & 255) / 255, Float(v & 255) / 255, 1)
            }
            guard s.hasPrefix("rgb"), let open = s.firstIndex(of: "("), s.hasSuffix(")") else { return nil }
            let n = s[s.index(after: open)...].dropLast().split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
            return n.count >= 3 ? SIMD4(n[0] / 255, n[1] / 255, n[2] / 255, n.count > 3 ? n[3] : 1) : nil
        }
    }

    // MARK: - GroundDrawing (baseline snapshot)

    /// Draws a page of the ground, away from the main thread.
    actor GroundDrawing {
        /// A tile read, and which of its areas and lines each layer of the style takes: light and dark have layers of their own.
        private final class Read {
            let tile: VectorTile
            var takes: [Bool: [Int: [Int32]]] = [:], used = 0
            init(_ t: VectorTile) { tile = t }
        }
        private struct Name: Hashable { var key: Santiago.TileKey, relief: Bool }

        /// By whether it is the dark one; read when first needed.
        private var styles: [Bool: GroundStyle]
        private var read: [Name: Read] = [:]
        private var count = 0

        init(_ styles: [Bool: GroundStyle] = [:]) { self.styles = styles }

        /// Pixels of a page for a point of the flat map, and how much the map's zoom is below the page's level: a page is seen where one of its pixels covers one or two of
        /// the screen's, this is between the two.
        static let points = 1.5 * 2.0.squareRoot(), below = log2(points)

        private static func style(dark: Bool) -> GroundStyle? {
            guard let url = Bundle.main.url(forResource: dark ? "ground-dark" : "ground-light", withExtension: "json", subdirectory: "Data/Map")
                ?? Bundle.main.url(forResource: dark ? "ground-dark" : "ground-light", withExtension: "json") ?? folder?.appending(path: dark ? "ground-dark.json" : "ground-light.json"),
                let data = try? Data(contentsOf: url) else { return nil }
            return try? GroundStyle(data).world(dark: dark)
        }
        /// Where the styles are when there is no app round this: tests and tools.
        nonisolated(unsafe) static var folder: URL?

        func map(_ page: Santiago.TileKey, dark: Bool, decks: Bool = false, base: TileBlob?, relief: TileBlob?, _ memory: Santiago.GroundMaker.Memory) -> Double {
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            if styles[dark] == nil { styles[dark] = Self.style(dark: dark) }
            guard let style = styles[dark] else { memset(memory.to, dark ? 0x15 : 0xF8, Santiago.GroundPages.full * Santiago.GroundPages.full * 4); return 0 }
            count += 1
            let up = max(0, Int(page.level) - 14), key = Santiago.GroundPages.parent(page, up: up)
            func open(_ blob: TileBlob?, _ isRelief: Bool) -> Read? {
                guard let blob else { return nil }
                let name = Name(key: key, relief: isRelief)
                if read[name] == nil { read[name] = OldDecode.vectorTileFromBlob(blob, names: style.names).map(Read.init) }
                read[name]?.used = count
                return read[name]
            }
            let tiles = ["base": open(base, false), "relief": open(relief, true)]
            while read.count > 8, let old = read.min(by: { $0.value.used < $1.value.used })?.key { read[old] = nil }
            Self.draw(page, up: up, style, dark, noBridges: decks && page.level >= Santiago.BridgePart.level, memory.to) { tiles[$0] ?? nil }
            Self.water(memory.to, style.water)
            return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
        }

        private static func draw(_ page: Santiago.TileKey, up: Int, _ style: GroundStyle, _ dark: Bool, noBridges: Bool, _ to: UnsafeMutableRawPointer, _ tile: (String) -> Read?) {
            let n = Santiago.GroundPages.full, side = Double(Santiago.GroundPages.side), zoom = Double(page.level) - below, space = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let c = CGContext(data: to, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
            func colour(_ v: SIMD4<Float>) -> CGColor { CGColor(colorSpace: space, components: [CGFloat(v.x), CGFloat(v.y), CGFloat(v.z), CGFloat(v.w)])! }
            c.setFillColor(colour(style.ground))
            c.fill(CGRect(x: 0, y: 0, width: n, height: n))
            // From the north-west down, as the tiles count.
            c.translateBy(x: 0, y: CGFloat(n))
            c.scaleBy(x: 1, y: -1)
            let times = Double(1 << up), corner = SIMD2(Double(Int(page.x) & (1 << up - 1)), Double(Int(page.y) & (1 << up - 1))) * side - Double(Santiago.GroundPages.margin)

            // (metres of a pixel of this page)
            let metres = Santiago.GroundPages.rect(page).width / side * Santiago.LocalFrame.equatorM / cosh(.pi * (1 - 2 * (Double(page.y) + 0.5) / Double(1 << Int(page.level))))
            for (i, l) in style.layers.enumerated() where zoom >= l.least && zoom < l.most {
                if Task.isCancelled { return }
                guard let read = tile(l.source), let layer = read.tile.layers[l.from] else { continue }
                let takes = read.takes[dark]?[i] ?? {
                    let list = layer.features.indices.compactMap { k -> Int32? in
                        let f = layer.features[k]
                        if l.isArea, f.kind != .area { return nil }
                        return l.filter.map { $0.value(GroundStyle.Scene(zoom: zoom, layer: layer, feature: f)).isTrue } ?? true ? Int32(k) : nil
                    }
                    read.takes[dark, default: [:]][i] = list
                    return list
                }()
                guard !takes.isEmpty else { continue }
                let scale = side * times / Double(layer.extent)
                func at(_ p: SIMD2<Int32>) -> CGPoint { CGPoint(x: Double(p.x) * scale - corner.x, y: Double(p.y) * scale - corner.y) }
                if !l.isArea {
                    c.setLineCap(l.cap == "round" ? .round : l.cap == "square" ? .square : .butt)
                    c.setLineJoin(l.join == "round" ? .round : l.join == "bevel" ? .bevel : .miter)
                    c.setMiterLimit(2)
                }
                let bend = l.bend / metres
                for k in takes {
                    if noBridges, l.from == "transportation", layer.value(layer.features[Int(k)], "brunnel") == .text("bridge") { continue }
                    let f = layer.features[Int(k)], low = at(f.low), high = at(f.high), room = 40.0
                    guard high.x > -room, high.y > -room, low.x < Double(n) + room, low.y < Double(n) + room else { continue }
                    let scene = GroundStyle.Scene(zoom: zoom, layer: layer, feature: f)
                    guard case var .colour(v) = l.colour.value(scene) else { continue }
                    v.w *= Float(l.opacity.value(scene).number ?? 1)
                    var width = 0.0
                    if !l.isArea {
                        width = (l.width.value(scene).number ?? 0) * points
                        if let wide = l.metres?.value(scene).number { width = max(l.thinnest, wide / metres + l.more) }
                        if let r = l.round, r.filter?.value(scene).isTrue ?? true, let inner = r.width.value(scene).number, inner > 0 { width = inner * points + l.more }
                        // (never thinner for it than a line that is still seen: from afar it stays as the flat map has it)
                        if let widest = l.widest { width = min(width, max(widest / metres, 1.8)) }
                        // (a soft line is as much lighter as it is wider)
                        let blur = (l.blur.value(scene).number ?? 0) * points
                        if blur > 1.5 { v.w *= Float(width / (width + blur)) }
                        guard width > 0.05 else { continue }
                    }
                    guard v.w > 0.01 else { continue }
                    c.beginPath()
                    let soft = bend > 0.7 ? CGMutablePath() : nil
                    for r in f.lines {
                        let points = layer.lines[r]
                        if let soft { Self.bent(points, layer.points, bend, tight: 3 / metres, isRing: f.kind == .area, soft, at); if f.kind == .area { soft.closeSubpath() }; continue }
                        c.move(to: at(layer.points[points.lowerBound]))
                        // (what is nearer than a third of a pixel is the same point)
                        var last = layer.points[points.lowerBound]
                        for j in points.dropFirst() {
                            let p = layer.points[j], d = p &- last
                            if j < points.upperBound - 1, Double(max(abs(d.x), abs(d.y))) * scale < 0.35 { continue }
                            c.addLine(to: at(p))
                            last = p
                        }
                        if f.kind == .area { c.closePath() }
                    }
                    if let soft { c.addPath(soft) }
                    if l.isArea {
                        c.setFillColor(colour(v))
                        c.fillPath()
                    } else {
                        c.setStrokeColor(colour(v))
                        c.setLineWidth(width)
                        if case let .list(d)? = l.dash?.value(scene) { c.setLineDash(phase: 0, lengths: d.compactMap(\.number).map { max(0.1, $0 * width) }) } else { c.setLineDash(phase: 0, lengths: []) }
                        c.strokePath()
                    }
                }
            }
        }

        nonisolated static func bent(_ range: Range<Int>, _ all: [SIMD2<Int32>], _ bend: Double, tight: Double, isRing: Bool, _ c: CGMutablePath, _ at: (SIMD2<Int32>) -> CGPoint) {
            guard range.count > (isRing ? 2 : 1) else { return }
            func point(_ i: Int) -> SIMD2<Double> { let p = at(all[i]); return SIMD2(p.x, p.y) }
            let first = point(range.lowerBound), n = range.count
            var a = isRing ? point(range.upperBound - 1) : first, p = isRing ? first : point(range.lowerBound + 1)
            let start = isRing ? (a + p) / 2 : first
            c.move(to: CGPoint(x: start.x, y: start.y))
            for j in (isRing ? 0 : 1)..<(isRing ? n : n - 1) {
                let b = j + 1 < n ? point(range.lowerBound + j + 1) : first
                let u = a - p, v = b - p, lu = simd_length(u), lv = simd_length(v)
                if lu < 0.3 || lv < 0.3 { if lv >= 0.3 || lu >= 0.3, lu >= 0.3 { c.addLine(to: CGPoint(x: p.x, y: p.y)); a = p }; p = b; continue }
                let turn = -simd_dot(u, v) / (lu * lv), d = min(turn < 0.26 ? min(tight, bend) : bend, lu / 2, lv / 2)
                if turn > 0.9999 || d < 0.4 { c.addLine(to: CGPoint(x: p.x, y: p.y)) } else {
                    let from = p + u / lu * d, to = p + v / lv * d
                    c.addLine(to: CGPoint(x: from.x, y: from.y))
                    c.addQuadCurve(to: CGPoint(x: to.x, y: to.y), control: CGPoint(x: p.x, y: p.y))
                }
                (a, p) = (p, b)
            }
            if !isRing { c.addLine(to: CGPoint(x: p.x, y: p.y)) }
        }

        /// The fourth byte of each pixel says "water": those that have its colour.
        private static func water(_ to: UnsafeMutableRawPointer, _ colour: SIMD4<Float>) {
            let n = Santiago.GroundPages.full * Santiago.GroundPages.full, px = to.bindMemory(to: UInt32.self, capacity: n)
            let c = SIMD3<UInt32>(SIMD3<Float>(colour.x, colour.y, colour.z) * 255 + 0.5), want = c.x << 16 | c.y << 8 | c.z
            for i in 0..<n { let v = px[i] & 0xffffff; px[i] = v == want ? v | 0xff000000 : v }
        }

        @concurrent nonisolated static func photos(_ parts: [(blob: TileBlob, x: Int, y: Int)], _ memory: Santiago.GroundMaker.Memory) async -> Double {
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let n = Santiago.GroundPages.full, m = Santiago.GroundPages.margin, side = Santiago.GroundPages.side / 2, to = memory.to
            memset(to, 0xF4, n * n * 4)
            guard let c = CGContext(data: to, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return 0 }
            c.interpolationQuality = .none
            c.setBlendMode(.copy)
            func draw(_ p: (blob: TileBlob, x: Int, y: Int)) {
                let data = p.blob.read(0, as: UInt8.self) { Data($0) }
                guard let s = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return }
                c.draw(image, in: CGRect(x: m + p.x * side, y: n - m - (p.y + 1) * side, width: side, height: side))
            }
            for p in parts where (0...1).contains(p.x) && (0...1).contains(p.y) { draw(p) }
            // The margin: the page's own edge drawn out, and over it the neighbours that are there.
            let px = to.bindMemory(to: UInt32.self, capacity: n * n)
            for y in m..<n - m { for x in 0..<m { px[y * n + x] = px[y * n + m]; px[y * n + n - 1 - x] = px[y * n + n - 1 - m] } }
            for y in 0..<m { memcpy(px + y * n, px + m * n, n * 4); memcpy(px + (n - 1 - y) * n, px + (n - 1 - m) * n, n * 4) }
            for p in parts where !(0...1).contains(p.x) || !(0...1).contains(p.y) { draw(p) }
            // (no water is known in a photo)
            for i in 0..<n * n { px[i] &= 0xffffff }
            return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
        }
    }

    // MARK: - TreeFile (baseline snapshot)

    /// Where swisstopo's tiles of trees lie: 1,024 by 1,024 over a box round Switzerland, some 340 by 220 m each, rows counted from the south.
    nonisolated enum TreeGrid {
        static let level = 10, side = 1024
        /// Radians.
        private static let west = 0.10395173048091878, south = 0.799669540091651, east = 0.18307746929678748, north = 0.83441919811829

        static func key(_ p: CLLocationCoordinate2D) -> TileKey {
            TileKey(level, Int(((p.longitude * .pi / 180 - west) / (east - west) * Double(side)).rounded(.down)), Int(((p.latitude * .pi / 180 - south) / (north - south) * Double(side)).rounded(.down)))
        }
        static func exists(_ k: TileKey) -> Bool { k.x >= 0 && k.y >= 0 && k.x < side && k.y < side }
        static func rect(_ k: TileKey) -> MercatorRect {
            func lon(_ x: Int32) -> Double { (west + (east - west) * Double(x) / Double(side)) * 180 / .pi }
            func lat(_ y: Int32) -> Double { (south + (north - south) * Double(y) / Double(side)) * 180 / .pi }
            return MercatorRect(west: LocalFrame.x(lon(k.x)), north: LocalFrame.y(lat(k.y + 1)), east: LocalFrame.x(lon(k.x + 1)), south: LocalFrame.y(lat(k.y)))
        }
    }

    /// The trees of one tile: each a place, the height of the ground there and how tall it is. From Cesium's "i3dm" files, one or several in a "cmpt".
    nonisolated struct TreeFile: Sendable {
        enum Failure: Error { case damaged }

        /// 8 bytes; `TreeShader` has the same.
        struct Tree: BitwiseCopyable, Sendable {
            /// 0…65535 from the west and from the north of the tile, and of `range` above `low`.
            var x: UInt16, y: UInt16, ground: UInt16
            /// Quarters of a metre.
            var tall: UInt8
            /// By chance: which shape and shade, and from how near it is seen.
            var seed: UInt8
        }

        var low: Float = 0, range: Float = 0.01
        var trees: [Tree] = []

        init(_ data: Data, _ key: TileKey) throws {
            var found: [(x: Double, y: Double, ground: Double, tall: Double)] = []
            let rect = TreeGrid.rect(key)
            try Self.parts(data[...], depth: 0) { p in
                func word(_ i: Int) throws -> Int { try Self.word(p, i * 4) }
                let ftJSON = try word(3), ftBin = try word(4), btJSON = try word(5), body = 32 + ftJSON
                guard ftJSON > 0, body + ftBin + btJSON <= p.count, let table = try JSONSerialization.jsonObject(with: p.oldSub(32, ftJSON)) as? [String: Any],
                      let n = (table["INSTANCES_LENGTH"] as? NSNumber)?.intValue, n >= 0, n < 200_000 else { throw Failure.damaged }
                func offset(_ k: String) -> Int? { ((table[k] as? [String: Any])?["byteOffset"] as? NSNumber)?.intValue }
                guard n > 0 else { return }
                guard let position = offset("POSITION"), position >= 0, position <= ftBin - n * 12 else { throw Failure.damaged }
                let scale = offset("SCALE")
                if let scale, scale < 0 || scale > ftBin - n * 4 { throw Failure.damaged }
                let middle = (table["RTC_CENTER"] as? [NSNumber])?.map(\.doubleValue) ?? [0, 0, 0]
                guard middle.count == 3 else { throw Failure.damaged }
                let names = btJSON > 0 ? try JSONSerialization.jsonObject(with: p.oldSub(body + ftBin, btJSON)) as? [String: Any] : nil
                let heights = (names?["Height"] as? [NSNumber])?.map(\.doubleValue)
                func float(_ at: Int) throws -> Double { Double(Float(bitPattern: UInt32(truncatingIfNeeded: try Self.word(p, body + at)))) }
                for i in 0..<n {
                    let e = SIMD3(try float(position + i * 12) + middle[0], try float(position + i * 12 + 4) + middle[1], try float(position + i * 12 + 8) + middle[2])
                    let g = Self.place(e), tall = try scale.map { try float($0 + i * 4) } ?? 12
                    // (above the sea; the file's own measure is above the ellipsoid, some 50 m more here)
                    let ground = heights.flatMap { i < $0.count ? $0[i] : nil } ?? g.height - 50
                    guard g.height.isFinite, tall.isFinite, tall > 1, ground > 100, ground < 4800 else { continue }
                    let x = (LocalFrame.x(g.longitude) - rect.west) / rect.width, y = (LocalFrame.y(g.latitude) - rect.north) / rect.height
                    guard x > -0.2, x < 1.2, y > -0.2, y < 1.2 else { continue }
                    found.append((min(1, max(0, x)), min(1, max(0, y)), ground, min(60, tall)))
                }
            }
            guard let least = found.map(\.ground).min(), let most = found.map(\.ground).max() else { return }
            (low, range) = (Float(least), Float(max(0.01, most - least)))
            var chance: UInt32 = 2_166_136_261 ^ UInt32(truncatingIfNeeded: Int(key.x) &* 73_856_093 ^ Int(key.y) &* 19_349_663)
            trees = found.map { t in
                chance = chance &* 1_664_525 &+ 1_013_904_223
                return Tree(x: UInt16(t.x * 65535), y: UInt16(t.y * 65535), ground: UInt16((t.ground - least) / Double(range) * 65535 > 65535 ? 65535 : (t.ground - least) / Double(range) * 65535),
                            tall: UInt8(min(255, t.tall * 4)), seed: UInt8(chance >> 24))
            }
            // (those seen from furthest away first: then from afar only a part of them is drawn at all)
            trees.sort { $0.seed > $1.seed }
        }

        private static func word(_ p: Data.SubSequence, _ at: Int) throws -> Int {
            guard at >= 0, at + 4 <= p.count else { throw Failure.damaged }
            return p.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self))) }
        }

        /// Each "i3dm" in a file.
        private static func parts(_ p: Data.SubSequence, depth: Int, _ body: (Data.SubSequence) throws -> Void) throws {
            let kind = p.prefix(4)
            if kind == Data("i3dm".utf8) { return try body(p) }
            guard kind == Data("cmpt".utf8), depth < 3 else { throw Failure.damaged }
            var at = 16
            for _ in 0..<min(1000, try word(p, 12)) {
                let n = try word(p, at + 8)
                guard n >= 16, at + n <= p.count else { throw Failure.damaged }
                try parts(p.oldSub(at, n), depth: depth + 1, body)
                at += n
            }
        }

        /// From the earth's own axes to a place (Bowring's way, exact to millimetres here).
        static func place(_ e: SIMD3<Double>) -> (latitude: Double, longitude: Double, height: Double) {
            let a = 6_378_137.0, f = 1 / 298.257223563, b = a * (1 - f), e2 = f * (2 - f), d2 = (a * a - b * b) / (b * b)
            let p = (e.x * e.x + e.y * e.y).squareRoot(), t = atan2(e.z * a, p * b)
            let lat = atan2(e.z + d2 * b * pow(sin(t), 3), p - e2 * a * pow(cos(t), 3)), n = a / (1 - e2 * sin(lat) * sin(lat)).squareRoot()
            return (lat * 180 / .pi, atan2(e.y, e.x) * 180 / .pi, p / cos(lat) - n)
        }

        /// nil: no tree in it.
        func blob() throws -> TileBlob? {
            guard !trees.isEmpty else { return nil }
            var w = TileBlob.Writer()
            w.add([low, range, trees.reduce(Float(0)) { max($0, Float($1.tall) / 4) }, Float(trees.count)])
            w.add(trees)
            return try w.blob()
        }
    }

    // MARK: - TreeShape (baseline snapshot)

    /// The forms of trees, as if of clay: four plump crowns of two or three lumps on a short trunk, two rounded cones, two bushes. Smooth all over: each point's way up is the
    /// surface's own, not that of its triangles.
    ///
    /// All forms of one fineness have the same triangles and only their points differ, so a tile's trees of all kinds are one draw.
    nonisolated enum TreeShape {
        static let leafy = 0..<4, firs = 4..<6, bushes = 6..<8, forms = 8

        /// A fir in widths of its crown (its half): its height, how high the middle of its lower ball is, the size of both balls, and from which way up on its surface is the upper one's.
        static let high: Float = 4.2, low: Float = 0.42
        static let cone: [(foot: Float, tip: Float, turn: Float)] = [(1, 0.27), (0.92, 0.35)].map { ($0.0, $0.1, ($0.0 - $0.1) / (high - $0.1 - low)) }

        /// How far a crown reaches at most, in its widths.
        static let bulge = 1.2

        struct Point: BitwiseCopyable, Sendable {
            /// x and y in widths of the crown (its half), z in heights of the tree, from the ground.
            var at: SIMD4<Float>
            var up: SIMD4<Float>
        }
        /// The finenesses, from near to far. The uppermost ring is close to the tip, or few triangles would make a point of it.
        static let near = (sides: 16, rings: [26, 52, 78, 105, 131, 157] as [Float], trunk: 6), middle = (sides: 12, rings: [38, 76, 116, 152] as [Float], trunk: 5), coarse = (sides: 10, rings: [52, 97, 148] as [Float], trunk: 3)

        /// - Parameters: sides: round the crown; at: its rings, degrees from its foot (0) to its tip (180); trunk: sides of the trunk
        struct Mesh: Sendable { var points: [Point], each: Int, triangles: [UInt16] }

        static func mesh(sides: Int, at: [Float], trunk: Int) -> Mesh {
            let rings = at.count
            var points: [Point] = [], triangles: [UInt16] = []
            for f in 0..<forms {
                points.append(Point(at: SIMD4(crown(f, 0, 0), 0), up: SIMD4(0, 0, -1, 0)))
                for r in 1...rings { for s in 0..<sides {
                    // (each ring is turned by half a side)
                    let t = at[r - 1] / 180 * .pi, a = (Float(s) + Float(r % 2) * 0.5) / Float(sides) * 2 * .pi, d: Float = 0.01
                    let n = simd_cross(crown(f, t, a + d) - crown(f, t, a - d), crown(f, t + d, a) - crown(f, t - d, a))
                    points.append(Point(at: SIMD4(crown(f, t, a), 0), up: SIMD4(simd_normalize(n), 0)))
                } }
                points.append(Point(at: SIMD4(crown(f, .pi, 0), 0), up: SIMD4(0, 0, 1, 0)))
                for s in 0..<trunk {
                    let a = Float(s) / Float(trunk) * 2 * .pi, side = SIMD3(cos(a), sin(a), 0), has: Float = leafy.contains(f) ? 1 : 0
                    // (short and thick, wider at its foot and sunk into the ground; the others have theirs inside)
                    points.append(Point(at: SIMD4(side * 0.23 * has + SIMD3(0, 0, has > 0 ? -0.08 : 0.3), 1), up: SIMD4(side, 0)))
                    points.append(Point(at: SIMD4(side * 0.15 * has + SIMD3(0, 0, 0.3), 1), up: SIMD4(side, 0)))
                }
            }
            func point(_ r: Int, _ s: Int) -> UInt16 { UInt16(1 + (r - 1) * sides + s % sides) }
            let tip = UInt16(1 + rings * sides)
            for s in 0..<sides {
                triangles += [0, point(1, s + 1), point(1, s)]
                for r in 1..<rings {
                    let k = r % 2
                    triangles += [point(r, s), point(r, s + 1), point(r + 1, s + k), point(r, s + 1), point(r + 1, s + 1 + k), point(r + 1, s + k)]
                }
                triangles += [point(rings, s), point(rings, s + 1), tip]
            }
            for s in 0..<trunk {
                let a = tip + 1 + UInt16(s * 2), b = tip + 1 + UInt16((s + 1) % trunk * 2)
                triangles += [a, b, a + 1, b, b + 1, a + 1]
            }
            return Mesh(points: points, each: points.count / forms, triangles: triangles)
        }

        /// The surface of a crown. - Parameters: t: 0 its foot … π its tip; a: round it
        static func crown(_ form: Int, _ t: Float, _ a: Float) -> SIMD3<Float> {
            let d = SIMD3(sin(t) * cos(a), sin(t) * sin(a), -cos(t))
            if firs.contains(form) {
                // A rounded cone: what a large ball near the ground and a small one at the tip have between them. Few points are enough, for each lies where the surface looks its way.
                let c = cone[form - firs.lowerBound], isTip = d.z > c.turn, ball = isTip ? c.tip : c.foot, wide = sin(t) * ball * (1 + 0.035 * sin(2 * a + Float(form)))
                return SIMD3(cos(a) * wide, sin(a) * wide, isTip ? 1 - (1 - d.z) * ball / high : (low + d.z * ball * (d.z < 0 ? 0.5 : 1)) / high)
            }
            if bushes.contains(form) {
                let r = sin(t) * (1 + (form == 6 ? 0.07 : 0.05) * sin(Float(form - 4) * a + 1) * sin(t))
                return SIMD3(cos(a) * r, sin(a) * r, d.z < 0 ? d.z * 0.12 : d.z * (1 - 0.06 * sin(3 * a) * sin(t)))
            }
            // Lumps pressed into each other: as far as the furthest of them reaches, with a soft fold between two.
            let lumps: [(SIMD3<Float>, Float)] = switch form {
            case 0: [(.zero, 1), (SIMD3(0.30, 0.12, 0.42), 0.74), (SIMD3(-0.34, -0.2, 0.16), 0.78)]
            case 1: [(.zero, 1), (SIMD3(-0.18, 0.3, 0.48), 0.72)]
            case 2: [(.zero, 0.98), (SIMD3(0.40, -0.1, 0.05), 0.72), (SIMD3(-0.16, 0.2, 0.5), 0.7)]
            default: [(.zero, 1), (SIMD3(0.1, -0.12, 0.4), 0.8)]
            }
            var sum: Float = 0
            for (c, r) in lumps { let b = simd_dot(d, c), e = b + max(0, b * b - simd_length_squared(c) + r * r).squareRoot(); sum += pow(e, 9) }
            var p = d * pow(sum, 1 / 9)
            // (heavier below than above)
            p *= SIMD3(1 - 0.1 * d.z, 1 - 0.1 * d.z, 1) * 0.95
            return SIMD3(p.x, p.y, 0.25 + (p.z + 0.95) / (0.95 + 1.22) * 0.75)
        }
    }

    // MARK: - TreeStand (baseline snapshot)

    /// The outlines of houses and the middles of roads and tracks in one of swisstopo's map tiles: no crown grows into a house or over the middle of a road.
    nonisolated struct TreeHouses: Sendable {
        private struct House: Sendable { var low: SIMD2<Double>, high: SIMD2<Double>, rings: [Range<Int>] }
        /// On Mercator's square.
        private var points: [SIMD2<Double>] = [], houses: [House] = [], roads: [House] = []
        /// Ways in woods and what hangs in the air or runs on water: trees may stand over these.
        private static let free: Set<String> = ["path", "footway", "trail", "track", "via_ferrata", "ferry", "car_ferry", "cable_car", "chair_lift", "gondola", "drag_lift", "aerialway_transportation", "aerialway_closed", "aerialway_goods", "goods_conveyor", "mask_terrain"]

        init() {}
        init(_ tile: VectorTile, _ key: TileKey) {
            let n = Double(1 << Int(key.level)), at = SIMD2(Double(key.x), Double(key.y)) / n
            func take(_ l: VectorTile.Layer, _ f: VectorTile.Feature) -> House {
                let unit = 1 / (n * Double(l.extent))
                func place(_ p: SIMD2<Int32>) -> SIMD2<Double> { at + SIMD2<Double>(Double(p.x), Double(p.y)) * unit }
                var rings: [Range<Int>] = []
                for r in l.lines[f.lines] { let from = points.count; points += l.points[r].map(place); rings.append(from..<points.count) }
                return House(low: place(f.low), high: place(f.high), rings: rings)
            }
            if let l = tile.layers["building"] { for f in l.features where f.kind == .area { houses.append(take(l, f)) } }
            if let l = tile.layers["transportation"] {
                let kind = l.keys["class"], over = l.keys["brunnel"]
                for f in l.features where f.kind == .line {
                    if case let .text(k) = l.value(f, kind), !Self.free.contains(k), l.value(f, over) != .text("tunnel") { roads.append(take(l, f)) }
                }
            }
        }

        /// Those near a tile of trees, round its north-west corner in metres to the east and to the south.
        struct Near: Sendable {
            fileprivate var roads: [(a: SIMD2<Double>, b: SIMD2<Double>)] = [], edges: [(a: SIMD2<Double>, b: SIMD2<Double>)] = [], houses: [(low: SIMD2<Double>, high: SIMD2<Double>, edges: Range<Int>)] = []

            /// The nearest middle of a road or track, and how far it is.
            func road(_ p: SIMD2<Double>, within reach: Double) -> (at: SIMD2<Double>, away: Double)? {
                var best: (at: SIMD2<Double>, away: Double)?, reach = reach
                for (a, b) in roads where p.x > min(a.x, b.x) - reach && p.x < max(a.x, b.x) + reach && p.y > min(a.y, b.y) - reach && p.y < max(a.y, b.y) + reach {
                    let d = b - a, q = a + d * min(1, max(0, simd_dot(p - a, d) / max(1e-9, simd_length_squared(d)))), away = simd_length(p - q)
                    if away < reach { best = (q, away); reach = away }
                }
                return best
            }

            /// The nearest wall: where, how far, and whether the point is inside that house.
            func wall(_ p: SIMD2<Double>, within reach: Double) -> (at: SIMD2<Double>, away: Double, isInside: Bool)? {
                var best: (at: SIMD2<Double>, away: Double, isInside: Bool)?
                for h in houses where p.x > h.low.x - reach && p.x < h.high.x + reach && p.y > h.low.y - reach && p.y < h.high.y + reach {
                    var inside = false, near = (at: SIMD2<Double>.zero, away: Double.infinity)
                    for i in h.edges {
                        let (a, b) = edges[i], d = b - a, q = a + d * min(1, max(0, simd_dot(p - a, d) / max(1e-9, simd_length_squared(d)))), away = simd_length(p - q)
                        if away < near.away { near = (q, away) }
                        if (a.y > p.y) != (b.y > p.y), p.x < a.x + d.x * (p.y - a.y) / d.y { inside.toggle() }
                    }
                    // (inside one of them counts before all others)
                    if inside || near.away < reach, best.map({ inside && !$0.isInside || inside == $0.isInside && near.away < $0.away }) ?? true { best = (near.at, near.away, inside) }
                }
                return best
            }
        }

        static func near(_ all: [TreeHouses], _ rect: MercatorRect, _ metre: Double, margin: Double = 20) -> Near {
            var out = Near()
            let corner = SIMD2(rect.west, rect.north), m = margin * metre
            for t in all { for h in t.houses where h.low.x < rect.east + m && h.high.x > rect.west - m && h.low.y < rect.south + m && h.high.y > rect.north - m {
                let from = out.edges.count
                for r in h.rings { for i in r { out.edges.append(((t.points[i] - corner) / metre, (t.points[i + 1 < r.upperBound ? i + 1 : r.lowerBound] - corner) / metre)) } }
                out.houses.append(((h.low - corner) / metre, (h.high - corner) / metre, from..<out.edges.count))
            } }
            // (only the pieces of a road that come near: it may go through the whole tile)
            let low = SIMD2(-margin, -margin), high = SIMD2(rect.width, rect.height) / metre + margin
            for t in all { for h in t.roads where h.low.x < rect.east + m && h.high.x > rect.west - m && h.low.y < rect.south + m && h.high.y > rect.north - m {
                for r in h.rings { for i in r.dropLast() {
                    let a = (t.points[i] - corner) / metre, b = (t.points[i + 1] - corner) / metre
                    if max(a.x, b.x) > low.x, min(a.x, b.x) < high.x, max(a.y, b.y) > low.y, min(a.y, b.y) < high.y { out.roads.append((a, b)) }
                } }
            } }
            return out
        }
    }

    /// A tree as it is drawn: where it stands on the land that is drawn there, how wide it is, which form it has. 16 bytes; `TreeShader` has the same.
    nonisolated struct TreeStand: BitwiseCopyable, Sendable {
        /// 0…65535 from the west and from the north of the tile.
        var x: UInt16, y: UInt16
        /// Its foot now and before the land there became finer, 0…65535 of the tile's `span` above its `low`.
        var foot: UInt16, before: UInt16
        /// Quarters of a metre, and sixteenths of one for half the crown.
        var tall: UInt8, broad: UInt8
        /// `TreeShape`'s, and how it is turned.
        var form: UInt8, turn: UInt8
        /// From how near it is seen.
        var seed: UInt8
        /// 1: a house or a road is so near that the crown may not be drawn any wider.
        var hemmed: UInt8 = 0
        /// The way up of the land under it, to the east and to the north, −127…127.
        var lean: SIMD2<Int8>

        /// Of the half crown: how far down a slope the foot is taken from. A cone reaches the ground on its lower side too.
        static let side = (trunk: 0.15, cone: 0.55)

        /// - Parameters:
        ///   - sheets: the land that is there, the finest first
        ///   - before: the same trees as they stood
        /// - Returns: in the order of `trees`; those that stand in a house or in a wall of rock are left out
        static func place(_ trees: [TreeFile.Tree], low: Float, range: Float, rect: MercatorRect, span: (low: Double, high: Double), sheets: [LandSheet], houses: [TreeHouses]) -> [TreeStand] {
            let middle = CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - (rect.north + rect.south)))) * 180 / .pi, longitude: (rect.west + rect.east) * 180 - 180)
            let metre = LocalFrame(middle).metre, size = SIMD2(rect.width, rect.height) / metre, near = TreeHouses.near(houses, rect, metre)
            var out: [TreeStand] = []
            out.reserveCapacity(trees.count)
            for (i, t) in trees.enumerated() {
                // (by chance, the same each time)
                var h = UInt32(truncatingIfNeeded: i) &* 2_654_435_761 ^ UInt32(t.x) &* 40_503 ^ UInt32(t.y) &* 30_011
                h = (h ^ h >> 15) &* 2_246_822_519
                h ^= h >> 13
                func chance(_ k: UInt32) -> Double { Double(h >> (k * 8) & 0xff) / 255 }
                var p = SIMD2(Double(t.x), Double(t.y)) / 65535 * size, tall = Double(t.tall) / 4
                let sea = Double(low) + Double(t.ground) / 65535 * Double(range), high = min(1, max(0, (sea - 600) / 900))
                let isBush = tall < 3, isFir = !isBush && (chance(0) < 0.12 + 0.78 * high * high * (3 - 2 * high) || tall > 32)
                let forms = isBush ? TreeShape.bushes : isFir ? TreeShape.firs : TreeShape.leafy
                // (the scan does not say how wide a crown is; swisstopo's own model of a tree is 0.4 times as wide as it is high)
                var broad = (isBush ? min(2.2, tall * 0.75) : isFir ? min(4.4, 0.2 + tall * 0.165) : min(6, 0.4 + tall * 0.215)) * (0.86 + 0.28 * chance(1))
                // Off the middle of a road.
                if let r = near.road(p, within: 2.5) { p += (r.away < 0.01 ? SIMD2(1, 0) : (p - r.at) / r.away) * (2.5 - r.away) }
                // Out of the houses: a step away from the wall, and what is still too wide becomes smaller.
                var isGone = false
                for _ in 0..<3 {
                    guard let w = near.wall(p, within: broad) else { break }
                    if w.isInside, w.away > 4 { isGone = true; break }
                    let out = w.away < 0.01 ? SIMD2(1, 0) : (w.isInside ? w.at - p : p - w.at) / w.away
                    p += out * (w.isInside ? w.away + 0.8 : min(1, broad - w.away + 0.05))
                }
                if let w = near.wall(p, within: broad), w.isInside { isGone = true }
                var hemmed: UInt8 = 0
                let room = min(near.road(p, within: 12)?.away ?? .infinity, near.wall(p, within: 12)?.away ?? .infinity)
                if room < broad * 1.5 * TreeShape.bulge { hemmed = 1; broad = min(broad, room / TreeShape.bulge) }
                guard !isGone, broad > 0.45 else { continue }
                tall = min(tall, broad * (isBush ? 1.5 : 5.5))
                p = simd_clamp(p, .zero, size)

                let x = rect.west + p.x * metre, y = rect.north + p.y * metre
                var ground = sea, lean = SIMD2<Double>.zero
                if let s = sheets.first(where: { x >= $0.rect.west && x <= $0.rect.east && y >= $0.rect.north && y <= $0.rect.south })?.spot(mercator: x, y) {
                    (ground, lean) = (Double(s.height), SIMD2(Double(s.lean.x), Double(s.lean.y)))
                }
                // In a wall of rock (from 60 degrees) none stands, it would hang before it, and on the way there they are smaller.
                let l = simd_length(lean)
                guard l < 0.87 else { continue }
                let small = 1 - 0.45 * max(0, l - 0.7) / 0.17
                (tall, broad) = (tall * small, broad * small)
                // On a slope the lower side counts, so that nothing hovers.
                let slope = simd_length(lean) / (1 - simd_length_squared(lean)).squareRoot()
                ground -= slope * broad * (forms == TreeShape.leafy ? side.trunk : side.cone)
                let foot = UInt16(max(0, min(65535, ((ground - span.low) / (span.high - span.low) * 65535).rounded())))
                out.append(TreeStand(x: UInt16(p.x / size.x * 65535), y: UInt16(p.y / size.y * 65535), foot: foot, before: foot, tall: UInt8(min(255, tall * 4)), broad: UInt8(min(255, broad * 16)),
                                     form: UInt8(forms.lowerBound + min(forms.count - 1, Int(chance(2) * Double(forms.count)))), turn: UInt8(h >> 24), seed: t.seed, hemmed: hemmed,
                                     lean: SIMD2(Int8(lean.x * 127), Int8(lean.y * 127))))
            }
            return out
        }
    }

    // MARK: - LandmarkFile (baseline snapshot)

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
        func footprint(_ v: [LandmarkVertex], _ i: [UInt32]) -> Santiago.Footprint? {
            let s = Self.stretch(latitude: origin.latitude)
            func at(_ k: Int) -> SIMD2<Double> { let c = v[Int(i[k])]; return SIMD2(Double(middle.x + step * Float(c.x)), Double(middle.y + step * Float(c.y))) * s }
            return Santiago.Footprint(LocalFrame(origin), stride(from: 0, to: i.count - 2, by: 3).lazy.map { (at($0), at($0 + 1), at($0 + 2)) })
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

    // MARK: - StationFile (baseline snapshot)

    /// All stations of the country in one file (`ios/scripts/world-stations`), each packed by itself. The format is in `ios/docs/world-stations.md`.
    ///
    /// Opening it reads the table only; `plan(_:)` unpacks one station, off the main thread.
    nonisolated struct StationFile: Sendable {
        enum Failure: Error { case notStations, damaged }

        struct Row: Sendable {
            let place: CLLocationCoordinate2D, frame: LocalFrame
            /// Metres above the sea its heights are counted from.
            let level: Double
            /// How far it reaches from its middle, and its lowest and highest point over `level`, metres.
            let reach: Double, low: Double, high: Double
            let number: Int
            fileprivate let at: Int, packed: Int, raw: Int
        }

        let rows: [Row]
        /// The surveyed buildings (the first 48 bits of their number) the stations have themselves, with the station each belongs to: sorted.
        let own: [(key: UInt64, row: Int)]
        /// Metres of one step.
        let step: Float
        private let data: Data

        private static let head = 32, row = 64, id = 10

        init(_ data: Data) throws {
            guard data.count >= Self.head else { throw Failure.notStations }
            func at<T: BitwiseCopyable>(_ i: Int, _: T.Type = T.self) -> T { data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: T.self) } }
            guard at(0, UInt32.self) == 0x3154_5353, at(4, UInt32.self) == 2 else { throw Failure.notStations }
            let count = Int(at(8, UInt32.self)), ids = Int(at(12, UInt32.self))
            step = at(20)
            guard count < 100_000, ids < 1_000_000, data.count >= Self.head + count * Self.row + ids * Self.id, step > 0 else { throw Failure.damaged }
            rows = try (0..<count).map { i in
                let o = Self.head + i * Self.row, place = CLLocationCoordinate2D(latitude: at(o + 8), longitude: at(o))
                let start = Int(at(o + 32, UInt32.self)), packed = Int(at(o + 36, UInt32.self)), raw = Int(at(o + 40, UInt32.self))
                guard CLLocationCoordinate2DIsValid(place), start + packed <= data.count, raw < 1 << 24 else { throw Failure.damaged }
                return Row(place: place, frame: LocalFrame(place), level: Double(at(o + 16, Float.self)), reach: Double(at(o + 20, Float.self)), low: Double(at(o + 24, Float.self)), high: Double(at(o + 28, Float.self)),
                           number: Int(at(o + 44, UInt32.self)), at: start, packed: packed, raw: raw)
            }
            own = try (0..<ids).map { i in
                let o = Self.head + count * Self.row + i * Self.id, row = Int(at(o + 6, UInt32.self))
                guard row < count else { throw Failure.damaged }
                return (UInt64(at(o, UInt32.self)) | UInt64(at(o + 4, UInt16.self)) << 32, row)
            }
            self.data = data
        }

        /// The app's own.
        static func bundled() -> StationFile? {
            (Bundle.main.url(forResource: "stations", withExtension: "bin") ?? Bundle.main.url(forResource: "stations", withExtension: "bin", subdirectory: "Stations"))
                .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }.flatMap { try? StationFile($0) }
        }

        func plan(_ i: Int) throws -> WorldStationPlan {
            let r = rows[i]
            var raw = [UInt8](repeating: 0, count: r.raw)
            let n = data.withUnsafeBytes { all in raw.withUnsafeMutableBufferPointer {
                compression_decode_buffer($0.baseAddress!, r.raw, all.baseAddress!.assumingMemoryBound(to: UInt8.self) + r.at, r.packed, nil, COMPRESSION_ZLIB)
            } }
            guard n == r.raw else { throw Failure.damaged }
            var reader = StationReader(bytes: raw, step: step)
            return try WorldStationPlan(&reader)
        }
    }

    /// Whole numbers one after the other: see `sst.py`.
    nonisolated struct StationReader {
        let bytes: [UInt8], step: Float
        private var i = 0

        init(bytes: [UInt8], step: Float) { (self.bytes, self.step) = (bytes, step) }

        var isDone: Bool { i == bytes.count }

        mutating func n() throws -> Int {
            var v = 0, shift = 0
            while true {
                guard i < bytes.count, shift < 56 else { throw StationFile.Failure.damaged }
                let b = bytes[i]
                i += 1
                v |= Int(b & 127) << shift
                if b < 128 { return v }
                shift += 7
            }
        }
        mutating func z() throws -> Int { let v = try n(); return v & 1 == 0 ? v / 2 : -(v / 2) - 1 }
        /// A number of things that follow, each at least one byte.
        mutating func count() throws -> Int {
            let v = try n()
            guard v <= bytes.count - i else { throw StationFile.Failure.damaged }
            return v
        }
        mutating func metres() throws -> Float { Float(try n()) / 100 }
        /// Radians from the east, against the clock.
        mutating func turn() throws -> Float { Float(try n()) / 1024 * 2 * .pi }
        mutating func text() throws -> String {
            let c = try count()
            defer { i += c }
            return String(decoding: bytes[i..<i + c], as: UTF8.self)
        }
        mutating func points() throws -> [SIMD3<Float>] { try points(count()) }
        mutating func points(_ c: Int) throws -> [SIMD3<Float>] {
            var p = SIMD3<Int>()
            return try (0..<c).map { _ in
                p = SIMD3(p.x + (try z()), p.y + (try z()), p.z + (try z()))
                return SIMD3(Float(p.x), Float(p.y), Float(p.z)) * step
            }
        }
        /// Triangles over `limit` corners.
        mutating func corners(_ limit: Int) throws -> [Int32] {
            var v = 0
            return try (0..<count() * 3).map { _ in
                v += try z()
                guard v >= 0, v < limit else { throw StationFile.Failure.damaged }
                return Int32(v)
            }
        }
    }

    /// What a station is made of. Metres round its middle, heights over its `level`.
    nonisolated struct WorldStationPlan: Sendable {
        struct Track: Sendable {
            /// The middle between the rails, at the height of their heads.
            var line: [SIMD3<Float>], gauge: Float
            var onBridge: Bool, rack: Bool, funicular: Bool, inStreet: Bool
            /// Where its wire hangs, metres along it: not where a roof is.
            var wires: [ClosedRange<Float>]
            /// Its beginning or its end is only where the station's piece of it ends.
            var fades: (Bool, Bool)
        }
        struct Platform: Sendable {
            /// The outline, then the holes; heights are the surface's.
            var rings: [[SIMD3<Float>]], corners: [Int32]
            /// For each edge, ring after ring: whether a track lies along it.
            var kerbs: [Bool]
            /// How far it is over the rail, and how far down its outer walls go: to the land where that is lower.
            var over: Float, deep: Float
        }
        struct Body: Sendable {
            enum Kind: Int, Sendable { case roof, hall, house, glass, skylight }
            var kind: Kind, key: UInt64
            var points: [SIMD3<Float>], corners: [Int32]
            /// Where each stands, and how long it is.
            var columns: [SIMD4<Float>]
        }
        struct Flight: Sendable {
            enum Kind: Int, Sendable { case stairs, escalator, ramp }
            /// From the top down.
            var kind: Kind, line: [SIMD3<Float>], width: Float, steps: Int
            /// It goes under the ground: one looks into it from above.
            var isWell: Bool
        }
        /// `up`: how far it goes over where it stands, 0: only down.
        struct Lift: Sendable { var at: SIMD3<Float>, up: Float, turn: Float }
        struct Deck: Sendable { var line: [SIMD3<Float>], width: Float, isCovered: Bool }
        /// `reach`: how far its arm goes over the tracks, 0: none (the far foot of a portal).
        struct Mast: Sendable { var at: SIMD3<Float>, turn: Float, reach: Float, height: Float }
        struct Thing: Sendable {
            enum Kind: Int, Sendable { case number, sector, name, clock, machine, bench, shelter, buffer, stop }
            var kind: Kind, at: SIMD3<Float>, turn: Float, text: String, size: Float
        }

        /// Ballast between the tracks of one group and up to the platforms.
        struct Bed: Sendable { var points: [SIMD3<Float>], corners: [Int32] }

        /// What a bridge, or a platform on one, stands on. `turn`: along the track; `wide`: across it.
        struct Pier: Sendable { var at: SIMD3<Float>, height: Float, turn: Float, wide: Float }

        var name = "", tracks: [Track] = [], platforms: [Platform] = [], bodies: [Body] = [], flights: [Flight] = [], lifts: [Lift] = [], decks: [Deck] = [], masts: [Mast] = [], things: [Thing] = [], beds: [Bed] = [], piers: [Pier] = []

        init() {}

        init(_ r: inout StationReader) throws {
            name = try r.text()
            tracks = try (0..<r.count()).map { _ in
                let gauge = try r.metres(), f = try r.n(), line = try r.points()
                let wires: [ClosedRange<Float>] = f & 256 == 0 ? [] : try (0..<r.count()).map { _ -> ClosedRange<Float> in
                    let from = Float(try r.n()) / 10
                    return from...(from + Float(try r.n()) / 10)
                }
                return Track(line: line, gauge: gauge, onBridge: f & 3 == 1, rack: f & 8 != 0, funicular: f & 16 != 0, inStreet: f & 32 != 0, wires: wires, fades: (f & 64 != 0, f & 128 != 0))
            }
            platforms = try (0..<r.count()).map { _ in
                let over = try r.metres(), deep = try r.metres(), rings = try (0..<r.count()).map { _ in try r.points() }, n = rings.reduce(0) { $0 + $1.count }
                var kerbs = [Bool](repeating: false, count: n), at = 0, on = false
                for _ in 0..<(try r.count()) {
                    let to = at + (try r.n())
                    guard to <= n else { throw StationFile.Failure.damaged }
                    if on { for i in at..<to { kerbs[i] = true } }
                    (at, on) = (to, !on)
                }
                return Platform(rings: rings, corners: try r.corners(n), kerbs: kerbs, over: over, deep: deep)
            }
            bodies = try (0..<r.count()).map { _ in
                guard let kind = Body.Kind(rawValue: try r.n()) else { throw StationFile.Failure.damaged }
                let key = UInt64(try r.n()), points = try r.points(), corners = try r.corners(points.count), n = try r.count(), feet = try r.points(n)
                return Body(kind: kind, key: key, points: points, corners: corners, columns: try feet.map { SIMD4($0, Float(try r.n()) * r.step) })
            }
            flights = try (0..<r.count()).map { _ in
                let f = try r.n(), width = try r.metres(), steps = try r.n()
                guard let kind = Flight.Kind(rawValue: f & 3) else { throw StationFile.Failure.damaged }
                return Flight(kind: kind, line: try r.points(), width: width, steps: steps, isWell: f & 4 != 0)
            }
            lifts = try (0..<r.count()).map { _ in
                guard let at = try r.points().first else { throw StationFile.Failure.damaged }
                return Lift(at: at, up: try r.metres(), turn: try r.turn())
            }
            decks = try (0..<r.count()).map { _ in
                let width = try r.metres(), covered = try r.n() != 0
                return Deck(line: try r.points(), width: width, isCovered: covered)
            }
            let feet = try r.count()
            if feet > 0 { masts = try r.points().map { Mast(at: $0, turn: try r.turn(), reach: try r.metres(), height: try r.metres()) } }
            let words = try (0..<r.count()).map { _ in try r.text() }, n = try r.count()
            if n > 0 {
                things = try r.points().map {
                    guard let kind = Thing.Kind(rawValue: try r.n()) else { throw StationFile.Failure.damaged }
                    let turn = try r.turn(), word = try r.n()
                    guard words.indices.contains(word) else { throw StationFile.Failure.damaged }
                    return Thing(kind: kind, at: $0, turn: turn, text: words[word], size: try r.metres())
                }
            }
            beds = try (0..<r.count()).map { _ in
                let points = try r.points()
                return Bed(points: points, corners: try r.corners(points.count))
            }
            if try r.count() > 0 { piers = try r.points().map { Pier(at: $0, height: try r.metres(), turn: try r.turn(), wide: try r.metres()) } }
            guard r.isDone else { throw StationFile.Failure.damaged }
        }
    }

    // MARK: - WorldStationMesh (baseline snapshot)

    /// What a face of a station is made of: a tone of the drawn map, light and dark (`StationShader`'s table has the same order).
    nonisolated enum StationTone: UInt8, Sendable, CaseIterable {
        case platform, side, bed, bridge, rail, post, roof, wall, step, well, sign, ink, face, machine, wood, glass, wire, belt
        /// Drawn by the shader along a ribbon: the track's bed with sleepers and rails, and the safety line.
        case track, kerb, street
        /// A roof without walls, or of glass: a sheet one sees through a little.
        case pane
    }

    /// A corner as the graphics chip gets it: 16 bytes.
    nonisolated struct StationVertex: BitwiseCopyable, Equatable, Sendable {
        /// Steps of `WorldStationMesh.step`, round the station's middle and over its level.
        var x: Int16, y: Int16, z: Int16
        var tone: UInt8
        /// 255: open to the sky, less: shade that is always there.
        var shade: UInt8
        /// Where the face looks, 127 = 1.
        var nx: Int8, ny: Int8, nz: Int8
        /// 127: all there, less: thinner, at the ends of tracks.
        var share: Int8
        /// Ribbons: 1/32 m along, 1/512 of half the gauge across. Solids: `v` is the height over the ground, 1/32 m. Text: the place in the letters' picture. Wells: `u` is which well.
        var u: Int16, v: Int16
    }

    /// Through which one looks into a flight under the ground.
    nonisolated struct StationMouth: BitwiseCopyable, Equatable, Sendable {
        /// Metres round the station's middle; `height` is of the ground round it.
        var middle: SIMD2<Float>, along: SIMD2<Float>, half: SIMD2<Float>, height: Float, pad: Float = 0
    }

    nonisolated enum StationLevel: Int, CaseIterable, Sendable { case near, middle, far }

    /// A letter in the picture of all letters, for the signs: where, and how far the next one is, in parts of its height.
    typealias StationLetter = Santiago.StationLetter

    /// One station, ready to be drawn: made from its plan in one go, off the main thread.
    nonisolated struct WorldStationMesh: Sendable {
        /// A piece of some 100 m of a station and where its triangles are at each level.
        struct Piece: Sendable {
            var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
            var spans = [Range<Int>](repeating: 0..<0, count: 3)
            /// Not 0: only this surveyed building, which a landmark may stand for.
            var key: UInt64 = 0
        }

        var step: Float
        var vertices: [StationVertex] = [], indices: [UInt32] = [], pieces: [Piece] = [], mouths: [StationMouth] = []
        /// Only near by: the insides of wells, the ends of tracks, letters, glass, wires (corners of `vertices`, three a triangle; wires are in fours of two ends).
        var wells = 0..<0, tails = 0..<0, letters = 0..<0, glass = 0..<0, wires = 0..<0
        /// Roofs that are sheets, from anywhere.
        var panes = 0..<0
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)

        var bytes: Int { vertices.count * MemoryLayout<StationVertex>.stride + indices.count * 4 + mouths.count * MemoryLayout<StationMouth>.stride }
        func triangles(_ l: StationLevel) -> Int { pieces.reduce(0) { $0 + $1.spans[l.rawValue].count / 3 } }

        static let piece: Float = 110

        init(_ plan: WorldStationPlan, reach: Float, letters: [Character: StationLetter] = [:], apart: Set<UInt64> = []) {
            step = max(0.02, reach / 32_000)
            var b = StationBuilder(step: step, letters: letters)
            b.apart = apart
            b.build(plan)
            // The solid triangles, piece by piece and level by level, so that neighbours at the same level are one draw.
            let cells = b.cells()
            for l in StationLevel.allCases {
                for (i, c) in cells.enumerated() {
                    let start = indices.count
                    for t in c where b.solid[Int(t)].levels & (1 << UInt8(l.rawValue)) != 0 { let s = b.solid[Int(t)]; indices.append(s.a); indices.append(s.b); indices.append(s.c) }
                    if pieces.count <= i { pieces.append(Piece(key: b.keyed.first { $0.solids.contains(Int(c.first ?? -1)) }?.key ?? 0)) }
                    pieces[i].spans[l.rawValue] = start..<indices.count
                    if l == .near || l == .far {
                        for k in start..<indices.count { let v = b.vertices[Int(indices[k])], p = SIMD3(Float(v.x), Float(v.y), Float(v.z)) * step; pieces[i].low = simd_min(pieces[i].low, p); pieces[i].high = simd_max(pieces[i].high, p) }
                    }
                }
            }
            func put(_ list: [UInt32]) -> Range<Int> { let s = indices.count; indices += list; return s..<indices.count }
            (wells, tails, self.letters, glass, wires, panes) = (put(b.wells), put(b.tails), put(b.text), put(b.glass), put(b.wires), put(b.panes))
            (vertices, mouths) = (b.vertices, b.mouths)
            for v in vertices { let p = SIMD3(Float(v.x), Float(v.y), Float(v.z)) * step; low = simd_min(low, p); high = simd_max(high, p) }
        }
    }

    /// Makes the triangles.
    fileprivate nonisolated struct StationBuilder {
        typealias P = SIMD3<Float>
        struct Solid { var a: UInt32, b: UInt32, c: UInt32, levels: UInt8 }
        static let near: UInt8 = 1, middle: UInt8 = 2, far: UInt8 = 4, all: UInt8 = 7

        let step: Float, letters: [Character: StationLetter]
        var vertices: [StationVertex] = [], solid: [Solid] = [], mouths: [StationMouth] = []
        var wells: [UInt32] = [], tails: [UInt32] = [], text: [UInt32] = [], glass: [UInt32] = [], wires: [UInt32] = [], panes: [UInt32] = []
        /// The buildings a landmark may stand for: pieces of their own.
        var inStreet = false
        var apart: Set<UInt64> = [], keyed: [(key: UInt64, solids: Range<Int>)] = []
        /// Where new faces go, and for which levels.
        enum Goal { case solid, well, tail, text, glass, wire, pane }
        var goal = Goal.solid, levels = StationBuilder.all
        /// What new corners get.
        var tone = StationTone.wall, shade: Float = 1, foot: Float?, share: Float = 1

        init(step: Float, letters: [Character: StationLetter]) { (self.step, self.letters) = (step, letters) }

        // MARK: Faces

        static func small(_ v: Float) -> Int16 { Int16(max(-32_767, min(32_767, v.rounded()))) }

        mutating func corner(_ p: P, _ n: P, _ u: Float = 0, _ v: Float? = nil) -> UInt32 {
            func byte(_ x: Float) -> Int8 { Int8(max(-127, min(127, (x * 127).rounded()))) }
            vertices.append(StationVertex(x: Self.small(p.x / step), y: Self.small(p.y / step), z: Self.small(p.z / step), tone: tone.rawValue, shade: UInt8(max(0, min(255, shade * 255))), nx: byte(n.x), ny: byte(n.y), nz: byte(n.z),
                                          share: byte(share), u: Self.small(u), v: Self.small(v ?? (p.z - (foot ?? p.z - 100)) * 32)))
            return UInt32(vertices.count - 1)
        }

        mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
            switch goal {
            case .solid: solid.append(Solid(a: a, b: b, c: c, levels: levels))
            case .well: wells += [a, b, c]
            case .tail: tails += [a, b, c]
            case .text: text += [a, b, c]
            case .glass: glass += [a, b, c]
            case .wire: wires += [a, b, c]
            case .pane: panes += [a, b, c]
            }
        }

        mutating func quad(_ a: P, _ b: P, _ c: P, _ d: P, u: Float = 0) {
            let m = simd_cross(c - a, d - b), l = simd_length(m)
            guard l > 1e-5 else { return }
            let n = m / l, i = corner(a, n, u), j = corner(b, n, u), k = corner(c, n, u), m2 = corner(d, n, u)
            triangle(i, j, k); triangle(i, k, m2)
        }

        mutating func quad(_ a: P, _ b: P, _ c: P, _ d: P, _ na: P, _ nb: P, _ nc: P, _ nd: P) {
            let i = corner(a, na), j = corner(b, nb), k = corner(c, nc), l = corner(d, nd)
            triangle(i, j, k); triangle(i, k, l)
        }

        /// A box round `at` (the middle of its foot): `x` along `turn`, `y` across.
        mutating func box(_ at: P, _ size: P, turn: Float = 0, top: Bool = true, bottom: Bool = false) {
            let u = P(cos(turn), sin(turn), 0) * size.x / 2, w = P(-sin(turn), cos(turn), 0) * size.y / 2, h = P(0, 0, size.z)
            let c = [at - u - w, at + u - w, at + u + w, at - u + w]
            for i in 0..<4 { let j = (i + 1) % 4; quad(c[i], c[j], c[j] + h, c[i] + h) }
            if top { quad(c[0] + h, c[1] + h, c[2] + h, c[3] + h) }
            if bottom { quad(c[3], c[2], c[1], c[0]) }
        }

        /// A round post of six sides, its shade round.
        mutating func post(_ at: P, _ height: Float, radius: Float, sides: Int = 6) {
            var ring: [(UInt32, UInt32)] = []
            for i in 0..<sides { let a = Float(i) / Float(sides) * 2 * .pi, n = P(cos(a), sin(a), 0), p = at + n * radius; ring.append((corner(p, n), corner(p + P(0, 0, height), n))) }
            for i in 0..<sides { let a = ring[i], b = ring[(i + 1) % sides]; triangle(a.0, b.0, b.1); triangle(a.0, b.1, a.1) }
        }

        /// A bar from one point to another.
        mutating func bar(_ a: P, _ b: P, _ thick: Float) {
            let d = simd_normalize(b - a), side = abs(d.z) > 0.95 ? P(1, 0, 0) : simd_normalize(simd_cross(d, P(0, 0, 1))), up = simd_cross(side, d), h = thick / 2
            let c = [side * -h - up * h, side * h - up * h, side * h + up * h, side * -h + up * h]
            for i in 0..<4 { let j = (i + 1) % 4; quad(a + c[i], b + c[i], b + c[j], a + c[j]) }
        }

        // MARK: A station

        mutating func build(_ s: WorldStationPlan) {
            inStreet = s.tracks.isEmpty
            for t in s.tracks { track(t) }
            for b in s.beds { bed(b) }
            (tone, shade, levels) = (.bridge, 1, Self.all)
            for p in s.piers { foot = p.at.z; box(p.at, P(0.9, p.wide, p.height), turn: p.turn, top: false) }
            foot = nil
            for p in s.platforms { platform(p) }
            for b in s.bodies { body(b) }
            for f in s.flights { flight(f) }
            for l in s.lifts { lift(l) }
            for d in s.decks { deck(d) }
            for m in s.masts { mast(m) }
            for t in s.things { thing(t) }
        }

        /// Directions across a line at its corners, long enough for ribbons to keep their width in bends.
        static func across(_ line: [P]) -> [P] {
            line.indices.map { i in
                func side(_ a: Int, _ b: Int) -> SIMD2<Float> { let d = SIMD2(line[b].x - line[a].x, line[b].y - line[a].y), l = simd_length(d); return l > 1e-4 ? SIMD2(-d.y, d.x) / l : .zero }
                let a = i > 0 ? side(i - 1, i) : side(i, i + 1), b = i + 1 < line.count ? side(i, i + 1) : a, m = a + b, l = simd_length(m)
                guard l > 0.3 else { return P(a, 0) }
                let n = m / l
                return P(n / max(0.5, simd_dot(n, b)), 0)
            }
        }

        static func lengths(_ line: [P]) -> [Float] { line.indices.dropFirst().reduce(into: [Float(0)]) { $0.append($0.last! + simd_distance(line[$1], line[$1 - 1])) } }

        /// The bed as a ribbon with sleepers and rails painted on; near by, real rails lie on it.
        mutating func track(_ t: WorldStationPlan.Track) {
            guard t.line.count > 1 else { return }
            let fade: Float = 48, d = Self.lengths(t.line), all = d.last!
            // The pieces that fade out are cut off where they begin to.
            var line = t.line
            func cut(_ at: Float) -> P { guard let i = d.firstIndex(where: { $0 >= at }), i > 0 else { return t.line[0] }; return simd_mix(t.line[i - 1], t.line[i], P(repeating: (at - d[i - 1]) / max(1e-4, d[i] - d[i - 1]))) }
            let from = t.fades.0 ? min(fade, all / 2) : 0, to = t.fades.1 ? max(all - fade, all / 2) : all
            func part(_ a: Float, _ b: Float) -> [P] { [cut(a)] + zip(t.line, d).filter { $0.1 > a + 0.05 && $0.1 < b - 0.05 }.map(\.0) + [b >= all ? t.line.last! : cut(b)] }
            if from > 0 { goal = .tail; ribbon(part(0, from), t, start: 0) { $0 / from }; goal = .solid }
            if to < all { goal = .tail; ribbon(part(to, all), t, start: to) { 1 - $0 / (all - to) }; goal = .solid }
            line = part(from, to)
            guard line.count > 1, to - from > 0.5 else { return }
            levels = Self.all
            ribbon(line, t, start: from) { _ in 1 }
            // rails
            levels = Self.near; tone = .rail; shade = 1; foot = nil
            let w = Self.across(line), half = t.gauge / 2 + 0.036
            for s: Float in [-1, 1] {
                for i in 1..<line.count {
                    let up = P(0, 0, 0.01), a = line[i - 1] + w[i - 1] * half * s + up, b = line[i] + w[i] * half * s + up, x = w[i - 1] * 0.036, y = w[i] * 0.036, h = P(0, 0, 0.15)
                    quad(a - x, b - y, b + y, a + x)
                    if !t.inStreet { quad(a - x - h, b - y - h, b - y, a - x); quad(a + x, b + y, b + y - h, a + x - h) }
                }
            }
            if t.rack {
                for i in 1..<line.count { let up = P(0, 0, 0.03), a = line[i - 1] + up, b = line[i] + up, x = w[i - 1] * 0.05, y = w[i] * 0.05, h = P(0, 0, 0.16); quad(a - x, b - y, b + y, a + x); quad(a - x - h, b - y - h, b - y, a - x); quad(a + x, b + y, b + y - h, a + x - h) }
            }
            for r in t.wires {
                let a = max(from, r.lowerBound), b = min(to, r.upperBound)
                if b - a > 5 { let l = part(a, b); wire(l, Self.across(l)) }
            }
            levels = Self.all
        }

        mutating func ribbon(_ line: [P], _ t: WorldStationPlan.Track, start: Float, _ share: (Float) -> Float) {
            let w = Self.across(line), d = Self.lengths(line), half = t.gauge / 2 + 0.036, top = t.gauge / 2 + (t.gauge > 1.2 ? 1.02 : 0.75), out = top + (t.onBridge ? 0.05 : 0.7), up = P(0, 0, 1)
            shade = 1; foot = nil
            var rows: [[UInt32]] = []
            for i in line.indices {
                let bed = line[i] - P(0, 0, t.inStreet ? 0.015 : 0.16), u = (start + d[i]).truncatingRemainder(dividingBy: 960) * 32, low = P(0, 0, t.inStreet ? 0.3 : t.onBridge ? 0.75 : 0.4)
                self.share = share(d[i])
                tone = t.inStreet ? .street : .track
                let m = [corner(bed - w[i] * top, up, u, -top / half * 512), corner(bed + w[i] * top, up, u, top / half * 512)]
                tone = .bed
                let n = simd_normalize(w[i]), k = [corner(bed - w[i] * top, simd_normalize(up - n * 0.7)), corner(bed - w[i] * out - low, simd_normalize(up - n * 0.7)), corner(bed + w[i] * top, simd_normalize(up + n * 0.7)), corner(bed + w[i] * out - low, simd_normalize(up + n * 0.7))]
                rows.append(m + k)
            }
            for i in 1..<rows.count {
                // (where the count along the track begins anew the pattern would run backwards: 960 m, longer than any station's piece)
                let a = rows[i - 1], b = rows[i]
                func strip(_ x: Int, _ y: Int) { triangle(a[x], b[x], b[y]); triangle(a[x], b[y], a[y]) }
                strip(1, 0); strip(3, 2); strip(4, 5)
            }
            self.share = 1
            if t.onBridge {  // the bridge's own body
                tone = .bridge
                for i in 1..<line.count {
                    let a = line[i - 1] - P(0, 0, 0.35), b = line[i] - P(0, 0, 0.35), x = w[i - 1] * out, y = w[i] * out, h = P(0, 0, 0.9)
                    quad(a - x - h, b - y - h, b - y + h * 0.35, a - x + h * 0.35); quad(a + x + h * 0.35, b + y + h * 0.35, b + y - h, a + x - h); quad(a + x - h, b + y - h, b - y - h, a - x - h)
                }
            }
        }

        /// Ballast from track to track.
        mutating func bed(_ b: WorldStationPlan.Bed) {
            (tone, shade, foot, levels) = (.bed, 1, nil, Self.all)
            let base = UInt32(vertices.count)
            for p in b.points { _ = corner(p, P(0, 0, 1)) }
            for t in stride(from: 0, to: b.corners.count, by: 3) { triangle(base + UInt32(b.corners[t]), base + UInt32(b.corners[t + 1]), base + UInt32(b.corners[t + 2])) }
        }

        /// Contact wire and its carrier, drawn at least a hair wide.
        mutating func wire(_ line: [P], _ w: [P]) {
            goal = .wire; tone = .wire
            defer { goal = .solid }
            for h: Float in [5.5, 6.8] {
                for i in 1..<line.count {
                    let a = line[i - 1] + P(0, 0, h), b = line[i] + P(0, 0, h), d = simd_normalize(b - a)
                    // (the normal is the wire's direction, `v` its side: the shader makes it as wide as it must be)
                    let c = [corner(a, d, 0, -1), corner(b, d, 0, -1), corner(b, d, 0, 1), corner(a, d, 0, 1)]
                    triangle(c[0], c[1], c[2]); triangle(c[0], c[2], c[3])
                }
            }
        }

        mutating func platform(_ p: WorldStationPlan.Platform) {
            let points = p.rings.flatMap(\.self), deep = p.over + 0.9
            (tone, shade, foot, levels) = (.platform, 1, nil, Self.all)
            let base = UInt32(vertices.count)
            for q in points { _ = corner(q, P(0, 0, 1)) }
            for t in stride(from: 0, to: p.corners.count, by: 3) { triangle(base + UInt32(p.corners[t]), base + UInt32(p.corners[t + 1]), base + UInt32(p.corners[t + 2])) }
            var at = 0
            for (r, ring) in p.rings.enumerated() {
                let n = ring.count, turn = inside(ring) * (r == 0 ? 1 : -1)
                let out: [P] = (0..<n).map { (i: Int) -> P in
                    let d = ring[(i + 1) % n] - ring[i], w = P(d.y, -d.x, 0)
                    return w * (turn / max(1e-4, simd_length(w)))
                }
                func round(_ i: Int, _ other: Int) -> P { simd_dot(out[i], out[other]) > 0.7 ? simd_normalize(out[i] + out[other]) : out[i] }
                for i in 0..<n {
                    let a = ring[i], b = ring[(i + 1) % n], beside = p.kerbs.indices.contains(at + i) && p.kerbs[at + i], h = P(0, 0, beside ? min(deep, p.deep) : p.deep), x = round(i, (i + n - 1) % n), y = round(i, (i + 1) % n), up = P(0, 0, 1)
                    (tone, foot, shade) = (.side, nil, 1)
                    let c0 = a + x * 0.04, d0 = b + y * 0.04, c = c0 - up * 0.04, d = d0 - up * 0.04
                    levels = Self.near
                    quad(c, d, b, a, x, y, up, up)
                    if beside {
                        let lip = P(0, 0, 0.16), e = a - x * 0.12, f = b - y * 0.12
                        quad(c0 - lip, d0 - lip, d, c, x, y, y, x)
                        shade = 0.75
                        quad(e - lip, f - lip, d0 - lip, c0 - lip); quad(e - h, f - h, f - lip, e - lip, x, y, y, x)
                        shade = 1
                    } else { quad(c0 - h, d0 - h, d, c, x, y, y, x) }
                    levels = Self.middle | Self.far
                    quad(a - h, b - h, b, a, x, y, y, x)
                }
                at += n
            }
            line(p)
            levels = Self.all
        }

        private func inside(_ ring: [P]) -> Float {
            var sum: Float = 0
            for i in ring.indices { let a = ring[i], b = ring[(i + 1) % ring.count]; sum += a.x * b.y - b.x * a.y }
            return sum >= 0 ? 1 : -1
        }

        /// The safety line: a ribbon along the edges with a track, the line painted on it. It bends with them.
        private mutating func line(_ p: WorldStationPlan.Platform) {
            guard let ring = p.rings.first, ring.count > 2 else { return }
            let n = ring.count, turn = inside(ring), wide: Float = 1.15, broad = inStreet ? 0.55 : wide
            func inward(_ i: Int) -> P { let a = ring[i], b = ring[(i + 1) % n], d = SIMD2(b.x - a.x, b.y - a.y), l = max(1e-4, simd_length(d)); return P(-d.y / l, d.x / l, 0) * turn }
            (tone, levels, shade, foot) = (.kerb, Self.near, 1, nil)
            for i in 0..<n where p.kerbs[i] {
                let here = inward(i), j = (i + 1) % n
                func joint(_ k: Int, _ other: Int) -> P {
                    guard p.kerbs[other] else { return here }
                    let m = here + inward(other), l = simd_length(m)
                    return l < 0.5 ? here : m / l / max(0.6, simd_dot(m / l, here))
                }
                let a = ring[i] + P(0, 0, 0.012), b = ring[j] + P(0, 0, 0.012), x = joint(i, (i + n - 1) % n) * broad, y = joint(j, j) * broad, up = P(0, 0, 1)
                let c = [corner(a, up, 0, 0), corner(b, up, 0, 0), corner(b + y, up, 0, wide * 512), corner(a + x, up, 0, wide * 512)]
                triangle(c[0], c[1], c[2]); triangle(c[0], c[2], c[3])
            }
        }

        mutating func body(_ b: WorldStationPlan.Body) {
            let first = solid.count
            defer { if apart.contains(b.key) { keyed.append((b.key, first..<solid.count)) } }
            let house = b.kind == .house, ground = b.points.reduce(Float.infinity) { min($0, $1.z) }
            let isSheet = b.kind == .glass || b.kind == .roof || b.kind == .skylight, shades = b.kind == .glass || b.kind == .roof
            // (of a sheet: the platform its shadow falls on)
            foot = house ? ground : isSheet ? (b.columns.isEmpty ? ground : b.columns.map(\.z).sorted()[b.columns.count / 2]) : nil
            shade = 1
            // (a landmark may stand for it: then it is a piece that goes)
            if isSheet, !apart.contains(b.key) { goal = .pane }
            let round = Self.round(b)
            for i in stride(from: 0, to: b.corners.count, by: 3) {
                let t = (b.points[Int(b.corners[i])], b.points[Int(b.corners[i + 1])], b.points[Int(b.corners[i + 2])]), m = simd_cross(t.1 - t.0, t.2 - t.0), l = simd_length(m)
                guard l > 1e-5 else { continue }
                let n = m / l
                // (the edge of a roof is no wall)
                tone = isSheet ? .pane : abs(n.z) > 0.3 ? .roof : b.kind == .hall && max(t.0.z, t.1.z, t.2.z) - min(t.0.z, t.1.z, t.2.z) < 2.5 ? .bridge : .wall
                // (what is smaller than a pixel from afar is left out there)
                levels = l < 0.5 ? Self.near : l < 5 ? Self.near | Self.middle : Self.all
                // (0 metres over the platform: it throws no shadow)
                let v: Float? = isSheet && !shades ? 0 : nil
                triangle(corner(t.0, round[i], 0, v), corner(t.1, round[i + 1], 0, v), corner(t.2, round[i + 2], 0, v))
            }
            goal = .solid
            tone = .post; foot = nil
            for c in b.columns {
                let at = P(c.x, c.y, c.z)
                levels = Self.near; post(at, c.w, radius: 0.14, sides: 10)
                levels = Self.middle; post(at, c.w, radius: 0.15, sides: 4)
            }
            levels = Self.all
        }

        static func round(_ b: WorldStationPlan.Body) -> [P] {
            let faces: [P] = stride(from: 0, to: b.corners.count, by: 3).map { (i: Int) -> P in
                let o = b.points[Int(b.corners[i])], x = b.points[Int(b.corners[i + 1])], y = b.points[Int(b.corners[i + 2])]
                return simd_cross(x - o, y - o)
            }
            var from = [Int32](repeating: 0, count: b.points.count + 1), at = [Int32](repeating: 0, count: b.corners.count)
            for c in b.corners { from[Int(c) + 1] += 1 }
            for i in b.points.indices { from[i + 1] += from[i] }
            var next = from
            for (i, c) in b.corners.enumerated() { at[Int(next[Int(c)])] = Int32(i / 3); next[Int(c)] += 1 }
            return b.corners.enumerated().map { (i: Int, c: Int32) -> P in
                let own = faces[i / 3], l = simd_length(own)
                guard l > 1e-5 else { return P(0, 0, 1) }
                var sum = P()
                for k in from[Int(c)]..<from[Int(c) + 1] { let f = faces[Int(at[Int(k)])]; if simd_dot(f, own) > 0.92 * l * simd_length(f) { sum += f } }
                return simd_normalize(sum)
            }
        }

        mutating func flight(_ f: WorldStationPlan.Flight) {
            guard f.line.count > 1, let top = f.line.first, let low = f.line.last else { return }
            if f.isWell { well(f, top, low); return }
            // In the open: a solid flight on its strings.
            let w = Self.across(f.line), d = Self.lengths(f.line)
            (tone, shade, foot) = (.step, 1, nil)
            for i in 1..<f.line.count {
                let a = f.line[i - 1], b = f.line[i], x = w[i - 1] * f.width / 2, y = w[i] * f.width / 2, h = P(0, 0, 0.45)
                levels = f.kind == .ramp ? Self.all : Self.middle | Self.far
                quad(a - x, b - y, b + y, a + x)
                levels = Self.all; tone = .side
                quad(a - x - h, b - y - h, b - y, a - x); quad(a + x, b + y, b + y - h, a + x - h); quad(a + x - h, b + y - h, b - y - h, a - x - h)
                tone = .step
                if f.kind != .ramp {
                    levels = Self.near
                    let n = max(1, Int((Float(f.steps) * (d[i] - d[i - 1]) / max(d.last!, 0.1)).rounded()))
                    steps(a, b, x, y, min(n, 120))
                }
                levels = Self.near | Self.middle
                rails(a, b, x, y)
            }
            levels = Self.all
        }

        /// Treads and risers from `a` down to `b`.
        private mutating func steps(_ a: P, _ b: P, _ x: P, _ y: P, _ n: Int, well: Float = 0) {
            for k in 0..<n {
                let s = Float(k) / Float(n), e = Float(k + 1) / Float(n), p = simd_mix(a, b, P(repeating: s)), q = simd_mix(a, b, P(repeating: e)), m = simd_mix(x, y, P(repeating: s)), o = simd_mix(x, y, P(repeating: e)), flat = P(q.x, q.y, p.z)
                quad(p - m, flat - o, flat + o, p + m, u: well); quad(flat - o, q - o, q + o, flat + o, u: well)
            }
        }

        /// Handrails on posts on both sides.
        private mutating func rails(_ a: P, _ b: P, _ x: P, _ y: P) {
            let old = (tone, levels); tone = .post
            let up = P(0, 0, 1), n = max(1, Int(simd_distance(a, b) / 2.4))
            for s: Float in [-1, 1] {
                bar(a + x * s + up, b + y * s + up, 0.05)
                levels = Self.near
                for k in 0...n { let t = Float(k) / Float(n), p = simd_mix(a + x * s, b + y * s, P(repeating: t)); bar(p, p + up, 0.04) }
                levels = old.1
            }
            (tone, levels) = old
        }

        /// A flight under the ground: steps between walls in a shaft, a parapet round its mouth.
        private mutating func well(_ f: WorldStationPlan.Flight, _ top: P, _ low: P) {
            let id = Float(mouths.count), along = SIMD2(low.x - top.x, low.y - top.y), run = simd_length(along)
            guard run > 1.5, mouths.count < 4000 else { return }
            // (one with a turn is looked into along its first piece)
            let next = f.line.count > 2 ? f.line[1] : low, first = SIMD2(next.x - top.x, next.y - top.y), straight = f.line.count == 2 || simd_dot(simd_normalize(first), along / run) > 0.985
            let end = straight ? low : next, d2 = SIMD2(end.x - top.x, end.y - top.y), l = simd_length(d2)
            guard l > 1.2 else { return }
            let u = d2 / l, w = P(-u.y, u.x, 0) * f.width / 2, d = P(u, 0), fall = top.z - end.z
            // As far as one's head fits under the edge at its end: 2.6 m below the ground.
            let open = min(l, max(l * 0.62, l * min(1, 3.0 / max(fall, 0.5)))), mid = SIMD2(top.x, top.y) + u * open / 2
            mouths.append(StationMouth(middle: mid, along: u, half: SIMD2(open / 2, f.width / 2), height: top.z))
            (goal, shade, foot) = (.well, 1, nil)
            let bottom = P(end.x, end.y, end.z), floor = bottom + d * 3
            tone = .step
            if f.kind == .ramp { quad(top - w, bottom - w, bottom + w, top + w, u: id) } else { steps(top, bottom, w, w, min(60, max(2, Int(Float(f.steps) * l / run)))  , well: id) }
            tone = .platform; shade = 0.6
            quad(bottom - w, floor - w, floor + w, bottom + w, u: id)
            tone = .well; shade = 0.85
            let edge = top + d * open, h = P(0, 0, 1)
            for s: Float in [-1, 1] {
                let a = top + w * s, foot0 = bottom + w * s, back = P(floor.x, floor.y, end.z) + w * s, over = P(floor.x, floor.y, top.z - 0.4) + w * s
                quad(a - h * 0.02, foot0, P(foot0.x, foot0.y, top.z), a, u: id); quad(foot0, back, over, P(foot0.x, foot0.y, top.z), u: id)
            }
            // the far wall over the passage, and the dark of the passage below it
            let lip = P(edge.x, edge.y, top.z)
            quad(lip - w - h * 0.5, lip + w - h * 0.5, lip + w, lip - w, u: id)
            shade = 0.35
            quad(floor - w, floor + w, P(floor.x, floor.y, top.z) + w, P(floor.x, floor.y, top.z) - w, u: id)
            // the parapet, on three sides
            (goal, tone, shade, levels) = (.solid, .side, 1, Self.near | Self.middle)
            let a = top - w, b = top + w, c = lip + w, e = lip - w, angle = atan2(u.y, u.x), tall: Float = 1.05, thick: Float = 0.14, out = w / max(0.1, simd_length(w)) * thick / 2
            box((a + e) / 2 - out, P(open, thick, tall), turn: angle); box((b + c) / 2 + out, P(open, thick, tall), turn: angle); box((c + e) / 2 + d * thick / 2, P(thick, f.width + thick * 2, tall), turn: angle)
            levels = Self.all
        }

        mutating func lift(_ l: WorldStationPlan.Lift) {
            let high = l.up > 0 ? l.up + 2.7 : 2.9, w: Float = 2.0, u = P(cos(l.turn), sin(l.turn), 0), v = P(-u.y, u.x, 0)
            (tone, shade, foot, levels) = (.post, 1, nil, Self.near | Self.middle)
            for s: Float in [-1, 1] { for t: Float in [-1, 1] { box(l.at + u * s * w / 2 + v * t * w / 2, P(0.12, 0.12, high), turn: l.turn) } }
            levels = Self.all; tone = .roof
            box(l.at + P(0, 0, high), P(w + 0.3, w + 0.3, 0.18), turn: l.turn, bottom: true)
            levels = Self.near | Self.middle; tone = .machine
            box(l.at + P(0, 0, 0), P(w - 0.3, w - 0.3, 0.12), turn: l.turn)
            (goal, tone) = (.glass, .glass)
            box(l.at + P(0, 0, 0.05), P(w, w, high - 0.05), turn: l.turn, top: false)
            goal = .solid; levels = Self.all
        }

        mutating func deck(_ d: WorldStationPlan.Deck) {
            guard d.line.count > 1 else { return }
            let w = Self.across(d.line), h = P(0, 0, 0.5)
            (shade, foot) = (1, nil)
            for i in 1..<d.line.count {
                let a = d.line[i - 1], b = d.line[i], x = w[i - 1] * d.width / 2, y = w[i] * d.width / 2
                (tone, levels) = (.platform, Self.all)
                quad(a - x, b - y, b + y, a + x)
                tone = .bridge
                quad(a - x - h, b - y - h, b - y, a - x); quad(a + x, b + y, b + y - h, a + x - h); quad(a + x - h, b + y - h, b - y - h, a - x - h)
                levels = Self.near | Self.middle
                rails(a, b, x, y)
            }
            levels = Self.all
        }

        mutating func mast(_ m: WorldStationPlan.Mast) {
            (tone, shade, foot, levels) = (.post, 1, nil, Self.near)
            let u = P(cos(m.turn), sin(m.turn), 0)
            box(m.at, P(0.2, 0.2, m.height + 0.5), turn: m.turn)
            if m.reach > 5 {  // a portal: a flat beam to its other foot
                for z in [m.height - 0.1, m.height + 0.45] { bar(m.at + P(0, 0, z), m.at + u * m.reach + P(0, 0, z), 0.1) }
                let n = max(2, Int(m.reach / 1.6))
                for i in 0..<n { let a = Float(i) / Float(n), b = Float(i + 1) / Float(n), low = m.height - 0.1, high = m.height + 0.45; bar(m.at + u * m.reach * a + P(0, 0, i % 2 == 0 ? low : high), m.at + u * m.reach * b + P(0, 0, i % 2 == 0 ? high : low), 0.05) }
            } else if m.reach > 0 {
                bar(m.at + P(0, 0, 7.0), m.at + u * m.reach + P(0, 0, 6.8), 0.06); bar(m.at + P(0, 0, 5.6), m.at + u * m.reach + P(0, 0, 6.8), 0.06); bar(m.at + P(0, 0, 5.75), m.at + u * m.reach + P(0, 0, 5.55), 0.04)
            }
            levels = Self.all
        }

        mutating func thing(_ t: WorldStationPlan.Thing) {
            let u = P(cos(t.turn), sin(t.turn), 0), v = P(-u.y, u.x, 0), up = P(0, 0, 1)
            (shade, foot, levels, tone) = (1, nil, Self.near, .post)
            defer { levels = Self.all }
            /// A plate standing across `u`, words on both sides.
            func plate(_ at: P, _ wide: Float, _ tall: Float, _ words: String, letters h: Float) {
                tone = .sign
                box(at, P(0.1, wide, tall), turn: t.turn, bottom: true)
                for s: Float in [-1, 1] { write(words, at + u * s * 0.056 + up * (tall / 2), v * s, h) }
            }
            switch t.kind {
            case .number:
                post(t.at, 3.1, radius: 0.045); plate(t.at + up * 2.5, 0.75, 0.75, t.text, letters: t.text.count > 2 ? 0.3 : 0.46)
            case .stop:
                post(t.at, 2.75, radius: 0.035); tone = .sign; box(t.at + up * 2.2, P(0.5, 0.05, 0.5), turn: t.turn, bottom: true)
                for s: Float in [-1, 1] where !t.text.isEmpty { write(t.text, t.at + v * s * 0.03 + up * 2.45, u * -s, t.text.count > 1 ? 0.22 : 0.32) }
            case .sector:
                post(t.at, 3.0, radius: 0.04); plate(t.at + up * 2.55, t.text.count > 1 ? 0.8 : 0.5, 0.5, t.text.replacingOccurrences(of: "|", with: " "), letters: 0.32)
            case .name:
                let wide = max(2.0, width(t.text, 0.3) + 0.5)
                for s: Float in [-1, 1] { post(t.at + v * s * (wide / 2 - 0.15), 2.95, radius: 0.045); tone = .post }
                plate(t.at + up * 2.35, wide, 0.6, t.text, letters: 0.3)
            case .clock:
                post(t.at, 3.0, radius: 0.045); tone = .face
                disc(t.at + up * 3.35, u, 0.36)
            case .machine: tone = .machine; box(t.at, P(0.55, 0.9, 1.95), turn: t.turn)
            case .bench:
                tone = .wood; box(t.at + up * 0.42, P(0.42, 1.9, 0.06), turn: t.turn, bottom: true); box(t.at - u * 0.2 + up * 0.55, P(0.05, 1.9, 0.35), turn: t.turn, bottom: true)
                tone = .post; for s: Float in [-1, 1] { box(t.at + v * s * 0.7, P(0.36, 0.06, 0.42), turn: t.turn) }
            case .shelter:
                let l = max(2, t.size), d: Float = 1.6
                for a: Float in [-1, 1] { for b: Float in [-1, 1] { box(t.at + v * a * (l / 2 - 0.05) + u * b * (d / 2 - 0.05), P(0.08, 0.08, 2.35), turn: t.turn) } }
                tone = .roof; levels = Self.near | Self.middle; box(t.at + up * 2.35, P(d + 0.4, l + 0.3, 0.12), turn: t.turn, bottom: true)
                (goal, tone) = (.glass, .glass)
                quad(t.at - u * d / 2 - v * l / 2, t.at - u * d / 2 + v * l / 2, t.at - u * d / 2 + v * l / 2 + up * 2.3, t.at - u * d / 2 - v * l / 2 + up * 2.3)
                for s: Float in [-1, 1] { quad(t.at - u * d / 2 + v * s * l / 2, t.at + u * d / 2 + v * s * l / 2, t.at + u * d / 2 + v * s * l / 2 + up * 2.3, t.at - u * d / 2 + v * s * l / 2 + up * 2.3) }
                goal = .solid
            case .buffer:
                tone = .side; box(t.at - up * 0.1, P(0.9, 0.5, 0.75), turn: t.turn); tone = .machine; box(t.at + up * 0.65, P(0.25, 2.4, 0.35), turn: t.turn, bottom: true)
            }
        }

        /// The clock: a white face to both sides, its marks and hands at eight past ten.
        private mutating func disc(_ at: P, _ n: P, _ r: Float) {
            let side = simd_cross(P(0, 0, 1), n), k = 20
            for s: Float in [-1, 1] {
                tone = .face
                let m = at + n * s * 0.07, c = corner(m, n * s), ring = (0..<k).map { i -> UInt32 in let a = Float(i) / Float(k) * 2 * .pi; return corner(m + (side * cos(a) + P(0, 0, sin(a))) * r, n * s) }
                for i in 0..<k { triangle(c, ring[i], ring[(i + 1) % k]) }
                tone = .ink
                func hand(_ degrees: Float, _ from: Float, _ to: Float, _ w: Float) {
                    let a = degrees * .pi / 180, d = side * -s * sin(a) + P(0, 0, cos(a)), e = simd_cross(d, n) * w / 2, o = at + n * s * 0.078
                    quad(o + d * from - e, o + d * to - e, o + d * to + e, o + d * from + e)
                }
                for i in 0..<12 { hand(Float(i) * 30, r * 0.8, r * 0.95, 0.035) }
                hand(304, -0.05, r * 0.6, 0.05); hand(48, -0.05, r * 0.88, 0.04)
            }
            tone = .post
            for i in 0..<k { let a = Float(i) / Float(k) * 2 * .pi, b = Float(i + 1) / Float(k) * 2 * .pi, p = (side * cos(a) + P(0, 0, sin(a))) * r, q = (side * cos(b) + P(0, 0, sin(b))) * r; quad(at + p - n * 0.07, at + q - n * 0.07, at + q + n * 0.07, at + p + n * 0.07) }
        }

        // MARK: Letters

        private func width(_ s: String, _ h: Float) -> Float { s.reduce(0) { $0 + (letters[$1]?.advance ?? 0.3) } * h }

        /// Words round `at`, along `right`, `h` metres high.
        private mutating func write(_ s: String, _ at: P, _ right: P, _ h: Float) {
            let old = (goal, tone); (goal, tone) = (.text, .face)
            defer { (goal, tone) = old }
            var x = -width(s, h) / 2
            let n = simd_cross(right, P(0, 0, 1))
            for c in s {
                guard let l = letters[c] else { x += 0.3 * h; continue }
                // (the letter's cell is 1.5 of its height each way, its foot at a quarter)
                let a = at + right * (x - 0.25 * h) - P(0, 0, h * 0.62), w = right * (l.u1 - l.u0) / max(1e-6, l.v1 - l.v0) * h * 1.5, t = P(0, 0, h * 1.5)
                let k = [corner(a, n, l.u0 * 32_000, l.v1 * 32_000), corner(a + w, n, l.u1 * 32_000, l.v1 * 32_000), corner(a + w + t, n, l.u1 * 32_000, l.v0 * 32_000), corner(a + t, n, l.u0 * 32_000, l.v0 * 32_000)]
                triangle(k[0], k[1], k[2]); triangle(k[0], k[2], k[3])
                x += l.advance * h
            }
        }

        // MARK: Pieces

        /// The solid triangles of each piece.
        func cells() -> [[Int32]] {
            guard !solid.isEmpty else { return [] }
            let size = WorldStationMesh.piece / step
            var low = SIMD2<Float>(repeating: .infinity), high = -low
            func middle(_ s: Solid) -> SIMD2<Float> { let a = vertices[Int(s.a)], b = vertices[Int(s.b)], c = vertices[Int(s.c)]; return SIMD2(Float(a.x) + Float(b.x) + Float(c.x), Float(a.y) + Float(b.y) + Float(c.y)) / 3 }
            for s in solid { let m = middle(s); low = simd_min(low, m); high = simd_max(high, m) }
            // Along the longer side only: a station is long, not deep.
            let isWide = high.x - low.x >= high.y - low.y, from = isWide ? low.x : low.y, all = max(1, (isWide ? high.x - low.x : high.y - low.y)), n = max(1, min(10, Int((all / size).rounded())))
            var out = [[Int32]](repeating: [], count: n)
            var next = 0
            for (i, s) in solid.enumerated() {
                while next < keyed.count, keyed[next].solids.upperBound <= i { next += 1 }
                if next < keyed.count, keyed[next].solids.contains(i) { continue }
                let m = middle(s)
                out[min(n - 1, Int(((isWide ? m.x : m.y) - from) / all * Float(n)))].append(Int32(i))
            }
            return out + keyed.map { $0.solids.map(Int32.init) }
        }
    }
}

nonisolated extension OldDecode.LandSheet {
    /// How far a tile is from the one above it, metres: at the worst twentieth of its points, at most, and at most along its edges.
    struct Steps: Sendable { var usual: Float = 0, most: Float = 0, edge: Float = 0 }

    /// Writes the vertices for the graphics chip and measures.
    func write(to out: UnsafeMutablePointer<OldDecode.LandVertex>, above: OldDecode.LandSheet?) -> Steps {
        guard let above else {
            blob.read(2, as: OldDecode.LandMesh.Point.self) { p in for i in 0..<points { let q = p[i]; out[i] = OldDecode.LandVertex(x: q.x, y: q.y, h: q.h, lean: q.lean, step: 0, leanAbove: q.lean) } }
            return Steps()
        }
        return above.blob.read(2, as: OldDecode.LandMesh.Point.self) { over in
            if above.short { return above.blob.read(3, as: UInt16.self) { write(out, above, over.baseAddress!, $0.baseAddress, nil) } }
            return above.blob.read(3, as: UInt32.self) { write(out, above, over.baseAddress!, nil, $0.baseAddress) }
        }
    }

    private func write(_ out: UnsafeMutablePointer<OldDecode.LandVertex>, _ above: OldDecode.LandSheet, _ over: UnsafePointer<OldDecode.LandMesh.Point>, _ small: UnsafePointer<UInt16>?, _ big: UnsafePointer<UInt32>?) -> Steps {
        var steps = Steps(), all: [Float] = []
        all.reserveCapacity(points / 4 + 1)
        // (from this tile's numbers to the other's 0…1)
        let ax = rect.width / 32767 / above.rect.width, bx = (rect.west - above.rect.west) / above.rect.width, ay = rect.height / 32767 / above.rect.height, by = (rect.north - above.rect.north) / above.rect.height
        let toMetres = range / 65535
        blob.read(2, as: OldDecode.LandMesh.Point.self) { all16 in
            guard let p = all16.baseAddress else { return }
            var i = 0
            while i < points {
                let q = p[i], x = q.x & 0x7fff
                var v = OldDecode.LandVertex(x: q.x, y: q.y, h: q.h, lean: q.lean, step: 0, leanAbove: q.lean)
                if let s = above.find(bx + Double(x) * ax, by + Double(q.y) * ay, over, small, big) {
                    let step = s.height - (low + Float(q.h) * toMetres), away = step < 0 ? -step : step
                    v.step = Float16(step)
                    v.leanAbove = SIMD2(Int8((s.lean.x * 127).rounded()), Int8((s.lean.y * 127).rounded()))
                    if away > steps.most { steps.most = away }
                    if x == 0 || x == 32767 || q.y == 0 || q.y == 32767, away > steps.edge { steps.edge = away }
                    if i & 3 == 0 { all.append(away) }
                }
                out[i] = v
                i += 1
            }
        }
        all.sort()
        steps.usual = all.isEmpty ? 0 : all[all.count * 19 / 20]
        return steps
    }
}

nonisolated extension OldDecode.GroundStyle.Rule {
    func value(_ s: OldDecode.GroundStyle.Scene) -> OldDecode.MapValue {
        switch self {
        case let .value(v): return v
        case let .get(k): return s.layer.value(s.feature, k)
        case let .has(k): return .flag(s.layer.value(s.feature, k) != .none)
        case .type: return .text(s.feature.kind == .line ? "LineString" : s.feature.kind == .point ? "Point" : "Polygon")
        case .zoom: return .number(s.zoom)
        case let .match(v, table, otherwise): return (table[v.value(s)] ?? otherwise).value(s)
        case let .choice(list, otherwise):
            for (test, v) in list where test.value(s).isTrue { return v.value(s) }
            return otherwise.value(s)
        case let .steps(x, list):
            let at = x.value(s).number ?? 0
            return (list.last { $0.0 <= at } ?? list.first)?.1.value(s) ?? .none
        case let .curve(x, base, list):
            guard let first = list.first, let last = list.last else { return .none }
            let at = x.value(s).number ?? 0
            if at <= first.0 { return first.1.value(s) }
            if at >= last.0 { return last.1.value(s) }
            let i = list.lastIndex { $0.0 <= at } ?? 0, (a, b) = (list[i], list[i + 1]), wide = b.0 - a.0
            let t = base == 1 ? (at - a.0) / wide : (pow(base, at - a.0) - 1) / (pow(base, wide) - 1)
            switch (a.1.value(s), b.1.value(s)) {
            case let (.number(p), .number(q)): return .number(p + (q - p) * t)
            case let (.colour(p), .colour(q)): return .colour(p + (q - p) * Float(t))
            case let (p, _): return p
            }
        case let .bent(x, c, list):
            guard let at = x.value(s).number, let k = list.lastIndex(where: { $0.0 <= at }), k + 1 < list.count else { return OldDecode.GroundStyle.Rule.curve(x, 1, list).value(s) }
            let a = list[k], b = list[k + 1], t = Self.bend((at - a.0) / (b.0 - a.0), c)
            guard let p = a.1.value(s).number, let q = b.1.value(s).number else { return a.1.value(s) }
            return .number(p + (q - p) * t)
        case let .join(l): return .text(l.map { if case let .text(t) = OldDecode.GroundStyle.Rule.toText($0).value(s) { t } else { "" } }.joined())
        case let .length(r): if case let .text(t) = r.value(s) { return .number(Double(t.count)) } else { return .number(0) }
        case let .all(l): return .flag(l.allSatisfy { $0.value(s).isTrue })
        case let .any(l): return .flag(l.contains { $0.value(s).isTrue })
        case let .not(r): return .flag(!r.value(s).isTrue)
        case let .equal(a, b): return .flag(a.value(s) == b.value(s))
        case let .greater(a, b): if let p = a.value(s).number, let q = b.value(s).number { return .flag(p > q) } else { return .flag(false) }
        case let .rest(a, b):
            guard let p = a.value(s).number, let q = b.value(s).number, q != 0 else { return .none }
            return .number(p.truncatingRemainder(dividingBy: q))
        case let .toNumber(r):
            switch r.value(s) {
            case let .number(n): return .number(n)
            case let .text(t): return Double(t).map { .number($0) } ?? .none
            case let .flag(f): return .number(f ? 1 : 0)
            default: return .number(0)
            }
        case let .toText(r):
            switch r.value(s) {
            case let .number(n): return .text(n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n))
            case let .text(t): return .text(t)
            case let .flag(f): return .text(f ? "true" : "false")
            default: return .text("")
            }
        case let .kind(r):
            switch r.value(s) {
            case .number: return .text("number")
            case .text: return .text("string")
            case .flag: return .text("boolean")
            case .colour: return .text("color")
            case .list: return .text("array")
            case .none: return .text("null")
            }
        }
    }

    private static func bend(_ x: Double, _ c: SIMD4<Double>) -> Double {
        func on(_ t: Double, _ a: Double, _ b: Double) -> Double { 3 * a * t * (1 - t) * (1 - t) + 3 * b * t * t * (1 - t) + t * t * t }
        var low = 0.0, high = 1.0
        for _ in 0..<24 { let m = (low + high) / 2; if on(m, c.x, c.z) < x { low = m } else { high = m } }
        return on((low + high) / 2, c.y, c.w)
    }
}

private nonisolated extension Data {
    /// A part of it, counted from its own start.
    func oldSub(_ at: Int, _ n: Int) -> Data { self[index(startIndex, offsetBy: at)..<index(startIndex, offsetBy: at + n)] }
}
