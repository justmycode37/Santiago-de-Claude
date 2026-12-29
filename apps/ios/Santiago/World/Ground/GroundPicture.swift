import CoreLocation
import Foundation
import Metal
import os
import QuartzCore
import simd

/// The ground's picture: a fixed number of pages in one texture array, and the table that says where each is (`GroundPages`). The land and the roofs read
/// it through `GroundShader`.
final class GroundPicture {
    /// Pixels of the screen a pixel of the ground may cover.
    var sharp = 2.0
    /// Bytes of all pages, taken at the start.
    let memory: Int

    private(set) var pages: GroundPages
    private var texture: (any MTLTexture)?
    private var views: [any MTLTexture] = []
    /// What compresses fresh pages; those from the disk are compressed already (`getEncoder`).
    private var astc: GroundASTC?
    private let maker = GroundMaker()
    /// Whether this GPU uses 4×4 ASTC compressed ground pages (4× larger VRAM pool, pre-mipped warm blits).
    private(set) var isASTC = false
    private var offset = 0
    /// What the pages show; nil: nothing yet.
    private var kind: GroundMaker.Kind?
    /// The pages this frame copies, and their layers.
    private var coming: [(key: TileKey, layer: Int)] = []
    /// Scratch buffer of ready page keys sorted by priority for this frame's copy loop.
    private var readyKeys: [TileKey] = []
    /// Adaptive per-frame copy cap: starts conservatively at 2 for BGRA8 and grows up to 6;
    /// fresh ASTC pages (3 encoders each) upload 1 per frame and pre-mipped 370 KB ASTC warm blits cap at 2, both bounded by `encodeBudget` in `before()`.
    static let minBatch = 1, startBatch = 2, maxBatch = 6
    static let astcFreshMaxBatch = 1, astcWarmStartBatch = 2, astcWarmMaxBatch = 2
    /// Main-thread ceiling (seconds) for scheduling extra copies beyond the first in a single frame, for extra page height lookups beyond the per-frame floor,
    /// and for encoding extra Metal blit/compute passes inside `before()` (4 ms while the 3D world is still hidden at `blend == 0`, 1.5 ms once shown).
    static let defaultCopyPrepBudget = 0.00015, defaultHeightPrepBudget = 0.00015, defaultEncodeBudget = 0.0015,
               defaultHiddenEncodeBudget = 0.004
    /// Overridable by tests so batching, encode deferral, and cold-height progress do not depend on wall-clock load.
    var copyPrepBudget = GroundPicture.defaultCopyPrepBudget
    var heightPrepBudget = GroundPicture.defaultHeightPrepBudget
    var encodeBudget = GroundPicture.defaultEncodeBudget
    var hiddenEncodeBudget = GroundPicture.defaultHiddenEncodeBudget
    /// Optional test override pinning `batchLimit` so multi-page copy tests do not depend on busy-Mac GPU/CPU timing.
    var fixedBatchLimit: Int?
    private(set) var batchLimit = GroundPicture.startBatch
    private(set) var lastCopied = 0
    /// In-flight copy batch waiting for its GPU frame (`ring.finished >= frame`) before steering `batchLimit`, plus recent copy frames with their counts and copy-loop durations.
    private var pendingBatch: (count: Int, frame: Int, prepMs: Double)?
    private var copyFrames: [(frame: Int, count: Int, prepMs: Double)] = []
    private(set) var lastCopyPrepMs = 0.0
    private(set) var lastBeforeMs = 0.0
    /// How many lost frames it knows of (`WorldRing.lost`).
    private var told = 0
    /// How high the land in a page is, and how old what was known of it then. A few are looked up again in each frame, and until its turn a page has what it had.
    private var heights: [TileKey: (low: Double, high: Double, version: Int)] = [:]
    static let looks = 8
    /// The state of the land all of them were looked up in; nil: not yet.
    private var known: Int?
    /// Camera pose of the previous frame so interim `base`-only draws never repaint pages while the map moves.
    private var lastEye = SIMD3<Double>(repeating: .nan), lastLook = SIMD3<Double>(repeating: .nan)

    init(memory: Int = 48 << 20) {
        self.memory = memory
        pages = GroundPages(count: memory / GroundPages.bytes)
    }

