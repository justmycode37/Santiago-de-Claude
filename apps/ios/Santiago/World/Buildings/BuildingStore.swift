import CoreLocation
import Metal
import simd

/// The buildings of one cell on the graphics chip.
final class StandingCell {
    let cell: BuildingCell, key: TileKey, frame: LocalFrame
    let head: BuildingMesh.Head, parts: [BuildingMesh.Part], slice: WorldArena.Slice
    /// Where the numbers begin in the slice's buffer.
    let vertices: Int, indices: Int
    /// The same for what is said of each house (`BuildingInfo`): in the cell's own slice, and once that was changed in one of its own (`change`).
    private(set) var infos: (buffer: any MTLBuffer, offset: Int)
    private(set) var changed: WorldArena.Slice?
    /// Whether a frame has read them since they were written last.
    private var isRead = false
    /// At each level.
    let triangles: SIMD4<Int32>
    /// The number of each building.
    let keys: [UInt64]
    /// Where it is, metres from the cell's middle.
    let middles: [SIMD2<Float>]
    /// Which of its parts have roofs without walls.
    let canopies: [Bool]
    var fade = BuildingFade(), hides = false
    /// The station (`WorldOpening.id`) whose levels are known to be under its houses or not.
    var opened = 0
    /// Metres from the eye, and when it was last wanted.
    var away = 0.0, wanted = 0.0
    /// How many read its corners away from the main thread just now, and whether the cell was let go meanwhile (`BuildingStore.floors`).
    fileprivate var readers = 0, isGone = false

    /// nil: a tile that is damaged.
    init?(_ cell: BuildingCell, _ key: TileKey, _ blob: TileBlob, _ slice: WorldArena.Slice) {
        typealias B = BuildingMesh.Block
        guard let head = blob.value(B.head.rawValue, as: BuildingMesh.Head.self) else { return nil }
        let parts = blob.array(B.parts.rawValue, as: BuildingMesh.Part.self)
        func count(_ b: B, _ stride: Int) -> Int {
            blob.size(b.rawValue) / stride
        }
        let (nv, ni, no) = (
            count(.vertices, MemoryLayout<BuildingVertex>.stride),
            count(.indices, 2),
            count(.infos, 16)
        )
        guard !parts.isEmpty, parts.allSatisfy({ p in
            p.vertices.range.upperBound <= nv && p.infos.range.upperBound <= no && [p.near, p.middle, p.far, p.block]
                .allSatisfy { $0.range.upperBound <= ni }
        }) else { return nil }
        (self.cell, self.key, self.head, self.parts, self.slice) = (cell, key, head, parts, slice)
        keys = blob.array(B.keys.rawValue)
        middles = blob.array(B.middles.rawValue)
        guard keys.count == no, middles.count == no else { return nil }
        let infos = blob.array(B.infos.rawValue, as: BuildingInfo.self)
        canopies = parts.map { infos[$0.infos.range].contains { $0.flags & BuildingInfo.canopy != 0 } }
        frame = LocalFrame(cell.middle)
        func at(_ b: B) -> Int {
            slice.offset + blob.offset(b.rawValue)
        }
        (vertices, indices, self.infos) = (at(.vertices), at(.indices), (slice.buffer, at(.infos)))
        triangles = parts.reduce(into: SIMD4()) { $0 &+= SIMD4(
            Int32($1.near.count / 3),
            Int32($1.middle.count / 3),
            Int32($1.far.count / 3),
            Int32($1.block.count / 3)
        ) }
        blob.data.withUnsafeBytes { slice.contents.copyMemory(from: $0.baseAddress!, byteCount: blob.bytes) }
    }

    func span(_ p: BuildingMesh.Part, _ l: BuildingLevel) -> BuildingMesh.Span {
        switch l { case .near: p.near; case .middle: p.middle; case .far: p.far; case .block: p.block }
    }

