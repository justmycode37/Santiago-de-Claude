import CoreLocation
import Metal
import simd

/// The land: swisstopo's terrain, from the horizon to the pavement.
final class LandPart: WorldPart, WorldGround {
    let store = LandStore(), picture: GroundPicture
    private weak var world: WorldContext?
    private var tree = LandTree()
    private var pipeline: (any MTLRenderPipelineState)?
    private var source: Int?
    private var uniforms = 0
    private var landGPUVersion: Int?
    private var wanted: Set<TileKey> = [], wantedAncestors: Set<TileKey> = [], told = 0.0
    private var asked = 0.0, seen = -1, seenEmpty = -1
    private var askedEye = SIMD3<Double>(repeating: .nan), askedLook = SIMD3<Double>.zero
    private var lastPredicted = false, lastBlocked = false
    private var groundDeferred = false
    /// Cached `(key, rect)` pairs for `tree.wishes` in the current frame, populated lazily on first `isSettled` call.
    private var wishRects: [(key: TileKey, rect: MercatorRect)]?
    /// Cached `WorldRenderer.isClear` terrain column under `frame.middle` (updated only when the column leaf key changes).
    private var clearColumnLeaf: TileKey?
    private var essentialLand: Set<TileKey> = []
    /// Points the land may be off when there is room for all of it.
    var finest = 0.5

    private weak var gpu: WorldGPU?

    /// - Parameter pictures: bytes for the ground's pictures: 64 MB on phones with 6 GB or more (they say a little less), 48 on others
    init(pictures: Int = ProcessInfo.processInfo.physicalMemory > 5_300_000_000 ? 64 << 20 : 48 << 20) { picture = GroundPicture(memory: pictures) }

    var isThere: Bool { !tree.runs.isEmpty }
    /// Whether `build(_:)` precomputed both `land-gpu` and `ground-page` cache versions off-main (exposed for tests).
    var hasPrecomputedCacheVersions: Bool { landGPUVersion != nil && picture.hasPrecomputedStyleHashes }
    /// Wishes chosen in the latest `prepare` frame (exposed for tests).
    var lastWishes: [TileQueue.Wish] { tree.wishes }
    /// Whether all land tiles currently wanted over `rect` have finished arriving and attaching their height sheets.
    func isSettled(in rect: MercatorRect, feed: TileFeed) -> Bool {
        if store.hasPendingSheet(in: rect) { return false }
        guard let source else { return !store.isBusy }
        if tree.wishes.isEmpty { return true }
        let rects = wishRects ?? {
            let built = tree.wishes.map { ($0.key, LandGrid.rect($0.key)) }
            wishRects = built
            return built
        }()
        var checkedWanted = false
        for item in rects where item.rect.meets(rect) {
            if lastBlocked { return false }
            if !lastPredicted, wantedAncestors.contains(item.key) {
                if store.isBusy { return false }
                if !checkedWanted {
                    checkedWanted = true
                    var matched = false
                    for k in wanted where LandGrid.rect(k).meets(rect) {
                        matched = true
                        if !feed.hasFailed(TileQueue.Job(source: source, key: k)) { return false }
                    }
                    if !matched { return false }
                }
                continue
            }
            if !feed.hasFailed(TileQueue.Job(source: source, key: item.key)) { return false }
        }
        return true
    }
    /// How far the land that is drawn may be from the finest that is there: metres for each metre from the eye.
    private(set) var slack = 0.0
    func height(at p: CLLocationCoordinate2D) -> Double? { store.height(at: p) }
    var version: Int { store.version }
    var heights: WorldHeights { WorldHeights { [slots = store.slots] in LandStore.height(at: $0, slots) } }
    func off(at p: CLLocationCoordinate2D) -> Double? { store.off(at: p) }
    func heightRange(west: Double, south: Double, east: Double, north: Double) -> (low: Double, high: Double)? {
        store.heightRange(west: west, south: south, east: east, north: north)
    }
    func cellHeights(west: Double, south: Double, east: Double, north: Double) -> (low: Double, high: Double, isCoarse: Bool)? {
        store.cellHeights(west: west, south: south, east: east, north: north)
    }

