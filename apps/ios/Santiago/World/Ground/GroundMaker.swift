import Compression
import CoreGraphics
import Foundation
import ImageIO
import Metal
import os
import simd

/// Makes the pages of the ground's picture in the background: from swisstopo's aerial pictures, from a disk cache of
/// already-rendered pages (LZ4-compressed), or drawn in parallel from swisstopo's vector tiles in the flat map's own style.
final class GroundMaker {
    enum Kind: Equatable {
        case photo
        /// `decks`: bridges are drawn for themselves.
        case map(dark: Bool, decks: Bool)
        /// Where there is something, and the finest level of pages of it.
        var bounds: MercatorRect {
            self == .photo ? MercatorRect(
                west: LocalFrame.x(4.75),
                north: LocalFrame.y(48.74),
                east: LocalFrame.x(11.60),
                south: LocalFrame.y(45.22)
            ) // (PHOTOS in scripts/build-map-style.mjs)
                : MercatorRect(
                    west: LocalFrame.x(4.6),
                    north: LocalFrame.y(48.5),
                    east: LocalFrame.x(12.2),
                    south: LocalFrame.y(45.0)
                )
        }
        var last: Int { GroundPages.last }
        var look: Int {
            switch self { case .photo: 1; case let .map(dark, decks): 2 + (dark ? 1 : 0) + (decks ? 2 : 0) }
        }
        /// That of the pages above the level from which on bridges are left out.
        var coarse: Int { switch self { case .photo: 1; case let .map(dark, _): 2 + (dark ? 1 : 0) } }
    }

    private final class Tile { let blob: TileBlob; var used: Int; init(_ blob: TileBlob, _ used: Int) {
        (
            self.blob,
            self.used
        ) = (blob, used)
    } }
    /// The tiles as they came, by source and place.
    private var tiles: [TileQueue.Job: Tile] = [:]
    private var nothing: Set<TileQueue.Job> = []
    private var sources: [Int] = []
    private var kind: Kind?
    /// Those a page of `Kind.map(decks: true)` leaves out.
    var decks: BridgeIndex?
    private var wanted: Set<TileQueue.Job> = [], told = 0.0
    private var asked = 0.0, version = 0, seen = -1
    /// The pages the last look was for.
    private var looked = 0
    private var missing: [TileQueue.Job: Float] = [:]
    nonisolated struct SendableBuffer: @unchecked Sendable {
        let buffer: any MTLBuffer
        func copyBytes(_ count: Int) -> Data {
            Data(bytes: buffer.contents(), count: count)
        }
    }
    private var free: [any MTLBuffer] = [], leaving: [(buffer: any MTLBuffer, frame: Int)] = []
    /// Shared `370 KB` ASTC 4×4 staging buffers (4.0× smaller than BGRA8) for fast warm cache unpacks and GPU encode output.
    private var astcFree: [any MTLBuffer] = [], astcLeaving: [(buffer: any MTLBuffer, frame: Int)] = []
    private let returnedASTC = OSAllocatedUnfairLock<[SendableBuffer]>(initialState: [])
    /// Where a page is encoded that is not kept on the disk: only the graphics chip reads it, in the same frame, so one is enough for all of them.
    private var astcPassing: (any MTLBuffer)?
    private(set) var useASTC = false
    private struct ReadyItem {
        var key: TileKey, buffer: any MTLBuffer, rank: Float
        var isPrecompressed: Bool, isInterim: Bool, cacheShelf: TileShelf?, turn: Int
    }
    private var ready: [ReadyItem] = []
    private var making: [TileKey: (task: Task<Void, Never>, isCache: Bool)] = [:]
    private var makingCacheCount = 0, makingDrawCount = 0
    private var packTasks: [UInt64: Task<Void, Never>] = [:]
    private var nextPackID: UInt64 = 0
    /// Grows when all becomes something else: what is still on its way then is of no use.
    private var turn = 0
    /// Parallel drawing workers: each holds up to 2 parsed `VectorTile`s (8 total across 4 workers) so four pages rasterize simultaneously.
    private let drawings = (0 ..< 4).map { _ in GroundDrawing() }
    private var workerLoad = [0, 0, 0, 0]
    /// Disk caches of LZ4-compressed rendered map pages keyed by `Kind.look` / `Kind.coarse` (15 MB per look × 4 = 60 MB; 140 MB base map disk total with 40 MB each for `base` and `relief`).
    private var pageShelves: [Int: TileShelf] = [:]
    private var cacheFolder: URL?
    private var cacheMissed: Set<TileKey> = []
    /// Pending ground wishes captured while a page shelf's background directory scan finishes (~0.2 ms), flushed immediately on MainActor so ground queues before NamePart fills `vectortiles.geo.admin.ch`.
    private var pendingScan: (
        kind: Kind,
        wishes: [GroundPages.Wish],
        hash: Int,
        frameTime: Double,
        count: Int,
        feed: TileFeed,
        turn: Int,
        restCount: Int
    )?
    /// Style-file hashes precomputed off the main thread in `LandPart.build()` so `prepare()` never reads or hashes style JSON.
    var styleHashes: StyleHashes?
    private var warmingStyleHashes = false
    /// Count of opened page cache shelves (exposed for tests).
    var openPageShelfCount: Int { pageShelves.count }
    /// Whether any opened page cache shelf is still completing its initial directory scan (exposed for tests).
    var hasScanningShelf: Bool { pageShelves.values.contains(where: \.isScanning) }
    /// Whether `key` is currently marked as a cache miss (exposed for tests).
    func isCacheMissed(_ key: TileKey) -> Bool {
        cacheMissed.contains(key)
    }
    /// Seconds of a processor each page took, for the numbers.
    private(set) var took: [Double] = []

