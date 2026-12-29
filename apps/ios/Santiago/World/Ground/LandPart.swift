import CoreLocation
import Metal
import simd

/// The land: swisstopo's terrain, from the horizon to the pavement.
final class LandPart: WorldPart, WorldGround {
    let store = LandStore(), picture: GroundPicture
    private weak var world: WorldContext?
    private var tree = LandTree(), around = LandAround()
    private var pipeline: (any MTLRenderPipelineState)?, cut: (any MTLRenderPipelineState)?
    private var source: Int?
    private var uniforms = 0
    private struct InnerSkirtKey: Hashable {
        var serial: UInt64, isVertical: Bool, cut: UInt16, span0: UInt16, span1: UInt16, isClosed: Bool
    }
    private struct InnerSkirtRun { var uniform: Int, vertexOffset: Int, vertexCount: Int }
    private var innerSkirtCache = KeptWithTiles<InnerSkirtKey, [LandVertex]>()
    private var innerSkirtRuns: [InnerSkirtRun] = []
    private var innerSkirtBufferOffset = 0
    private var innerSkirtTriangles = 0
    /// Whether the strips know of the tunnels, at whose ceilings they end.
    private var knowsTubes = false
    private var landGPUVersion: Int?
    private var wanted: Set<TileKey> = [], wantedAncestors: Set<TileKey> = [], told = 0.0
    /// Of the land beside the picture what is asked for. (Apart from `wanted`: whether the land in the picture is there does not depend on it.)
    private var wantedAround: Set<TileKey> = []
    private var asked = 0.0, seen = -1, seenEmpty = -1
    private var askedEye = SIMD3<Double>(repeating: .nan), askedLook = SIMD3<Double>.zero
    private var lastPredicted = false, lastBlocked = false
    private(set) var isComing = true
    private var groundDeferred = false
    /// Cached `(key, rect)` pairs for `tree.wishes` in the current frame, populated lazily on first `isSettled` call.
    private var wishRects: [(key: TileKey, rect: MercatorRect)]?
    /// Cached `WorldRenderer.isClear` terrain column under `frame.middle` (updated only when the column leaf key changes).
    private var clearColumnLeaf: TileKey?
    private var essentialLand: Set<TileKey> = []
    /// Points the land may be off when there is room for all of it.
    var finest = 0.5
    /// Where the eye comes past in a shot of a film (`LandTree.path`).
    var path: [(x: Double, y: Double, sea: Double)] { get { tree.path } set { tree.path = newValue } }

    private weak var gpu: WorldGPU?
    private var encoding: Task<Void, Never>?
    deinit { encoding?.cancel() }

    /// - Parameter pictures: bytes for the ground's pictures: 64 MB on phones with 6 GB or more (they say a little less), 48 on others
    init(pictures: Int = ProcessInfo.processInfo.physicalMemory > 5_300_000_000 ? 64 << 20 : 48 << 20) {
        picture = GroundPicture(memory: pictures)
    }

    var isThere: Bool { !tree.runs.isEmpty }
    /// Whether `build(_:)` precomputed both `land-gpu` and `ground-page` cache versions off-main (exposed for tests).
    var hasPrecomputedCacheVersions: Bool { landGPUVersion != nil && picture.hasPrecomputedStyleHashes }
    /// Wishes chosen in the latest `prepare` frame (exposed for tests).
    var lastWishes: [TileQueue.Wish] { tree.wishes }
    /// And those beside the picture.
    var lastAround: LandAround { around }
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
    func height(at p: CLLocationCoordinate2D) -> Double? {
        store.height(at: p)
    }
    var version: Int { store.version }
    var heights: WorldHeights { WorldHeights { [slots = store.slots] in LandStore.height(at: $0, slots) } }
    func off(at p: CLLocationCoordinate2D) -> Double? {
        store.off(at: p)
    }
    func heightRange(west: Double, south: Double, east: Double, north: Double) -> (low: Double, high: Double)? {
        store.heightRange(west: west, south: south, east: east, north: north)
    }
    func cellHeights(west: Double, south: Double, east: Double,
                     north: Double) -> (low: Double, high: Double, isCoarse: Bool)?
    {
        store.cellHeights(west: west, south: south, east: east, north: north)
    }

    var isFirst: Bool { true }