    /// The box its buildings are in.
    func box(_ f: WorldFrame) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
        let c = SIMD2(frame.x - f.anchor.x, f.anchor.y - frame.y) / f.anchor.metre, r = SIMD2<Double>(head.reach)
        return (
            SIMD3(c.x - r.x, c.y - r.y, f.up(head.level + Double(head.low))),
            SIMD3(c.x + r.x, c.y + r.y, f.up(head.level + Double(head.high)))
        )
    }

    /// Which levels of a station are under each of its houses, a bit for each level: worked out away from the main thread from what the graphics chip has of them.
    @concurrent fileprivate nonisolated static func floors(_ m: Memory, by o: WorldOpening) async -> [UInt32] {
        let base = UnsafeRawPointer(m.slice.buffer.contents()), t = o.from(m.frame)
        let corners = (base + m.vertices).assumingMemoryBound(to: BuildingVertex.self),
            indices = (base + m.indices).assumingMemoryBound(to: UInt16.self)
        var out = [UInt32](repeating: 0, count: m.count)
        for p in m.parts {
            let first = Int(p.vertices.start), last = Int(p.vertices.count), infos = Int(p.infos.start)
            func at(_ i: Int) -> (p: SIMD2<Double>, house: Int)? {
                guard i < last else { return nil }
                let v = corners[first + i]
                return (
                    t.offset + SIMD2(Double(v.x), Double(v.y)) * 0.1 * t.scale,
                    infos + Int(v.building & ~BuildingVertex.foot)
                )
            }
            for k in stride(from: Int(p.near.start), to: Int(p.near.start) + Int(p.near.count) - 2, by: 3) {
                // (a damaged tile)
                guard let a = at(Int(indices[k])), let b = at(Int(indices[k + 1])), let c = at(Int(indices[k + 2])),
                      a.house < out.count else { continue }
                out[a.house] |= o.floors(a.p, b.p, c.p, known: out[a.house])
            }
        }
        return out
    }
    nonisolated fileprivate struct Memory: @unchecked Sendable { let slice: WorldArena.Slice, frame: LocalFrame,
                                                                     parts: [BuildingMesh.Part], vertices: Int,
                                                                     indices: Int, count: Int
    }
    fileprivate var memory: Memory { Memory(
        slice: slice,
        frame: frame,
        parts: parts,
        vertices: vertices,
        indices: indices,
        count: keys.count
    ) }

    // MARK: What is said of its houses

    private var list: UnsafeMutablePointer<BuildingInfo> {
        (infos.buffer.contents() + infos.offset).assumingMemoryBound(to: BuildingInfo.self)
    }
    /// `BuildingInfo.flags` of each.
    var flags: [UInt32] { let l = list; return keys.indices.map { l[$0].flags } }
    /// A frame is drawn with them.
    func bind(_ e: any MTLRenderCommandEncoder, at index: Int) {
        isRead = true
        e.setVertexBuffer(infos.buffer, offset: infos.offset, index: index)
    }
    /// (for the tests: as if one was)
    func read() {
        isRead = true
    }

    /// The levels of a station that reach under each of its houses (`floors`).
    func open(_ floors: [UInt32], _ gpu: WorldGPU) {
        change(
            flags.enumerated().map { i, f in f & 0xffff | (i < floors.count ? floors[i] << 16 : 0) },
            gpu
        )
    }
    /// Sets one of `BuildingInfo`'s flags for the buildings it holds for.
    func mark(_ flag: UInt32, _ gpu: WorldGPU, _ holds: (Int) -> Bool) {
        change(
            flags.enumerated().map { i, f in holds(i) ? f | flag : f & ~flag },
            gpu
        )
    }

    /// What a frame on its way may still read stays as it is: a copy takes its place, and goes itself after the last frame that has it.
    private func change(_ new: [UInt32], _ gpu: WorldGPU) {
        guard new != flags else { return }
        // (without any room for one it is written where it is: a frame may have half of it, which is better than a house in the way for good)
        let bytes = keys.count * MemoryLayout<BuildingInfo>.stride
        if isRead, let copy = gpu.arena.take(bytes) {
            copy.contents.copyMemory(from: list, byteCount: bytes)
            if let changed { gpu.arena.give(changed, after: gpu.ring.frame) }
            (changed, infos, isRead) = (copy, (copy.buffer, copy.offset), false)
        }
        let l = list
        for i in keys.indices { l[i].flags = new[i] }
    }
}