    /// Of the two styles, and of the tunnels' file: what is painted follows from that, too.
    nonisolated struct StyleHashes: Equatable, Sendable { let light: UInt64, dark: UInt64; var tunnels: UInt64 = 0 }

    private nonisolated static let pageCacheFormatBGRA = 7
    private nonisolated static let pageCacheFormatASTC = 8
    private nonisolated static let rawPageBytes = GroundPages.full * GroundPages.full * 4
    private var pageCacheFormat: Int { useASTC ? Self.pageCacheFormatASTC : Self.pageCacheFormatBGRA }
    private nonisolated static let styleHashCache = OSAllocatedUnfairLock<(
        folder: URL?,
        hashes: StyleHashes
    )?>(initialState: nil)

    /// Fast deterministic FNV-1a hash of raw file bytes in 64-bit chunks.
    nonisolated static func hashData(_ data: Data?) -> UInt64 {
        guard let data else { return 0 }
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        @inline(__always) func mix(_ v: UInt64) {
            h ^= v; h &*= 0x0000_0100_0000_01b3
        }
        mix(UInt64(data.count))
        data.withUnsafeBytes { raw in
            let n = raw.count
            var i = 0
            while i + 8 <= n { mix(raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)); i += 8 }
            while i < n { mix(UInt64(raw[i])); i += 1 }
        }
        return h
    }

    /// Reads and hashes `ground-light.json`, `ground-dark.json` and `tunnels.bin` once off the main thread so `prepare()` never touches these files.
    @concurrent nonisolated static func resolvedStyleHashes() async -> StyleHashes {
        let folder = GroundDrawing.folder
        if let cached = styleHashCache.withLock({ $0 }), cached.folder == folder { return cached.hashes }
        let hashes = StyleHashes(
            light: hashData(GroundDrawing.file("ground-light")),
            dark: hashData(GroundDrawing.file("ground-dark")),
            tunnels: TunnelFile.appFingerprint
        )
        styleHashCache.withLock { $0 = (folder, hashes) }
        return hashes
    }

    /// Deterministic FNV-1a cache version combining format, drawing version, look, precomputed style hash, precomputed bridge fingerprint, and app build.
    nonisolated static func cacheVersion(
        format: Int = pageCacheFormatBGRA,
        drawVersion: Int = GroundDrawing.drawVersion,
        look: Int,
        styleHash: UInt64,
        bridgeFingerprint: UInt64,
        build: String
    ) -> Int {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        @inline(__always) func mix(_ v: UInt64) {
            h ^= v; h &*= 0x0000_0100_0000_01b3
        }
        mix(UInt64(bitPattern: Int64(format)))
        mix(UInt64(bitPattern: Int64(drawVersion)))
        mix(UInt64(bitPattern: Int64(look)))
        mix(styleHash)
        mix(bridgeFingerprint)
        for b in build.utf8 { mix(UInt64(b)) }
        mix(0xff)
        let folded = Int((h ^ (h >> 32)) & 0x7fff_ffff)
        return folded == 0 ? 1 : folded
    }

    /// Convenience overload hashing style buffers directly (for tests).
    nonisolated static func cacheVersion(
        format: Int = pageCacheFormatBGRA,
        drawVersion: Int = GroundDrawing.drawVersion,
        look: Int,
        styleData: [Data],
        bridgeFingerprint: UInt64,
        build: String
    ) -> Int {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for d in styleData { h ^= hashData(d); h &*= 0x0000_0100_0000_01b3 }
        return cacheVersion(
            format: format,
            drawVersion: drawVersion,
            look: look,
            styleHash: h,
            bridgeFingerprint: bridgeFingerprint,
            build: build
        )
    }

    private nonisolated static let appBuild: String = {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "")-\(info?["CFBundleVersion"] as? String ?? "")"
    }()

    func build(_ gpu: WorldGPU, astc: Bool = false) -> Bool {
        useASTC = astc
        if astc {
            // 18 ASTC buffers (370 KB each = 6.7 MB) for fast warm bursts + 8 BGRA8 buffers (8.8 MB) so 4 draw workers never stall behind 6-page hidden batches.
            free = (0 ..< 8).compactMap { _ in gpu.device.makeBuffer(
                length: Self.rawPageBytes,
                options: .storageModeShared
            ) }
            astcFree = (0 ..< 18).compactMap { _ in gpu.device.makeBuffer(
                length: GroundASTC.pageBytes,
                options: .storageModeShared
            ) }
            astcPassing = gpu.device.makeBuffer(length: GroundASTC.pageBytes, options: .storageModePrivate)
            return free.count == 8 && astcFree.count == 18 && astcPassing != nil
        }
        free = (0 ..< 10)
            .compactMap { _ in gpu.device.makeBuffer(length: Self.rawPageBytes, options: .storageModeShared) }
        (astcFree, astcPassing) = ([], nil)
        return free.count == 10
    }

    private func drainReturnedASTC() {
        let back = returnedASTC.withLock { list -> [SendableBuffer] in
            guard !list.isEmpty else { return [] }
            let out = list
            list.removeAll(keepingCapacity: true)
            return out
        }
        for item in back { astcFree.append(item.buffer) }
    }

    /// Returns an ASTC staging buffer from a GPU completion handler safely across threads.
    nonisolated func recycleASTCBuffer(_ wrapped: SendableBuffer) {
        returnedASTC.withLock { $0.append(wrapped) }
    }

    /// Where a page is encoded to. No more memory is ever taken for it: when all buffers are out, as while many pages come and the chip is behind, the page is shown and not kept on the disk.
    /// - Returns: `isKept`: it is the caller's until `recycleASTCBuffer(_:)`, and can be read once the chip is done; otherwise its content lasts until the next page is encoded
    func takeASTCBuffer(toKeep: Bool) -> (buffer: any MTLBuffer, isKept: Bool)? {
        drainReturnedASTC()
        if toKeep, let own = astcFree.popLast() { return (own, true) }
        return astcPassing.map { ($0, false) }
    }
    /// How many buffers wait for a page (for the tests).
    var idleASTCBuffers: Int { drainReturnedASTC(); return astcFree.count }

    /// Persists a GPU-encoded 4-mip ASTC page to its LZ4 disk shelf on a background utility task.
    func saveCompressedPage(_ data: Data, into shelf: TileShelf, key: TileKey, turn expectedTurn: Int) {
        nextPackID &+= 1
        let id = nextPackID
        let task = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let saved = Self.packPage(data, into: shelf, key: key)
            await MainActor.run { [weak self] in
                self?.packTasks[id] = nil
                if saved, self?.turn == expectedTurn { self?.cacheMissed.remove(key) }
            }
        }
        packTasks[id] = task
    }

    /// - Parameter keeping: the tiles stay: light and dark are drawn from the same ones, and who looks at the photos for a moment comes back.
    func clear(keeping: Bool = false) {
        for item in ready {
            if item.isPrecompressed { astcFree.append(item.buffer) } else { free.append(item.buffer) }
        }
        ready = []
        making.values.forEach { $0.task.cancel() }
        making = [:]
        (makingCacheCount, makingDrawCount) = (0, 0)
        workerLoad = [0, 0, 0, 0]
        cacheMissed = []
        pendingScan = nil
        if !keeping {
            packTasks.values.forEach { $0.cancel() }
            packTasks = [:]
            tiles = [:]
            for d in drawings { Task { await d.clear() } }
        }
        turn += 1
        seen = -1
        (wanted, missing) = ([], [:])
        told = 0
    }

    /// The pages will be of another format (`build`): those that were made, and where they are kept, are of no use.
    func startsOver() {
        clear(keeping: true)
        (pageShelves, leaving, astcLeaving) = ([:], [], [])
    }

    private func pageShelf(for kind: Kind, usesDecks: Bool) -> TileShelf? {
        guard kind != .photo, let folder = cacheFolder else { return nil }
        let look = usesDecks ? kind.look : kind.coarse
        if let existing = pageShelves[look] { return existing }
        // Never read or hash style JSON synchronously on the main thread; warm off-main if not precomputed by `LandPart.build()`.
        guard let hashes = styleHashes else {
            if !warmingStyleHashes {
                warmingStyleHashes = true
                Task { [weak self] in
                    let resolved = await Self.resolvedStyleHashes()
                    self?.styleHashes = resolved
                }
            }
            return nil
        }
        let styleHash: UInt64
        switch kind {
        case .photo: return nil
        case let .map(dark, _): styleHash = dark ? hashes.dark : hashes.light
        }
        if usesDecks, decks == nil { return nil }
        let bridges = usesDecks ? (decks?.file.fingerprint ?? 0) ^ hashes.tunnels : 0
        let version = Self.cacheVersion(
            format: pageCacheFormat,
            look: look,
            styleHash: styleHash,
            bridgeFingerprint: bridges,
            build: Self.appBuild
        )
        let shelf = TileShelf(folder: folder, name: "ground-page-\(look)", version: version,
                              limit: 15_000_000)
        { [weak self] in
            Task { @MainActor [weak self] in self?.flushPendingScan() }
        }
        pageShelves[look] = shelf
        return shelf
    }

    private var maxCacheWorkers: Int { useASTC ? 12 : 8 }
    private var hasCacheBuffer: Bool { useASTC ? !astcFree.isEmpty : !free.isEmpty }
    private func popCacheBuffer() -> any MTLBuffer {
        useASTC ? astcFree.removeLast() : free.removeLast()
    }
    private func returnCacheBuffer(_ buffer: any MTLBuffer, precompressed: Bool) {
        if precompressed { astcFree.append(buffer) } else { free.append(buffer) }
    }

    /// Shared page-shelf scan and vector-wish dispatch used by both `prepare` and `flushPendingScan` so rules never drift apart.
    /// - Returns: whether any page shelf is still completing its initial background directory scan
    private func scanAndAsk(
        _ kind: Kind,
        _ wishes: [GroundPages.Wish],
        hash: Int,
        frameTime: Double,
        count: Int,
        feed: TileFeed,
        startCached: Bool
    ) -> Bool {
        drainReturnedASTC()
        missing.removeAll(keepingCapacity: true)
        // Hoist the at-most-two page shelves and scanning state outside the 48-wish loop so Frame 1 avoids repeated lock acquisitions.
        let hasSplitShelves = kind.look != kind.coarse
        let coarseShelf = pageShelf(for: kind, usesDecks: false)
        let fineShelf = hasSplitShelves ? pageShelf(for: kind, usesDecks: true) : coarseShelf
        let coarseScanning = coarseShelf?.isScanning ?? false
        let fineScanning = fineShelf?.isScanning ?? false
        var scanning = false, hasOnDisk = false
        for w in wishes.prefix(48) {
            let usesDecks = hasSplitShelves && w.key.level >= BridgePart.level
            let pageShelf = usesDecks ? fineShelf : coarseShelf
            let shelfScanning = usesDecks ? fineScanning : coarseScanning
            if let pageShelf, !cacheMissed.contains(w.key) {
                if shelfScanning { scanning = true; continue }
                let onDisk = pageShelf.isOnDisk(w.key)
                if onDisk == true {
                    hasOnDisk = true
                    if startCached, hasCacheBuffer, makingCacheCount < maxCacheWorkers, making[w.key] == nil,
                       !ready.contains(where: { $0.key == w.key })
                    {
                        makeFromCache(w.key, w.rank, popCacheBuffer(), pageShelf, feed)
                    }
                    continue
                }
                if onDisk == nil { scanning = true; continue }
            }
            for i in 0 ..< self.count(kind, w.key) {
                let j = need(kind, w.key, i)
                // Rank `relief` behind `base` on `vectortiles.geo.admin.ch` (>= urgentGroundRank) so `base` paints bare ground first without holding back `3d.geo.admin.ch` once `base` finishes.
                let r: Float = (kind != .photo && i == 1) ? max(w.rank + 60, TileQueue.urgentGroundRank + w.rank) : w
                    .rank
                if let t = tiles[j] { t.used = count } else if !nothing.contains(j) { missing[j] = min(
                    missing[j] ?? .infinity,
                    r
                ) }
            }
        }
        if !scanning {
            pendingScan = nil
            (asked, seen, looked) = (frameTime, version, hash)
        } else {
            pendingScan = (kind, wishes, hash, frameTime, count, feed, turn, feed.restCount)
        }
        if !scanning || !missing.isEmpty {
            let keys = Set(missing.keys)
            if keys != wanted || frameTime - told > 1 && !keys.isEmpty {
                (wanted, told) = (keys, frameTime)
                for s in kind == .photo ? sources.prefix(1) : sources.suffix(2) {
                    feed.want(
                        s,
                        missing
                            .compactMap { $0.key.source == s ? TileQueue.Wish(key: $0.key.key, rank: $0.value) : nil }
                    )
                }
            }
        }
        if startCached, hasOnDisk { feed.arrived() }
        return scanning
    }

    /// Immediately dispatches ground vector wishes (or starts warm-cache page unpacks) once a page shelf's initial directory scan finishes (~0.2 ms) instead of waiting for the next frame.
    private func flushPendingScan() {
        guard let pending = pendingScan, pending.turn == turn, self.kind == pending.kind,
              pending.restCount == pending.feed.restCount
        else {
            pendingScan = nil
            return
        }
        _ = scanAndAsk(
            pending.kind,
            pending.wishes,
            hash: pending.hash,
            frameTime: pending.frameTime,
            count: pending.count,
            feed: pending.feed,
            startCached: true
        )
    }

    /// The tiles a page is made of: four photos, or one of the map and one of its relief.
    // (there is no relief worth drawing further out)
    private func count(_ kind: Kind, _ page: TileKey) -> Int {
        kind == .photo ? 4 : page.level < 10 ? 1 : 2
    }
    private func need(_ kind: Kind, _ page: TileKey, _ i: Int) -> TileQueue.Job {
        if kind == .photo { return TileQueue.Job(source: sources[0], key: GroundPages.child(page, i)) }
        return TileQueue.Job(
            source: sources[1 + i],
            key: page.level > 14 ? GroundPages.parent(page, up: Int(page.level) - 14) : page
        )
    }

    /// Pages are being made, or wait to be copied.
    var isAtWork: Bool { !making.isEmpty || !ready.isEmpty }

    /// That page cannot be had for now: one of its tiles was asked for in vain, and it was not drawn at an earlier visit either.
    func lacks(_ kind: Kind, _ page: TileKey, _ feed: TileFeed) -> Bool {
        // (asked for every page that is missing, and those above it, in each frame)
        guard feed.hasFailures, !sources.isEmpty else { return false }
        let isLost = (0 ..< count(kind, page)).contains { i in
            let job = need(kind, page, i)
            return tiles[job] == nil && !nothing.contains(job) && feed.hasFailed(job)
        }
        return isLost && !mayBeKept(kind, page)
    }
    /// It was drawn before and is on the disk, or that is not known yet.
    private func mayBeKept(_ kind: Kind, _ page: TileKey) -> Bool {
        guard kind != .photo, cacheFolder != nil, !cacheMissed.contains(page) else { return false }
        // (no shelf: which bridges it leaves out, or how it is drawn, is being read)
        guard let shelf = shelf(kind, page) else { return true }
        return shelf.isOnDisk(page) != false
    }
    /// Where a page is kept. Those below `BridgePart.level` look the same with and without bridges and share a shelf, also while it is not known which bridges there are.
    private func shelf(_ kind: Kind, _ page: TileKey) -> TileShelf? {
        pageShelf(
            for: kind,
            usesDecks: kind.look != kind.coarse && page.level >= BridgePart.level
        )
    }

    func prepare(
        _ kind: Kind,
        _ wishes: [GroundPages.Wish],
        _ frame: WorldFrame,
        _ world: WorldContext,
        isBusy: Bool,
        forceDue: Bool = false,
        interimAllowed: (TileKey) -> Bool = { _ in false }
    ) -> Bool {
        let feed = world.feed, count = world.gpu.ring.frame
        if feed.isConstrained != world.lean { feed.isConstrained = world.lean }
        if sources.isEmpty {
            cacheFolder = feed.folderURL
            func add(_ s: any TileSource, _ i: Int) {
                // (not the world itself: it owns the feed, which keeps this)
                sources.append(feed.add(s) { [weak self, ring = world.gpu.ring] key, blob in
                    guard let self else { return }
                    let job = TileQueue.Job(source: sources[i], key: key)
                    if let blob { tiles[job] = Tile(blob, ring.frame) } else { nothing.insert(job) }
                    version += 1
                })
            }
            add(PhotoSource(), 0)
            add(VectorSource(name: "base", isGround: true), 1)
            add(VectorSource(name: "relief", isGround: true), 2)
        }
        if self.kind != kind {
            self.kind = kind
            pendingScan = nil
            for s in sources { feed.want(s, []) }
        }
        // (the graphics chip is done with these)
        drainReturnedASTC()
        for i in leaving.indices.reversed()
            where leaving[i].frame <= world.gpu.ring.finished { free.append(leaving.remove(at: i).buffer) }
        for i in astcLeaving.indices.reversed()
            where astcLeaving[i].frame <= world.gpu.ring.finished { astcFree.append(astcLeaving.remove(at: i).buffer) }

        // (what nobody wants any more is given up)
        for (k, entry) in making where !wishes.contains(where: { $0.key == k }) { entry.task.cancel() }
        var hash = Hasher()
        for w in wishes.prefix(48) { hash.combine(w.key) }
        let now = hash.finalize(), isNew = seen != version || looked != now
        // If the camera moved since a deferred shelf scan started, drop the stale pending scan so it never dispatches an old view's tiles.
        if let pending = pendingScan, pending.hash != now { pendingScan = nil }

        let maxDrawWorkers = 4
        if (hasCacheBuffer && makingCacheCount < maxCacheWorkers) ||
            (!free.isEmpty && makingDrawCount < maxDrawWorkers)
        {
            for w in wishes {
                let canCache = hasCacheBuffer && makingCacheCount < maxCacheWorkers
                let canDraw = !free.isEmpty && makingDrawCount < maxDrawWorkers
                if !canCache && !canDraw { break }
                if making[w.key] != nil || ready.contains(where: { $0.key == w.key }) { continue }
                let pageShelf = shelf(kind, w.key)
                if let pageShelf, !cacheMissed.contains(w.key), pageShelf.isOnDisk(w.key) != false {
                    if canCache { makeFromCache(w.key, w.rank, popCacheBuffer(), pageShelf, feed) }
                    continue
                }
                if canDraw {
                    let tileCount = self.count(kind, w.key)
                    let haveAll = (0 ..< tileCount)
                        .allSatisfy { let j = need(kind, w.key, $0); return tiles[j] != nil || nothing.contains(j) }
                    if haveAll {
                        let worker = pickWorker(for: w.key)
                        make(
                            kind,
                            w.key,
                            w.rank,
                            free.removeLast(),
                            feed,
                            worker: worker,
                            pageShelf: pageShelf,
                            isInterim: false
                        )
                    } else if kind != .photo, tileCount == 2, interimAllowed(w.key) {
                        let baseJob = need(kind, w.key, 0)
                        if tiles[baseJob] != nil || nothing.contains(baseJob) {
                            let worker = pickWorker(for: w.key)
                            make(
                                kind,
                                w.key,
                                w.rank,
                                free.removeLast(),
                                feed,
                                worker: worker,
                                pageShelf: nil,
                                isInterim: true
                            )
                        }
                    }
                }
            }
        }

        let due = forceDue || seen != version || (isNew && (frame.time - asked > 0.08 || wanted.isEmpty))
        var scanning = false
        if due, !isBusy {
            scanning = scanAndAsk(
                kind,
                wishes,
                hash: now,
                frameTime: frame.time,
                count: count,
                feed: feed,
                startCached: false
            )
            if tiles
                .count >
                400
            {
                for (k, _) in tiles.sorted(by: { $0.value.used < $1.value.used })
                    .prefix(tiles.count - 300) { tiles[k] = nil }
            }
        }
        if (due && isBusy) || scanning { return true }
        if isNew, !due { world.soon(0.09) }
        // (a buffer that comes back when its frame is done may be what the next page waits for)
        return (!leaving.isEmpty || !astcLeaving.isEmpty) && !wishes.isEmpty
    }

    private func pickWorker(for key: TileKey) -> Int {
        let k = key.level > 14 ? GroundPages.parent(key, up: Int(key.level) - 14) : key
        let preferred = Int(UInt(bitPattern: Int(k.x) &* 73856093 ^ Int(k.y) &* 19349663) % UInt(drawings.count))
        if workerLoad[preferred] == 0 { return preferred }
        return workerLoad.indices.min { workerLoad[$0] < workerLoad[$1] } ?? preferred
    }

    /// Collects all ready pages that are still wished into `out` (highest priority first) and returns stale buffers to their pool in a single pass.
    func collectReady(_ wishes: [GroundPages.Wish], into out: inout [TileKey]) {
        out.removeAll(keepingCapacity: true)
        guard !ready.isEmpty else { return }
        if ready.count > 1 { ready.sort { $0.rank < $1.rank } }
        var kept = 0
        for i in ready.indices {
            let item = ready[i]
            if wishes.contains(where: { $0.key == item.key }) {
                ready[kept] = item
                kept += 1
                out.append(item.key)
            } else {
                returnCacheBuffer(item.buffer, precompressed: item.isPrecompressed)
            }
        }
        if kept < ready.count { ready.removeLast(ready.count - kept) }
    }

    /// Whether a currently ready page holds pre-encoded 4-mip ASTC bytes ready for a single direct blit.
    func isReadyPrecompressed(_ key: TileKey) -> Bool {
        ready.first(where: { $0.key == key })?.isPrecompressed ?? false
    }

    /// The next page that is ready and still wanted, highest priority first (used by unit tests).
    func next(_ wishes: [GroundPages.Wish]) -> (key: TileKey, buffer: any MTLBuffer)? {
        var keys: [TileKey] = []
        collectReady(wishes, into: &keys)
        guard let first = keys.first, let item = ready.first(where: { $0.key == first }) else { return nil }
        return (item.key, item.buffer)
    }

    struct ReadyTake {
        let buffer: any MTLBuffer
        let isPrecompressed: Bool
        let isInterim: Bool
        let cacheShelf: TileShelf?
        let turn: Int
    }

    /// Claims a ready page's staging buffer and metadata for GPU upload in `frame`.
    func takeReadyInfo(_ key: TileKey, frame: Int) -> ReadyTake? {
        guard let i = ready.firstIndex(where: { $0.key == key }) else { return nil }
        let item = ready.remove(at: i)
        if item.isPrecompressed { astcLeaving.append((item.buffer, frame)) }
        else { leaving.append((item.buffer, frame)) }
        return ReadyTake(
            buffer: item.buffer,
            isPrecompressed: item.isPrecompressed,
            isInterim: item.isInterim,
            cacheShelf: item.cacheShelf,
            turn: item.turn
        )
    }

    /// Claims a ready page's staging buffer for GPU copy in `frame`; returns nil if it is no longer ready.
    func takeReady(_ key: TileKey, frame: Int) -> (any MTLBuffer)? {
        takeReadyInfo(key, frame: frame)?.buffer
    }

    nonisolated struct Memory: @unchecked Sendable { let to: UnsafeMutableRawPointer }

    private func makeFromCache(
        _ key: TileKey,
        _ rank: Float,
        _ buffer: any MTLBuffer,
        _ shelf: TileShelf,
        _ feed: TileFeed
    ) {
        let to = Memory(to: buffer.contents()), turn = turn, restCount = feed.restCount, isASTC = useASTC
        let expectedBytes = isASTC ? GroundASTC.pageBytes : Self.rawPageBytes
        makingCacheCount += 1
        let task = Task {
            let (ok, seconds) = await Self.unpackPage(shelf, key, to, expectedBytes: expectedBytes)
            let isWhole = !Task.isCancelled
            if turn == self.turn {
                making[key] = nil
                makingCacheCount = max(0, makingCacheCount - 1)
            }
            if turn == self.turn, isWhole, ok {
                if took.count < 1000 { took.append(seconds) }
                ready.append(ReadyItem(
                    key: key,
                    buffer: buffer,
                    rank: rank,
                    isPrecompressed: isASTC,
                    isInterim: false,
                    cacheShelf: nil,
                    turn: turn
                ))
                if feed.restCount == restCount { feed.arrived() }
                return
            }
            returnCacheBuffer(buffer, precompressed: isASTC)
            if turn == self.turn, isWhole, !ok {
                cacheMissed.insert(key)
                version += 1
            }
            // Wake a frame when a staging buffer returns unless the feed has since rested.
            if feed.restCount == restCount { feed.arrived() }
        }
        making[key] = (task, true)
    }

    private func make(
        _ kind: Kind,
        _ key: TileKey,
        _ rank: Float,
        _ buffer: any MTLBuffer,
        _ feed: TileFeed,
        worker: Int,
        pageShelf: TileShelf?,
        isInterim: Bool
    ) {
        let to = Memory(to: buffer.contents()), turn = turn, drawing = drawings[worker], bridges = decks,
            isASTC = useASTC
        workerLoad[worker] += 1
        makingDrawCount += 1
        var photos: [(blob: TileBlob, x: Int, y: Int)] = [], needed: [TileBlob?] = []
        if kind == .photo {
            for y in -1 ... 2 { for x in -1 ... 2 {
                // (the corners' few pixels are the edges' too)
                if x == -1 || x == 2, y == -1 || y == 2 { continue }
                if let t = tiles[TileQueue.Job(
                    source: sources[0],
                    key: TileKey(Int(key.level) + 1, Int(key.x) * 2 + x, Int(key.y) * 2 + y)
                )] { photos.append((t.blob, x, y)) }
            } }
        } else { needed = (0 ..< count(kind, key)).map { i in
            (isInterim && i == 1) ? nil : tiles[need(kind, key, i)]?.blob
        } }
        let cacheShelf = (!isInterim && pageShelf != nil && needed.allSatisfy { $0 != nil }) ? pageShelf : nil
        let needsRopes = kind != .photo && key.level > GroundPages.cableways
        let cachedRopes = needsRopes ? CablewayRopes.shared.index : nil
        let task = Task {
            // (which cableways hang in the air is read once, in a few hundredths of a second)
            var ropes = cachedRopes
            if needsRopes, ropes == nil { await CablewayRopes.shared.load(); ropes = CablewayRopes.shared.index }
            let (seconds, rawCopy) = await Self.renderPage(
                kind,
                key,
                drawing: drawing,
                bridges: bridges,
                ropes: ropes,
                photos: photos,
                needed: needed,
                to: to,
                shouldCopy: !isASTC && cacheShelf != nil
            )
            let isWhole = !Task.isCancelled
            if isWhole, took.count < 1000 { took.append(seconds) }
            if turn == self.turn {
                making[key] = nil
                makingDrawCount = max(0, makingDrawCount - 1)
                workerLoad[worker] = max(0, workerLoad[worker] - 1)
            }
            if turn == self.turn, isWhole {
                ready.append(ReadyItem(
                    key: key,
                    buffer: buffer,
                    rank: rank,
                    isPrecompressed: false,
                    isInterim: isInterim,
                    cacheShelf: isASTC ? cacheShelf : nil,
                    turn: turn
                ))
                if let rawCopy, let cacheShelf {
                    saveCompressedPage(rawCopy, into: cacheShelf, key: key, turn: turn)
                }
            } else {
                free.append(buffer)
            }
            feed.arrived()
        }
        making[key] = (task, false)
    }

    @concurrent private nonisolated static func renderPage(
        _ kind: Kind, _ key: TileKey, drawing: GroundDrawing, bridges: BridgeIndex?, ropes: CablewayIndex?,
        photos: [(blob: TileBlob, x: Int, y: Int)], needed: [TileBlob?],
        to: Memory, shouldCopy: Bool
    ) async -> (Double, Data?) {
        let seconds: Double
        switch kind {
        case .photo: seconds = await GroundDrawing.photos(photos, to)
        case let .map(dark, decks): seconds = await drawing.map(
                key,
                dark: dark,
                decks: decks ? bridges : nil,
                ropes: ropes,
                tunnels: decks ? TunnelIndex.app : nil,
                base: needed.first ?? nil,
                relief: needed.count > 1 ? needed[1] : nil,
                to
            )
        }
        let copy = (shouldCopy && !Task.isCancelled) ? Data(bytes: to.to, count: Self.rawPageBytes) : nil
        return (seconds, copy)
    }

    @concurrent private nonisolated static func unpackPage(
        _ shelf: TileShelf,
        _ key: TileKey,
        _ memory: Memory,
        expectedBytes: Int
    ) async -> (Bool, Double) {
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let kept = shelf.read(key)
        guard case let .tile(blob) = kept else {
            if case .broken = kept { shelf.remove(key) }
            return (false, 0)
        }
        let ok = blob.read(0, as: UInt8.self) { src -> Bool in
            guard let base = src.baseAddress, !src.isEmpty else { return false }
            let n = compression_decode_buffer(
                memory.to.assumingMemoryBound(to: UInt8.self),
                expectedBytes,
                base,
                src.count,
                nil,
                COMPRESSION_LZ4
            )
            return n == expectedBytes
        }
        if !ok { shelf.remove(key) }
        return (ok, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9)
    }

    @discardableResult private nonisolated static func packPage(_ raw: Data, into shelf: TileShelf,
                                                                key: TileKey) -> Bool
    {
        guard !Task.isCancelled else { return false }
        let capacity = raw.count + 65536
        var dst = [UInt8](repeating: 0, count: capacity)
        let n = raw.withUnsafeBytes { src in
            dst.withUnsafeMutableBufferPointer { out in
                guard let s = src.baseAddress, let d = out.baseAddress else { return 0 }
                return compression_encode_buffer(
                    d,
                    capacity,
                    s.assumingMemoryBound(to: UInt8.self),
                    src.count,
                    nil,
                    COMPRESSION_LZ4
                )
            }
        }
        guard n > 0, !Task.isCancelled else { return false }
        var w = TileBlob.Writer()
        w.add(Array(dst.prefix(n)))
        guard let blob = try? w.blob(), !Task.isCancelled else { return false }
        shelf.writeAsync(key, blob)
        return true
    }
}

