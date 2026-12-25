import CoreLocation
import Metal
import simd

/// swisstopo's buildings: real walls and roofs, at their true height, to scale.
final class BuildingPart: WorldPart {
    let store: BuildingStore
    private var solid: (any MTLRenderPipelineState)?, fading: (any MTLRenderPipelineState)?
    private var solidSat: (any MTLRenderPipelineState)?, fadingSat: (any MTLRenderPipelineState)?
    private var canopy: (any MTLRenderPipelineState)?, cover: (any MTLRenderPipelineState)?, shadow: (any MTLRenderPipelineState)?
    private weak var world: WorldContext?
    private var source: Int?, gpu: WorldGPU?, replacings = 0, asked = -Double.infinity

    private let stations: @Sendable () -> StationBuildings?

    /// - Parameter stations: reads the list of the stations' buildings; away from the main thread
    init(sets: BuildingSets = .last(), stations: @escaping @Sendable () -> StationBuildings? = { nil }) {
        store = BuildingStore(sets: sets)
        self.stations = stations
        batcher.onInstalled = { [weak self] in
            self?.isStale = true
            self?.layoutDirty = true
        }
    }

    /// The app's own list of the stations' buildings.
    nonisolated static func bundled() -> StationBuildings? {
        (Bundle.main.url(forResource: "station-buildings", withExtension: "bin") ?? Bundle.main.url(forResource: "station-buildings", withExtension: "bin", subdirectory: "Data/Map"))
            .flatMap { try? Data(contentsOf: $0) }.map(StationBuildings.init)
    }

    func build(_ gpu: WorldGPU) async throws {
        async let had = Self.read(stations)
        let l = try await gpu.library(GroundShader.source + BuildingShader.source)
        async let solid = gpu.pipeline(l, "buildingLitVertex", "buildingLitFragment"), fading = gpu.pipeline(l, "buildingLitVertex", "buildingLitFading")
        async let solidSat = gpu.pipeline(l, "buildingVertex", "buildingFragment"), fadingSat = gpu.pipeline(l, "buildingVertex", "buildingFading")
        async let canopy = gpu.pipeline(l, "canopyVertex", "canopyFragment"), shadow = gpu.pipeline(l, "canopyShadowVertex", "canopyShadowFragment", blend: .over)
        async let cover = gpu.pipeline(l, "canopyVertex", "canopyCover", blend: .unseen)
        (self.solid, self.fading, self.solidSat, self.fadingSat, self.canopy, self.cover, self.shadow) = try await (solid, fading, solidSat, fadingSat, canopy, cover, shadow)
        store.stations = await had
        self.gpu = gpu
    }
    @concurrent private nonisolated static func read(_ list: @Sendable () -> StationBuildings?) async -> StationBuildings? { list() }

    // MARK: Which

