import Foundation

/// The triangles of one compressed mesh of swisstopo's buildings: where its corners are and which building each is of.
///
/// A decoder of just what those tiles use of Google's Draco format (the bitstream 2.2: triangle meshes, the "edgebreaker"
/// way of writing them down, whole numbers and quantised positions), after the format's description and Google's own
/// decoder (Apache 2.0), which it was compared with bit by bit (docs/map-3d.md). Normals are skipped: the buildings are
/// lit by the way their faces look.
///
/// What it reads comes from the network and from the disk, so nothing is taken for granted: a damaged mesh throws, and
/// can neither read nor write outside its own memory (`DracoMemory`).
nonisolated struct DracoMesh {
    enum Failure: Error { case notDraco, unsupported(String), damaged }
    static let maxCorners = 10_000_000

    /// x, y, z of each point.
    var positions: [Float]
    /// Three points a triangle.
    var corners: [Int32]
    /// The number of the building at each of `corners`; empty when the mesh has none.
    var batches: [Int32]
    #if DEBUG
        /// Total `Step.s` vertex-fan walk steps taken while decoding connectivity (for time-free budget tests).
        var splitWalkSteps = 0
    #endif

    /// - Parameters:
    ///   - position: the number the glTF gives the positions
    ///   - batch: the one it gives the buildings' numbers
    init(_ data: UnsafeRawBufferPointer, position: Int, batch: Int?) throws {
        let decoder = DracoDecoder(DracoBytes(data), position: position, batch: batch)
        try decoder.run()
        guard decoder.memory.isSound, !decoder.positions.isEmpty else { throw Failure.damaged }
        (positions, corners, batches) = (decoder.positions, decoder.corners, decoder.batches)
        #if DEBUG
            splitWalkSteps = decoder.splitWalkSteps
        #endif
    }

    #if DEBUG
        /// Debug/test entry point: when `isolateAllocations` is true, every scratch buffer gets its own exact-sized heap block for ASan.
        init(_ data: UnsafeRawBufferPointer, position: Int, batch: Int?, isolateAllocations: Bool) throws {
            let decoder = DracoDecoder(
                DracoBytes(data),
                position: position,
                batch: batch,
                isolateAllocations: isolateAllocations
            )
            try decoder.run()
            guard decoder.memory.isSound, !decoder.positions.isEmpty else { throw Failure.damaged }
            (positions, corners, batches) = (decoder.positions, decoder.corners, decoder.batches)
            splitWalkSteps = decoder.splitWalkSteps
        }
    #endif
}

// MARK: Memory

/// Bump-allocated scratch memory for one decoding: frees everything in bulk on `deinit`.
private nonisolated final class DracoMemory {
    private var slabs: [(ptr: UnsafeMutableRawPointer, size: Int)] = []
    private var cur: UnsafeMutableRawPointer?
    private var curUsed = 0, curCap = 0
    private var totalUsed = 0
    #if DEBUG
        private let isolate: Bool
    #endif
    let bad = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
    var isSound: Bool { !bad.pointee }

    #if DEBUG
        init(isolate: Bool = false) {
            self.isolate = isolate
            bad.initialize(to: false)
        }
    #else
        init(isolate: Bool = false) {
            bad.initialize(to: false)
        }
    #endif
    deinit {
        for s in slabs { s.ptr.deallocate() }
        bad.deallocate()
    }

    /// Counts what is held in arrays of their own beside this; less than nothing gives back what was counted before it was known how much comes.
    func count(_ bytes: Int) throws {
        totalUsed += bytes
        guard totalUsed <= 400_000_000 else { throw DracoMesh.Failure.damaged }
    }

    private func allocBytes(_ bytes: Int) throws -> UnsafeMutableRawPointer {
        let aligned = (max(1, bytes) + 15) & ~15
        totalUsed += aligned
        // (no tile has a mesh of more than a few megabytes: a damaged number must not ask for gigabytes)
        guard totalUsed <= 400_000_000 else { throw DracoMesh.Failure.damaged }
        if let c = cur, curUsed + aligned <= curCap {
            let p = c + curUsed
            curUsed += aligned
            return p
        }
        let slabSize = max(aligned, max(262_144, min(curCap * 2, 4_194_304)))
        let raw = UnsafeMutableRawPointer.allocate(byteCount: slabSize, alignment: 16)
        slabs.append((raw, slabSize))
        cur = raw
        curCap = slabSize
        curUsed = aligned
        return raw
    }

    func raw<T: BitwiseCopyable>(_ count: Int, as _: T.Type = T.self) throws -> UnsafeMutablePointer<T> {
        guard count >= 0, count <= 100_000_000 else { throw DracoMesh.Failure.damaged }
        let bytes = count * MemoryLayout<T>.stride
        #if DEBUG
            if isolate {
                let exact = max(1, bytes)
                totalUsed += exact
                guard totalUsed <= 400_000_000 else { throw DracoMesh.Failure.damaged }
                let raw = UnsafeMutableRawPointer.allocate(byteCount: exact, alignment: MemoryLayout<T>.alignment)
                slabs.append((raw, exact))
                return raw.bindMemory(to: T.self, capacity: max(1, count))
            }
        #endif
        let ptr = try allocBytes(bytes)
        return ptr.bindMemory(to: T.self, capacity: max(1, count))
    }

    func zeroed<T: BitwiseCopyable>(_ count: Int, as _: T.Type = T.self) throws -> UnsafeMutablePointer<T> {
        let p = try raw(count, as: T.self)
        if count > 0 { memset(p, 0, count * MemoryLayout<T>.stride) }
        return p
    }

    func filled<T: BitwiseCopyable>(_ count: Int, _ value: T) throws -> UnsafeMutablePointer<T> {
        let p = try raw(count, as: T.self)
        if count > 0 { p.initialize(repeating: value, count: count) }
        return p
    }
}

// MARK: Reading

private nonisolated struct DracoBytes {
    let p: UnsafePointer<UInt8>, count: Int
    var at = 0

    init(_ data: UnsafeRawBufferPointer) {
        count = data.count
        p = data.baseAddress?.assumingMemoryBound(to: UInt8.self) ?? UnsafePointer(bitPattern: 1)!
    }

    @inline(__always) var left: Int { count - at }

    @inline(__always) mutating func byte() throws -> Int {
        guard at < count else { throw DracoMesh.Failure.damaged }
        let v = Int(p[at])
        at += 1
        return v
    }
    @inline(__always) mutating func skip(_ n: Int) throws {
        guard n >= 0, n <= left else { throw DracoMesh.Failure.damaged }
        at += n
    }
    @inline(__always) mutating func signedByte() throws -> Int {
        Int(Int8(truncatingIfNeeded: try byte()))
    }
    @inline(__always) mutating func word() throws -> UInt32 {
        guard left >= 4 else { throw DracoMesh.Failure.damaged }
        let v = UInt32(littleEndian: UnsafeRawPointer(p + at).loadUnaligned(as: UInt32.self))
        at += 4
        return v
    }
    @inline(__always) mutating func number() throws -> Int32 {
        Int32(bitPattern: try word())
    }
    @inline(__always) mutating func float() throws -> Float {
        Float(bitPattern: try word())
    }

    /// A number of up to 32 bits, seven of them a byte.
    @inline(__always) mutating func varint() throws -> Int {
        guard at < count else { throw DracoMesh.Failure.damaged }
        let b0 = Int(p[at])
        at += 1
        if b0 < 0x80 { return b0 }
        var out = b0 & 0x7f, shift = 7
        while true {
            guard at < count else { throw DracoMesh.Failure.damaged }
            let b = Int(p[at])
            at += 1
            out |= (b & 0x7f) << shift
            if b < 0x80 { break }
            shift += 7
            guard shift < 35 else { throw DracoMesh.Failure.damaged }
        }
        guard out <= Int(UInt32.max) else { throw DracoMesh.Failure.damaged }
        return out
    }
}