    func build(_ gpu: WorldGPU) async throws {
        try begin(gpu)
        // (a picture proves nothing about the encoder where the graphics chip cannot read its pages)
        Logger(subsystem: "app.omniroute.santiago", category: "World")
            .notice("GROUND \(self.isASTC ? "ASTC" : "BGRA", privacy: .public), \(self.pages.layers.count) pages")
        await getEncoder(gpu)
    }

    /// What compresses the pages. Made for the first time it takes longer than all else the land needs, and the first page is drawn much later: the land does not wait for it, only pages do.
    func getEncoder(_ gpu: WorldGPU) async {
        guard isASTC, astc == nil else { return }
        let made = await makeEncoder(gpu)
        guard !Task.isCancelled else { return }
        (astc, awaitsEncoder) = (made, false)
        // (it cannot be had: the pages stay as they are drawn, and what was begun counts for nothing)
        if made == nil {
            for c in coming { pages.leave(c.key) }
            coming.removeAll(keepingCapacity: true)
            maker.startsOver()
            (kind, known) = (nil, nil)
            do { try begin(gpu, isCompressed: false) } catch {
                Logger(subsystem: "app.omniroute.santiago", category: "World")
                    .error("GROUND has no pages: \(error.localizedDescription, privacy: .public)")
                // (something has to be bound all the same)
                let d = MTLTextureDescriptor()
                (d.textureType, d.pixelFormat, d.usage, d.storageMode) = (
                    .type2DArray,
                    .bgra8Unorm,
                    .shaderRead,
                    .private
                )
                texture = gpu.device.makeTexture(descriptor: d)
            }
        }
    }
    /// (another one for the tests)
    var makeEncoder: (WorldGPU) async -> GroundASTC? = { await GroundASTC.build($0) }
    private(set) var awaitsEncoder = false
    /// (and none for the tests)
    var makeTexture: (any MTLDevice, MTLTextureDescriptor) -> (any MTLTexture)? = { $0.makeTexture(descriptor: $1) }
    /// Whether there is room for pages. Without it the land is drawn in its plain colour, and nothing is asked for.
    private(set) var hasRoom = true

    /// The chip takes hold of all that memory when it is first used: so that this falls into no frame. (Before the first page is there: it writes where one may lie.)
    func touch(_ gpu: WorldGPU) async {
        if isASTC, let texture { await GroundASTC.touch(texture, gpu.device) }
    }

    /// Room for the pages, and what they are made in. Where it throws there is none at all (`hasRoom`).
    func begin(_ gpu: WorldGPU, isCompressed: Bool = true) throws {
        if isCompressed, GroundASTC.isSupported(gpu.device) {
            let astcPages = GroundPages(count: memory / GroundPages.astcBytes)
            let d = MTLTextureDescriptor()
            d.textureType = .type2DArray
            d.pixelFormat = .astc_4x4_ldr
            (d.width, d.height, d.arrayLength, d.mipmapLevelCount) = (
                GroundPages.full,
                GroundPages.full,
                astcPages.layers.count,
                4
            )
            d.usage = .shaderRead
            d.storageMode = .private
            if let t = makeTexture(gpu.device, d), maker.build(gpu, astc: true) {
                t.label = "GroundASTC"
                pages = astcPages
                (isASTC, awaitsEncoder) = (true, true)
                (texture, views, hasRoom) = (t, [], true)
                return
            }
        }
        // (what was there goes first: there is hardly room for both)
        (texture, views, hasRoom) = (nil, [], false)
        (isASTC, awaitsEncoder) = (false, false)
        pages = GroundPages(count: memory / GroundPages.bytes)
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = .bgra8Unorm
        (d.width, d.height, d.arrayLength, d.mipmapLevelCount) = (
            GroundPages.full,
            GroundPages.full,
            pages.layers.count,
            4
        )
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        guard let t = makeTexture(gpu.device, d) else { throw CocoaError(.featureUnsupported) }
        t.label = "Ground"
        let each = (0 ..< d.arrayLength).compactMap { t.makeTextureView(
            pixelFormat: d.pixelFormat,
            textureType: .type2D,
            levels: 0 ..< 4,
            slices: $0 ..< $0 + 1
        ) }
        guard each.count == d.arrayLength, maker.build(gpu, astc: false) else { throw CocoaError(.featureUnsupported) }
        (texture, views, hasRoom) = (t, each, true)
    }