/// swisstopo's aerial pictures, 256 pixels wide, kept as they come: packed they are a tenth of the size.
nonisolated struct PhotoSource: TileSource {
    let name = "photo", version = 1, networkHost = "wmts.geo.admin.ch"
    let limit = 200_000_000, maxBytes = 2_000_000
    var countsTowardUpload: Bool { false }
    var isGround: Bool { true }
    /// (400: outside Switzerland)
    let empty: Set<Int> = [204, 400, 403, 404]
    func proof(_ key: TileKey) -> URL? {
        url(TileKey(7, 66, 45))
    }
    func url(_ k: TileKey)
        -> URL?
    {
        URL(
            string: "https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/\(k.level)/\(k.x)/\(k.y).jpeg"
        )
    }
    /// Pixels a side: unpacked it is as large as its head says, however small the file.
    static let sides = 1 ... 2048

    /// Opens a JPEG header and checks that its pixel dimensions lie within `sides` before any pixel decode.
    static func imageSource(_ data: Data) -> CGImageSource? {
        guard data.starts(with: [0xff, 0xd8]),
              let picture = CGImageSourceCreateWithData(data as CFData, nil),
              let head = CGImageSourceCopyPropertiesAtIndex(picture, 0, nil) as? [CFString: Any],
              let width = head[kCGImagePropertyPixelWidth] as? Int,
              let height = head[kCGImagePropertyPixelHeight] as? Int,
              sides.contains(width), sides.contains(height) else { return nil }
        return picture
    }

    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
        // (only the head is read here)
        guard Self.imageSource(data) != nil else { throw TileBlob.Failure.damaged }
        var w = TileBlob.Writer()
        w.add([UInt8](data))
        return try w.blob()
    }
}