    /// The camera the choice was last made for, and when. New tiles: it is made again.
    private var chosen: (eye: SIMD3<Double>, look: SIMD3<Double>, anchor: SIMD2<Double>, at: Double)?, isStale = true
    private var quality = Budget.Quality(), moved: Int?
    private var tight = 1.0, full = -Double.infinity
    /// Farther away nothing is drawn: there are too many cells in view to draw each. And whether the choice made is still to be asked for.
    private var crowd = Double.infinity, isWishing = false
    /// Houses in the picture are still on their way.
    private var misses = true
    /// The view moved, or all cells were cleared: `misses` is not known for this view until the next `wish`.
    private var needsWish = true
    var isReady: Bool { !misses && !needsWish }
    /// `low`: how much of their height the houses still lack.
    private struct Draw { var cell: StandingCell, level: BuildingLevel, shown: Float, low: Float = 0, hasCanopy: Bool = false, away: Double = 0 }
    private struct BatchDraw { var batch: BuildingBatcher.Ready, away: Double }
    private var draws: [Draw] = []
    private var batchDraws: [BatchDraw] = []
    private var canopyDraws: [Draw] = []
    private let batcher = BuildingBatcher()
    /// True whenever cell membership, LOD assignments, fades, or installed super-cells changed and `batcher.collect` must refresh cached draw groups.
    private var layoutDirty = true
    private var hadMovingUnbatched = false
    /// Reusable scratch buffers so steady frames allocate nothing.
    private var seenScratch: [(away: Double, triangles: SIMD4<Int32>)] = []
    private var nearScratch: [Double] = []
    private var batchScratch: [BuildingBatcher.Ready] = []
    private var unbatchedScratch: [StandingCell] = []
    private var batchedCanopyScratch: [(cell: StandingCell, level: BuildingLevel)] = []
    private var groupAwayScratch: [BuildingBatch.Key: Double] = [:]

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        self.world = world
        let now = frame.time, feed = world.feed, gpu = world.gpu
        if let old = moved { feed.want(old, []); moved = nil }
        if source == nil {
            let sets = store.sets, fetch = feed.fetch
            source = feed.add(BuildingSource(sets: sets, lost: { [weak self] in Task { @MainActor in await self?.lost(sets, fetch) } })) { [weak self] key, blob in
                guard let self, store.sets == sets else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if !store.put(key, blob, gpu, now: now) { (full, gpu.arena.isRefused) = (now, true) }
                isStale = true
                layoutDirty = true
            }
        }
        if replacings != world.replacings { (replacings, store.replacing, layoutDirty) = (world.replacings, world.replacing, true) }
        // (no room a while ago: now there may be some)
        if full > -.infinity, now - full > gpu.arena.pause { (full, isStale) = (-.infinity, true) }
        let anchor = SIMD2(frame.anchor.x, frame.anchor.y)
        let cameraMoved = chosen.map { simd_distance($0.eye, frame.eye) > 2 || simd_dot($0.look, frame.look) < 0.99995 || $0.anchor != anchor } ?? true
        if cameraMoved { needsWish = true }
        let has = cameraMoved || quality != world.quality || reserve != after(world)
        var waits = has || isStale
        // (ten times a second is often enough; in between the same cells are drawn from where the camera is)
        if waits, now - (chosen?.at ?? -1) >= 0.1 { choose(frame, world); layoutDirty = true; waits = true } else {
            if isWishing { wish(frame, world) }
            if waits, !has { world.soon(0.1); waits = false }
        }

        draws.removeAll(keepingCapacity: true)
        batchDraws.removeAll(keepingCapacity: true)
        canopyDraws.removeAll(keepingCapacity: true)
        var moving = false, triangles = 0, calls = 0