    /// Installs style-file hashes precomputed off the main thread in `LandPart.build()` so `prepare()` never reads style files.
    func configure(styleHashes: GroundMaker.StyleHashes) {
        maker.styleHashes = styleHashes
    }
    /// Whether off-main style hashes have been installed (exposed for tests).
    var hasPrecomputedStyleHashes: Bool { maker.styleHashes != nil }
    /// Latest `LandStore.version` whose visible page heights have all resolved (`nil` while lookups are still trailing; exposed for tests).
    var knownLandVersion: Int? { known }

    /// Updates the adaptive per-frame copy cap from the previous copy frame's measured GPU and copy-loop durations and quality strain.
    /// When `gpuMs` is nil (a later non-copy frame overwrote `ring.gpuTime`), the cap never grows without a measured copy GPU time.
    static func nextBatchLimit(
        current: Int,
        lastCopied: Int,
        gpuMs: Double?,
        prepMs: Double = 0,
        isLight: Bool,
        maxCap: Int = maxBatch
    ) -> Int {
        guard lastCopied > 0 else { return current }
        if isLight || (gpuMs.map { $0 > 4.5 } ?? false) || prepMs > 0.35 { return max(minBatch, current - 1) }
        if let gpuMs, gpuMs > 0, gpuMs < 3.0, prepMs < 0.25, lastCopied >= current { return min(maxCap, current + 1) }
        return current
    }

    /// Vertical stand-in interval around `shift` when no real terrain height is loaded under a page.
    /// Uses `shift ± half` so mountain walls are not frustum-culled while avoiding `z19` explosions.
    static func standInHeight(shift: Double, half: Double) -> (Double, Double) {
        (max(min(150, shift), shift - half), min(max(4700, shift), shift + half))
    }