/// swisstopo's vector tiles, the same as the flat map's: "base" or "relief". What neither the ground nor its names need is left out (their own shading), the rest kept packed.
nonisolated struct VectorSource: TileSource {
    let name: String, version = 3, networkHost = "vectortiles.geo.admin.ch"
    /// 40 MB each for `base` and `relief` vector tiles + 15 MB × 4 rendered-page cache looks in `GroundMaker` = 140 MB base map disk budget. Max real `.pbf` ~616 KB -> 4 MB cap.
    let limit = 40_000_000, maxBytes = 4_000_000
    let isGround: Bool
    var countsTowardUpload: Bool { false }
    /// `vectortiles.geo.admin.ch` serves `.pbf` with `Content-Encoding: gzip` (~2:1).
    var isCompressedOnWire: Bool { true }
    /// Bundled coarse `z6..z8` overview is served locally whenever absent from disk (never written into `TileShelf` so a newer disk tile always wins).
    var cachesInside: Bool { false }
    let overview: GroundOverview?
    init(name: String, isGround: Bool = false, overview: GroundOverview? = GroundOverview.app) {
        (self.name, self.isGround, self.overview) = (name, isGround, (isGround && name == "base") ? overview : nil)
    }
    func hasInside(_ key: TileKey) -> Bool {
        isGround && name == "base" && overview?.contains(key) == true
    }
    func inside(_ key: TileKey) -> Data? {
        (isGround && name == "base") ? overview?.tile(key) : nil
    }
    private static let names: Set<String> = [
        "landcover",
        "landuse",
        "water",
        "waterway",
        "transportation",
        "building",
        "building_ln",
        "contour_line",
        "aeroway",
        "construct",
        "boundary",
        "park",
        "hachure",
        "scree",
        "place",
        "mountain_peak",
        "water_name",
        "poi",
        "transportation_name",
        "area_name",
        "aerodrome_label",
        "spot_elevation"
    ]
    func proof(_ key: TileKey)
        -> URL?
    {
        URL(string: "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.\(name).vt/v1.0.0/tiles.json")
    }
    func url(_ k: TileKey)
        -> URL?
    {
        URL(
            string: "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.\(name).vt/v1.0.0/\(k.level)/\(k.x)/\(k.y).pbf"
        )
    }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
        guard !data.isEmpty else { return nil }
        let data = try VectorTile.only(Self.names, of: data)
        var w = TileBlob.Writer()
        w.add([UInt8](try (data as NSData).compressed(using: .lzfse) as Data))
        return try w.blob()
    }
    static func tile(_ blob: TileBlob, names: Set<String>, points: Bool = false) -> VectorTile? {
        let packed = blob.read(0, as: UInt8.self) { Data($0) }
        return (try? (packed as NSData).decompressed(using: .lzfse) as Data).flatMap { try? VectorTile(
            $0,
            names: names,
            points: points
        ) }
    }
}
