import CoreLocation
import Foundation
import Metal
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
    /// Four rotating Ground uniform buffers (avoids copying 57 KB into `WorldRing` every frame) and four matching `r32Uint` table textures.
    private var groundBuffers: [any MTLBuffer] = []
    private var tableTextures: [any MTLTexture] = []
    private var slotGen: [UInt64] = [0, 0, 0, 0], tableGen: UInt64 = 1, lastTurn = -1, currentTurn = 0
    private let maker = GroundMaker()
    /// What the pages show; nil: nothing yet.
    private var kind: GroundMaker.Kind?
    /// The pages this frame copies, and their layers.
    private var coming: [(key: TileKey, layer: Int)] = []
    /// Scratch buffer of ready page keys sorted by priority for this frame's copy loop.
    private var readyKeys: [TileKey] = []
    /// Adaptive per-frame copy cap: starts conservatively at 2 for slower iPhone blits and grows up to 6 while GPU & prepare budgets have room.
    static let minBatch = 1, startBatch = 2, maxBatch = 6
    /// Main-thread ceiling (seconds) for scheduling extra copies beyond the first in a single frame, and for extra page height lookups beyond the per-frame floor.
    static let defaultCopyPrepBudget = 0.00015, defaultHeightPrepBudget = 0.00015
    /// Overridable by tests so batching and cold-height progress do not depend on wall-clock load.
    var copyPrepBudget = GroundPicture.defaultCopyPrepBudget
    var heightPrepBudget = GroundPicture.defaultHeightPrepBudget
    /// Optional test override pinning `batchLimit` so multi-page copy tests do not depend on busy-Mac GPU/CPU timing.
    var fixedBatchLimit: Int?
    private(set) var batchLimit = GroundPicture.startBatch
    private(set) var lastCopied = 0
    /// In-flight copy batch waiting for its GPU frame (`ring.finished >= frame`) before steering `batchLimit`, plus recent copy frames with their counts and copy-loop durations.
    private var pendingBatch: (count: Int, frame: Int, prepMs: Double)?
    private var copyFrames: [(frame: Int, count: Int, prepMs: Double)] = []
    private(set) var lastCopyPrepMs = 0.0
    /// How many lost frames it knows of (`WorldRing.lost`).
    private var told = 0
    /// How high the land in a page is, and how old what was known of it then. A few are looked up again in each frame, and until its turn a page has what it had.
    private var heights: [TileKey: (low: Double, high: Double, version: Int)] = [:]
    static let looks = 8
    /// The state of the land all of them were looked up in; nil: not yet.
    private var known: Int?

    init(memory: Int = 48 << 20) {
        self.memory = memory
        pages = GroundPages(count: memory / GroundPages.bytes)
    }

    func build(_ gpu: WorldGPU) throws {
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = .bgra8Unorm
        (d.width, d.height, d.arrayLength, d.mipmapLevelCount) = (GroundPages.full, GroundPages.full, pages.layers.count, 4)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        guard let t = gpu.device.makeTexture(descriptor: d) else { throw CocoaError(.featureUnsupported) }
        t.label = "Ground"
        views = (0..<d.arrayLength).compactMap { t.makeTextureView(pixelFormat: d.pixelFormat, textureType: .type2D, levels: 0..<4, slices: $0..<$0 + 1) }
        let groundBytes = MemoryLayout<GroundShader.Head>.stride + GroundPages.levels * (MemoryLayout<GroundShader.Level>.stride + GroundPages.window * GroundPages.window * 4)
        groundBuffers = (0..<4).compactMap { _ in gpu.device.makeBuffer(length: groundBytes, options: .storageModeShared) }
        let td = MTLTextureDescriptor()
        td.textureType = .type2DArray
        td.pixelFormat = .r32Uint
        (td.width, td.height, td.arrayLength, td.mipmapLevelCount) = (GroundPages.window, GroundPages.window, GroundPages.levels, 1)
        td.usage = .shaderRead
        td.storageMode = .shared
        tableTextures = (0..<4).compactMap { _ in gpu.device.makeTexture(descriptor: td) }
        guard views.count == d.arrayLength, groundBuffers.count == 4, tableTextures.count == 4, maker.build(gpu) else { throw CocoaError(.featureUnsupported) }
        texture = t
    }

    /// Installs style-file hashes precomputed off the main thread in `LandPart.build()` so `prepare()` never reads style files.
    func configure(styleHashes: GroundMaker.StyleHashes) { maker.styleHashes = styleHashes }
    /// Whether off-main style hashes have been installed (exposed for tests).
    var hasPrecomputedStyleHashes: Bool { maker.styleHashes != nil }
    /// Latest `LandStore.version` whose visible page heights have all resolved (`nil` while lookups are still trailing; exposed for tests).
    var knownLandVersion: Int? { known }

    /// Updates the adaptive per-frame copy cap from the previous copy frame's measured GPU and copy-loop durations and quality strain.
    /// When `gpuMs` is nil (a later non-copy frame overwrote `ring.gpuTime`), the cap never grows without a measured copy GPU time.
    static func nextBatchLimit(current: Int, lastCopied: Int, gpuMs: Double?, prepMs: Double = 0, isLight: Bool) -> Int {
        guard lastCopied > 0 else { return current }
        if isLight || (gpuMs.map { $0 > 4.5 } ?? false) || prepMs > 0.35 { return max(minBatch, current - 1) }
        if let gpuMs, gpuMs > 0, gpuMs < 3.0, prepMs < 0.25, lastCopied >= current { return min(maxBatch, current + 1) }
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
        if maker.decks == nil, let b = world.decks as? BridgePart { maker.decks = b.index }
        let kind: GroundMaker.Kind = world.look.satellite ? .photo : .map(dark: world.look.isDark, decks: maker.decks != nil || world.awaitsDecks)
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
            if let measured = copyFrames.last(where: { $0.frame == ring.finished }) {
                batchLimit = Self.nextBatchLimit(current: batchLimit, lastCopied: measured.count, gpuMs: ring.gpuTime * 1000, prepMs: measured.prepMs, isLight: world.quality.isLight)
            } else {
                batchLimit = Self.nextBatchLimit(current: batchLimit, lastCopied: batch.count, gpuMs: nil, prepMs: batch.prepMs, isLight: world.quality.isLight)
            }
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
        pages.choose(frame, sharp: sharp, count: ring.frame, bounds: kind.bounds, most: kind.last, lacks: { [maker, feed = world.feed] in maker.lacks(kind, $0, feed) }, covers: allowCovers, coverFloor: coverFloor) { [self] k in
            let old = heights[k]
            if let old, old.version == version { return (old.low, old.high) }
            let r = GroundPages.rect(k), half = r.width / metre / 2
            guard half < 5000 else { return (150, 4700) }
            let standIn = Self.standInHeight(shift: frame.shift, half: half)
            if let old {
                // Guarantee at least `minLooks` (`Self.looks = 8` when idle) stale refreshes per frame before applying the time budget.
                if staleDone + coldDone >= maxLooks || (staleDone >= minLooks && CACurrentMediaTime() - heightStart >= heightPrepBudget) {
                    late = true
                    return (old.low, old.high)
                }
            } else {
                if store.slots.isEmpty { return standIn }
                // Guarantee at least `minCold` real cold lookups per frame before applying the time cap so a loaded CPU can never livelock `known == nil`.
                if staleDone + coldDone >= maxLooks || (coldDone >= minCold && CACurrentMediaTime() - heightStart >= heightPrepBudget) {
                    late = true
                    return heights[GroundPages.parent(k)].map { ($0.low, $0.high) } ?? standIn
                }
            }
            let middle = CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - (r.north + r.south)))) * 180 / .pi, longitude: (r.west + r.east) * 180 - 180)
            guard let h = store.height(at: middle) else {
                // Never save a stand-in, count it in `coldDone`/`staleDone`, or set `late` so warm starts, another z6 root, shift changes, and border tiles stay exact.
                return old.map { ($0.low, $0.high) } ?? standIn
            }
            if old == nil { coldDone += 1 } else { staleDone += 1 }
            let out = (max(150, h - half), min(4700, h + half))
            heights[k] = (out.0, out.1, version)
            return out
        }
        var again = maker.prepare(kind, Self.due(pages.wishes, kind, awaitsDecks: world.awaitsDecks), frame, world, isBusy: isBusy) || pages.moving || late
        if late { known = nil } else if known != version { known = version; if pages.landIsKnown() { again = true } }
        // (each layer is taken before the table is written, so this frame never reads a layer while it is being copied)
        let cap = fixedBatchLimit ?? (!world.isSeen
            ? (batchLimit < Self.startBatch ? batchLimit : (world.quality.isLight ? Self.startBatch : Self.maxBatch))
            : (world.quality.isLight ? min(batchLimit, Self.startBatch) : batchLimit))
        maker.collectReady(pages.wishes, into: &readyKeys)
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

    /// Copies ready pages queued this frame in a single blit pass.
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        guard let texture, !coming.isEmpty, let e = commands.makeBlitCommandEncoder() else { return }
        let n = GroundPages.full, count = world.gpu.ring.frame, hidden = !world.isSeen
        var copied = 0
        for (key, layer) in coming {
            guard let buffer = maker.takeReady(key, frame: count) else {
                pages.leave(key)
                continue
            }
            e.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: n * 4, sourceBytesPerImage: n * n * 4, sourceSize: MTLSize(width: n, height: n, depth: 1),
                   to: texture, destinationSlice: layer, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            e.generateMipmaps(for: views[layer])
            pages.made(key, at: frame.time, count: count, immediate: hidden)
            copied += 1
        }
        e.endEncoding()
        coming.removeAll(keepingCapacity: true)
        lastCopied = copied
        if copied > 0, !hidden {
            if pendingBatch == nil || copied > pendingBatch!.count { pendingBatch = (copied, count, lastCopyPrepMs) }
            copyFrames.append((count, copied, lastCopyPrepMs))
        }
    }

    /// The colour of the ground, and of roofs, where there is no picture: the flat map's (`MapStyle.ground`).
    static func plain(_ l: WorldLook) -> SIMD3<Float> { WorldLook.rgb(l.satellite ? 0x5A6A54 : l.isDark ? 0x151515 : 0xF8F8F8) }

    private func write(_ frame: WorldFrame, _ world: WorldContext) {
        guard groundBuffers.count == 4, tableTextures.count == 4 else { return }
        let head = MemoryLayout<GroundShader.Head>.stride, levels = GroundPages.levels * MemoryLayout<GroundShader.Level>.stride, table = pages.table.count * 4
        let turn = world.gpu.ring.frame % 4
        currentTurn = turn
        let to = groundBuffers[turn].contents()
        var h = GroundShader.Head()
        h.plain = SIMD4(Self.plain(world.look), 1)
        h.near = Float(pages.near / Double(1 << GroundPages.first))
        h.finest = Int32(pages.finest)
        h.high = Float(frame.eye.z + frame.shift * frame.order)
        h.most = Int32((kind?.last ?? GroundPages.last) - GroundPages.first)
        if let v = world.sight.view?.seen(from: frame) { h.sight = (SIMD4(v.columns.0, 1), SIMD4(v.columns.1, world.sight.counts), SIMD4(v.columns.2, 0)) }
        // (the land and its pictures end some way beyond the border: there it goes over into the air)
        let ends = kind.map { $0.bounds.common(LandGrid.ends) } ?? LandGrid.ends, a = frame.anchor
        h.ends = SIMD4<Float>(SIMD4((ends.west - a.x) / a.metre - frame.eye.x, (a.y - ends.south) / a.metre - frame.eye.y, (ends.east - a.x) / a.metre - frame.eye.x, (a.y - ends.north) / a.metre - frame.eye.y))
        to.storeBytes(of: h, as: GroundShader.Head.self)
        let l = (to + head).bindMemory(to: GroundShader.Level.self, capacity: GroundPages.levels)
        let x = frame.anchor.x + frame.eye.x * frame.anchor.metre, y = frame.anchor.y - frame.eye.y * frame.anchor.metre
        for i in 0..<GroundPages.levels {
            let n = Double(1 << (GroundPages.first + i)), c = pages.corners[i]
            l[i] = GroundShader.Level(corner: c, eye: SIMD2(Float(x * n - Double(c.x)), Float(y * n - Double(c.y))), scale: Float(frame.anchor.metre * n))
        }
        // Only copy the 57 KB page table and refresh the r32Uint table texture when `pages.table` actually changed (~1.5 µs memcmp vs 57 KB copy every frame).
        let changed = lastTurn < 0 || pages.table.withUnsafeBytes { memcmp(groundBuffers[lastTurn].contents() + head + levels, $0.baseAddress!, table) != 0 }
        if changed { tableGen &+= 1 }
        if slotGen[turn] != tableGen {
            let side = GroundPages.window, rowBytes = side * 4, sliceBytes = side * rowBytes
            pages.table.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                (to + head + levels).copyMemory(from: base, byteCount: table)
                let tex = tableTextures[turn]
                let region = MTLRegionMake2D(0, 0, side, side)
                for s in 0..<GroundPages.levels {
                    tex.replace(region: region, mipmapLevel: 0, slice: s, withBytes: base + s * sliceBytes, bytesPerRow: rowBytes, bytesPerImage: sliceBytes)
                }
            }
            slotGen[turn] = tableGen
        }
        lastTurn = turn
    }

    func bind(_ e: any MTLRenderCommandEncoder, _ world: WorldContext) {
        guard groundBuffers.count == 4, tableTextures.count == 4 else { return }
        let sight = world.sight.texture, turn = currentTurn
        e.setFragmentTexture(texture, index: 0)
        e.setVertexTexture(texture, index: 0)
        e.setFragmentTexture(sight, index: 1)
        e.setVertexTexture(sight, index: 1)
        e.setFragmentTexture(tableTextures[turn], index: 2)
        e.setVertexTexture(tableTextures[turn], index: 2)
        e.setVertexBuffer(groundBuffers[turn], offset: 0, index: 1)
        e.setFragmentBuffer(groundBuffers[turn], offset: 0, index: 1)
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
    /// Nearly all pages of this frame are there.
    var isReady: Bool { pages.wanted > 0 && pages.lacking * 5 <= pages.wanted }
    /// All of them, and each fully shown.
    var isWhole: Bool { pages.wanted > 0 && pages.lacking == 0 && !pages.moving }
    /// Pages are being made, wait to be copied, still fade in, or are missing and can be had; or it is still being looked up how high the land in them is, which says how many are wanted.
    var isAtWork: Bool { maker.isAtWork || pages.isWaiting || pages.moving || known == nil }
    /// Somewhere nothing of it is there yet, or only far too coarsely.
    var isBare: Bool { pages.wanted == 0 || pages.bare > 0 }
    var numbers: (wanted: Int, missing: Int, strain: Double) { (pages.wanted, pages.lacking, pages.strain) }
}