    /// - Parameters:
    ///   - store: whose heights say where a page is
    ///   - isBusy: the land asks for tiles in this frame: what can wait does, so that not all of it falls into one
    /// - Returns: whether another frame has to follow
    func prepare(_ frame: WorldFrame, _ world: WorldContext, _ store: LandStore, isBusy: Bool = false) -> Bool {
        guard hasRoom else {
            // (the table names no page: nothing is read from the texture that is not there)
            pages.fill(frame)
            write(frame, world)
            return false
        }
        if maker.decks == nil, let b = world.decks as? BridgePart { maker.decks = b.index }
        let kind: GroundMaker.Kind = world.look.satellite ? .photo : .map(
            dark: world.look.isDark,
            decks: maker.decks != nil || world.awaitsDecks
        )
        if self.kind != kind {
            self.kind = kind
            // (what is there stays until the new picture has come, page by page)
            pages.show(kind.look, coarse: (BridgePart.level, kind.coarse))
            maker.clear(keeping: true)
        }
        let ring = world.gpu.ring
        for n in ring.lost(&told) {
            pages.lost(n)
            copyFrames.removeAll { $0.frame == n }
            if pendingBatch?.frame == n { pendingBatch = nil }
        }
        // (the last frame was not drawn after all: release every layer taken for it)
        if !coming.isEmpty {
            for c in coming { pages.leave(c.key) }
            coming.removeAll(keepingCapacity: true)
        }
        if let fixed = fixedBatchLimit {
            batchLimit = fixed
            pendingBatch = nil
            copyFrames.removeAll(keepingCapacity: true)
        } else if let batch = pendingBatch, ring.finished >= batch.frame {
            let measured = copyFrames.last(where: { $0.frame == ring.finished })
            let gpuMs = measured != nil ? ring.gpuTime * 1000 : nil
            batchLimit = Self.nextBatchLimit(
                current: batchLimit,
                lastCopied: measured?.count ?? batch.count,
                gpuMs: gpuMs,
                prepMs: measured?.prepMs ?? batch.prepMs,
                isLight: world.quality.isLight
            )
            pendingBatch = nil
            copyFrames.removeAll { $0.frame <= ring.finished }
        }
        if heights.count > 4000 { heights.removeAll(keepingCapacity: true) }
        let minLooks = isBusy ? 1 : Self.looks, minCold = isBusy ? 1 : 4
        var staleDone = 0, coldDone = 0, late = false
        let maxLooks = isBusy ? 1 : 128, heightStart = CACurrentMediaTime()
        let version = store.version, metre = frame.anchor.metre
        // Uncounted coarse covers are disabled while the flat map's sight covers the ground or in Low Data Mode.
        // Vector maps clamp `z15..z19` covers at `z14` (zero extra server requests) and only request `< z14` covers when >= 4 bare pages share one (e.g. zoom-out to z12).
        let allowCovers = !world.lean && world.sight.counts <= 0
        let coverFloor = kind == .photo ? GroundPages.first : 14
        pages.choose(
            frame,
            sharp: sharp,
            count: ring.frame,
            bounds: kind.bounds,
            most: kind.last,
            lacks: { [maker, feed = world.feed] in maker.lacks(kind, $0, feed) },
            covers: allowCovers,
            coverFloor: coverFloor
        ) { [self] k in
            let old = heights[k]
            if let old, old.version == version { return (old.low, old.high) }
            let r = GroundPages.rect(k), half = r.width / metre / 2
            guard half < 5000 else { return (150, 4700) }
            let standIn = Self.standInHeight(shift: frame.shift, half: half)
            if let old {
                // Guarantee at least `minLooks` (`Self.looks = 8` when idle) stale refreshes per frame before applying the time budget.
                if staleDone + coldDone >= maxLooks ||
                    (staleDone >= minLooks && CACurrentMediaTime() - heightStart >= heightPrepBudget)
                {
                    late = true
                    return (old.low, old.high)
                }
            } else {
                if store.slots.isEmpty { return standIn }
                // Guarantee at least `minCold` real cold lookups per frame before applying the time cap so a loaded CPU can never livelock `known == nil`.
                if staleDone + coldDone >= maxLooks ||
                    (coldDone >= minCold && CACurrentMediaTime() - heightStart >= heightPrepBudget)
                {
                    late = true
                    return heights[GroundPages.parent(k)].map { ($0.low, $0.high) } ?? standIn
                }
            }
            let middle = CLLocationCoordinate2D(
                latitude: atan(sinh(.pi * (1 - (r.north + r.south)))) * 180 / .pi,
                longitude: (r.west + r.east) * 180 - 180
            )
            guard let h = store.height(at: middle) else {
                // Never save a stand-in, count it in `coldDone`/`staleDone`, or set `late` so warm starts, another z6 root, shift changes, and border tiles stay exact.
                return old.map { ($0.low, $0.high) } ?? standIn
            }
            if old == nil { coldDone += 1 } else { staleDone += 1 }
            let out = (max(150, h - half), min(4700, h + half))
            heights[k] = (out.0, out.1, version)
            return out
        }
        let cameraStill = lastEye.x
            .isNaN || (simd_distance(lastEye, frame.eye) < 1 && simd_dot(lastLook, frame.look) > 0.9999)
        (lastEye, lastLook) = (frame.eye, frame.look)
        // Wake shortly after a pan stops while bare vector pages remain so `base`-only interim pages paint without waiting for `relief`.
        if !cameraStill, kind != .photo, pages.bare > 0 { world.soon(0.05) }
        var again = maker.prepare(
            kind,
            Self.due(pages.wishes, kind, awaitsDecks: world.awaitsDecks),
            frame,
            world,
            isBusy: isBusy,
            forceDue: world.feed.isLocalLandJustSettled,
            interimAllowed: { [pages] in cameraStill && pages.isBarePage($0) }
        ) || pages.moving || late
        if late {
            known = nil
            if world.feed.isLocalLandJustSettled { world.feed.deferLocalLandSettle() }
        } else if known != version {
            known = version
            if pages.landIsKnown() { again = true }
        }
        // (each layer is taken before the table is written, so this frame never reads a layer while it is being copied)
        maker.collectReady(pages.wishes, into: &readyKeys)
        if awaitsEncoder, !readyKeys.isEmpty {
            readyKeys.removeAll { !maker.isReadyPrecompressed($0) }
            world.soon(0.03)
        }
        let isWarmASTCBatch = isASTC && !readyKeys.isEmpty && readyKeys.allSatisfy { maker.isReadyPrecompressed($0) }
        let isTestBudgetLift = copyPrepBudget >= 0.05
        let cap: Int
        if let fixed = fixedBatchLimit {
            cap = fixed
        } else if isWarmASTCBatch {
            cap = !world.isSeen
                ?
                (batchLimit < Self
                    .startBatch ? batchLimit : (world.quality.isLight ? Self.startBatch : Self.astcWarmMaxBatch))
                : (world.quality.isLight ? min(batchLimit, Self.startBatch) : min(
                    Self.astcWarmMaxBatch,
                    batchLimit * 2
                ))
        } else if !world.isSeen {
            // While the 3D world is still hidden (`blend == 0`), burst up to 6 pages per frame (bounded by `hiddenEncodeBudget = 4 ms` in `before()`).
            cap = batchLimit < Self.startBatch ? batchLimit : (world.quality.isLight ? Self.startBatch : Self.maxBatch)
        } else if isASTC, !isTestBudgetLift {
            cap = world.quality.isLight ? min(batchLimit, Self.minBatch) : min(batchLimit, Self.astcFreshMaxBatch)
        } else {
            cap = world.quality.isLight ? min(batchLimit, Self.startBatch) : batchLimit
        }
        if !readyKeys.isEmpty {
            let copyStart = CACurrentMediaTime()
            for key in readyKeys {
                if coming.count >= cap { break }
                if !coming.isEmpty, CACurrentMediaTime() - copyStart >= copyPrepBudget { break }
                guard let layer = pages.take(key, count: ring.frame) else { continue }
                coming.append((key, layer))
                again = true
            }
            lastCopyPrepMs = coming.isEmpty ? 0 : (CACurrentMediaTime() - copyStart) * 1000
        } else {
            lastCopyPrepMs = 0
        }
        pages.fill(frame)
        write(frame, world)
        return again
    }