/// Unaligned 64-bit load bit reader, lowest bit of each byte first; 0 behind the end.
private nonisolated struct DracoBits {
    let p: UnsafePointer<UInt8>, byteCount: Int
    var bitPos = 0

    init(_ b: DracoBytes) {
        p = b.p + b.at; byteCount = b.left
    }
    init(p: UnsafePointer<UInt8>, byteCount: Int) {
        self.p = p; self.byteCount = byteCount
    }

    private mutating func readSlow(_ n: Int) -> UInt32 {
        var out: UInt32 = 0
        var got = 0
        while got < n {
            let byteIdx = bitPos >> 3
            if byteIdx >= byteCount { break }
            let sub = bitPos & 7
            let avail = 8 - sub
            let take = (n - got) < avail ? (n - got) : avail
            let bits = (UInt32(p[byteIdx]) >> UInt32(sub)) & ((UInt32(1) << UInt32(take)) &- 1)
            out |= bits << UInt32(got)
            bitPos &+= take
            got &+= take
        }
        return out
    }

    @inline(__always) mutating func read(_ n: Int) -> UInt32 {
        guard n > 0 else { return 0 }
        let byteIdx = bitPos >> 3
        if byteIdx &+ 8 <= byteCount {
            let raw = UInt64(littleEndian: UnsafeRawPointer(p + byteIdx).loadUnaligned(as: UInt64.self)) &>>
                UInt64(bitPos & 7)
            bitPos &+= n
            return n == 32 ? UInt32(truncatingIfNeeded: raw) :
                UInt32(truncatingIfNeeded: raw & ((UInt64(1) &<< UInt64(n)) &- 1))
        }
        return readSlow(n)
    }

    /// Reads 3 packed values of `n` bits each (`1 <= n <= 19`) in a single unaligned 64-bit load.
    @inline(__always) mutating func read3(_ n: Int) -> (UInt32, UInt32, UInt32) {
        let byteIdx = bitPos >> 3
        if byteIdx &+ 8 <= byteCount {
            let raw = UInt64(littleEndian: UnsafeRawPointer(p + byteIdx).loadUnaligned(as: UInt64.self)) &>>
                UInt64(bitPos & 7)
            let mask = (UInt64(1) &<< UInt64(n)) &- 1
            let s0 = UInt32(truncatingIfNeeded: raw & mask)
            let s1 = UInt32(truncatingIfNeeded: (raw &>> UInt64(n)) & mask)
            let s2 = UInt32(truncatingIfNeeded: (raw &>> UInt64(n &* 2)) & mask)
            bitPos &+= n &* 3
            return (s0, s1, s2)
        }
        return (readSlow(n), readSlow(n), readSlow(n))
    }

    var bytes: Int { min(byteCount, (bitPos + 7) >> 3) }
}

/// Yes or no, each written in less than a bit (rANS with one probability).
private nonisolated struct DracoFlags {
    private let p: UnsafePointer<UInt8>, one: UInt32
    private var at: Int, state: UInt32

    init(_ b: inout DracoBytes) throws {
        let zero = UInt32(try b.byte())
        one = 256 &- zero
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
        for k in 0 ... kind { v |= UInt32(p[n - 1 - kind + k]) << UInt32(8 * k) }
        v &= (1 << UInt32(8 * kind + 6)) - 1
        guard UInt64(v) + UInt64(base) < UInt64(base) * 256 else { throw DracoMesh.Failure.damaged }
        return (n - 1 - kind, v + base)
    }

    @inline(__always) mutating func next() -> Bool {
        if state < 4096 && at > 0 {
            at -= 1
            state = (state &<< 8) | UInt32(p[at])
        }
        let rest = state & 255, part = (state >> 8) &* one
        if rest < one { state = part &+ rest; return true }
        state = state &- part &- one
        return false
    }
}

/// Symbols with a probability each (rANS) using a single packed lookup table (symbol | freq | slot offset).
/// Uses a compact 16 KB `UInt32` table for the common 12-bit small-alphabet case (`tags`, connectivity contexts),
/// and a `UInt64` table for wider alphabets.
private nonisolated struct DracoSymbols {
    private let p: UnsafePointer<UInt8>, bits: UInt32, mask: UInt32, base: UInt32
    private var at: Int, state: UInt32
    /// Compact 32-bit LUT when `bits == 12 && n <= 128`: bits 0..<7 sym, 7..<20 freq, 20..<32 off.
    let lut32: UnsafePointer<UInt32>?
    /// Wide 64-bit LUT: bits 0..<20 sym, 20..<41 freq, 41..<61 off.
    private let lut64: UnsafePointer<UInt64>?

    /// - Parameter length: the bits of the largest symbol
    init(_ b: inout DracoBytes, length: Int, _ memory: DracoMemory) throws {
        bits = UInt32(min(20, max(12, 3 * length / 2)))
        let whole: UInt32 = 1 << bits
        mask = whole &- 1
        base = 4 << bits
        let n = try b.varint()
        guard n > 0, n / 64 <= b.left else { throw DracoMesh.Failure.damaged }
        let useCompact = (bits == 12 && n <= 128)
        let l32: UnsafeMutablePointer<UInt32>? = useCompact ? try memory.raw(Int(whole), as: UInt32.self) : nil
        let l64: UnsafeMutablePointer<UInt64>? = useCompact ? nil : try memory.raw(Int(whole), as: UInt64.self)
        var i = 0
        var sum: UInt32 = 0
        while i < n {
            let v = try b.byte(), kind = v & 3
            if kind == 3 {
                i += (v >> 2) + 1
                guard i <= n else { throw DracoMesh.Failure.damaged }
                continue
            }
            var c = UInt32(v >> 2)
            if kind == 1 {
                c |= UInt32(try b.byte()) << 6
            } else if kind == 2 {
                c |= UInt32(try b.byte()) << 6
                c |= UInt32(try b.byte()) << 14
            }
            if c > 0 {
                guard i < (1 << 20), c <= whole &- sum else { throw DracoMesh.Failure.damaged }
                var k = Int(sum)
                let end = k + Int(c)
                if let l32 {
                    let baseEntry = UInt32(i) | (c << 7)
                    var off: UInt32 = 0
                    while k < end {
                        l32[k] = baseEntry | (off << 20)
                        k += 1
                        off &+= 1
                    }
                } else if let l64 {
                    let baseEntry = UInt64(i) | (UInt64(c) << 20)
                    var off: UInt64 = 0
                    while k < end {
                        l64[k] = baseEntry | (off << 41)
                        k += 1
                        off &+= 1
                    }
                }
                sum &+= c
            }
            i += 1
        }
        guard sum == whole else { throw DracoMesh.Failure.damaged }
        lut32 = l32.map { UnsafePointer($0) }
        lut64 = l64.map { UnsafePointer($0) }
        let size = try b.varint(), head = b.p + b.at
        try b.skip(size)
        p = head
        (at, state) = try DracoFlags.start(head, size, base: base, wide: true)
    }

    /// Fast specialized 12-bit rANS step with hoisted non-optional LUT and flat 2-step refill (max 2 bytes for 12-bit base=16384).
    @inline(__always) mutating func next12(_ lut: UnsafePointer<UInt32>) -> UInt32 {
        if state < 16384 {
            if at > 0 { at -= 1; state = (state &<< 8) | UInt32(p[at]) }
            if state < 16384 && at > 0 { at -= 1; state = (state &<< 8) | UInt32(p[at]) }
        }
        let entry = lut[Int(state & 0xfff)]
        let sym = entry & 0x7f
        let freq = (entry >> 7) & 0x1fff
        let off = entry >> 20
        state = (state >> 12) &* freq &+ off
        return sym
    }

    @inline(__always) mutating func next() -> UInt32 {
        if let lut32 { return next12(lut32) }
        if state < base && at > 0 {
            at -= 1
            state = (state &<< 8) | UInt32(p[at])
            while state < base && at > 0 {
                at -= 1
                state = (state &<< 8) | UInt32(p[at])
            }
        }
        let entry = lut64![Int(state & mask)]
        let sym = UInt32(entry & 0xfffff)
        let freq = UInt32((entry >> 20) & 0x1fffff)
        let off = UInt32(entry >> 41)
        state = (state >> bits) &* freq &+ off
        return sym
    }
}

// MARK: The mesh

