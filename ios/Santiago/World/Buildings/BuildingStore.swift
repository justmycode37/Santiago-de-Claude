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
    /// Which of its parts have roofs without walls.
    let canopies: [Bool]
    var fade = BuildingFade()
    /// Metres from the eye, and when it was last wanted.
    var away = 0.0, wanted = 0.0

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
        guard keys.count == no else { return nil }
        let infos = blob.array(B.infos.rawValue, as: BuildingInfo.self)
        canopies = parts.map { infos[$0.infos.range].contains { $0.flags & BuildingInfo.canopy != 0 } }
        frame = LocalFrame(cell.middle)
        func at(_ b: B) -> Int { slice.offset + blob.offset(b.rawValue) }
        (vertices, indices, self.infos) = (at(.vertices), at(.indices), at(.infos))
        triangles = parts.reduce(into: SIMD4()) { $0 &+= SIMD4(Int32($1.near.count / 3), Int32($1.middle.count / 3), Int32($1.far.count / 3), Int32($1.block.count / 3)) }
        blob.data.withUnsafeBytes { slice.contents.copyMemory(from: $0.baseAddress!, byteCount: blob.bytes) }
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
    func mark(_ flag: UInt32, _ holds: (UInt64) -> Bool) {
        let list = (slice.buffer.contents() + infos).assumingMemoryBound(to: BuildingInfo.self)
        for (i, k) in keys.enumerated() {
            let isOne = holds(k)
            if isOne != (list[i].flags & flag != 0) { list[i].flags ^= flag }
        }
    }
}

/// The cells that are there, those with nothing in them, and the memory they take.
final class BuildingStore {
    let sets: BuildingSets
    private(set) var cells: [TileKey: StandingCell] = [:]
    /// Nothing is in them, or another set has their buildings.
    private(set) var empty: Set<TileKey> = []
    private(set) var bytes = 0
    var limit = 96 << 20
    var stations: StationBuildings?
    /// The buildings landmarks stand for.
    var replaced: Set<UInt64> = [] {
        didSet {
            let changed = replaced.symmetricDifference(oldValue)
            for c in cells.values where c.keys.contains(where: changed.contains) { c.mark(BuildingInfo.hidden, replaced.contains) }
        }
    }

    init(sets: BuildingSets) { self.sets = sets }

    func isKnown(_ k: TileKey) -> Bool { cells[k] != nil || empty.contains(k) }

    /// - Returns: false: there was no room for it
    func put(_ key: TileKey, _ blob: TileBlob?, _ gpu: WorldGPU, now: Double) -> Bool {
        guard cells[key] == nil, let cell = sets.cell(key) else { return true }
        guard let blob else { nothing(at: key); return true }
        while bytes + blob.bytes > limit { guard drop(gpu, now: now) else { return false } }
        var slice = gpu.arena.take(blob.bytes)
        while slice == nil, drop(gpu, now: now) { slice = gpu.arena.take(blob.bytes) }
        guard let slice else { return false }
        guard let c = StandingCell(cell, key, blob, slice) else { gpu.arena.give(slice, after: gpu.ring.frame); nothing(at: key); return true }
        if let stations { c.mark(BuildingInfo.station, stations.contains) }
        if !replaced.isEmpty { c.mark(BuildingInfo.hidden, replaced.contains) }
        c.wanted = now
        cells[key] = c
        bytes += slice.bytes
        // The other set has nothing where these stand: that need not be asked for.
        for middle in blob.array(BuildingMesh.Block.middles.rawValue, as: SIMD2<Float>.self) {
            for other in sets.sets where other.level > cell.level {
                if let k = other.cell(at: c.frame.place(SIMD2<Double>(middle))) { nothing(at: TileKey(other.level, Int(k.key.x), Int(k.key.y))) }
            }
        }
        return true
    }

    private func nothing(at k: TileKey) {
        if empty.count > 40_000 { empty = [] }
        empty.insert(k)
    }

    /// Lets the cell go that nobody has wanted for longest. - Returns: false: all are being drawn
    private func drop(_ gpu: WorldGPU, now: Double) -> Bool {
        guard let c = cells.values.filter({ $0.fade.isGone(now) }).min(by: { $0.wanted < $1.wanted }) else { return false }
        cells[c.key] = nil
        bytes -= c.slice.bytes
        gpu.arena.give(c.slice, after: gpu.ring.frame)
        return true
    }

    /// All that is not drawn.
    func shrink(_ gpu: WorldGPU, now: Double) { while drop(gpu, now: now) {} }
}
