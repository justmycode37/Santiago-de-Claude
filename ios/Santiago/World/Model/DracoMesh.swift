import Foundation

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
private nonisolated final class DracoMemory {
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
private nonisolated struct DracoCells<T: ExpressibleByIntegerLiteral> {
    let p: UnsafeMutablePointer<T>
    let count: Int
    fileprivate let bad: UnsafeMutablePointer<Bool>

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

private nonisolated struct DracoBytes {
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
private nonisolated struct DracoBits {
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
private nonisolated struct DracoFlags {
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
private nonisolated struct DracoSymbols {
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
private nonisolated struct DracoCorners {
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

private nonisolated final class DracoDecoder {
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
