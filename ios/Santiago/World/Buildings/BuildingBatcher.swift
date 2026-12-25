import Foundation
import Metal
import simd

/// Manages cached GPU super-cell batches (`BuildingBatch`) for `BuildingPart`, merging 4×4 groups of settled
/// coarse-LOD building cells off the main thread into one `WorldArena.Slice` per super-cell.
final class BuildingBatcher {
    final class Ready {
        let key: BuildingBatch.Key
        let memberKeys: [TileKey]
        let memberSet: Set<TileKey>
        let skippedKeys: Set<TileKey>
        let replacings: Int
        let frame: LocalFrame
        let level: Double
        let low: Float, high: Float
        let reach: SIMD2<Float>
        let slice: WorldArena.Slice
        let vertices: Int, infos: Int, indices: Int
        let indexCount: Int, triangles: Int, isNarrow: Bool
        var usedFrame = 0

        init(built: BuildingBatch.Built, replacings: Int, slice: WorldArena.Slice, vertices: Int, infos: Int, indices: Int) {
            self.key = built.key
            self.memberKeys = built.mergedKeys
            self.memberSet = Set(built.mergedKeys)
            self.skippedKeys = built.skippedKeys
            self.replacings = replacings
            self.frame = built.frame
            self.level = built.level
            self.low = built.low
            self.high = built.high
            self.reach = built.reach
            self.slice = slice
            self.vertices = vertices
            self.infos = infos
            self.indices = indices
            self.indexCount = built.triangles * 3
            self.triangles = built.triangles
            self.isNarrow = built.isNarrow
        }

