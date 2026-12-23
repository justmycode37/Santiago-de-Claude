import CoreLocation
import simd

/// The buildings of one cell on the graphics chip.
final class StandingCell {
    let cell: BuildingCell, key: TileKey, frame: LocalFrame
    let head: BuildingMesh.Head, parts: [BuildingMesh.Part], slice: WorldArena.Slice
    /// Where the numbers begin in the slice's buffer.
    let vertices: Int, indices: Int, infos: Int
    /// At each level.
    let triangles: SIMD4<Int32>
    /// The number of each building.
    let keys: [UInt64]
    /// Where it is, metres from the cell's middle.
    let middles: [SIMD2<Float>]
    /// Which of its parts have roofs without walls.
    let canopies: [Bool]
    var fade = BuildingFade(), hides = false
    /// Metres from the eye, and when it was last wanted.
    var away = 0.0, wanted = 0.0

    nonisolated struct Prepared: Sendable {
        let cell: BuildingCell, key: TileKey, frame: LocalFrame
        let head: BuildingMesh.Head, parts: [BuildingMesh.Part]
        let verticesOffset: Int, indicesOffset: Int, infosOffset: Int
        let triangles: SIMD4<Int32>, keys: [UInt64], middles: [SIMD2<Float>], canopies: [Bool]
        let otherEmpty: [TileKey]
    }

    /// nil: a tile that is damaged.
    init?(_ cell: BuildingCell, _ key: TileKey, _ blob: TileBlob, _ slice: WorldArena.Slice) {
        typealias B = BuildingMesh.Block
        guard let head = blob.value(B.head.rawValue, as: BuildingMesh.Head.self) else { return nil }
        let parts = blob.array(B.parts.rawValue, as: BuildingMesh.Part.self)
        func count(_ b: B, _ stride: Int) -> Int { blob.size(b.rawValue) / stride }
        let (nv, ni, no) = (count(.vertices, MemoryLayout<BuildingVertex>.stride), count(.indices, 2), count(.infos, 16))
        guard !parts.isEmpty, parts.allSatisfy({ p in
            p.vertices.range.upperBound <= nv && p.infos.range.upperBound <= no && [p.near, p.middle, p.far, p.block].allSatisfy { $0.range.upperBound <= ni }
        }) else { return nil }
        (self.cell, self.key, self.head, self.parts, self.slice) = (cell, key, head, parts, slice)
        keys = blob.array(B.keys.rawValue)
        middles = blob.array(B.middles.rawValue)
        guard keys.count == no, middles.count == no else { return nil }
        let infos = blob.array(B.infos.rawValue, as: BuildingInfo.self)
        canopies = parts.map { infos[$0.infos.range].contains { $0.flags & BuildingInfo.canopy != 0 } }
        frame = LocalFrame(cell.middle)
        func at(_ b: B) -> Int { slice.offset + blob.offset(b.rawValue) }
        (vertices, indices, self.infos) = (at(.vertices), at(.indices), at(.infos))
        triangles = parts.reduce(into: SIMD4()) { $0 &+= SIMD4(Int32($1.near.count / 3), Int32($1.middle.count / 3), Int32($1.far.count / 3), Int32($1.block.count / 3)) }
        blob.data.withUnsafeBytes { slice.contents.copyMemory(from: $0.baseAddress!, byteCount: blob.bytes) }
    }

    init(_ p: Prepared, slice: WorldArena.Slice) {
        (cell, key, frame, head, parts, self.slice) = (p.cell, p.key, p.frame, p.head, p.parts, slice)
        vertices = slice.offset + p.verticesOffset
        indices = slice.offset + p.indicesOffset
        infos = slice.offset + p.infosOffset
        (triangles, keys, middles, canopies) = (p.triangles, p.keys, p.middles, p.canopies)
    }

    func span(_ p: BuildingMesh.Part, _ l: BuildingLevel) -> BuildingMesh.Span {
        switch l { case .near: p.near; case .middle: p.middle; case .far: p.far; case .block: p.block }
    }

    /// The box its buildings are in.
    func box(_ f: WorldFrame) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
        let c = SIMD2(frame.x - f.anchor.x, f.anchor.y - frame.y) / f.anchor.metre, r = SIMD2<Double>(head.reach)
        return (SIMD3(c.x - r.x, c.y - r.y, f.up(head.level + Double(head.low))), SIMD3(c.x + r.x, c.y + r.y, f.up(head.level + Double(head.high))))
    }

    /// Sets one of `BuildingInfo`'s flags for the buildings it holds for.
    func mark(_ flag: UInt32, _ holds: (UInt64) -> Bool) { mark(flag) { holds(keys[$0]) } }
    func mark(_ flag: UInt32, one holds: (Int) -> Bool) {
        let list = (slice.buffer.contents() + infos).assumingMemoryBound(to: BuildingInfo.self)
        for i in keys.indices {
            let isOne = holds(i)
            if isOne != (list[i].flags & flag != 0) { list[i].flags ^= flag }
        }
    }
}

