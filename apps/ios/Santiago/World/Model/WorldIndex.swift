import Compression
import Foundation
import os

/// Bundled tile-availability index for Switzerland (`Resources/Data/Map/world-index.bin`, built by `apps/ios/scripts/make-world-index.py`).
/// Tells the 3D world in O(1) which building, tree, and terrain tiles actually exist on swisstopo's servers so missing tiles are never requested.
nonisolated final class WorldIndex: Sendable {
    private enum Kind: UInt32 { case sb3 = 1, sb2 = 2, trees = 3, land = 4 }

    private struct Section: Sendable {
        let kind: Kind, tag: Int, level: Int, rawSize: Int, range: Range<Int>
    }

    struct LandTable: Sendable {
        let x0: Int, y0: Int, w: Int, h: Int
        let flags: [UInt32]
        let offsets: [UInt32]
        /// Packed 4 × UInt32 per rect: startX, startY, endX, endY (inclusive), sorted by startY per bucket/level slice.
        let rects: [UInt32]
        /// Prefix max of endY within each bucket/level slice for O(log N) binary-search lookup.
        let prefixMaxEndY: [UInt32]

        init?(_ raw: [UInt8]) {
            guard raw.count >= 16 else { return nil }
            func u32(_ byteOffset: Int) -> UInt32 {
                raw
                    .withUnsafeBytes {
                        UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self))
                    }
            }
            let x0 = Int(u32(0)), y0 = Int(u32(4)), w = Int(u32(8)), h = Int(u32(12))
            guard w > 0, h > 0, w <= 1024, h <= 1024 else { return nil }
            let buckets = w * h
            let flagsBytes = buckets * 4
            let offsetsCount = buckets * 8 + 1
            let offsetsBytes = offsetsCount * 4
            let headerEnd = 16 + flagsBytes + offsetsBytes
            guard raw.count >= headerEnd else { return nil }
            let flags = (0 ..< buckets).map { u32(16 + $0 * 4) }
            let offsets = (0 ..< offsetsCount).map { u32(16 + flagsBytes + $0 * 4) }
            let totalRects = Int(offsets[offsetsCount - 1])
            guard raw.count == headerEnd + totalRects * 16 else { return nil }
            var rects = (0 ..< (totalRects * 4)).map { u32(headerEnd + $0 * 4) }
            var prefixMaxEndY = [UInt32](repeating: 0, count: totalRects)
            for slot in 0 ..< (offsetsCount - 1) {
                let from = Int(offsets[slot]), to = Int(offsets[slot + 1])
                guard from < to else { continue }
                if to - from > 1 {
                    var slice: [(UInt32, UInt32, UInt32, UInt32)] = []
                    slice.reserveCapacity(to - from)
                    for i in from ..< to {
                        let o = i * 4
                        slice.append((rects[o], rects[o + 1], rects[o + 2], rects[o + 3]))
                    }
                    slice.sort { ($0.1, $0.0) < ($1.1, $1.0) }
                    for (idx, r) in slice.enumerated() {
                        let o = (from + idx) * 4
                        rects[o] = r.0; rects[o + 1] = r.1; rects[o + 2] = r.2; rects[o + 3] = r.3
                    }
                }
                var bestEndY: UInt32 = 0
                for i in from ..< to {
                    bestEndY = max(bestEndY, rects[i * 4 + 3])
                    prefixMaxEndY[i] = bestEndY
                }
            }
            (self.x0, self.y0, self.w, self.h, self.flags, self.offsets, self.rects, self.prefixMaxEndY) = (
                x0,
                y0,
                w,
                h,
                flags,
                offsets,
                rects,
                prefixMaxEndY
            )
        }

        func contains(_ k: TileKey) -> Bool {
            let level = Int(k.level)
            guard (10 ... 18).contains(level), k.x >= 0, k.y >= 0 else { return false }
            let shift = level - 10
            let bx = Int(k.x) >> shift - x0, by = Int(k.y) >> shift - y0
            guard bx >= 0, bx < w, by >= 0, by < h else { return false }
            let b = by * w + bx
            guard flags[b] & 1 != 0 else { return false }
            if level == 10 { return true }
            let slot = b * 8 + (level - 11)
            let from = Int(offsets[slot]), to = Int(offsets[slot + 1])
            guard from < to else { return false }
            let x = UInt32(k.x), y = UInt32(k.y)
            // Binary search first rect whose prefixMaxEndY >= y, then scan only rects with startY <= y.
            var lo = from, hi = to
            while lo < hi {
                let mid = (lo + hi) >> 1
                if prefixMaxEndY[mid] < y { lo = mid + 1 } else { hi = mid }
            }
            var i = lo
            while i < to {
                let o = i * 4
                if rects[o + 1] > y { break }
                if x >= rects[o] && x <= rects[o + 2] && y <= rects[o + 3] { return true }
                i += 1
            }
            return false
        }
    }

    private struct Cache {
        var bitmaps: [Kind: [UInt8]?] = [:]
        var land: LandTable?
        var landLoaded = false
        var warmTask: Task<Void, Never>?
        var warmRuns = 0
    }

    /// Exact terrain `layer.json` version stamped into `world-index.bin`; any newer terrain version bypasses the index.
    static let landVersion = "1.43646.0"

    private let data: Data
    private let sections: [Kind: Section]
    private let cache = OSAllocatedUnfairLock(initialState: Cache())
    /// Number of times the shared warm pass has executed (exposed for tests; always <= 1).
    var warmRunCount: Int { cache.withLock { $0.warmRuns } }

    init?(_ data: Data) {
        guard data.count >= 16, data.starts(with: Array("SNWI".utf8)) else { return nil }
        func u32(_ o: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt32.self)) }
        }
        guard u32(4) == 1 else { return nil }
        let count = Int(u32(8))
        guard count > 0, count <= 32, data.count >= 16 + count * 24 else { return nil }
        var map: [Kind: Section] = [:]
        for i in 0 ..< count {
            let o = 16 + i * 24
            guard let kind = Kind(rawValue: u32(o)) else { continue }
            let tag = Int(u32(o + 4)), level = Int(u32(o + 8)), rawSize = Int(u32(o + 12)), at = Int(u32(o + 16)),
                packed = Int(u32(o + 20))
            guard rawSize > 0, rawSize <= 16 << 20, at >= 16 + count * 24, at + packed <= data.count else { return nil }
            map[kind] = Section(kind: kind, tag: tag, level: level, rawSize: rawSize, range: at ..< at + packed)
        }
        (self.data, self.sections) = (data, map)
    }

    /// Inflates all bundled availability sections off the main thread once via a single shared Task so cold start never decompresses sections twice in parallel.
    func warm() async {
        await sharedWarmTask().value
    }

    private func sharedWarmTask() -> Task<Void, Never> {
        cache.withLock { c in
            if let existing = c.warmTask { return existing }
            let t = Task.detached(priority: .userInitiated) { [self] in self.warmSync() }
            c.warmTask = t
            return t
        }
    }

    private func warmInBackground() {
        _ = sharedWarmTask()
    }

    private func warmSync() {
        cache.withLock { $0.warmRuns += 1 }
        for (kind, section) in sections {
            if kind == .land {
                let already = cache.withLock { $0.landLoaded }
                if !already {
                    let loaded = inflate(section).flatMap(LandTable.init)
                    cache.withLock { c in
                        if !c.landLoaded { c.land = loaded; c.landLoaded = true }
                    }
                }
            } else {
                let already = cache.withLock { $0.bitmaps[kind] != nil }
                if !already {
                    let side = 1 << section.level
                    let raw = inflate(section).flatMap { $0.count == side * side / 8 ? $0 : nil }
                    cache.withLock { c in
                        if c.bitmaps[kind] == nil { c.bitmaps[kind] = raw }
                    }
                }
            }
        }
    }

    private func inflate(_ s: Section) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: s.rawSize)
        let decoded = data.withUnsafeBytes { all in
            out.withUnsafeMutableBufferPointer { dst in
                guard let src = all.baseAddress, let to = dst.baseAddress else { return 0 }
                return compression_decode_buffer(
                    to,
                    s.rawSize,
                    src.assumingMemoryBound(to: UInt8.self) + s.range.lowerBound,
                    s.range.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        return decoded == s.rawSize ? out : nil
    }

    private func bitmap(_ kind: Kind, expectedTag: Int) -> ([UInt8], side: Int)? {
        guard let s = sections[kind], s.tag == expectedTag else { return nil }
        let side = 1 << s.level
        if let entry = cache.withLock({ $0.bitmaps[kind] }) {
            return entry.map { ($0, side) }
        }
        if Thread.isMainThread {
            warmInBackground()
            return nil
        }
        let raw = inflate(s).flatMap { $0.count == side * side / 8 ? $0 : nil }
        cache.withLock { c in if c.bitmaps[kind] == nil { c.bitmaps[kind] = raw } }
        return raw.map { ($0, side) }
    }

    /// Whether a building cell exists in the bundled index for `day`; nil when the index does not cover `day` or `set`.
    func hasBuilding(set: String, day: Int, x: Int, y: Int) -> Bool? {
        let kind: Kind
        switch set {
        case "sb3_0": kind = .sb3
        case "sb2_0": kind = .sb2
        default: return nil
        }
        guard let (bits, side) = bitmap(kind, expectedTag: day) else { return nil }
        guard x >= 0, x < side, y >= 0, y < side else { return false }
        let idx = y * side + x
        return bits[idx >> 3] & (1 << (idx & 7)) != 0
    }

    /// Whether a vegetation tile exists in the bundled index.
    func hasTree(x: Int, y: Int, day: Int = 20250728) -> Bool? {
        guard let (bits, side) = bitmap(.trees, expectedTag: day) else { return nil }
        guard x >= 0, x < side, y >= 0, y < side else { return false }
        let idx = y * side + x
        return bits[idx >> 3] & (1 << (idx & 7)) != 0
    }

    /// Returns the warmed terrain availability table for lock-free repeated queries within one `LandTree.choose` pass; nil if unwarmed or mismatched.
    func landTable(day: Int = 20250101, version: String = landVersion) -> LandTable? {
        guard version == Self.landVersion, let s = sections[.land], s.tag == day else { return nil }
        let loadedState: (loaded: Bool, table: LandTable?) = cache.withLock { ($0.landLoaded, $0.land) }
        if loadedState.loaded { return loadedState.table }
        if Thread.isMainThread {
            warmInBackground()
            return nil
        }
        let loaded = inflate(s).flatMap(LandTable.init)
        cache.withLock { c in
            if !c.landLoaded { c.land = loaded; c.landLoaded = true }
        }
        return loaded
    }

    /// Whether a terrain tile at levels 10…18 exists in the bundled index; nil outside those levels or if `day` or `version` differs.
    func hasLand(_ k: TileKey, day: Int = 20250101, version: String = landVersion) -> Bool? {
        guard k.level >= 10, k.level <= 18 else { return nil }
        return landTable(day: day, version: version)?.contains(k)
    }

    /// The app's bundled index, mapped into memory and warmed off the main thread; nil when not present.
    static let app: WorldIndex? = {
        let idx = (Bundle.main.url(forResource: "world-index", withExtension: "bin", subdirectory: "Data/Map")
            ?? Bundle.main.url(forResource: "world-index", withExtension: "bin")
            ?? ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            .map { URL(filePath: $0 + "/Map/world-index.bin") })
            .flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }.flatMap(WorldIndex.init)
        idx?.warmInBackground()
        return idx
    }()
}