    func build(_ gpu: WorldGPU) async throws {
        self.gpu = gpu
        async let indexWarm: ()? = WorldIndex.app?.warm()
        async let groundWarm: () = GroundOverview.warm()
        async let landWarm: () = LandOverview.warm()
        async let gpuVersion = LandStore.resolvedGPUVersion()
        async let styleHashes = GroundMaker.resolvedStyleHashes()
        try picture.begin(gpu)
        // (not waited for: `GroundPicture.getEncoder`)
        encoding = Task { [picture] in await picture.getEncoder(gpu) }
        let library = try await gpu.library(GroundShader.source + LandShader.source)
        async let program = gpu.pipeline(library, "landVertex", "landFragment"), cut = gpu.pipeline(
            library,
            "landVertex",
            "landCut"
        )
        async let touched: () = picture.touch(gpu)
        (pipeline, self.cut) = try await (program, cut)
        await touched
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
            // (the feed keeps this: it would keep itself, and the memory of the graphics chip with it)
            source = feed.add(LandSource()) { [weak self, weak feed] key, blob in
                guard let self else { return }
                if let blob {
                    store.put(key, blob, gpu, now: { ProcessInfo.processInfo.systemUptime }) { feed?.arrived() }
                } else { store.nothing(at: key) }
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
        let due = frame.time - asked > 0.1 || seen != store.version || seenEmpty != store.empty.count,
            isFull = frame.time - store.full < gpu.arena.pause
        let predicting = due && !isFull && !store.isEarlyFull
        if due, !isFull { store.joinAgain(gpu, now: { ProcessInfo.processInfo.systemUptime }) { feed.arrived() } }
        lastPredicted = predicting
        lastBlocked = isFull || store.isEarlyFull
        // (until a tunnel's front is there its opening is land: there is no hole to see the sky through while the fronts are built, on their way, or cannot be had)
        let tunnels = world.tunnels
        tree.choose(
            frame,
            error: finest * world.quality.error / 2,
            isLight: world.quality.isLight,
            slots: store.slots,
            empty: store.empty,
            allowPredict: predicting,
            essential: essentialLand,
            under: store.under,
            isOpen: { tunnels?.isOpen($0) ?? false }
        )
        wishRects = nil
        // (only in the frames that ask: in between the list names levels that are left out for good. What was asked for in vain nobody waits for)
        if predicting { isComing = tree.wishes.contains { w in source.map { !feed.hasFailed(TileQueue.Job(
            source: $0,
            key: w.key
        )) } ?? true } }
        if due { around.choose(frame, slots: store.slots, empty: store.empty) }
        store.used(tree.visited, gpu.ring.frame)
        store.used(around.held.compactMap { store.slots[$0]?.place }, gpu.ring.frame)
        slack = finest * world.quality.error / 2 * tree.strain / frame.focal
        let isFirstAsk = seen == -1
        var landAsked = false
        if let source, due {
            (asked, seen, seenEmpty) = (frame.time, store.version, store.empty.count)
            (askedEye, askedLook) = (frame.eye, frame.look)
            let list = isFull ? [] : tree.wishes.filter { !store.isComing($0.key) }, keys = Set(list.map(\.key))
            let beside = isFull ? [] : around.wishes.filter { !keys.contains($0.key) && !store.isComing($0.key) },
                besideKeys = Set(beside.map(\.key))
            if keys != wanted || besideKeys != wantedAround || frame.time - told > 1 {
                store.pruneEarly(keeping: Set(tree.wishes.map(\.key)).union(around.wishes.map(\.key)))
                (wanted, wantedAround, told) = (keys, besideKeys, frame.time)
                wantedAncestors.removeAll(keepingCapacity: true)
                for k in keys where k.level > LandTree.first {
                    var p = LandGrid.parent(k)
                    while p.level >= LandTree.first {
                        if !wantedAncestors.insert(p).inserted { break }
                        p = LandGrid.parent(p)
                    }
                }
                feed.want(source, list + beside)
                landAsked = true
            }
        }
        // Track whether warm on-disk fine terrain (`level > 9`) is still loading so non-land network requests wait ~20 ms
        // until real fine terrain heights settle (preventing transient coarse-height borderline network fetches on warm starts).
        feed.updateLocalLandState(storeBusy: store.isBusy, frame: gpu.ring.frame)
        // Never defer ground work on Frame 1, while page heights are still resolving (`knownLandVersion == nil`), or two consecutive frames.
        let groundBusy = landAsked && !groundDeferred && !isFirstAsk && picture.knownLandVersion != nil && !feed
            .isLocalLandJustSettled
        groundDeferred = groundBusy || isFirstAsk
        let paints = picture.prepare(frame, world, store, isBusy: groundBusy)
        feed.isGroundBare = picture.isBare && world.sight.counts <= 0
        guard let room = gpu.ring.room(tree.places.count, of: LandPlace.self) else { return false }
        tree.places.withUnsafeBufferPointer { if let from = $0.baseAddress { room.values.update(
            from: from,
            count: $0.count
        ) } }
        uniforms = room.offset
        innerSkirtRuns.removeAll(keepingCapacity: true)
        innerSkirtTriangles = 0
        // (before the tunnels are read nobody looks into one; the strips from that time hang across the tubes)
        let tubeIndex = tunnels?.index
        if !knowsTubes, tubeIndex != nil { knowsTubes = true; innerSkirtCache.removeAll() }
        if !tree.innerCuts.isEmpty {
            innerSkirtCache.tidy(\.serial) { Set(store.slots.values.map(\.serial)) }
            var grouped: [(uniform: Int, slices: [[LandVertex]])] = []
            grouped.reserveCapacity(tree.innerCuts.count)
            var totalVerts = 0
            for cut in tree.innerCuts {
                guard cut.place < store.places.count, let place = store.places[cut.place],
                      let slot = store.slots[cut.key], slot.serial == cut.serial else { continue }
                let cacheKey = InnerSkirtKey(
                    serial: cut.serial,
                    isVertical: cut.isVertical,
                    cut: cut.cut,
                    span0: cut.span0,
                    span1: cut.span1,
                    isClosed: cut.isClosed
                )
                let verts: [LandVertex]
                if let cached = innerSkirtCache[cacheKey] {
                    verts = cached
                } else {
                    let vertexCount = place.triangles / MemoryLayout<LandVertex>.stride
                    let indexBytes = place.corners * (place.short ? 2 : 4)
                    if vertexCount >= 3, place.corners >= 3, place.triangles + indexBytes <= place.slice.bytes {
                        let vBuf = UnsafeBufferPointer(
                            start: place.slice.contents.assumingMemoryBound(to: LandVertex.self),
                            count: vertexCount
                        )
                        let iBuf = UnsafeRawBufferPointer(
                            start: place.slice.contents + place.triangles,
                            count: indexBytes
                        )
                        verts = LandMesh.innerSkirt(
                            vertices: vBuf,
                            indices: iBuf,
                            short: place.short,
                            indexCount: place.corners,
                            parts: slot.parts,
                            isVertical: cut.isVertical,
                            cut: cut.cut,
                            span0: cut.span0,
                            span1: cut.span1,
                            low: slot.low,
                            range: slot.range,
                            tubes: tubeIndex?.tubes(in: slot.rect, level: Int(slot.key.level)).map { $0.within(
                                SIMD2(slot.rect.west, slot.rect.north),
                                SIMD2(slot.rect.width, slot.rect.height)
                            ) } ?? [],
                            isClosed: cut.isClosed
                        )
                    } else {
                        verts = []
                    }
                    innerSkirtCache[cacheKey] = verts
                }
                guard !verts.isEmpty else { continue }
                totalVerts += verts.count
                if let last = grouped.indices.last, grouped[last].uniform == cut.uniform {
                    grouped[last].slices.append(verts)
                } else {
                    grouped.append((cut.uniform, [verts]))
                }
            }
            if totalVerts > 0, let vRoom = gpu.ring.room(totalVerts, of: LandVertex.self) {
                innerSkirtBufferOffset = vRoom.offset
                var cursor = 0
                for group in grouped {
                    let start = cursor
                    for slice in group.slices {
                        slice.withUnsafeBufferPointer { buf in
                            if let src = buf.baseAddress, !buf.isEmpty {
                                (vRoom.values + cursor).update(from: src, count: buf.count)
                                cursor += buf.count
                            }
                        }
                    }
                    if cursor > start {
                        innerSkirtRuns.append(InnerSkirtRun(
                            uniform: group.uniform,
                            vertexOffset: start,
                            vertexCount: cursor - start
                        ))
                    }
                }
                innerSkirtTriangles = cursor / 3
            }
        }
        world.triangles += tree.triangles + innerSkirtTriangles
        world.calls += tree.runs.count + innerSkirtRuns.count
        // (only for what was not asked for yet, or after moving since the last ask—including pans within the same coarse ancestor tile)
        let movedSinceAsk = !askedEye.x.isNaN && (simd_distance(askedEye, frame.eye) > 1 || simd_dot(
            askedLook,
            frame.look
        ) < 0.9999)
        if !due, !isFull {
            // (near the ground also when all that is seen is there: what is beside the picture is another now)
            if movedSinceAsk, !tree.wishes.isEmpty || frame.eye.z < LandAround.reach(frame) { world.soon(0.11) }
            else if tree.wishes
                .contains(where: {
                    !wanted.contains($0.key) && !wantedAncestors.contains($0.key) && !store.isComing($0.key)
                })
            {
                world.soon(0.11)
            }
        }
        return paints || tree.moving
    }

    func bind(_ encoder: any MTLRenderCommandEncoder) {
        if let world { picture.bind(encoder, world) }
    }
    var pictures: GroundPictures { picture.isWhole ? .all : picture.isReady && !picture.isBare ? .most : .few }

    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        picture.before(
            commands,
            frame,
            world
        )
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid, let pipeline, let cut, !tree.runs.isEmpty || !innerSkirtRuns.isEmpty else { return }
        // (first all that is whole, then the few tiles one looks into a station through)
        for isCut in world
            .cut == nil ? [false] :
            [false, true] { runs(e, isCut ? cut : pipeline, frame, world) { isCut == ($0 && world.cut != nil) } }
    }