/// The cells that are there, those with nothing in them, and the memory they take.
final class BuildingStore {
    private(set) var sets: BuildingSets
    private(set) var cells: [TileKey: StandingCell] = [:]
    /// Nothing is in them, or another set has their buildings.
    private(set) var empty: Set<TileKey> = []
    private var busy: Set<TileKey> = []
    private(set) var bytes = 0
    var limit = 96 << 20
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
    private var generation = 0

    /// Leaves out what something else stands for: by its number, and where not all of the numbers are to be found (the survey may have been
    /// made anew since, with others) by its place, too.
    private func hide() {
        renewed = replacing.values.compactMap { r in r.keys.allSatisfy { there[$0] != nil } ? nil : r.place }
        for c in cells.values { hide(c) }
    }
    private func hide(_ c: StandingCell) {
        let near = renewed.filter { $0.isNear(c.cell.middle, SIMD2<Double>(c.head.reach)) }
        // (most cells have nothing of it, now and before)
        guard c.hides || !near.isEmpty || !replaced.isDisjoint(with: c.keys) else { return }
        c.hides = false
        c.mark(BuildingInfo.hidden, one: { i in
            let isGone = replaced.contains(c.keys[i]) || !near.isEmpty && { let p = c.frame.place(SIMD2<Double>(c.middles[i])); return near.contains { $0.contains(p) } }()
            if isGone { c.hides = true }
            return isGone
        })
    }

    init(sets: BuildingSets) { self.sets = sets }

    func isKnown(_ k: TileKey) -> Bool { cells[k] != nil || empty.contains(k) || busy.contains(k) }
    var hasPending: Bool { !busy.isEmpty }

    private nonisolated struct Destination: @unchecked Sendable { let contents: UnsafeMutableRawPointer }

    /// - Returns: false: there was no room for it
    func put(_ key: TileKey, _ blob: TileBlob?, _ gpu: WorldGPU, now: Double, done: (() -> Void)? = nil) -> Bool {
        guard cells[key] == nil, !busy.contains(key), let cell = sets.cell(key) else { return true }
        guard let blob else { nothing(at: key); return true }
        if bytes + blob.bytes > limit, !drop(bytes + blob.bytes - limit, gpu, now: now) { return false }
        var slice = gpu.arena.take(blob.bytes)
        // (what is dropped now is free in a frame or two: until then there is no room)
        if slice == nil, drop(blob.bytes, gpu, now: now) { slice = gpu.arena.take(blob.bytes) }
        guard let slice else { return false }

        if WorldLoadMode.legacy || done == nil {
            guard let c = StandingCell(cell, key, blob, slice) else { gpu.arena.give(slice, after: gpu.ring.frame); nothing(at: key); return true }
            if let stations { c.mark(BuildingInfo.station, stations.contains) }
            c.wanted = now
            cells[key] = c
            for k in c.keys { there[k, default: 0] += 1 }
            // (one of the numbers somebody waits for is here: that may put others right)
            if !replacing.isEmpty { if replaced.isDisjoint(with: c.keys) { hide(c) } else { hide() } }
            bytes += slice.bytes
            // The other set has nothing where these stand: that need not be asked for.
            for middle in blob.array(BuildingMesh.Block.middles.rawValue, as: SIMD2<Float>.self) {
                for other in sets.sets where other.level > cell.level {
                    if let k = other.cell(at: c.frame.place(SIMD2<Double>(middle))) { nothing(at: TileKey(other.level, Int(k.key.x), Int(k.key.y))) }
                }
            }
            return true
        }

        // Fast path: validate, copy into shared GPU memory, and mark station flags off the main thread.
        busy.insert(key)
        bytes += slice.bytes
        let dst = Destination(contents: slice.contents), gen = generation
        let stations = stations, sets = sets
        Task { [weak self] in
            let prepared = await Self.prepareOffMain(cell, key, blob, dst, stations: stations, sets: sets)
            guard let self else {
                gpu.arena.give(slice, after: gpu.ring.frame)
                return
            }
            self.busy.remove(key)
            guard gen == self.generation, let prepared else {
                self.bytes -= slice.bytes
                gpu.arena.give(slice, after: gpu.ring.frame)
                if gen == self.generation { self.nothing(at: key) }
                done?()
                return
            }
            let c = StandingCell(prepared, slice: slice)
            c.wanted = now
            self.cells[key] = c
            for k in c.keys { self.there[k, default: 0] += 1 }
            if !self.replacing.isEmpty { if self.replaced.isDisjoint(with: c.keys) { self.hide(c) } else { self.hide() } }
            for k in prepared.otherEmpty { self.nothing(at: k) }
            done?()
        }
        return true
    }

