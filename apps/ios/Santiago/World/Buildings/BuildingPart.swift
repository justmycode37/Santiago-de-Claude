import CoreLocation
import Metal
import simd

/// swisstopo's buildings: real walls and roofs, at their true height, to scale.
final class BuildingPart: WorldPart {
    let store: BuildingStore
    private var solid: (any MTLRenderPipelineState)?, fading: (any MTLRenderPipelineState)?,
                canopy: (any MTLRenderPipelineState)?, cover: (any MTLRenderPipelineState)?,
                shadow: (any MTLRenderPipelineState)?
    private weak var world: WorldContext?
    private var source: Int?, gpu: WorldGPU?, replacings = 0, asked = -Double.infinity

    private let stations: @Sendable () -> StationBuildings?, shader: String

    /// - Parameter stations: reads the list of the stations' buildings; away from the main thread
    /// - Parameter shader: how they look
    init(
        sets: BuildingSets = .last(),
        shader: String = BuildingShader.source,
        stations: @escaping @Sendable () -> StationBuildings? = { nil }
    ) {
        self.shader = shader
        store = BuildingStore(sets: sets)
        self.stations = stations
    }

    /// The app's own list of the stations' buildings.
    nonisolated static func bundled() -> StationBuildings? {
        (Bundle.main.url(forResource: "station-buildings", withExtension: "bin") ?? Bundle.main.url(
            forResource: "station-buildings",
            withExtension: "bin",
            subdirectory: "Data/Map"
        ))
        .flatMap { try? Data(contentsOf: $0) }.map(StationBuildings.init)
    }

    var isFirst: Bool { true }

    func build(_ gpu: WorldGPU) async throws {
        async let had = Self.read(stations)
        let l = try await gpu.library(GroundShader.source + shader)
        async let solid = gpu.pipeline(l, "buildingVertex", "buildingFragment"), fading = gpu.pipeline(
            l,
            "buildingVertex",
            "buildingFading"
        )
        async let canopy = gpu.pipeline(l, "canopyVertex", "canopyFragment"), shadow = gpu.pipeline(
            l,
            "canopyShadowVertex",
            "canopyShadowFragment",
            blend: .over
        )
        async let cover = gpu.pipeline(l, "canopyVertex", "canopyCover", blend: .unseen)
        (self.solid, self.fading, self.canopy, self.cover, self.shadow) = try await (
            solid,
            fading,
            canopy,
            cover,
            shadow
        )
        store.stations = await had
        self.gpu = gpu
    }
    @concurrent private nonisolated static func read(_ list: @Sendable () -> StationBuildings?) async
        -> StationBuildings?
    {
        list()
    }

    // MARK: Which