    func build(_ gpu: WorldGPU) async throws {
        self.gpu = gpu
        async let indexWarm: ()? = WorldIndex.app?.warm()
        async let groundWarm: () = GroundOverview.warm()
        async let landWarm: () = LandOverview.warm()
        async let gpuVersion = LandStore.resolvedGPUVersion()
        async let styleHashes = GroundMaker.resolvedStyleHashes()
        async let astc = GroundASTC.build(gpu)
        async let landPipeline = gpu.pipeline(try await gpu.library(GroundShader.source + LandShader.source), "landVertex", "landFragment")
        try picture.build(gpu, astc: await astc)
        pipeline = try await landPipeline
        _ = await (indexWarm, groundWarm, landWarm)
        landGPUVersion = await gpuVersion
        picture.configure(styleHashes: await styleHashes)
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        self.world = world
        let feed = world.feed, gpu = world.gpu
        if feed.isConstrained != world.lean { feed.isConstrained = world.lean }
        if source == nil {
            store.configureCache(folder: feed.folderURL, version: landGPUVersion)
            source = feed.add(LandSource()) { [weak self] key, blob in
                guard let self else { return }
                if let blob { store.put(key, blob, gpu, now: { ProcessInfo.processInfo.systemUptime }) { feed.arrived() } } else { store.nothing(at: key) }
            }
        }
        // Update the single first-look `isClear` terrain column under `frame.middle` so whichever target leaf covers
        // screen center gets top priority (never pulling other `z16+` polish tiles ahead of near houses).
        let leaf = LandGrid.key(LandTree.last, frame.middle)
        if leaf != clearColumnLeaf {
            clearColumnLeaf = leaf
            essentialLand.removeAll(keepingCapacity: true)
            var col = leaf
            while col.level >= LandTree.first {
                essentialLand.insert(col)
                col = LandGrid.parent(col)
            }
            feed.essentialLand = essentialLand
        }
        // (what is wanted changes slowly: asked ten times a second, or when something came or was marked absent; predict only on frames that actually ask)
        let due = frame.time - asked > 0.1 || seen != store.version || seenEmpty != store.empty.count, isFull = frame.time - store.full < gpu.arena.pause
        let predicting = due && !isFull && !store.isEarlyFull
        lastPredicted = predicting
        lastBlocked = isFull || store.isEarlyFull
        tree.choose(frame, error: finest * world.quality.error / 2, isLight: world.quality.isLight, slots: store.slots, empty: store.empty, allowPredict: predicting, essential: essentialLand, hasDescendant: store.hasDescendant)
        wishRects = nil
        store.used(tree.visited, gpu.ring.frame)
        slack = finest * world.quality.error / 2 * tree.strain / frame.focal
        let isFirstAsk = seen == -1
        var landAsked = false
        if let source, due {
            (asked, seen, seenEmpty) = (frame.time, store.version, store.empty.count)
            (askedEye, askedLook) = (frame.eye, frame.look)
            let list = isFull ? [] : tree.wishes.filter { !store.isComing($0.key) }, keys = Set(list.map(\.key))
            if keys != wanted || frame.time - told > 1 {
                store.pruneEarly(keeping: Set(tree.wishes.map(\.key)))
                (wanted, told) = (keys, frame.time)
                wantedAncestors.removeAll(keepingCapacity: true)
                for k in keys where k.level > LandTree.first {
                    var p = LandGrid.parent(k)
                    while p.level >= LandTree.first {
                        if !wantedAncestors.insert(p).inserted { break }
                        p = LandGrid.parent(p)
                    }
                }
                feed.want(source, list)
                landAsked = true
            }
        }
        // Never defer ground work on Frame 1, while page heights are still resolving (`knownLandVersion == nil`), or two consecutive frames.
        let groundBusy = landAsked && !groundDeferred && !isFirstAsk && picture.knownLandVersion != nil
        groundDeferred = groundBusy || isFirstAsk
        let paints = picture.prepare(frame, world, store, isBusy: groundBusy)
        feed.isGroundBare = picture.isBare && world.sight.counts <= 0
        guard let room = gpu.ring.room(tree.places.count, of: LandPlace.self) else { return false }
        tree.places.withUnsafeBufferPointer { if let from = $0.baseAddress { room.values.update(from: from, count: $0.count) } }
        uniforms = room.offset
        world.triangles += tree.triangles
        world.calls += tree.runs.count
        // (only for what was not asked for yet, or after moving since the last ask—including pans within the same coarse ancestor tile)
        let movedSinceAsk = !askedEye.x.isNaN && (simd_distance(askedEye, frame.eye) > 1 || simd_dot(askedLook, frame.look) < 0.9999)
        if !due, !isFull, !tree.wishes.isEmpty, movedSinceAsk || tree.wishes.contains(where: { !wanted.contains($0.key) && !wantedAncestors.contains($0.key) && !store.isComing($0.key) }) { world.soon(0.11) }
        return paints || tree.moving
    }

    func bind(_ encoder: any MTLRenderCommandEncoder) { if let world { picture.bind(encoder, world) } }
    var pictures: GroundPictures { picture.isWhole ? .all : picture.isReady && !picture.isBare ? .most : .few }

    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) { picture.before(commands, frame, world) }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid, let pipeline, !tree.runs.isEmpty else { return }
        e.setRenderPipelineState(pipeline)
        e.setVertexBuffer(world.gpu.ring.buffer, offset: uniforms, index: 2)
        var last = -1
        for r in tree.runs {
            guard let place = store.places[r.place] else { continue }
            if last != r.uniform {
                last = r.uniform
                e.setVertexBufferOffset(uniforms + r.uniform * MemoryLayout<LandPlace>.stride, index: 2)
                e.setVertexBuffer(place.slice.buffer, offset: place.slice.offset, index: 3)
            }
            e.drawIndexedPrimitives(type: .triangle, indexCount: r.count, indexType: place.short ? .uint16 : .uint32, indexBuffer: place.slice.buffer,
                                    indexBufferOffset: place.slice.offset + place.triangles + r.first * (place.short ? 2 : 4))
        }
    }

    /// What is on the screen stays, and half of the rest; when nobody sees the world only what the app has itself: with that it begins again.
    func shrink() {
        if let gpu { if world?.isSeen == false { store.clear(gpu) } else { store.shrink(to: store.limit / 2, gpu) } }
        picture.shrink()
    }

    var isReady: Bool { picture.isReady }
    var isAtWork: Bool { store.isBusy || picture.isAtWork }
    var isBare: Bool { picture.isBare }
    func makeRoom(_ bytes: Int) { if let gpu { store.makeRoom(bytes, gpu) } }

    var numbers: (tiles: Int, triangles: Int, draws: Int, bytes: Int, strain: Double) { (tree.tiles, tree.triangles, tree.runs.count, store.bytes, tree.strain) }
}