/// The cells that are there, those with nothing in them, and the memory they take.
final class BuildingStore {
    private(set) var sets: BuildingSets
    private(set) var cells: [TileKey: StandingCell] = [:]
    /// Nothing is in them, or another set has their buildings.
    private(set) var empty: Set<TileKey> = []
    private(set) var bytes = 0
    var limit = 96 << 20
    /// Above this, what is further away than `far` and was not wanted for `long` seconds goes: less than `limit` only on an iPhone with little memory.
    var soft = CacheRoom.here.buildings
    static let long = 30.0
    /// So far from the eye nothing is asked for, metres (`BuildingPart.choose`).
    var far = Double.infinity
    var stations: StationBuildings?
    /// What stands in the place of some of them.
    var replacing: [String: Replacing] = [:] {
        didSet {
            replaced = replacing.values.reduce(into: []) { $0.formUnion($1.keys) }
            hide()
        }
    }
    private var replaced: Set<UInt64> = [], renewed: [Footprint] = []
    /// How often each number is there.
    private var there: [UInt64: Int] = [:]
    /// Whose memory the cells are in.
    private weak var gpu: WorldGPU?

    /// Leaves out what something else stands for: by its number, and where not all of the numbers are to be found (the survey may have been
    /// made anew since, with others) by its place, too.
    private func hide() {
        renewed = replacing.values.compactMap { r in r.keys.allSatisfy { there[$0] != nil } ? nil : r.place }
        for c in cells.values { hide(c) }
    }
    private func hide(_ c: StandingCell) {
        let near = renewed.filter { $0.isNear(c.cell.middle, SIMD2<Double>(c.head.reach)) }
        // (most cells have nothing of it, now and before)
        guard let gpu, c.hides || !near.isEmpty || !replaced.isDisjoint(with: c.keys) else { return }
        c.hides = false
        c.mark(BuildingInfo.hidden, gpu) { i in
            let isGone = replaced.contains(c.keys[i]) || !near
                .isEmpty &&
                { let p = c.frame.place(SIMD2<Double>(c.middles[i])); return near.contains { $0.contains(p) } }()
            if isGone { c.hides = true }
            return isGone
        }
    }

    init(sets: BuildingSets) {
        self.sets = sets
    }

    func isKnown(_ k: TileKey) -> Bool {
        cells[k] != nil || empty.contains(k)
    }

    /// - Returns: false: there was no room for it
    func put(_ key: TileKey, _ blob: TileBlob?, _ gpu: WorldGPU, now: Double) -> Bool {
        guard cells[key] == nil, let cell = sets.cell(key) else { return true }
        guard let blob else { nothing(at: key); return true }
        dropFar(blob.bytes, gpu, now: now)
        if bytes + blob.bytes > limit, !drop(bytes + blob.bytes - limit, gpu, now: now) { return false }
        var slice = gpu.arena.take(blob.bytes)
        // (what is dropped now is free in a frame or two: until then there is no room)
        if slice == nil, drop(blob.bytes, gpu, now: now) { slice = gpu.arena.take(blob.bytes) }
        guard let slice else { return false }
        guard let c = StandingCell(cell, key, blob, slice)
        else { gpu.arena.give(slice, after: gpu.ring.frame); nothing(at: key); return true }
        self.gpu = gpu
        if let stations { c.mark(BuildingInfo.station, gpu) { stations.contains(c.keys[$0]) } }
        c.wanted = now
        cells[key] = c
        for k in c.keys { there[k, default: 0] += 1 }
        // (one of the numbers somebody waits for is here: that may put others right)
        if !replacing.isEmpty { if replaced.isDisjoint(with: c.keys) { hide(c) } else { hide() } }
        bytes += slice.bytes
        // The other set has nothing where these stand: that need not be asked for.
        for middle in blob.array(BuildingMesh.Block.middles.rawValue, as: SIMD2<Float>.self) {
            for other in sets.sets where other.level > cell.level {
                if let k = other.cell(at: c.frame.place(SIMD2<Double>(middle))) { nothing(at: TileKey(
                    other.level,
                    Int(k.key.x),
                    Int(k.key.y)
                )) }
            }
        }
        return true
    }