    private func runs(
        _ e: any MTLRenderCommandEncoder,
        _ pipeline: any MTLRenderPipelineState,
        _ frame: WorldFrame,
        _ world: WorldContext,
        _ isOne: (Bool) -> Bool
    ) {
        // (a place is told from the eye)
        func isMine(_ uniform: Int) -> Bool {
            let p = tree.places[uniform].place, west = Double(p.x) + frame.eye.x, north = Double(p.y) + frame.eye.y
            return isOne(world.isCut(SIMD3(west, north - Double(p.w), 0), SIMD3(west + Double(p.z), north, 0)))
        }
        e.setRenderPipelineState(pipeline)
        e.setVertexBuffer(world.gpu.ring.buffer, offset: uniforms, index: 2)
        var last = -1
        for r in tree.runs {
            guard let place = store.places[r.place] else { continue }
            guard isMine(r.uniform) else { continue }
            if last != r.uniform {
                last = r.uniform
                e.setVertexBufferOffset(uniforms + r.uniform * MemoryLayout<LandPlace>.stride, index: 2)
                e.setVertexBuffer(place.slice.buffer, offset: place.slice.offset, index: 3)
            }
            e.drawIndexedPrimitives(
                type: .triangle,
                indexCount: r.count,
                indexType: place.short ? .uint16 : .uint32,
                indexBuffer: place.slice.buffer,
                indexBufferOffset: place.slice.offset + place.triangles + r.first * (place.short ? 2 : 4)
            )
        }
        if !innerSkirtRuns.isEmpty {
            e.setVertexBuffer(world.gpu.ring.buffer, offset: innerSkirtBufferOffset, index: 3)
            for r in innerSkirtRuns where isMine(r.uniform) {
                e.setVertexBufferOffset(uniforms + r.uniform * MemoryLayout<LandPlace>.stride, index: 2)
                e.drawPrimitives(type: .triangle, vertexStart: r.vertexOffset, vertexCount: r.vertexCount)
            }
        }
    }

    /// What is on the screen stays, and half of the rest; when nobody sees the world only what the app has itself: with that it begins again.
    func shrink() {
        innerSkirtCache.removeAll()
        if let gpu { if world?.isSeen == false { store.clear(gpu) } else { store.shrink(to: store.limit / 2, gpu) } }
        picture.shrink()
    }

    var isReady: Bool { picture.isReady }
    /// (also land that is there and has not come in yet: its picture may stand still until its turn, and is not the last one)
    var isAtWork: Bool { store.isBusy || tree.moving || picture.isAtWork }
    var isBare: Bool { picture.isBare }
    func makeRoom(_ bytes: Int) {
        if let gpu { store.makeRoom(bytes, gpu) }
    }

    var numbers: (tiles: Int, triangles: Int, draws: Int, bytes: Int, strain: Double) { (
        tree.tiles,
        tree.triangles + innerSkirtTriangles,
        tree.runs.count + innerSkirtRuns.count,
        store.bytes,
        tree.strain
    ) }
}