        @inline(__always) func box(_ f: WorldFrame) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
            let c = SIMD2(frame.x - f.anchor.x, f.anchor.y - frame.y) / f.anchor.metre
            let r = SIMD2<Double>(reach)
            return (SIMD3(c.x - r.x, c.y - r.y, f.up(level + Double(low))), SIMD3(c.x + r.x, c.y + r.y, f.up(level + Double(high))))
        }
    }

    private final class Bucket {
        var cells: [StandingCell] = []
        init() { cells.reserveCapacity(64) }
    }

    private(set) var batches: [BuildingBatch.Key: Ready] = [:]
    private(set) var bytes = 0
    private var building: Set<BuildingBatch.Key> = []
    /// Remembers `(replacings, sortedKeys)` that produced no mergeable batch (e.g. all canopies/hidden/out-of-range) so we never retry in a loop.
    private var unmergeable: [BuildingBatch.Key: (replacings: Int, keys: [TileKey])] = [:]
    private var generation = 0
    /// Called on main actor whenever a new batch is installed so `BuildingPart` can widen `crowd` with the freed draw calls.
    var onInstalled: () -> Void = {}
    /// Memory cap for cached merged super-cells (12 MB: holds all coarse LODs for Zürich/Bern combined).
    var limit = 12 << 20
    private static let maxParallel = 2

    /// Reusable grouping buckets (reference type avoids Dictionary CoW copies — zero per-frame allocations).
    private var groups: [BuildingBatch.Key: Bucket] = [:]
    private var activeGroupKeys: [BuildingBatch.Key] = []
    private var tempKeys: [TileKey] = []

    func collect(
        cells: [TileKey: StandingCell],
        now: Double,
        replacings: Int,
        gpu: WorldGPU,
        feed: TileFeed,
        outBatches: inout [Ready],
        outUnbatched: inout [StandingCell],
        outCanopyFromBatched: inout [(cell: StandingCell, level: BuildingLevel)]
    ) {
        outBatches.removeAll(keepingCapacity: true)
        outUnbatched.removeAll(keepingCapacity: true)
        outCanopyFromBatched.removeAll(keepingCapacity: true)

        for k in activeGroupKeys { groups[k]?.cells.removeAll(keepingCapacity: true) }
        activeGroupKeys.removeAll(keepingCapacity: true)

        for c in cells.values {
            guard !c.fade.isGone(now) else { continue }
            if let l = c.fade.level, !c.fade.isMoving(now), BuildingBatch.isBatchable(l) {
                let bk = BuildingBatch.key(for: c.key, lod: l)
                let bucket: Bucket
                if let existing = groups[bk] {
                    bucket = existing
                } else {
                    bucket = Bucket()
                    groups[bk] = bucket
                }
                if bucket.cells.isEmpty { activeGroupKeys.append(bk) }
                bucket.cells.append(c)
            } else {
                outUnbatched.append(c)
            }
        }

        let frameNum = gpu.ring.frame
        var launchedThisCall = 0
        for bk in activeGroupKeys {
            guard let bucket = groups[bk], !bucket.cells.isEmpty else { continue }
            let members = bucket.cells
            if members.count < 2 {
                outUnbatched.append(contentsOf: members)
                continue
            }
            if let ready = batches[bk], ready.replacings == replacings, subsetMatches(ready: ready, members: members) {
                ready.usedFrame = frameNum
                outBatches.append(ready)
                let lod = BuildingLevel(rawValue: Int(bk.lod)) ?? .block
                var extras = 0
                for c in members {
                    if ready.memberSet.contains(c.key) {
                        if hasCanopy(c) { outCanopyFromBatched.append((c, lod)) }
                    } else {
                        outUnbatched.append(c)
                        if !ready.skippedKeys.contains(c.key) { extras += 1 }
                    }
                }
                // Only refresh an already-working super-cell when enough extra cells arrived so panning/turning never thrashes rebuilds.
                if extras >= 4, launchedThisCall == 0, building.isEmpty, !building.contains(bk), !isKnownUnmergeable(bk, members: members, replacings: replacings) {
                    launchBuild(key: bk, members: members, replacings: replacings, gpu: gpu, feed: feed)
                    launchedThisCall += 1
                }
            } else {
                outUnbatched.append(contentsOf: members)
                if launchedThisCall < Self.maxParallel, building.count < Self.maxParallel, !building.contains(bk), !isKnownUnmergeable(bk, members: members, replacings: replacings) {
                    launchBuild(key: bk, members: members, replacings: replacings, gpu: gpu, feed: feed)
                    launchedThisCall += 1
                }
            }
        }
    }

    @inline(__always) private func hasCanopy(_ c: StandingCell) -> Bool {
        for has in c.canopies where has { return true }
        return false
    }

    /// True when every cell baked into `ready` is still present in `members` (allows reusing a ready super-cell even if 1–3 new cells arrived).
    @inline(__always) private func subsetMatches(ready: Ready, members: [StandingCell]) -> Bool {
        guard members.count >= ready.memberKeys.count else { return false }
        var matched = 0
        for c in members where ready.memberSet.contains(c.key) { matched += 1 }
        return matched == ready.memberKeys.count
    }

    private func isKnownUnmergeable(_ key: BuildingBatch.Key, members: [StandingCell], replacings: Int) -> Bool {
        guard let u = unmergeable[key], u.replacings == replacings, u.keys.count == members.count else { return false }
        tempKeys.removeAll(keepingCapacity: true)
        for c in members { tempKeys.append(c.key) }
        tempKeys.sort(by: BuildingBatch.less)
        return tempKeys == u.keys
    }

    private func launchBuild(key: BuildingBatch.Key, members: [StandingCell], replacings: Int, gpu: WorldGPU, feed: TileFeed) {
        guard let lod = BuildingLevel(rawValue: Int(key.lod)) else { return }
        building.insert(key)
        let gen = generation
        let vStride = MemoryLayout<BuildingVertex>.stride
        let oStride = MemoryLayout<BuildingInfo>.stride
        var inputs: [BuildingBatch.CellInput] = []
        var sortedKeys: [TileKey] = []
        inputs.reserveCapacity(members.count)
        sortedKeys.reserveCapacity(members.count)
        for c in members {
            sortedKeys.append(c.key)
            let vEnd = c.parts.reduce(0) { max($0, Int($1.vertices.range.upperBound)) }
            let oEnd = c.parts.reduce(0) { max($0, Int($1.infos.range.upperBound)) }
            let iEnd = c.parts.reduce(0) { max($0, Int(c.span($1, lod).range.upperBound)) }
            guard vEnd > 0, oEnd > 0, iEnd >= 3 else { continue }
            let base = c.slice.buffer.contents()
            let vData = Data(bytes: base + c.vertices, count: vEnd * vStride)
            let oData = Data(bytes: base + c.infos, count: oEnd * oStride)
            let iData = Data(bytes: base + c.indices, count: iEnd * 2)
            inputs.append(BuildingBatch.CellInput(
                cellKey: c.key, frame: c.frame, level: c.head.level,
                low: c.head.low, high: c.head.high, reach: c.head.reach,
                parts: c.parts, verticesData: vData, infosData: oData, indicesData: iData
            ))
        }
        sortedKeys.sort(by: BuildingBatch.less)
        Task { [weak self] in
            let built = await Self.buildOffMain(key: key, lod: lod, inputs: inputs)
            guard let self else { return }
            self.building.remove(key)
            guard self.generation == gen else { return }
            if let built {
                self.unmergeable[key] = nil
                self.install(built, replacings: replacings, gpu: gpu)
                self.onInstalled()
                feed.arrived()
            } else {
                self.unmergeable[key] = (replacings, sortedKeys)
            }
        }
    }

    @concurrent private nonisolated static func buildOffMain(key: BuildingBatch.Key, lod: BuildingLevel, inputs: [BuildingBatch.CellInput]) async -> BuildingBatch.Built? {
        BuildingBatch.merge(key: key, lod: lod, inputs: inputs)
    }

    private func install(_ built: BuildingBatch.Built, replacings: Int, gpu: WorldGPU) {
        func align256(_ n: Int) -> Int { (n + 255) & ~255 }
        let vBytes = built.vertices.count * MemoryLayout<BuildingVertex>.stride
        let oBytes = built.infos.count * MemoryLayout<BuildingInfo>.stride
        let iBytes = built.isNarrow ? built.indices16.count * 2 : built.indices32.count * 4
        let oOff = align256(vBytes)
        let iOff = align256(oOff + oBytes)
        let total = iOff + iBytes
        guard total > 0 else { return }

        if let old = batches.removeValue(forKey: built.key) {
            bytes -= old.slice.bytes
            gpu.arena.give(old.slice, after: gpu.ring.frame)
        }
        while bytes + total > limit, dropOldest(gpu) {}
        guard bytes + total <= limit, let slice = gpu.arena.take(total) else { return }
        let dst = slice.contents
        built.vertices.withUnsafeBytes { if let p = $0.baseAddress { dst.copyMemory(from: p, byteCount: vBytes) } }
        built.infos.withUnsafeBytes { if let p = $0.baseAddress { (dst + oOff).copyMemory(from: p, byteCount: oBytes) } }
        if built.isNarrow {
            built.indices16.withUnsafeBytes { if let p = $0.baseAddress { (dst + iOff).copyMemory(from: p, byteCount: iBytes) } }
        } else {
            built.indices32.withUnsafeBytes { if let p = $0.baseAddress { (dst + iOff).copyMemory(from: p, byteCount: iBytes) } }
        }
        let ready = Ready(
            built: built, replacings: replacings, slice: slice,
            vertices: slice.offset, infos: slice.offset + oOff, indices: slice.offset + iOff
        )
        ready.usedFrame = gpu.ring.frame
        batches[built.key] = ready
        bytes += slice.bytes
    }

    @discardableResult private func dropOldest(_ gpu: WorldGPU) -> Bool {
        guard let old = batches.min(by: { $0.value.usedFrame < $1.value.usedFrame }),
              old.value.usedFrame < gpu.ring.frame - 4 else { return false }
        batches[old.key] = nil
        bytes -= old.value.slice.bytes
        gpu.arena.give(old.value.slice, after: gpu.ring.frame)
        return true
    }

    func invalidate(_ gpu: WorldGPU) {
        generation &+= 1
        unmergeable.removeAll(keepingCapacity: true)
        for b in batches.values { gpu.arena.give(b.slice, after: gpu.ring.frame) }
        batches.removeAll(keepingCapacity: true)
        bytes = 0
    }

    func shrink(_ gpu: WorldGPU, isSeen: Bool) {
        if !isSeen {
            invalidate(gpu)
            return
        }
        let cutoff = gpu.ring.frame - 4
        var dead: [BuildingBatch.Key] = []
        for (k, b) in batches where b.usedFrame < cutoff { dead.append(k) }
        for k in dead {
            if let b = batches.removeValue(forKey: k) {
                bytes -= b.slice.bytes
                gpu.arena.give(b.slice, after: gpu.ring.frame)
            }
        }
    }

    func makeRoom(_ target: Int, _ gpu: WorldGPU) {
        var freed = 0
        while freed < target {
            guard let old = batches.min(by: { $0.value.usedFrame < $1.value.usedFrame }),
                  old.value.usedFrame < gpu.ring.frame - 2 else { break }
            batches[old.key] = nil
            bytes -= old.value.slice.bytes
            freed += old.value.slice.bytes
            gpu.arena.give(old.value.slice, after: gpu.ring.frame)
        }
    }
}