    private func nothing(at k: TileKey) {
        if empty.count > 40_000 { empty = [] }
        empty.insert(k)
    }

    /// Lets cells go that are not drawn, first those nobody has wanted for longest. - Returns: whether it was as much as asked for
    @discardableResult private func drop(_ most: Int, _ gpu: WorldGPU, now: Double) -> Bool {
        var left = most
        for c in cells.values.filter({ $0.fade.isGone(now) }).sorted(by: { $0.wanted < $1.wanted }) {
            guard left > 0 else { break }
            left -= c.slice.bytes
            take(c, gpu)
        }
        return left <= 0
    }

    /// Room for so many bytes below `soft`, as far as what is far away gives it: nothing that would be asked for again from here.
    private func dropFar(_ size: Int, _ gpu: WorldGPU, now: Double) {
        guard soft < limit, bytes + size > soft else { return }
        for c in cells.values
            .filter({ $0.away > far && now - $0.wanted > Self.long && $0.fade.isGone(now) })
            .sorted(by: { $0.wanted < $1.wanted })
        {
            guard bytes + size > soft else { break }
            take(c, gpu)
        }
    }

    private func take(_ c: StandingCell, _ gpu: WorldGPU) {
        cells[c.key] = nil
        for k in c.keys { if let n = there[k], n > 1 { there[k] = n - 1 } else { there[k] = nil } }
        bytes -= c.slice.bytes
        if let changed = c.changed { gpu.arena.give(changed, after: gpu.ring.frame) }
        // (somebody still reads its corners: they are given back once that is done)
        c.isGone = true
        if c.readers == 0 { gpu.arena.give(c.slice, after: gpu.ring.frame) }
    }

    /// Which levels of a station are under each of a cell's houses, a bit for each level: until that is worked out, away from the main thread, nobody else gets the cell's memory.
    /// - Returns: nil: the cell has gone meanwhile
    func floors(of c: StandingCell, by o: WorldOpening, _ gpu: WorldGPU) async -> [UInt32]? {
        guard !c.isGone else { return nil }
        c.readers += 1
        let floors = await StandingCell.floors(c.memory, by: o)
        c.readers -= 1
        guard c.isGone else { return floors }
        if c.readers == 0 { gpu.arena.give(c.slice, after: gpu.ring.frame) }
        return nil
    }

    /// The tiles come from another folder from now on. What stands goes on standing where the cells are the same.
    func move(to new: BuildingSets, _ gpu: WorldGPU) {
        if !new.hasGrid(of: sets) { for c in Array(cells.values) { take(c, gpu) } }
        (sets, empty) = (new, [])
    }

    /// All of them: nobody sees any.
    func clear(_ gpu: WorldGPU) {
        for c in Array(cells.values) { take(c, gpu) }
    }
    /// All that is not drawn.
    func shrink(_ gpu: WorldGPU, now: Double) {
        drop(.max, gpu, now: now)
    }
    func makeRoom(_ size: Int, _ gpu: WorldGPU, now: Double) {
        drop(size, gpu, now: now)
    }
}