/// Which corner lies across which edge, and which point each is at. Of a triangle t the corners are 3t, 3t+1, 3t+2; -1: none.
private nonisolated struct DracoCorners {
    var across: UnsafeMutablePointer<Int32>
    var point: UnsafeMutablePointer<Int32>
    var first: UnsafeMutablePointer<Int32>
    let cornerCount: Int
    let pointCap: Int
    let bad: UnsafeMutablePointer<Bool>
    var points = 0

    @inline(__always) static func nextPos(_ c: Int32) -> Int32 {
        let u = UInt32(bitPattern: c)
        return u % 3 == 2 ? c &- 2 : c &+ 1
    }
    @inline(__always) static func beforePos(_ c: Int32) -> Int32 {
        let u = UInt32(bitPattern: c)
        return u % 3 == 0 ? c &+ 2 : c &- 1
    }
    @inline(__always) static func next(_ c: Int32) -> Int32 {
        c < 0 ? -1 : nextPos(c)
    }
    @inline(__always) static func before(_ c: Int32) -> Int32 {
        c < 0 ? -1 : beforePos(c)
    }

    @inline(__always) func opposite(_ c: Int32) -> Int32 {
        guard c >= 0, Int(c) < cornerCount else {
            if c >= 0 { bad.pointee = true }
            return -1
        }
        return across[Int(c)]
    }
    @inline(__always) func at(_ c: Int32) -> Int32 {
        guard c >= 0, Int(c) < cornerCount else {
            if c >= 0 { bad.pointee = true }
            return -1
        }
        return point[Int(c)]
    }
    @inline(__always) func firstOf(_ v: Int32) -> Int32 {
        guard v >= 0, Int(v) < pointCap else { bad.pointee = true; return -1 }
        return first[Int(v)]
    }
    @inline(__always) func setFirst(_ v: Int32, _ c: Int32) {
        guard v >= 0, Int(v) < pointCap else { bad.pointee = true; return }
        first[Int(v)] = c
    }
    @inline(__always) func setPoint(_ c: Int32, _ v: Int32) {
        guard c >= 0, Int(c) < cornerCount else { bad.pointee = true; return }
        point[Int(c)] = v
    }
    @inline(__always) func join(_ a: Int32, _ b: Int32) {
        guard a >= 0, Int(a) < cornerCount, b >= 0, Int(b) < cornerCount else { bad.pointee = true; return }
        across[Int(a)] = b
        across[Int(b)] = a
    }
    /// The next triangle round the same point, one way and the other.
    @inline(__always) func left(_ c: Int32) -> Int32 {
        guard c >= 0 else { return -1 }
        let o = opposite(Self.nextPos(c))
        return o < 0 ? -1 : Self.nextPos(o)
    }
    @inline(__always) func right(_ c: Int32) -> Int32 {
        guard c >= 0 else { return -1 }
        let o = opposite(Self.beforePos(c))
        return o < 0 ? -1 : Self.beforePos(o)
    }
}