    /// The pages that can be made now: until it is known which bridges stand for themselves, only those that look the same with and without them. (Each would be drawn twice.)
    static func due(_ wishes: [GroundPages.Wish], _ kind: GroundMaker.Kind, awaitsDecks: Bool) -> [GroundPages.Wish] {
        awaitsDecks && kind != .photo ? wishes.filter { $0.key.level < BridgePart.level } : wishes
    }

    /// Copies ready pages queued this frame in a single blit pass (or GPU mipmap + ASTC encode + blit for fresh pages),
    /// stopping after at least 1 page once `encodeBudget` is reached so no single frame spikes `prepare()`.
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        guard hasRoom, let texture, !coming.isEmpty else { lastBeforeMs = 0; return }
        let beforeStart = CACurrentMediaTime()
        let n = GroundPages.full, count = world.gpu.ring.frame, hidden = !world.isSeen
        let baseBudget = hidden ? hiddenEncodeBudget : encodeBudget
        let budget = copyPrepBudget >= 0.05 ? max(baseBudget, copyPrepBudget) : baseBudget
        var copied = 0
        if isASTC {
            var fresh: [(key: TileKey, layer: Int)] = []
            var precompressed: [(key: TileKey, layer: Int)] = []
            for (key, layer) in coming {
                if maker.isReadyPrecompressed(key) { precompressed.append((key, layer)) } else { fresh.append((
                    key,
                    layer
                )) }
            }
            var pendingSaves: [(key: TileKey, buffer: GroundMaker.SendableBuffer, shelf: TileShelf, turn: Int)] = []
            for item in fresh {
                guard let astc, copied == 0 || CACurrentMediaTime() - beforeStart < budget else {
                    pages.leave(item.key)
                    continue
                }
                guard let take = maker.takeReadyInfo(item.key, frame: count) else {
                    pages.leave(item.key)
                    continue
                }
                guard let (astcBuf, isKept) = maker.takeASTCBuffer(toKeep: take.cacheShelf != nil) else {
                    pages.leave(item.key)
                    continue
                }
                guard let blit1 = commands.makeBlitCommandEncoder() else {
                    if isKept { maker.recycleASTCBuffer(GroundMaker.SendableBuffer(buffer: astcBuf)) }
                    pages.leave(item.key)
                    continue
                }
                blit1.copy(from: take.buffer, sourceOffset: 0, sourceBytesPerRow: n * 4, sourceBytesPerImage: n * n * 4,
                           sourceSize: MTLSize(width: n, height: n, depth: 1),
                           to: astc.scratch, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(
                               x: 0,
                               y: 0,
                               z: 0
                           ))
                blit1.generateMipmaps(for: astc.scratch)
                blit1.endEncoding()
                astc.encode(into: astcBuf, commands: commands)
                if let blit2 = commands.makeBlitCommandEncoder() {
                    GroundASTC.blit(astcBuf, to: texture, layer: item.layer, encoder: blit2)
                    blit2.endEncoding()
                }
                if isKept, let shelf = take.cacheShelf {
                    pendingSaves.append((item.key, GroundMaker.SendableBuffer(buffer: astcBuf), shelf, take.turn))
                }
                pages.made(item.key, at: frame.time, count: count, immediate: hidden, isInterim: take.isInterim)
                copied += 1
            }
            if !precompressed.isEmpty {
                var enc: (any MTLBlitCommandEncoder)?
                for item in precompressed {
                    if copied > 0, CACurrentMediaTime() - beforeStart >= budget {
                        pages.leave(item.key)
                        continue
                    }
                    guard let take = maker.takeReadyInfo(item.key, frame: count) else {
                        pages.leave(item.key)
                        continue
                    }
                    if enc == nil { enc = commands.makeBlitCommandEncoder() }
                    guard let e = enc else {
                        pages.leave(item.key)
                        continue
                    }
                    GroundASTC.blit(take.buffer, to: texture, layer: item.layer, encoder: e)
                    pages.made(item.key, at: frame.time, count: count, immediate: hidden, isInterim: false)
                    copied += 1
                }
                enc?.endEncoding()
            }
            if !pendingSaves.isEmpty {
                let saves = pendingSaves
                let makerRef = maker
                commands.addCompletedHandler { cmd in
                    let ok = cmd.status != .error
                    var copiedData: [(key: TileKey, data: Data, shelf: TileShelf, turn: Int)] = []
                    if ok {
                        copiedData.reserveCapacity(saves.count)
                        for s in saves {
                            copiedData.append((s.key, s.buffer.copyBytes(GroundASTC.pageBytes), s.shelf, s.turn))
                        }
                    }
                    for s in saves { makerRef.recycleASTCBuffer(s.buffer) }
                    guard !copiedData.isEmpty else { return }
                    let copies = copiedData
                    Task { @MainActor [weak makerRef] in
                        guard let makerRef else { return }
                        for item in copies {
                            makerRef.saveCompressedPage(item.data, into: item.shelf, key: item.key, turn: item.turn)
                        }
                    }
                }
            }
            coming.removeAll(keepingCapacity: true)
            lastCopied = copied
            lastBeforeMs = copied == 0 ? 0 : (CACurrentMediaTime() - beforeStart) * 1000
            if copied > 0, !hidden {
                if pendingBatch == nil || copied > pendingBatch!
                    .count { pendingBatch = (copied, count, lastCopyPrepMs) }
                copyFrames.append((count, copied, lastCopyPrepMs))
            }
            return
        }
        guard let e = commands.makeBlitCommandEncoder() else {
            for (key, _) in coming { pages.leave(key) }
            coming.removeAll(keepingCapacity: true)
            lastBeforeMs = 0
            return
        }
        for (key, layer) in coming {
            if copied > 0, CACurrentMediaTime() - beforeStart >= budget {
                pages.leave(key)
                continue
            }
            guard let take = maker.takeReadyInfo(key, frame: count) else {
                pages.leave(key)
                continue
            }
            e.copy(
                from: take.buffer,
                sourceOffset: 0,
                sourceBytesPerRow: n * 4,
                sourceBytesPerImage: n * n * 4,
                sourceSize: MTLSize(width: n, height: n, depth: 1),
                to: texture,
                destinationSlice: layer,
                destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
            )
            e.generateMipmaps(for: views[layer])
            pages.made(key, at: frame.time, count: count, immediate: hidden, isInterim: take.isInterim)
            copied += 1
        }
        e.endEncoding()
        coming.removeAll(keepingCapacity: true)
        lastCopied = copied
        lastBeforeMs = copied == 0 ? 0 : (CACurrentMediaTime() - beforeStart) * 1000
        if copied > 0, !hidden {
            if pendingBatch == nil || copied > pendingBatch!.count { pendingBatch = (copied, count, lastCopyPrepMs) }
            copyFrames.append((count, copied, lastCopyPrepMs))
        }
    }

    /// The colour of the ground, and of roofs, where there is no picture: the flat map's (`MapStyle.ground`).
    static func plain(_ l: WorldLook) -> SIMD3<Float> {
        WorldLook
            .rgb(l.satellite ? 0x5A6A54 : l.isDark ? 0x151515 : 0xF8F8F8)
    }

    private func write(_ frame: WorldFrame, _ world: WorldContext) {
        let head = MemoryLayout<GroundShader.Head>.stride,
            levels = GroundPages.levels * MemoryLayout<GroundShader.Level>.stride, table = pages.table.count * 4
        guard let room = world.gpu.ring.room(head + levels + table, of: UInt8.self) else { return }
        offset = room.offset
        let to = UnsafeMutableRawPointer(room.values)
        var h = GroundShader.Head()
        h.plain = SIMD4(Self.plain(world.look), 1)
        h.near = Float(pages.near / Double(1 << GroundPages.first))
        h.finest = Int32(pages.finest)
        h.high = Float(frame.eye.z + frame.shift * frame.order)
        h.most = Int32((kind?.last ?? GroundPages.last) - GroundPages.first)
        if let v = world.sight.view?.seen(from: frame) { h.sight = (
            SIMD4(v.columns.0, 1),
            SIMD4(v.columns.1, world.sight.counts),
            SIMD4(v.columns.2, 0)
        ) }
        // (the land and its pictures end some way beyond the border: there it goes over into the air)
        let ends = kind.map { $0.bounds.common(LandGrid.ends) } ?? LandGrid.ends, a = frame.anchor
        h.ends = SIMD4<Float>(SIMD4(
            (ends.west - a.x) / a.metre - frame.eye.x,
            (a.y - ends.south) / a.metre - frame.eye.y,
            (ends.east - a.x) / a.metre - frame.eye.x,
            (a.y - ends.north) / a.metre - frame.eye.y
        ))
        to.storeBytes(of: h, as: GroundShader.Head.self)
        let l = (to + head).bindMemory(to: GroundShader.Level.self, capacity: GroundPages.levels)
        let x = frame.anchor.x + frame.eye.x * frame.anchor.metre, y = frame.anchor.y - frame.eye.y * frame.anchor.metre
        for i in 0 ..< GroundPages.levels {
            let n = Double(1 << (GroundPages.first + i)), c = pages.corners[i]
            l[i] = GroundShader.Level(
                corner: c,
                eye: SIMD2(Float(x * n - Double(c.x)), Float(y * n - Double(c.y))),
                scale: Float(frame.anchor.metre * n)
            )
        }
        pages.table.withUnsafeBytes { (to + head + levels).copyMemory(from: $0.baseAddress!, byteCount: table) }
    }

    func bind(_ e: any MTLRenderCommandEncoder, _ world: WorldContext) {
        let gpu = world.gpu, sight = world.sight.texture
        e.setFragmentTexture(texture, index: 0)
        e.setVertexTexture(texture, index: 0)
        e.setFragmentTexture(sight, index: 1)
        e.setVertexTexture(sight, index: 1)
        e.setVertexBuffer(gpu.ring.buffer, offset: offset, index: 1)
        e.setFragmentBuffer(gpu.ring.buffer, offset: offset, index: 1)
    }

    /// The pages stay as they are (their memory is fixed); what is only on its way goes.
    func shrink() {
        for c in coming { pages.leave(c.key) }
        coming.removeAll(keepingCapacity: true)
        pendingBatch = nil
        copyFrames.removeAll(keepingCapacity: true)
        lastCopied = 0
        lastCopyPrepMs = 0
        maker.clear()
    }

    /// Seconds the pages took to make, in the background.
    var took: [Double] { maker.took }
    /// Nearly all pages of this frame are there (interim `base`-only bare pages count as ready while `isWhole` still waits for `relief`).
    var isReady: Bool { pages.wanted > 0 && pages.lackingWithoutInterim * 5 <= pages.wanted }
    /// All of them, and each fully shown.
    var isWhole: Bool { pages.wanted > 0 && pages.lacking == 0 && !pages.moving }
    /// Pages are being made, wait to be copied, still fade in, or are missing and can be had; or it is still being looked up how high the land in them is, which says how many are wanted.
    var isAtWork: Bool { hasRoom && (maker.isAtWork || pages.isWaiting || pages.moving || known == nil) }
    /// Somewhere nothing of it is there yet, or only far too coarsely. (Without room for any nothing is on its way that would be worth waiting for.)
    var isBare: Bool { hasRoom && (pages.wanted == 0 || pages.bare > 0) }
    var numbers: (wanted: Int, missing: Int, strain: Double) { (pages.wanted, pages.lacking, pages.strain) }
}