    /// The camera the choice was last made for, and when. New tiles: it is made again.
    private var chosen: (eye: SIMD3<Double>, look: SIMD3<Double>, anchor: SIMD2<Double>, at: Double)?, isStale = true
    private var quality = Budget.Quality(), moved: Int?
    private var landVersion = -1, isLandComing = true, lastPlane = SIMD2<Double>(.nan, .nan)
    private var motion = WorldPrefetch.Motion()
    private var lookAheadPoint: CLLocationCoordinate2D?
    /// Distances of already-loaded visible cells from the latest `choose` pass so `wish` applies the exact `crowd` cell ceiling before downloading.
    private var knownVisibleDistances: [Double] = []
    private(set) var visibleCellBudget = Budget.calls
    private var tight = 1.0, full = -Double.infinity
    /// Farther away nothing is drawn: there are too many cells in view to draw each. And whether the choice made is still to be asked for.
    private var crowd = Double.infinity, isWishing = false
    /// Houses in the picture are still on their way.
    private var misses = true
    /// The view moved, or all cells were cleared: `misses` is not known for this view until the next `wish`.
    private var needsWish = true
    /// Those of the houses nearby that were asked for. (In a big town some house far away is being copied in nearly every frame: only these are waited for.)
    private var nearby: Set<TileKey> = []
    var isReady: Bool { hasNear && store.busy.isDisjoint(with: nearby) }
    /// None of the houses nearby is still to be loaded.
    var hasNear: Bool { !misses && !needsWish }
    /// Wishes chosen in the latest `wish` frame (exposed for tests).
    private(set) var lastWishes: [TileQueue.Wish] = []
    /// `low`: how much of their height the houses still lack.
    private struct Draw { var cell: StandingCell, level: BuildingLevel, shown: Float, low: Float = 0, isCut = false }
    private var draws: [Draw] = []

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        self.world = world
        let now = frame.time, feed = world.feed, gpu = world.gpu
        if let old = moved { feed.want(old, []); moved = nil }
        if source == nil {
            let sets = store.sets, fetch = feed.fetch
            source = feed.add(BuildingSource(
                sets: sets,
                lost: { [weak self] in Task { @MainActor in await self?.lost(sets, fetch) } }
            )) { [weak self, weak feed] key, blob in
                guard let self, store.sets == sets else { return }
                store.putAsync(
                    key, blob, gpu,
                    now: { ProcessInfo.processInfo.systemUptime },
                    onFull: { [weak self] in
                        self?.full = ProcessInfo.processInfo.systemUptime
                        gpu.arena.isRefused = true
                    },
                    done: { [weak self] in
                        self?.isStale = true
                        feed?.arrived()
                    }
                )
            }
        }
        if replacings != world.replacings { (replacings, store.replacing) = (world.replacings, world.replacing) }
        // Refresh frustum wishes as terrain refines or tilt/plane settles (throttled to 0.1 s, zero wakeups at rest).
        let groundVersion = world.ground?.version ?? -1
        if groundVersion != landVersion { (landVersion, isStale) = (groundVersion, true) }
        // (no more of it comes: what waited for it is asked for as things are)
        let isComing = world.ground?.isComing ?? true
        if isComing != isLandComing { (isLandComing, isStale) = (isComing, isStale || !isComing) }
        let plane = SIMD2(frame.shift, max(frame.rise, WorldFrame.rise(pitch: frame.pitch)))
        if !(abs(plane.x - lastPlane.x) <= 1 && abs(plane.y - lastPlane.y) <= 0.05 &&
            (plane.y != 1 || lastPlane.y == 1))
        {
            (lastPlane, isStale) = (plane, true)
        }
        // (no room a while ago: now there may be some)
        if full > -.infinity, now - full > gpu.arena.pause { (full, isStale) = (-.infinity, true) }
        lookAheadPoint = world.lean ? nil : motion.lookAhead(for: frame)
        let anchor = SIMD2(frame.anchor.x, frame.anchor.y)
        let cameraMoved = chosen
            .map {
                simd_distance($0.eye, frame.eye) > 2 || simd_dot($0.look, frame.look) < 0.99995 || $0.anchor != anchor
            } ??
            true
        // (what was far away may be near now)
        if cameraMoved { needsWish = true; nearby.formUnion(store.busy) }
        let has = cameraMoved || quality != world.quality || reserve != after(world)
        var waits = has || isStale
        // Track whether warm on-disk visible building cells are still mounting so farther remote cells wait ~40 ms until `crowd` settles.
        if let source { feed.updateLocalSlowState(source: source, storeBusy: store.isBusy, frame: gpu.ring.frame) }
        // Wait for bundled z6/z9 terrain (~10 ms locally) while land is loading before the very first building wish so Frame 1 never projects the frustum at sea level (shift = 0).
        if frame.zoom >= BuildingChoice.zoom, world.ground != nil, store.cells.isEmpty,
           world.height(at: frame.middle) == nil,
           world.ground?.isAtWork == true || world.feed.isBusy
        {
            needsWish = true
            misses = true
            return true
        }
        // (ten times a second is often enough; on the very first empty-store frame, or right when warm land/buildings finish mounting, wish immediately)
        let forceRechoose = feed
            .isLocalLandJustSettled || (source.map { feed.isLocalSlowJustSettled(source: $0) } ?? false)
        let wishNow = (chosen == nil && store.cells.isEmpty) || forceRechoose
        if (waits && now - (chosen?.at ?? -1) >= 0.1) || forceRechoose {
            choose(frame, world)
            if wishNow && isWishing { wish(frame, world) }
            waits = true
        } else {
            if isWishing { wish(frame, world) }
            if waits, !has { world.soon(0.1); waits = false }
        }