        if layoutDirty {
            layoutDirty = false
            batcher.collect(
                cells: store.cells, now: now, replacings: replacings, gpu: gpu, feed: feed,
                outBatches: &batchScratch, outUnbatched: &unbatchedScratch, outCanopyFromBatched: &batchedCanopyScratch
            )
        } else {
            let frameNum = gpu.ring.frame
            for b in batchScratch { b.usedFrame = frameNum }
        }
        for b in batchScratch {
            let box = b.box(frame)
            guard frame.sees(low: box.low, high: box.high) else { continue }
            let away = simd_distance(simd_clamp(frame.eye, box.low, box.high), frame.eye)
            guard !world.horizon.isHidden(frame, low: box.low, high: box.high, minAway: away) else { continue }
            batchDraws.append(BatchDraw(batch: b, away: away))
            calls += 1
            triangles += b.triangles
        }
        for item in batchedCanopyScratch {
            let c = item.cell, box = c.box(frame)
            guard frame.sees(low: box.low, high: box.high), !world.horizon.isHidden(frame, low: box.low, high: box.high, minAway: c.away) else { continue }
            var canopyCalls = 0
            for has in c.canopies where has { canopyCalls += 3 }
            calls += canopyCalls
            canopyDraws.append(Draw(cell: c, level: item.level, shown: 1, low: 0, hasCanopy: true, away: c.away))
        }
        for c in unbatchedScratch {
            if c.fade.isGone(now) { continue }
            let changes = c.fade.isMoving(now)
            moving = moving || changes
            let box = c.box(frame)
            guard frame.sees(low: box.low, high: box.high), !world.horizon.isHidden(frame, low: box.low, high: box.high, minAway: c.away) else { continue }
            let t = Float(c.fade.share(now))
            var each = c.parts.count, hasCanopy = false
            for has in c.canopies where has { each += 3; hasCanopy = true }
            if let l = c.fade.level {
                let new = c.fade.coming(now, isCalm: world.isCalm)
                calls += each
                let d = Draw(cell: c, level: l, shown: Float(new.shown), low: Float(new.low), hasCanopy: hasCanopy, away: c.away)
                draws.append(d)
                if hasCanopy { canopyDraws.append(d) }
                triangles += Int(c.triangles[l.rawValue])
            }
            if changes, let l = c.fade.before {
                calls += each
                let d = Draw(cell: c, level: l, shown: t - 1, hasCanopy: hasCanopy, away: c.away)
                draws.append(d)
                if hasCanopy { canopyDraws.append(d) }
                triangles += Int(c.triangles[l.rawValue])
            }
        }
        // When a fading unbatched cell settles, refresh groups on the next frame so it joins its super-cell.
        if hadMovingUnbatched && !moving { layoutDirty = true }
        hadMovingUnbatched = moving
        // Sort solid draws front-to-back for early-Z / TBDR HSR rejection.
        if batchDraws.count > 1 { batchDraws.sort { $0.away < $1.away } }
        if draws.count > 1 { draws.sort { $0.away < $1.away } }
        // (once more for what is under roofs, `cover`)
        if world.vehicles > 0 {
            for d in canopyDraws {
                for i in d.cell.parts.indices where d.cell.canopies[i] {
                    triangles += Int(d.cell.span(d.cell.parts[i], d.level).count) / 3
                }
            }
        }
        world.triangles += triangles
        world.calls += calls
        // (a level that was due during another change comes after it)
        if moving { isStale = true }
        return moving || waits
    }

    /// The folder with the tiles is gone: swisstopo has made its buildings anew. They are taken from where they are now, at once.
    private func lost(_ sets: BuildingSets, _ fetch: TileFeed.Fetch) async {
        let now = ProcessInfo.processInfo.systemUptime
        guard sets == store.sets, now - asked > 60 else { return }
        asked = now
        guard let new = await BuildingSets.ask(fetch), new != store.sets, let gpu else { return }
        if let source { moved = source }
        (source, isStale, misses, needsWish, layoutDirty) = (nil, true, true, true, true)
        batcher.invalidate(gpu)
        store.move(to: new, gpu)
    }

    /// What the trees need of the draws, who come after; and what the vehicles do, in steps, and fewer only when it is well below, or the houses at the edge would come and go with every bus.
    private static let after = 60
    private var reserve = 0
    private func after(_ world: WorldContext) -> Int {
        let needs = Self.after + (world.vehicleCalls + 19) / 20 * 20
        return needs > reserve || needs < reserve - 20 || world.vehicleCalls == 0 ? needs : reserve
    }

    private func choose(_ frame: WorldFrame, _ world: WorldContext) {
        let now = frame.time
        chosen = (frame.eye, frame.look, SIMD2(frame.anchor.x, frame.anchor.y), now)
        isStale = false
        (quality, reserve) = (world.quality, after(world))
        let isOn = frame.zoom >= BuildingChoice.zoom, limits = world.lean ? BuildingChoice.Limits.lean : BuildingChoice.Limits()
        let reach = limits.reach * world.quality.radius
        let isLoading = world.feed.isBusy
        seenScratch.removeAll(keepingCapacity: true)
        nearScratch.removeAll(keepingCapacity: true)
        groupAwayScratch.removeAll(keepingCapacity: true)
        for c in store.cells.values {
            let box = c.box(frame)
            c.away = simd_distance(simd_clamp(frame.eye, box.low, box.high), frame.eye)
            // (also those that are left out for being too many: there may be room for them again)
            guard frame.sees(low: box.low, high: box.high) else { continue }
            if c.away <= reach {
                if let l = c.fade.level, !c.fade.isMoving(now), BuildingBatch.isBatchable(l) {
                    let bk = BuildingBatch.key(for: c.key, lod: l)
                    if let ready = batcher.batches[bk], ready.replacings == replacings, ready.memberSet.contains(c.key) {
                        if let prev = groupAwayScratch[bk] {
                            if c.away < prev { groupAwayScratch[bk] = c.away }
                        } else {
                            groupAwayScratch[bk] = c.away
                        }
                    } else {
                        nearScratch.append(c.away)
                    }
                } else {
                    nearScratch.append(c.away)
                }
            }
            if !c.fade.isGone(now) { seenScratch.append((c.away, c.triangles)) }
        }
        for (_, away) in groupAwayScratch { nearScratch.append(away) }
        crowd = BuildingDetail.within(&nearScratch, most: max(80, world.quality.calls - world.calls - reserve), now: crowd)
        // (the land and the landmarks are counted by now; the trees come after)
        let most = max(100_000, min(Budget.triangles.buildings, Budget.triangles.all - Budget.triangles.trees - world.triangles))
        tight = BuildingDetail.tight(seenScratch, focal: frame.focal, most: most, now: tight)
        for c in store.cells.values {
            let stands = c.fade.level != nil
            // (what is there stays a little longer than what is not there comes)
            var isNear = isOn && c.away <= min(reach * (stands ? 1.1 : 1), crowd)
            // (sharp houses on land that is still coarse would stand in it or over it: they come once it is right to some points)
            if isNear, !stands, isLoading, (world.ground?.off(at: c.cell.middle) ?? 0) * frame.focal > 8 * max(c.away, 1) { isNear = false; isStale = true; c.wanted = now }
            if isNear { c.wanted = now }
            c.fade.go(to: isNear ? BuildingDetail.level(away: c.away, focal: frame.focal, tight: tight, now: c.fade.level) : nil, at: now)
        }

        isWishing = true
    }

    /// In the frame after `choose`: over a town nobody has been to, there is much to ask for.
    private func wish(_ frame: WorldFrame, _ world: WorldContext) {
        (isWishing, needsWish) = (false, false)
        guard let source else { return }
        // No room a moment ago: nothing new until some of it is free again.
        misses = false
        guard frame.zoom >= BuildingChoice.zoom, full == -.infinity else { world.feed.want(source, []); return }
        let limits = world.lean ? BuildingChoice.Limits.lean : BuildingChoice.Limits()
        let list = BuildingChoice.wishes(frame, store.sets.sets, limits, reach: min(crowd, limits.reach * world.quality.radius), land: world.height(at: frame.middle) ?? frame.shift, isKnown: store.isKnown)
        // (from where one stands to a little beyond the middle of the picture)
        let near = TileQueue.rank(away: min(2500, simd_length(frame.eye - SIMD3(frame.anchor.metres(frame.middle), 0)) * 1.4))
        misses = list.contains { $0.rank < near }
        world.feed.want(source, list)
    }

    // MARK: Drawn

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        let isSat = world.look.satellite
        switch pass {
        case .solid: if let p = isSat ? solidSat : solid { faces(e, frame, p, fading: false) }
        case .fading:
            if let p = isSat ? fadingSat : fading { faces(e, frame, p, fading: true) }
            if let canopy { canopies(e, frame, canopy, copies: 1) }
        case .decal: if let shadow { canopies(e, frame, shadow, copies: 4) }
        case .moving: if let cover, world.vehicles > 0 { e.setDepthStencilState(world.gpu.nearest); canopies(e, frame, cover, copies: 1) }
        case .glass: break
        }
    }

    private func faces(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ pipeline: any MTLRenderPipelineState, fading: Bool) {
        var isSet = false
        // Draw near/individual cells first (closest to eye), then coarse 4×4 super-cells front-to-back for Early-Z / TBDR HSR.
        for d in draws where (d.shown != 1) == fading {
            if !isSet { e.setRenderPipelineState(pipeline); isSet = true }
            bind(e, frame, d)
            if fading { var shown = d.shown; e.setFragmentBytes(&shown, length: 4, index: 2) }
            for p in d.cell.parts {
                let s = d.cell.span(p, d.level)
                guard s.count > 0 else { continue }
                part(e, d.cell, p)
                e.drawIndexedPrimitives(type: .triangle, indexCount: Int(s.count), indexType: .uint16, indexBuffer: d.cell.slice.buffer, indexBufferOffset: d.cell.indices + Int(s.start) * 2)
            }
        }
        if !fading {
            for bd in batchDraws {
                if !isSet { e.setRenderPipelineState(pipeline); isSet = true }
                let b = bd.batch
                var place = frame.place(b.frame, height: b.level)
                (place.a, place.b) = (1, 0)
                e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
                e.setVertexBuffer(b.slice.buffer, offset: b.vertices, index: 3)
                e.setVertexBuffer(b.slice.buffer, offset: b.infos, index: 4)
                e.drawIndexedPrimitives(
                    type: .triangle, indexCount: b.indexCount, indexType: b.isNarrow ? .uint16 : .uint32,
                    indexBuffer: b.slice.buffer, indexBufferOffset: b.indices
                )
            }
        }
    }

    /// Only the roofs without walls: few cells have any.
    private func canopies(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ pipeline: any MTLRenderPipelineState, copies: Int) {
        var isSet = false
        for d in canopyDraws {
            if !isSet { e.setRenderPipelineState(pipeline); isSet = true }
            bind(e, frame, d)
            var shown = d.shown
            e.setFragmentBytes(&shown, length: 4, index: 2)
            for i in d.cell.parts.indices where d.cell.canopies[i] {
                let p = d.cell.parts[i], s = d.cell.span(p, d.level)
                guard s.count > 0 else { continue }
                part(e, d.cell, p)
                e.drawIndexedPrimitives(type: .triangle, indexCount: Int(s.count), indexType: .uint16, indexBuffer: d.cell.slice.buffer, indexBufferOffset: d.cell.indices + Int(s.start) * 2, instanceCount: copies)
            }
        }
    }

    private func bind(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ d: Draw) {
        let c = d.cell
        var place = frame.place(c.frame, height: c.head.level)
        (place.a, place.b) = (d.shown, d.low)
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(c.slice.buffer, offset: c.vertices, index: 3)
        e.setVertexBuffer(c.slice.buffer, offset: c.infos, index: 4)
    }

    private func part(_ e: any MTLRenderCommandEncoder, _ c: StandingCell, _ p: BuildingMesh.Part) {
        guard c.parts.count > 1 else { return }
        e.setVertexBufferOffset(c.vertices + Int(p.vertices.start) * MemoryLayout<BuildingVertex>.stride, index: 3)
        e.setVertexBufferOffset(c.infos + Int(p.infos.start) * MemoryLayout<BuildingInfo>.stride, index: 4)
    }

    func shrink() {
        guard let gpu else { return }
        batcher.shrink(gpu, isSeen: world?.isSeen != false)
        if world?.isSeen == false {
            draws = []; batchDraws = []; canopyDraws = []
            batchScratch.removeAll(keepingCapacity: true)
            unbatchedScratch.removeAll(keepingCapacity: true)
            batchedCanopyScratch.removeAll(keepingCapacity: true)
            store.clear(gpu)
            (misses, needsWish) = (true, true)
        } else {
            store.shrink(gpu, now: ProcessInfo.processInfo.systemUptime)
        }
        // (what was on its way may have been given up with it: `TileFeed.rest`)
        isStale = true
        layoutDirty = true
    }
    func makeRoom(_ bytes: Int) {
        if let gpu {
            batcher.makeRoom(bytes / 4, gpu)
            store.makeRoom(bytes, gpu, now: ProcessInfo.processInfo.systemUptime)
            layoutDirty = true
        }
    }

    var numbers: (cells: Int, drawn: Int, bytes: Int, tight: Double) { (store.cells.count, draws.count + batchDraws.reduce(0) { $0 + $1.batch.memberKeys.count }, store.bytes + batcher.bytes, tight) }
}