private nonisolated final class DracoDecoder {
    typealias Failure = DracoMesh.Failure
    private typealias C = DracoCorners

    let memory: DracoMemory
    private(set) var positions: [Float] = [], corners: [Int32] = [], batches: [Int32] = []
    private(set) var splitWalkSteps = 0
    /// At most fifty million decoded or skipped attribute symbols per mesh.
    private var symbolWork = 0
    static let maxSymbolWork = 50_000_000
    private var bytes: DracoBytes
    private let position: Int, batch: Int?
    private var faces = 0
    private var mesh: DracoCorners!
    /// Of each attribute with edges of its own, the corners across from them.
    private var seams: [[Int32]] = []

    init(_ bytes: DracoBytes, position: Int, batch: Int?, isolateAllocations: Bool = false) {
        self.memory = DracoMemory(isolate: isolateAllocations)
        (self.bytes, self.position, self.batch) = (bytes, position, batch)
    }

    func run() throws {
        guard bytes.left > 11,
              bytes.p[0] == 0x44, bytes.p[1] == 0x52, bytes.p[2] == 0x41, bytes.p[3] == 0x43, bytes.p[4] == 0x4f
        else {
            throw Failure.notDraco
        }
        try bytes.skip(5)
        let version = (try bytes.byte(), try bytes.byte()), kind = try bytes.byte(), method = try bytes.byte(),
            flags = try bytes.byte() | bytes.byte() << 8
        guard version == (2, 2), kind == 1, method == 1,
              flags & 0x8000 == 0
        else { throw Failure.unsupported("version \(version), kind \(kind), method \(method), flags \(flags)") }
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
        guard faces > 0, faces <= DracoMesh.maxCorners / 3, faces <= bytes.left * 64, written <= faces * 3,
              steps <= faces, faces <= steps + steps / 3, splits <= steps,
              attributes <= 8 else { throw Failure.damaged }
        let most = written + splits
        let cornerCount = faces * 3
        let acrossP = try memory.filled(cornerCount, Int32(-1))
        let pointP = try memory.filled(cornerCount, Int32(-1))
        let firstP = try memory.filled(max(1, most), Int32(-1))
        mesh = DracoCorners(
            across: acrossP,
            point: pointP,
            first: firstP,
            cornerCount: cornerCount,
            pointCap: most,
            bad: memory.bad
        )

        // Where the walk through the triangles came back to one of its earlier branches.
        struct Split { var from: Int, to: Int, right: Bool }
        let count = try bytes.varint()
        guard count <= faces else { throw Failure.damaged }
        var jumps: [Split] = []
        jumps.reserveCapacity(count)
        var last = 0
        for _ in 0 ..< count {
            last += try bytes.varint()
            let back = try bytes.varint()
            guard back <= last else { throw Failure.damaged }
            jumps.append(Split(from: last, to: last - back, right: false))
        }
        if count > 0 {
            var bits = DracoBits(bytes)
            for i in 0 ..< count { jumps[i].right = bits.read(1) == 1 }
            try bytes.skip(bits.bytes)
        }

        // The steps: as bits, or as symbols by how many triangles meet at the point ahead.
        var plain = DracoBits(bytes)
        let isPlain = walk == 0
        if isPlain {
            let size = try bytes.varint()
            let startP = bytes.p + bytes.at
            try bytes.skip(size)
            plain = DracoBits(p: startP, byteCount: size)
        }
        var starts = try DracoFlags(&bytes)
        var edges: [DracoFlags] = []
        edges.reserveCapacity(attributes)
        for _ in 0 ..< attributes { edges.append(try DracoFlags(&bytes)) }

        var k0: UnsafeMutablePointer<UInt32>?, k1: UnsafeMutablePointer<UInt32>?, k2: UnsafeMutablePointer<UInt32>?
        var k3: UnsafeMutablePointer<UInt32>?, k4: UnsafeMutablePointer<UInt32>?, k5: UnsafeMutablePointer<UInt32>?
        var r0 = 0, r1 = 0, r2 = 0, r3 = 0, r4 = 0, r5 = 0
        let meetingP: UnsafeMutablePointer<Int32>
        var context = -1
        if walk == 2 {
            meetingP = try memory.zeroed(max(1, most), as: Int32.self)
            for i in 0 ..< 6 {
                let n = try bytes.varint()
                guard n <= faces else { throw Failure.damaged }
                let buf = try memory.raw(max(1, n), as: UInt32.self)
                if n > 0 { try symbolsU32(n, 1, into: buf) }
                switch i {
                case 0: k0 = buf; r0 = n
                case 1: k1 = buf; r1 = n
                case 2: k2 = buf; r2 = n
                case 3: k3 = buf; r3 = n
                case 4: k4 = buf; r4 = n
                default: k5 = buf; r5 = n
                }
            }
        } else {
            meetingP = try memory.raw(1, as: Int32.self)
        }

        // Flat stack for `open` and flat array for `waiting` (instead of Swift Dictionary!)
        let openP = try memory.raw(steps + 1, as: Int32.self)
        var openCount = 0
        let waitingP: UnsafeMutablePointer<Int32>? = count > 0 ? try memory.filled(max(1, steps), Int32(-1)) : nil
        var jumpIdx = count - 1
        var made = 0
        var totalSplitWalk = 0
        let maxSplitWalk = max(256, cornerCount * 8)
        var m = mesh!
        let stepOrder: (Int, Int, Int, Int, Int) = (Step.c, Step.s, Step.l, Step.r, Step.e)

        @inline(__always) func newPoint() throws -> Int32 {
            guard m.points < most else { throw Failure.damaged }
            let id = Int32(m.points)
            m.points += 1
            return id
        }

        for id in 0 ..< steps {
            var step = Step.e
            if isPlain {
                step = Int(plain.read(1))
                if step != 0 { step |= Int(plain.read(2)) << 1 }
            } else if context >= 0 {
                let s: UInt32
                switch context {
                case 0: r0 -= 1; guard r0 >= 0 else { throw Failure.damaged }; s = k0![r0]
                case 1: r1 -= 1; guard r1 >= 0 else { throw Failure.damaged }; s = k1![r1]
                case 2: r2 -= 1; guard r2 >= 0 else { throw Failure.damaged }; s = k2![r2]
                case 3: r3 -= 1; guard r3 >= 0 else { throw Failure.damaged }; s = k3![r3]
                case 4: r4 -= 1; guard r4 >= 0 else { throw Failure.damaged }; s = k4![r4]
                default: r5 -= 1; guard r5 >= 0 else { throw Failure.damaged }; s = k5![r5]
                }
                switch s {
                case 0: step = stepOrder.0
                case 1: step = stepOrder.1
                case 2: step = stepOrder.2
                case 3: step = stepOrder.3
                case 4: step = stepOrder.4
                default: throw Failure.damaged
                }
            }
            let c = Int32(3 * made)
            made += 1
            var branches = false
            switch step {
            case Step.c:
                guard openCount > 0 else { throw Failure.damaged }
                let a = openP[openCount - 1]
                let x = m.at(C.next(a))
                let fx = x < 0 ? -1 : m.firstOf(x)
                let b = C.next(fx)
                guard b >= 0, a != b, m.opposite(a) < 0, m.opposite(b) < 0 else { throw Failure.damaged }
                m.join(a, c + 1)
                m.join(b, c + 2)
                let pa = m.at(C.before(a)), pb = m.at(C.nextPos(b))
                guard x != pa, x != pb else { throw Failure.damaged }
                pointP[Int(c)] = x
                pointP[Int(c + 1)] = pb
                pointP[Int(c + 2)] = pa
                m.setFirst(pa, c + 2)
                openP[openCount - 1] = c
            case Step.r, Step.l:
                guard openCount > 0 else { throw Failure.damaged }
                let a = openP[openCount - 1]
                guard m.opposite(a) < 0 else { throw Failure.damaged }
                let (tip, l, r) = step == Step.r ? (c + 2, c + 1, c) : (c + 1, c, c + 2)
                m.join(tip, a)
                let newP = try newPoint()
                pointP[Int(tip)] = newP
                firstP[Int(newP)] = tip
                let pr = m.at(C.before(a))
                pointP[Int(r)] = pr
                m.setFirst(pr, r)
                pointP[Int(l)] = m.at(C.next(a))
                openP[openCount - 1] = c
                branches = true
            case Step.s:
                guard openCount > 0 else { throw Failure.damaged }
                openCount -= 1
                let b = openP[openCount]
                if let wp = waitingP {
                    let w = wp[id]
                    if w >= 0 {
                        openP[openCount] = w
                        openCount += 1
                    }
                }
                guard openCount > 0 else { throw Failure.damaged }
                let a = openP[openCount - 1]
                guard a != b, m.opposite(a) < 0, m.opposite(b) < 0 else { throw Failure.damaged }
                m.join(a, c + 2)
                m.join(b, c + 1)
                let p = m.at(C.before(a)), pb = m.at(C.before(b))
                pointP[Int(c)] = p
                pointP[Int(c + 1)] = m.at(C.next(a))
                pointP[Int(c + 2)] = pb
                m.setFirst(pb, c + 2)
                var n = C.next(b)
                let start = n, old = m.at(n)
                guard p >= 0, Int(p) < most, old >= 0, Int(old) < most else { throw Failure.damaged }
                if walk == 2 { meetingP[Int(p)] = meetingP[Int(p)] &+ meetingP[Int(old)] }
                firstP[Int(p)] = firstP[Int(old)]
                while n >= 0 {
                    m.setPoint(n, p)
                    n = m.left(n)
                    totalSplitWalk += 1
                    guard n != start, totalSplitWalk <= maxSplitWalk else { throw Failure.damaged }
                }
                firstP[Int(old)] = -1
                openP[openCount - 1] = c
            case Step.e:
                let p0 = try newPoint(), p1 = try newPoint(), p2 = try newPoint()
                pointP[Int(c)] = p0; firstP[Int(p0)] = c
                pointP[Int(c + 1)] = p1; firstP[Int(p1)] = c + 1
                pointP[Int(c + 2)] = p2; firstP[Int(p2)] = c + 2
                openP[openCount] = c
                openCount += 1
                branches = true
            default: throw Failure.damaged
            }
            if walk == 2 {
                let top = openP[openCount - 1]
                let p = m.at(top), pn = m.at(C.next(top)), pb = m.at(C.before(top))
                guard p >= 0, Int(p) < most, pn >= 0, Int(pn) < most, pb >= 0,
                      Int(pb) < most else { throw Failure.damaged }
                switch step {
                case Step.c, Step.s:
                    meetingP[Int(pn)] &+= 1
                    meetingP[Int(pb)] &+= 1
                case Step.r:
                    meetingP[Int(p)] &+= 1
                    meetingP[Int(pn)] &+= 1
                    meetingP[Int(pb)] &+= 2
                case Step.l:
                    meetingP[Int(p)] &+= 1
                    meetingP[Int(pn)] &+= 2
                    meetingP[Int(pb)] &+= 1
                default:
                    meetingP[Int(p)] &+= 2
                    meetingP[Int(pn)] &+= 2
                    meetingP[Int(pb)] &+= 2
                }
                let deg = meetingP[Int(pn)]
                context = Int(deg < 2 ? 2 : (deg > 7 ? 7 : deg)) - 2
            }
            if branches && jumpIdx >= 0 {
                let mine = steps - id - 1
                while jumpIdx >= 0 && jumps[jumpIdx].from >= mine {
                    let j = jumps[jumpIdx]
                    guard j.from == mine else { throw Failure.damaged }
                    jumpIdx -= 1
                    let top = openP[openCount - 1]
                    let target = steps - j.to - 1
                    if let wp = waitingP, target >= 0 && target < steps {
                        wp[target] = j.right ? C.next(top) : C.before(top)
                    }
                }
            }
        }
        // What is still open closes on itself with one more triangle, or stays an edge.
        while openCount > 0 {
            openCount -= 1
            let a = openP[openCount]
            guard starts.next() else { continue }
            guard made < faces else { throw Failure.damaged }
            let n = m.at(C.next(a))
            let b = C.next(n < 0 ? -1 : m.firstOf(n))
            let x = m.at(C.next(b))
            let d = C.next(x < 0 ? -1 : m.firstOf(x))
            guard b >= 0, d >= 0, a != b, a != d, b != d, m.opposite(a) < 0, m.opposite(b) < 0,
                  m.opposite(d) < 0 else { throw Failure.damaged }
            let c = Int32(3 * made), p = m.at(C.nextPos(d))
            guard p >= 0, p == m.at(C.beforePos(a)) else { throw Failure.damaged }
            made += 1
            m.join(c, a)
            m.join(c + 1, b)
            m.join(c + 2, d)
            pointP[Int(c)] = x
            pointP[Int(c + 1)] = p
            pointP[Int(c + 2)] = n
        }
        mesh = m
        splitWalkSteps = totalSplitWalk
        guard made == faces, memory.isSound else { throw Failure.damaged }

        seams = Array(repeating: [], count: attributes)
        guard attributes > 0 else { return }
        // (every corner may lie at an edge of every attribute: there has to be room for that before any of it is made)
        let room = attributes * faces * 3 * MemoryLayout<Int32>.stride
        try memory.count(room)
        // Fast path: iterate face by face so `o / 3 < c / 3` becomes `o < baseC` with ZERO divisions.
        if attributes == 1 {
            var e0 = edges[0]
            var s0: [Int32] = []
            s0.reserveCapacity(faces / 4)
            var baseC: Int32 = 0
            for _ in 0 ..< faces {
                for k: Int32 in 0 ..< 3 {
                    let c = baseC &+ k
                    let o = acrossP[Int(c)]
                    if o >= 0 {
                        if o < baseC { continue }
                        if e0.next() { s0.append(c) }
                    } else {
                        s0.append(c)
                    }
                }
                baseC &+= 3
            }
            seams[0] = s0
        } else {
            edges.withUnsafeMutableBufferPointer { ep in
                var baseC: Int32 = 0
                for _ in 0 ..< faces {
                    for k: Int32 in 0 ..< 3 {
                        let c = baseC &+ k
                        let o = acrossP[Int(c)]
                        if o >= 0 && o < baseC { continue }
                        if o < 0 {
                            for i in 0 ..< attributes { seams[i].append(c) }
                        } else {
                            for i in 0 ..< attributes where ep[i].next() { seams[i].append(c) }
                        }
                    }
                    baseC &+= 3
                }
            }
        }
        try memory.count(seams.reduce(0) { $0 + $1.count } * MemoryLayout<Int32>.stride - room)
    }

    /// The mesh with its points parted where an attribute has edges.
    private func parted(_ i: Int) throws -> DracoCorners {
        let cornerCount = faces * 3
        let acrossP = try memory.raw(cornerCount, as: Int32.self)
        let onSeam = try memory.zeroed(max(1, mesh.pointCap), as: UInt8.self)
        acrossP.update(from: mesh.across, count: cornerCount)
        let meshPointP = mesh.point
        let meshAcrossP = mesh.across
        let pointCap = mesh.pointCap

        @inline(__always) func markEdge(_ c: Int32) {
            guard c >= 0, Int(c) < cornerCount else { return }
            acrossP[Int(c)] = -1
            let vn = Int(meshPointP[Int(C.nextPos(c))])
            let vb = Int(meshPointP[Int(C.beforePos(c))])
            if vn >= 0 && vn < pointCap { onSeam[vn] = 1 }
            if vb >= 0 && vb < pointCap { onSeam[vb] = 1 }
        }
        for c in seams[i] {
            let opp = Int(c) >= 0 && Int(c) < cornerCount ? meshAcrossP[Int(c)] : -1
            markEdge(c)
            if opp >= 0 { markEdge(opp) }
        }

        let outPointP = try memory.filled(cornerCount, Int32(-1))
        let outFirstP = try memory.filled(cornerCount, Int32(-1))
        var out = DracoCorners(
            across: acrossP,
            point: outPointP,
            first: outFirstP,
            cornerCount: cornerCount,
            pointCap: cornerCount,
            bad: memory.bad
        )
        let meshFirstP = mesh.first
        let m = mesh!
        guard m.points >= 0, m.points <= m.pointCap, cornerCount > 0 else { throw Failure.damaged }
        var totalPartedWalk = 0
        let maxPartedWalk = max(256, cornerCount * 8)
        for v in 0 ..< m.points {
            let c = meshFirstP[v]
            if c < 0 { continue }
            var start = c
            if onSeam[v] != 0 {
                var l = out.left(start)
                while l >= 0 {
                    start = l
                    l = out.left(l)
                    totalPartedWalk += 1
                    guard l != c, totalPartedWalk <= maxPartedWalk else { throw Failure.damaged }
                }
            }
            guard start >= 0, Int(start) < cornerCount, out.points < cornerCount else { throw Failure.damaged }
            outPointP[Int(start)] = Int32(out.points)
            outFirstP[out.points] = start
            var a = m.right(start)
            while a >= 0 && a != start {
                guard Int(a) < cornerCount else { throw Failure.damaged }
                let na = Int(C.nextPos(a))
                if acrossP[na] < 0 {
                    out.points += 1
                    guard out.points < cornerCount else { throw Failure.damaged }
                    outFirstP[out.points] = a
                }
                outPointP[Int(a)] = Int32(out.points)
                a = m.right(a)
                totalPartedWalk += 1
                guard totalPartedWalk <= maxPartedWalk else { throw Failure.damaged }
            }
            out.points += 1
        }
        return out
    }

    // MARK: What is at the points

    /// The order the values are written in: the corner each belongs to, and the value at each point.
    private struct Order {
        var corner: UnsafeMutablePointer<Int32>
        var count: Int
        var value: UnsafeMutablePointer<Int32>
        var valueCap: Int
    }

    private func order(_ m: DracoCorners, byDegree: Bool) throws -> Order {
        guard m.points >= 0, m.points <= m.pointCap, m.cornerCount == faces * 3 else { throw Failure.damaged }
        let valueCap = max(m.points, 1)
        let valueP = try memory.filled(valueCap, Int32(-1))
        let seenP = try memory.zeroed(faces, as: UInt8.self)
        let cornerP = try memory.raw(valueCap, as: Int32.self)
        var cornerCount = 0
        let acrossP = m.across, pointP = m.point, firstP = m.first
        let cornerCap = m.cornerCount, pointCap = m.pointCap
        // Validate every corner-table link once before the traversal loops.
        for c in 0 ..< cornerCap {
            let a = acrossP[c]
            guard a >= -1, Int(a) < cornerCap else { throw Failure.damaged }
        }

        @inline(__always) func visit(_ p: Int32, _ c: Int32) throws {
            guard p >= 0, Int(p) < valueCap else { throw Failure.damaged }
            if valueP[Int(p)] < 0 {
                valueP[Int(p)] = Int32(cornerCount)
                cornerP[cornerCount] = c
                cornerCount += 1
            }
        }
        @inline(__always) func faceOf(_ c: Int32) -> Int {
            Int(UInt32(bitPattern: c) / 3)
        }

        if byDegree {
            let degreeP = try memory.zeroed(valueCap, as: Int32.self)
            let stackCap = faces * 2 + 4
            let s0 = try memory.raw(stackCap, as: Int32.self)
            let s1 = try memory.raw(stackCap, as: Int32.self)
            let s2 = try memory.raw(stackCap, as: Int32.self)
            var n0 = 0, n1 = 0, n2 = 0
            var best = 0

            @inline(__always) func push(_ c: Int32, _ pri: Int) throws {
                switch pri {
                case 0: guard n0 < stackCap else { throw Failure.damaged }; s0[n0] = c; n0 += 1
                case 1: guard n1 < stackCap else { throw Failure.damaged }; s1[n1] = c; n1 += 1
                default: guard n2 < stackCap else { throw Failure.damaged }; s2[n2] = c; n2 += 1
                }
                if pri < best { best = pri }
            }
            @inline(__always) func priority(_ c: Int32) throws -> Int {
                let p = pointP[Int(c)]
                guard p >= 0, Int(p) < valueCap else { throw Failure.damaged }
                if valueP[Int(p)] >= 0 { return 0 }
                let d = degreeP[Int(p)] &+ 1
                degreeP[Int(p)] = d
                return d > 1 ? 1 : 2
            }

            for f in 0 ..< faces {
                if seenP[f] != 0 { continue }
                let start = Int32(f * 3)
                guard n0 < stackCap else { throw Failure.damaged }
                s0[n0] = start; n0 += 1
                best = 0
                let p0 = pointP[Int(start)], p1 = pointP[Int(start + 1)], p2 = pointP[Int(start + 2)]
                guard p0 >= 0 else { throw Failure.damaged }
                try visit(p1, start + 1)
                try visit(p2, start + 2)
                try visit(p0, start)
                while true {
                    var c: Int32
                    if best == 0 && n0 > 0 {
                        n0 -= 1; c = s0[n0]
                    } else if best <= 1 && n1 > 0 {
                        best = 1; n1 -= 1; c = s1[n1]
                    } else if n2 > 0 {
                        best = 2; n2 -= 1; c = s2[n2]
                    } else {
                        break
                    }
                    let cf0 = faceOf(c)
                    if seenP[cf0] != 0 { continue }
                    while true {
                        let cf = faceOf(c)
                        seenP[cf] = 1
                        let pc = pointP[Int(c)]
                        guard pc >= 0 else { throw Failure.damaged }
                        try visit(pc, c)
                        let r = acrossP[Int(C.nextPos(c))]
                        let l = acrossP[Int(C.beforePos(c))]
                        let rightDone = r < 0 || seenP[faceOf(r)] != 0
                        if l >= 0 && seenP[faceOf(l)] == 0 {
                            let pri = try priority(l)
                            if rightDone && pri <= best { c = l; continue }
                            try push(l, pri)
                        }
                        if !rightDone {
                            let pri = try priority(r)
                            if pri <= best { c = r; continue }
                            try push(r, pri)
                        }
                        break
                    }
                }
            }
        } else {
            let stackCap = faces + 4
            let stackP = try memory.raw(stackCap, as: Int32.self)
            for f in 0 ..< faces where seenP[f] == 0 {
                let start = Int32(f * 3)
                stackP[0] = start
                var sp = 1
                let p0 = pointP[Int(start)], p1 = pointP[Int(start + 1)], p2 = pointP[Int(start + 2)]
                guard p0 >= 0 else { throw Failure.damaged }
                try visit(p1, start + 1)
                try visit(p2, start + 2)
                while sp > 0 {
                    var c = stackP[sp - 1]
                    if c < 0 || Int(c) >= cornerCap || seenP[faceOf(c)] != 0 { sp -= 1; continue }
                    while true {
                        guard c >= 0, Int(c) < cornerCap else { throw Failure.damaged }
                        seenP[faceOf(c)] = 1
                        let p = pointP[Int(c)]
                        guard p >= 0, Int(p) < valueCap else { throw Failure.damaged }
                        if valueP[Int(p)] < 0 {
                            valueP[Int(p)] = Int32(cornerCount)
                            cornerP[cornerCount] = c
                            cornerCount += 1
                            guard Int(p) < pointCap else { throw Failure.damaged }
                            let fp = firstP[Int(p)]
                            if fp >= 0 && Int(fp) < cornerCap && acrossP[Int(C.nextPos(fp))] >= 0 {
                                c = acrossP[Int(C.nextPos(c))]
                                if c < 0 { throw Failure.damaged }
                                continue
                            }
                        }
                        let r = acrossP[Int(C.nextPos(c))]
                        let l = acrossP[Int(C.beforePos(c))]
                        let rightDone = r < 0 || seenP[faceOf(r)] != 0
                        let leftDone = l < 0 || seenP[faceOf(l)] != 0
                        if rightDone {
                            if leftDone { sp -= 1; break }
                            c = l
                        } else if leftDone {
                            c = r
                        } else {
                            stackP[sp - 1] = l
                            guard sp < stackCap else { throw Failure.damaged }
                            stackP[sp] = r
                            sp += 1
                            break
                        }
                    }
                }
            }
        }
        guard memory.isSound else { throw Failure.damaged }
        return Order(corner: cornerP, count: cornerCount, value: valueP, valueCap: valueCap)
    }

    private struct Attribute { var kind: Int, type: Int, parts: Int, id: Int, coding = 0 }

    private func attributes() throws {
        let decoders = try bytes.byte()
        var plans: [(seams: Int, corner: Bool, byDegree: Bool, list: [Attribute])] = []
        plans.reserveCapacity(decoders)
        for _ in 0 ..< decoders {
            let s = try bytes.signedByte(), corner = try bytes.byte(), way = try bytes.byte()
            guard s < seams.count, corner < 2, way < 2, corner == 0 || s >= 0 else { throw Failure.damaged }
            plans.append((s, corner == 1, way == 1, []))
        }
        for i in 0 ..< decoders {
            let n = try bytes.varint()
            guard n > 0, n <= 16 else { throw Failure.damaged }
            plans[i].list.reserveCapacity(n)
            for _ in 0 ..< n {
                let kind = try bytes.byte(), type = try bytes.byte(), parts = try bytes.byte()
                _ = try bytes.byte()
                guard parts > 0, parts <= 4 else { throw Failure.damaged }
                plans[i].list.append(Attribute(kind: kind, type: type, parts: parts, id: try bytes.varint()))
            }
            for k in 0 ..< n { plans[i].list[k].coding = try bytes.byte() }
        }
        // (what comes after the last one that is needed is not read)
        var needed = batch == nil ? 1 : 2
        for plan in plans {
            let m = plan.corner ? try parted(plan.seams) : mesh!
            let wanted = plan.list.contains { $0.id == position || $0.id == batch }
            // (values nobody asks for: only how many there are is needed)
            let o = wanted ? try order(m, byDegree: plan.byDegree) : nil
            let count: Int
            if let o {
                count = o.count
            } else {
                guard m.points >= 0, m.points <= m.pointCap else { throw Failure.damaged }
                var c = 0
                for p in 0 ..< m.points where m.first[p] >= 0 { c += 1 }
                count = c
            }
            var values: [UnsafeMutablePointer<Int32>?] = []
            values.reserveCapacity(plan.list.count)
            for a in plan.list { values.append(try numbers(a, count, m, o)) }
            for idx in 0 ..< plan.list.count {
                let a = plan.list[idx]
                let v = values[idx]
                var scale: Float = 1
                var low0: Float = 0, low1: Float = 0, low2: Float = 0, low3: Float = 0
                switch a.coding {
                case 2:
                    low0 = try bytes.float()
                    if a.parts > 1 { low1 = try bytes.float() }
                    if a.parts > 2 { low2 = try bytes.float() }
                    if a.parts > 3 { low3 = try bytes.float() }
                    let range = try bytes.float(), bits = try bytes.byte()
                    guard (1 ... 30).contains(bits), range.isFinite, low0.isFinite, low1.isFinite, low2.isFinite,
                          low3.isFinite else { throw Failure.damaged }
                    scale = range / Float((1 << bits) - 1)
                case 3: _ = try bytes.byte()
                default: break
                }
                guard let v, let o, memory.isSound else { continue }
                let cornerTotal = faces * 3
                if a.id == position {
                    guard a.parts == 3 else { throw Failure.damaged }
                    positions = [Float](unsafeUninitializedCapacity: count * 3) { dst, used in
                        var i = 0
                        let end = count * 3
                        while i < end {
                            dst[i] = low0 + Float(v[i]) * scale
                            dst[i + 1] = low1 + Float(v[i + 1]) * scale
                            dst[i + 2] = low2 + Float(v[i + 2]) * scale
                            i += 3
                        }
                        used = end
                    }
                    let pointP = m.point, valP = o.value, valCap = o.valueCap
                    var badCorner = false
                    corners = [Int32](unsafeUninitializedCapacity: cornerTotal) { dst, used in
                        for c in 0 ..< cornerTotal {
                            let pt = Int(pointP[c])
                            if pt >= 0 && pt < valCap {
                                let vi = valP[pt]
                                if vi >= 0 && Int(vi) < count {
                                    dst[c] = vi
                                    continue
                                }
                            }
                            badCorner = true
                            dst[c] = 0
                        }
                        used = cornerTotal
                    }
                    if badCorner { throw Failure.damaged }
                    needed -= 1
                } else if a.id == batch {
                    let pointP = m.point, valP = o.value, valCap = o.valueCap
                    let parts = a.parts
                    var badBatch = false
                    if a.coding == 2 {
                        batches = [Int32](unsafeUninitializedCapacity: cornerTotal) { dst, used in
                            for c in 0 ..< cornerTotal {
                                let pt = Int(pointP[c])
                                guard pt >= 0 && pt < valCap else { badBatch = true; dst[c] = 0; continue }
                                let vi = Int(valP[pt])
                                guard vi >= 0 && vi < count else { badBatch = true; dst[c] = 0; continue }
                                let n = v[vi * parts]
                                if let whole = Int32(exactly: (low0 + Float(n) * scale).rounded()) {
                                    dst[c] = whole
                                } else {
                                    badBatch = true
                                    dst[c] = 0
                                }
                            }
                            used = cornerTotal
                        }
                    } else {
                        batches = [Int32](unsafeUninitializedCapacity: cornerTotal) { dst, used in
                            for c in 0 ..< cornerTotal {
                                let pt = Int(pointP[c])
                                guard pt >= 0 && pt < valCap else { badBatch = true; dst[c] = 0; continue }
                                let vi = Int(valP[pt])
                                guard vi >= 0 && vi < count else { badBatch = true; dst[c] = 0; continue }
                                dst[c] = v[vi * parts]
                            }
                            used = cornerTotal
                        }
                    }
                    if badBatch { throw Failure.damaged }
                    needed -= 1
                }
            }
            if needed == 0 { return }
        }
        throw Failure.damaged
    }

    /// The whole numbers written for an attribute; nil for one that is only passed over.
    private func numbers(_ a: Attribute, _ count: Int, _ m: DracoCorners,
                         _ o: Order?) throws -> UnsafeMutablePointer<Int32>?
    {
        let n = count * a.parts
        let parts = a.coding == 3 ? 2 : a.parts, total = a.coding == 3 ? count * 2 : n
        let (nextWork, workOverflow) = symbolWork.addingReportingOverflow(total)
        guard !workOverflow, nextWork <= Self.maxSymbolWork else { throw Failure.damaged }
        symbolWork = nextWork
        if a.coding == 0 { return try plainNumbers(a, count) }
        guard a.coding <= 3 else { throw Failure.unsupported("coding \(a.coding)") }
        let method = try bytes.signedByte(), wrap = method == -2 ? 0 : try bytes.signedByte()
        let used = (a.id == position || a.id == batch) && a.coding != 3 ? o : nil
        let out: UnsafeMutablePointer<Int32>? = used == nil ? nil : try memory.raw(max(1, total), as: Int32.self)
        if try bytes.byte() > 0 {
            if let out {
                try symbolsZigzag(total, parts, into: out)
            } else {
                try skipSymbols(total, parts)
            }
        } else {
            let size = try bytes.byte()
            guard (1 ... 4).contains(size), total * size <= bytes.left else { throw Failure.damaged }
            if let out {
                let src = bytes.p + bytes.at
                switch size {
                case 1:
                    for i in 0 ..< total {
                        let s = UInt32(src[i])
                        out[i] = Int32(bitPattern: s >> 1) ^ -Int32(bitPattern: s & 1)
                    }
                case 2:
                    for i in 0 ..< total {
                        let s =
                            UInt32(UInt16(littleEndian: UnsafeRawPointer(src + i * 2).loadUnaligned(as: UInt16.self)))
                        out[i] = Int32(bitPattern: s >> 1) ^ -Int32(bitPattern: s & 1)
                    }
                case 3:
                    for i in 0 ..< total {
                        let o3 = i * 3
                        let s = UInt32(src[o3]) | UInt32(src[o3 + 1]) << 8 | UInt32(src[o3 + 2]) << 16
                        out[i] = Int32(bitPattern: s >> 1) ^ -Int32(bitPattern: s & 1)
                    }
                default:
                    for i in 0 ..< total {
                        let s = UInt32(littleEndian: UnsafeRawPointer(src + i * 4).loadUnaligned(as: UInt32.self))
                        out[i] = Int32(bitPattern: s >> 1) ^ -Int32(bitPattern: s & 1)
                    }
                }
            }
            bytes.at += total * size
        }
        guard let used, let out else {
            try passPrediction(method)
            return nil
        }
        if method == -2 { return out }
        guard wrap == 1 else { throw Failure.unsupported("transform \(wrap)") }
        var cr0: UnsafeMutablePointer<UInt8>?, cr1: UnsafeMutablePointer<UInt8>?, cr2: UnsafeMutablePointer<UInt8>?,
            cr3: UnsafeMutablePointer<UInt8>?
        var cn0 = 0, cn1 = 0, cn2 = 0, cn3 = 0
        if method == 4 {
            for g in 0 ..< 4 {
                let k = try bytes.varint()
                guard k <= faces * 3 else { throw Failure.damaged }
                let flags = try memory.raw(max(1, k), as: UInt8.self)
                if k > 0 {
                    var f = try DracoFlags(&bytes)
                    for i in 0 ..< k { flags[i] = f.next() ? 1 : 0 }
                }
                switch g {
                case 0: cr0 = flags; cn0 = k
                case 1: cr1 = flags; cn1 = k
                case 2: cr2 = flags; cn2 = k
                default: cr3 = flags; cn3 = k
                }
            }
        }
        let low = try bytes.number(), high = try bytes.number()
        guard low <= high, Int(high) - Int(low) < Int(Int32.max) else { throw Failure.damaged }
        guard method == 0 || method == 1 || method == 4 else { throw Failure.unsupported("prediction \(method)") }
        if count > 0 {
            try predict(out, count, method, parts, m, used, (cr0, cn0, cr1, cn1, cr2, cn2, cr3, cn3), low, high)
        }
        return out
    }

    /// Adds to each value what its neighbours say it should be: the last one, or the corner that makes a parallelogram.
    private func predict(
        _ v: UnsafeMutablePointer<Int32>,
        _ count: Int,
        _ method: Int,
        _ parts: Int,
        _ m: DracoCorners,
        _ o: Order,
        _ creases: (
            UnsafeMutablePointer<UInt8>?,
            Int,
            UnsafeMutablePointer<UInt8>?,
            Int,
            UnsafeMutablePointer<UInt8>?,
            Int,
            UnsafeMutablePointer<UInt8>?,
            Int
        ),
        _ low: Int32,
        _ high: Int32
    ) throws {
        let span = high &- low &+ 1
        @inline(__always) func settle(_ idx: Int, _ guess: Int32) {
            let clamped = guess < low ? low : (guess > high ? high : guess)
            var x = clamped &+ v[idx]
            if x > high { x = x &- span } else if x < low { x = x &+ span }
            v[idx] = x
        }
        for k in 0 ..< parts { settle(k, 0) }
        guard count > 1 else { return }

        if method == 0 {
            // Pure delta prediction
            if parts == 3 {
                var idx = 3
                let end = count * 3
                while idx < end {
                    settle(idx, v[idx - 3])
                    settle(idx + 1, v[idx - 2])
                    settle(idx + 2, v[idx - 1])
                    idx += 3
                }
            } else if parts == 1 {
                for i in 1 ..< count { settle(i, v[i - 1]) }
            } else {
                for i in 1 ..< count {
                    let to = i * parts
                    for k in 0 ..< parts { settle(to + k, v[to - parts + k]) }
                }
            }
            return
        }

        let acrossP = m.across, pointP = m.point, valP = o.value, cornerP = o.corner
        let cornerCount = m.cornerCount, valCap = o.valueCap
        let maxRounds = faces * 6

        // Pre-validate `acrossP` and pre-resolve `corner -> valP[pointP[corner]] * parts` once up front
        // so the inner multi-parallelogram loop has zero per-corner bounds checks and 1 indirection instead of 2!
        let cvP = try memory.raw(max(1, cornerCount), as: Int32.self)
        let parts32 = Int32(parts)
        for c in 0 ..< cornerCount {
            let ac = acrossP[c]
            if ac < -1 || Int(ac) >= cornerCount { throw Failure.damaged }
            let pt = Int(pointP[c])
            if pt >= 0 && pt < valCap {
                let vi = valP[pt]
                cvP[c] = vi >= 0 ? vi &* parts32 : Int32.max
            } else {
                cvP[c] = Int32.max
            }
        }

        @inline(__always) func acrossTri(_ c: Int32, _ iParts: Int32) -> (Int, Int, Int)? {
            let x = acrossP[Int(c)]
            if x < 0 { return nil }
            let xi = Int(x)
            let base = (xi / 3) &* 3
            let r = xi &- base
            let x1 = base &+ (r == 2 ? 0 : r &+ 1)
            let x2 = base &+ (r == 0 ? 2 : r &- 1)
            let far = cvP[xi], a = cvP[x1], b = cvP[x2]
            if far < iParts && a < iParts && b < iParts {
                return (Int(far), Int(a), Int(b))
            }
            return nil
        }

        if method == 1 {
            if parts == 3 {
                for i in 1 ..< count {
                    let to = i &* 3, start = cornerP[i]
                    if start >= 0 && Int(start) < cornerCount, let (far, a, b) = acrossTri(start, Int32(to)) {
                        settle(to, v[a] &+ v[b] &- v[far])
                        settle(to + 1, v[a + 1] &+ v[b + 1] &- v[far + 1])
                        settle(to + 2, v[a + 2] &+ v[b + 2] &- v[far + 2])
                    } else {
                        settle(to, v[to - 3])
                        settle(to + 1, v[to - 2])
                        settle(to + 2, v[to - 1])
                    }
                }
            } else if parts == 1 {
                for i in 1 ..< count {
                    let start = cornerP[i]
                    if start >= 0 && Int(start) < cornerCount, let (far, a, b) = acrossTri(start, Int32(i)) {
                        settle(i, v[a] &+ v[b] &- v[far])
                    } else {
                        settle(i, v[i - 1])
                    }
                }
            } else {
                for i in 1 ..< count {
                    let to = i &* parts, start = cornerP[i]
                    if start >= 0 && Int(start) < cornerCount, let (far, a, b) = acrossTri(start, Int32(to)) {
                        for k in 0 ..< parts { settle(to + k, v[a + k] &+ v[b + k] &- v[far + k]) }
                    } else {
                        for k in 0 ..< parts { settle(to + k, v[to - parts + k]) }
                    }
                }
            }
            return
        }

        // method == 4 (constrained multi-parallelogram — primary mode for swisstopo positions)
        var u0 = 0, u1 = 0, u2 = 0, u3 = 0
        let (cr0, cn0, cr1, cn1, cr2, cn2, cr3, cn3) = creases
        for i in 1 ..< count {
            let to = i &* parts, iParts = Int32(to), start = cornerP[i]
            var foundN = 0
            var f0 = (0, 0, 0), f1 = (0, 0, 0), f2 = (0, 0, 0), f3 = (0, 0, 0)
            var c = (start >= 0 && Int(start) < cornerCount) ? start : -1
            var firstDir = true, rounds = 0
            while c >= 0 && rounds < maxRounds {
                rounds &+= 1
                if let t = acrossTri(c, iParts) {
                    switch foundN {
                    case 0: f0 = t
                    case 1: f1 = t
                    case 2: f2 = t
                    default: f3 = t
                    }
                    foundN &+= 1
                    if foundN == 4 { break }
                }
                if firstDir {
                    let o = acrossP[Int(C.nextPos(c))]
                    c = o < 0 ? -1 : C.nextPos(o)
                    if c == start { break }
                    if c < 0 {
                        firstDir = false
                        let o2 = acrossP[Int(C.beforePos(start))]
                        c = o2 < 0 ? -1 : C.beforePos(o2)
                        if c == start { break }
                    }
                } else {
                    let o = acrossP[Int(C.beforePos(c))]
                    c = o < 0 ? -1 : C.beforePos(o)
                    if c == start { break }
                }
            }
            if foundN > 0 {
                let crP: UnsafeMutablePointer<UInt8>?
                let crLen: Int
                var uIdx: Int
                switch foundN {
                case 1: crP = cr0; crLen = cn0; uIdx = u0; u0 += 1
                case 2: crP = cr1; crLen = cn1; uIdx = u1; u1 += 2
                case 3: crP = cr2; crLen = cn2; uIdx = u2; u2 += 3
                default: crP = cr3; crLen = cn3; uIdx = u3; u3 += 4
                }
                guard let cp = crP, uIdx + foundN <= crLen else { memory.bad.pointee = true; throw Failure.damaged }
                var take: Int32 = 0
                if parts == 3 {
                    var s0: Int32 = 0, s1: Int32 = 0, s2: Int32 = 0
                    for k in 0 ..< foundN {
                        if cp[uIdx + k] != 0 { continue }
                        take &+= 1
                        let (far, a, b) = k == 0 ? f0 : (k == 1 ? f1 : (k == 2 ? f2 : f3))
                        s0 = s0 &+ v[a] &+ v[b] &- v[far]
                        s1 = s1 &+ v[a + 1] &+ v[b + 1] &- v[far + 1]
                        s2 = s2 &+ v[a + 2] &+ v[b + 2] &- v[far + 2]
                    }
                    if take > 0 {
                        switch take {
                        case 1: settle(to, s0); settle(to + 1, s1); settle(to + 2, s2)
                        case 2: settle(to, s0 / 2); settle(to + 1, s1 / 2); settle(to + 2, s2 / 2)
                        case 3: settle(to, s0 / 3); settle(to + 1, s1 / 3); settle(to + 2, s2 / 3)
                        default: settle(to, s0 / 4); settle(to + 1, s1 / 4); settle(to + 2, s2 / 4)
                        }
                        continue
                    }
                } else {
                    var s0: Int32 = 0, s1: Int32 = 0, s2: Int32 = 0, s3: Int32 = 0
                    for k in 0 ..< foundN {
                        if cp[uIdx + k] != 0 { continue }
                        take &+= 1
                        let (far, a, b) = k == 0 ? f0 : (k == 1 ? f1 : (k == 2 ? f2 : f3))
                        s0 = s0 &+ v[a] &+ v[b] &- v[far]
                        if parts > 1 { s1 = s1 &+ v[a + 1] &+ v[b + 1] &- v[far + 1] }
                        if parts > 2 { s2 = s2 &+ v[a + 2] &+ v[b + 2] &- v[far + 2] }
                        if parts > 3 { s3 = s3 &+ v[a + 3] &+ v[b + 3] &- v[far + 3] }
                    }
                    if take > 0 {
                        settle(to, s0 / take)
                        if parts > 1 { settle(to + 1, s1 / take) }
                        if parts > 2 { settle(to + 2, s2 / take) }
                        if parts > 3 { settle(to + 3, s3 / take) }
                        continue
                    }
                }
            }
            if parts == 3 {
                settle(to, v[to - 3]); settle(to + 1, v[to - 2]); settle(to + 2, v[to - 1])
            } else {
                for k in 0 ..< parts { settle(to + k, v[to - parts + k]) }
            }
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
    private func plainNumbers(_ a: Attribute, _ count: Int) throws -> UnsafeMutablePointer<Int32> {
        let size: Int
        switch a.type {
        case 1, 2: size = 1
        case 3, 4: size = 2
        case 5, 6, 9: size = 4
        default: size = 0
        }
        let n = count * a.parts
        guard size > 0, n * size <= bytes.left else { throw Failure.damaged }
        let out = try memory.raw(max(1, n), as: Int32.self)
        let src = bytes.p + bytes.at
        switch size {
        case 1:
            for i in 0 ..< n { out[i] = Int32(src[i]) }
        case 2:
            for i in 0 ..<
                n { out[i] = Int32(UInt16(littleEndian: UnsafeRawPointer(src + i * 2).loadUnaligned(as: UInt16.self))) }
        default:
            if a.type == 9 {
                for i in 0 ..< n {
                    let s = UInt32(littleEndian: UnsafeRawPointer(src + i * 4).loadUnaligned(as: UInt32.self))
                    let f = Float(bitPattern: s)
                    out[i] = f.isFinite ? Int32(clamping: Int(max(-1e9, min(1e9, f)).rounded())) : 0
                }
            } else {
                for i in 0 ..< n {
                    out[i] =
                        Int32(bitPattern: UInt32(littleEndian: UnsafeRawPointer(src + i * 4)
                                    .loadUnaligned(as: UInt32.self)))
                }
            }
        }
        bytes.at += n * size
        return out
    }

    // MARK: Symbols

    private func symbolsU32(_ n: Int, _ parts: Int, into out: UnsafeMutablePointer<UInt32>) throws {
        guard n > 0 else { return }
        switch try bytes.byte() {
        case 0:
            var tags = try DracoSymbols(&bytes, length: 5, memory), bits = DracoBits(bytes), i = 0
            while i < n {
                let length = Int(tags.next())
                guard length <= 32 else { throw Failure.damaged }
                if length == 0 {
                    for _ in 0 ..< parts where i < n { out[i] = 0; i += 1 }
                } else {
                    for _ in 0 ..< parts where i < n { out[i] = bits.read(length); i += 1 }
                }
            }
            try bytes.skip(min(bits.bytes, bytes.left))
        case 1:
            let length = try bytes.byte()
            guard (1 ... 18).contains(length) else { throw Failure.damaged }
            var s = try DracoSymbols(&bytes, length: length, memory)
            if let l32 = s.lut32 {
                for i in 0 ..< n { out[i] = s.next12(l32) }
            } else {
                for i in 0 ..< n { out[i] = s.next() }
            }
        default: throw Failure.damaged
        }
    }

    /// Decodes symbols and applies zigzag transform inline without an intermediate buffer.
    private func symbolsZigzag(_ n: Int, _ parts: Int, into out: UnsafeMutablePointer<Int32>) throws {
        guard n > 0 else { return }
        @inline(__always) func unzig(_ s: UInt32) -> Int32 {
            Int32(bitPattern: s >> 1) ^ -Int32(bitPattern: s & 1)
        }
        switch try bytes.byte() {
        case 0:
            var tags = try DracoSymbols(&bytes, length: 5, memory), bits = DracoBits(bytes), i = 0
            let tagLut = tags.lut32
            @inline(__always) func nextLength() throws -> Int {
                let len = Int(tagLut != nil ? tags.next12(tagLut!) : tags.next())
                guard len <= 32 else { throw Failure.damaged }
                return len
            }
            if parts == 3 {
                while i + 3 <= n {
                    let length = try nextLength()
                    if length == 0 {
                        out[i] = 0; out[i + 1] = 0; out[i + 2] = 0
                    } else if length <= 19 {
                        let (s0, s1, s2) = bits.read3(length)
                        out[i] = unzig(s0); out[i + 1] = unzig(s1); out[i + 2] = unzig(s2)
                    } else {
                        out[i] = unzig(bits.read(length))
                        out[i + 1] = unzig(bits.read(length))
                        out[i + 2] = unzig(bits.read(length))
                    }
                    i += 3
                }
            }
            while i < n {
                let length = try nextLength()
                if length == 0 {
                    for _ in 0 ..< parts where i < n { out[i] = 0; i += 1 }
                } else {
                    for _ in 0 ..< parts where i < n { out[i] = unzig(bits.read(length)); i += 1 }
                }
            }
            try bytes.skip(min(bits.bytes, bytes.left))
        case 1:
            let length = try bytes.byte()
            guard (1 ... 18).contains(length) else { throw Failure.damaged }
            var s = try DracoSymbols(&bytes, length: length, memory)
            if let l32 = s.lut32 {
                for i in 0 ..< n { out[i] = unzig(s.next12(l32)) }
            } else {
                for i in 0 ..< n { out[i] = unzig(s.next()) }
            }
        default: throw Failure.damaged
        }
    }

    private func skipSymbols(_ n: Int, _ parts: Int) throws {
        guard n > 0 else { return }
        switch try bytes.byte() {
        case 0:
            var tags = try DracoSymbols(&bytes, length: 5, memory), totalBits = 0, i = 0
            while i < n {
                let length = Int(tags.next())
                guard length <= 32 else { throw Failure.damaged }
                let take = min(parts, n - i)
                totalBits += length * take
                i += take
            }
            try bytes.skip(min((totalBits + 7) >> 3, bytes.left))
        case 1:
            let length = try bytes.byte()
            guard (1 ... 18).contains(length) else { throw Failure.damaged }
            try passSymbols()
        default: throw Failure.damaged
        }
    }

    /// Goes past symbols written with a probability each (mode and bit-length bytes already consumed).
    private func passSymbols() throws {
        let n = try bytes.varint()
        guard n > 0, n / 64 <= bytes.left else { throw Failure.damaged }
        var i = 0
        while i < n {
            let v = try bytes.byte(), kind = v & 3
            if kind == 3 {
                i += (v >> 2) + 1
                guard i <= n else { throw Failure.damaged }
                continue
            }
            try bytes.skip(kind)
            i += 1
        }
        try bytes.skip(try bytes.varint())
    }
}