        if let o = world.opening { open(o, gpu) }
        draws.removeAll(keepingCapacity: true)
        var moving = false, triangles = 0, calls = 0
        for c in store.cells.values {
            if c.fade.isGone(now) { continue }
            let changes = c.fade.isMoving(now)
            moving = moving || changes
            let box = c.box(frame)
            guard frame.sees(low: box.low, high: box.high) else { continue }
            let t = Float(c.fade.share(now)), isCut = world.isCut(box.low, box.high)
            let each = c.canopies.reduce(c.parts.count) { $0 + ($1 ? 3 : 0) }
            if let l = c.fade.level {
                let new = c.fade.coming(now, isCalm: world.isCalm)
                calls += each
                draws.append(Draw(cell: c, level: l, shown: Float(new.shown), low: Float(new.low), isCut: isCut))
                triangles += Int(c.triangles[l.rawValue])
            }
            if changes, let l = c.fade.before { calls += each; draws.append(Draw(
                cell: c,
                level: l,
                shown: t - 1,
                isCut: isCut
            )); triangles += Int(c.triangles[l.rawValue]) }
        }
        // (once more for what is under roofs, `cover`)
        if world.vehicles > 0 { for d in draws where d.cell.canopies.contains(true) { for (p, has) in zip(
            d.cell.parts,
            d.cell.canopies
        ) where has { triangles += Int(d.cell.span(p, d.level).count) / 3 } } }
        world.triangles += triangles
        world.calls += calls
        // (a level that was due during another change comes after it)
        if moving { isStale = true }
        return moving || waits
    }

    /// A station stands ready whose levels can be looked at: which of them are under which house, a tile after the other.
    private func open(_ o: WorldOpening, _ gpu: WorldGPU) {
        guard !isOpening else { return }
        for c in store.cells.values where c.opened != o.id {
            guard o.isNear(c.frame, SIMD2<Double>(c.head.reach)) else {
                if c.opened != 0 { c.open([], gpu) }
                c.opened = o.id
                continue
            }
            isOpening = true
            Task {
                let floors = await store.floors(of: c, by: o, gpu)
                isOpening = false
                guard let floors else { return }
                c.opened = o.id
                c.open(floors, gpu)
                world?.feed.arrived()
            }
            return
        }
    }
    private var isOpening = false

    /// The folder with the tiles is gone: swisstopo has made its buildings anew. They are taken from where they are now, at once.
    private func lost(_ sets: BuildingSets, _ fetch: TileFeed.Fetch) async {
        let now = ProcessInfo.processInfo.systemUptime
        guard sets == store.sets, now - asked > 60 else { return }
        asked = now
        guard let new = await BuildingSets.ask(fetch), new != store.sets, let gpu else { return }
        if let source { moved = source }
        (source, isStale, misses, needsWish) = (nil, true, true, true)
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
        let isOn = frame.zoom >= BuildingChoice.zoom,
            limits = world.lean ? BuildingChoice.Limits.lean : BuildingChoice.Limits()
        let reach = limits.reach * world.quality.radius
        let isLoading = world.feed.isBusy
        var seen: [(away: Double, triangles: SIMD4<Int32>)] = [], near: [Double] = []
        var nearCalls = 0
        for c in store.cells.values {
            let box = c.box(frame)
            c.away = simd_distance(simd_clamp(frame.eye, box.low, box.high), frame.eye)
            // (also those that are left out for being too many: there may be room for them again)
            guard frame.sees(low: box.low, high: box.high) else { continue }
            if c.away <= reach {
                near.append(c.away)
                nearCalls += c.canopies.reduce(c.parts.count) { $0 + ($1 ? 3 : 0) }
            }
            if !c.fade.isGone(now) { seen.append((c.away, c.triangles)) }
        }
        // Count cells as cells (converting remaining draw-call budget by measured calls-per-cell, defaulting to 1.5 before cells load).
        let callBudget = max(80, world.quality.calls - world.calls - reserve)
        let callsPerCell = near.isEmpty ? 1.5 : max(1.0, Double(nearCalls) / Double(near.count))
        visibleCellBudget = max(60, Int((Double(callBudget) / callsPerCell).rounded(.down)))
        knownVisibleDistances = near
        crowd = BuildingDetail.within(near, most: visibleCellBudget, now: crowd)
        // (the land and the landmarks are counted by now; the trees come after)
        let most = max(
            100_000,
            min(Budget.triangles.buildings, Budget.triangles.all - Budget.triangles.trees - world.triangles)
        )
        tight = BuildingDetail.tight(seen, focal: frame.focal, most: most, now: tight)
        for c in store.cells.values {
            let stands = c.fade.level != nil
            // (what is there stays a little longer than what is not there comes)
            var isNear = isOn && c.away <= min(reach * (stands ? 1.1 : 1), crowd)
            // (sharp houses on land that is still coarse would stand in it or over it: they come once it is right to some points)
            if isNear, !stands, isLoading,
               (world.ground?.off(at: c.cell.nearest(to: frame.middle)) ?? 0) * frame.focal > 8 * max(
                   c.away,
                   1
               ) { isNear = false; isStale = true; c.wanted = now }
            if isNear { c.wanted = now }
            c.fade.go(
                to: isNear ? BuildingDetail
                    .level(away: c.away, focal: frame.focal, tight: tight, now: c.fade.level) : nil,
                at: now
            )
        }

        isWishing = true
    }

    /// In the frame after `choose`: over a town nobody has been to, there is much to ask for.
    private func wish(_ frame: WorldFrame, _ world: WorldContext) {
        (isWishing, needsWish) = (false, false)
        guard let source else { return }
        // No room a moment ago: nothing new until some of it is free again.
        misses = false
        guard frame.zoom >= BuildingChoice.zoom,
              full == -.infinity
        else { (lastWishes, nearby) = ([], []); world.feed.want(
            source,
            []
        ); return }
        let limits = world.lean ? BuildingChoice.Limits.lean : BuildingChoice.Limits()
        // (from where one stands to a little beyond the middle of the picture)
        let near = TileQueue.rank(away: min(
            2500,
            simd_length(frame.eye - SIMD3(frame.anchor.metres(frame.middle), 0)) * 1.4
        ))
        let list = BuildingChoice.wishes(
            frame, store.sets.sets, limits,
            reach: min(crowd, limits.reach * world.quality.radius),
            land: world.height(at: frame.middle) ?? frame.shift,
            cellHeights: { world.ground?.cellHeights(west: $0, south: $1, east: $2, north: $3) },
            lookAhead: world.lean ? nil : lookAheadPoint,
            maxVisible: visibleCellBudget,
            knownVisibleDistances: knownVisibleDistances,
            nearRank: near,
            isLandComing: isLandComing,
            isKnown: store.isKnown
        )
        lastWishes = list
        let missing = list.filter { $0.rank < near }.map(\.key)
        misses = !missing.isEmpty
        nearby = nearby.intersection(store.busy).union(missing)
        world.feed.want(source, list)
    }

    // MARK: Drawn

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        switch pass {
        case .solid: if let solid { faces(e, frame, solid, fading: false) }
        case .fading:
            if let fading { faces(e, frame, fading, fading: true) }
            if let canopy { canopies(e, frame, canopy, copies: 1) }
        case .decal: if let shadow { canopies(e, frame, shadow, copies: 4) }
        case .moving: if let cover, world.vehicles > 0 { e.setDepthStencilState(world.gpu.nearest); canopies(
                e,
                frame,
                cover,
                copies: 1
            ) }
        case .glass: break
        }
    }

    private func faces(
        _ e: any MTLRenderCommandEncoder,
        _ frame: WorldFrame,
        _ pipeline: any MTLRenderPipelineState,
        fading: Bool
    ) {
        var isSet = false
        for d in draws where (d.shown != 1 || d.isCut) == fading {
            if !isSet { e.setRenderPipelineState(pipeline); isSet = true }
            bind(e, frame, d)
            if fading { var shown = d.shown; e.setFragmentBytes(&shown, length: 4, index: 2) }
            for p in d.cell.parts {
                let s = d.cell.span(p, d.level)
                guard s.count > 0 else { continue }
                part(e, d.cell, p)
                e.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: Int(s.count),
                    indexType: .uint16,
                    indexBuffer: d.cell.slice.buffer,
                    indexBufferOffset: d.cell.indices + Int(s.start) * 2
                )
            }
        }
    }

    /// Only the roofs without walls: few cells have any.
    private func canopies(
        _ e: any MTLRenderCommandEncoder,
        _ frame: WorldFrame,
        _ pipeline: any MTLRenderPipelineState,
        copies: Int
    ) {
        var isSet = false
        for d in draws where d.cell.canopies.contains(true) {
            if !isSet { e.setRenderPipelineState(pipeline); isSet = true }
            bind(e, frame, d)
            var shown = d.shown
            e.setFragmentBytes(&shown, length: 4, index: 2)
            for (p, has) in zip(d.cell.parts, d.cell.canopies) where has {
                let s = d.cell.span(p, d.level)
                guard s.count > 0 else { continue }
                part(e, d.cell, p)
                e.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: Int(s.count),
                    indexType: .uint16,
                    indexBuffer: d.cell.slice.buffer,
                    indexBufferOffset: d.cell.indices + Int(s.start) * 2,
                    instanceCount: copies
                )
            }
        }
    }

    private func bind(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ d: Draw) {
        let c = d.cell
        var place = frame.place(c.frame, height: c.head.level)
        (place.a, place.b) = (d.shown, d.low)
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(c.slice.buffer, offset: c.vertices, index: 3)
        c.bind(e, at: 4)
    }

    private func part(_ e: any MTLRenderCommandEncoder, _ c: StandingCell, _ p: BuildingMesh.Part) {
        guard c.parts.count > 1 else { return }
        e.setVertexBufferOffset(c.vertices + Int(p.vertices.start) * MemoryLayout<BuildingVertex>.stride, index: 3)
        e.setVertexBufferOffset(c.infos.offset + Int(p.infos.start) * MemoryLayout<BuildingInfo>.stride, index: 4)
    }

    func shrink() {
        guard let gpu else { return }
        if world?.isSeen == false { draws = []; store.clear(gpu); motion.reset(); lookAheadPoint = nil; (
            misses,
            needsWish
        ) = (true, true) } else { store.shrink(gpu, now: ProcessInfo.processInfo.systemUptime) }
        // (what was on its way may have been given up with it: `TileFeed.rest`)
        isStale = true
    }
    func makeRoom(_ bytes: Int) {
        if let gpu { store.makeRoom(bytes, gpu, now: ProcessInfo.processInfo.systemUptime) }
    }

    var numbers: (cells: Int, drawn: Int, bytes: Int, tight: Double) { (
        store.cells.count,
        draws.count,
        store.bytes,
        tight
    ) }
}