    @concurrent private nonisolated static func prepareOffMain(
        _ cell: BuildingCell, _ key: TileKey, _ blob: TileBlob, _ dst: Destination,
        stations: StationBuildings?, sets: BuildingSets
    ) async -> StandingCell.Prepared? {
        typealias B = BuildingMesh.Block
        guard let head = blob.value(B.head.rawValue, as: BuildingMesh.Head.self) else { return nil }
        let parts = blob.array(B.parts.rawValue, as: BuildingMesh.Part.self)
        func count(_ b: B, _ stride: Int) -> Int { blob.size(b.rawValue) / stride }
        let (nv, ni, no) = (count(.vertices, MemoryLayout<BuildingVertex>.stride), count(.indices, 2), count(.infos, 16))
        guard !parts.isEmpty, parts.allSatisfy({ p in
            p.vertices.range.upperBound <= nv && p.infos.range.upperBound <= no && [p.near, p.middle, p.far, p.block].allSatisfy { $0.range.upperBound <= ni }
        }) else { return nil }
        let keys: [UInt64] = blob.array(B.keys.rawValue)
        let middles: [SIMD2<Float>] = blob.array(B.middles.rawValue)
        guard keys.count == no, middles.count == no else { return nil }
        let infos = blob.array(B.infos.rawValue, as: BuildingInfo.self)
        let canopies = parts.map { infos[$0.infos.range].contains { $0.flags & BuildingInfo.canopy != 0 } }
        let frame = LocalFrame(cell.middle)
        let verticesOffset = blob.offset(B.vertices.rawValue)
        let indicesOffset = blob.offset(B.indices.rawValue)
        let infosOffset = blob.offset(B.infos.rawValue)
        let triangles = parts.reduce(into: SIMD4<Int32>()) {
            $0 &+= SIMD4(Int32($1.near.count / 3), Int32($1.middle.count / 3), Int32($1.far.count / 3), Int32($1.block.count / 3))
        }
        blob.data.withUnsafeBytes { dst.contents.copyMemory(from: $0.baseAddress!, byteCount: blob.bytes) }
        if let stations {
            let list = (dst.contents + infosOffset).assumingMemoryBound(to: BuildingInfo.self)
            for (i, k) in keys.enumerated() where stations.contains(k) { list[i].flags |= BuildingInfo.station }
        }
        var otherEmpty: [TileKey] = []
        let higherSets = sets.sets.filter { $0.level > cell.level }
        if !higherSets.isEmpty {
            for middle in middles {
                let place = frame.place(SIMD2<Double>(middle))
                for other in higherSets {
                    if let k = other.cell(at: place) { otherEmpty.append(TileKey(other.level, Int(k.key.x), Int(k.key.y))) }
                }
            }
        }
        return StandingCell.Prepared(cell: cell, key: key, frame: frame, head: head, parts: parts,
                                     verticesOffset: verticesOffset, indicesOffset: indicesOffset, infosOffset: infosOffset,
                                     triangles: triangles, keys: keys, middles: middles, canopies: canopies, otherEmpty: otherEmpty)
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

    private func take(_ c: StandingCell, _ gpu: WorldGPU) {
        cells[c.key] = nil
        for k in c.keys { if let n = there[k], n > 1 { there[k] = n - 1 } else { there[k] = nil } }
        bytes -= c.slice.bytes
        gpu.arena.give(c.slice, after: gpu.ring.frame)
    }

    /// The tiles come from another folder from now on. What stands goes on standing where the cells are the same.
    func move(to new: BuildingSets, _ gpu: WorldGPU) {
        if !new.hasGrid(of: sets) {
            generation += 1
            for c in Array(cells.values) { take(c, gpu) }
        }
        (sets, empty) = (new, [])
    }

    /// All that is not drawn.
    func shrink(_ gpu: WorldGPU, now: Double) { drop(.max, gpu, now: now) }
}
