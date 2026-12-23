import CoreLocation
import Metal
import simd

/// swisstopo's buildings: real walls and roofs, at their true height, to scale.
final class BuildingPart: WorldPart {
    let store: BuildingStore
    private var solid: (any MTLRenderPipelineState)?, fading: (any MTLRenderPipelineState)?, canopy: (any MTLRenderPipelineState)?, shadow: (any MTLRenderPipelineState)?
    private var source: Int?, gpu: WorldGPU?, replacings = 0, asked = -Double.infinity

    private let stations: @Sendable () -> StationBuildings?

    /// - Parameter stations: reads the list of the stations' buildings; away from the main thread
    init(sets: BuildingSets = .last(), stations: @escaping @Sendable () -> StationBuildings? = { nil }) {
        store = BuildingStore(sets: sets)
        self.stations = stations
    }

    /// The app's own list of the stations' buildings.
    nonisolated static func bundled() -> StationBuildings? {
        (Bundle.main.url(forResource: "station-buildings", withExtension: "bin") ?? Bundle.main.url(forResource: "station-buildings", withExtension: "bin", subdirectory: "Data/Map"))
            .flatMap { try? Data(contentsOf: $0) }.map(StationBuildings.init)
    }

    func build(_ gpu: WorldGPU) async throws {
        let l = try await gpu.library(BuildingShader.source)
        solid = try await gpu.pipeline(l, "buildingVertex", "buildingFragment")
        fading = try await gpu.pipeline(l, "buildingVertex", "buildingFading")
        canopy = try await gpu.pipeline(l, "canopyVertex", "canopyFragment")
        shadow = try await gpu.pipeline(l, "canopyShadowVertex", "canopyShadowFragment", blend: .over)
        store.stations = await Self.read(stations)
        self.gpu = gpu
    }
    @concurrent private nonisolated static func read(_ list: @Sendable () -> StationBuildings?) async -> StationBuildings? { list() }

    // MARK: Which

    /// The camera the choice was last made for, and when. New tiles: it is made again.
    private var chosen: (eye: SIMD3<Double>, look: SIMD3<Double>, at: Double)?, isStale = true, arrivedNew = false
    private var lastMotion: (x: Double, y: Double, time: Double) = (0, 0, -1), panVel = SIMD2<Double>.zero
    private var quality = Budget.Quality(), moved: Int?
    private var tight = 1.0, full = -Double.infinity
    /// Farther away nothing is drawn: there are too many cells in view to draw each. And whether the choice made is still to be asked for.
    private var crowd = Double.infinity, isWishing = false
    private var waitingGround = 0, lastLandVersion = -1
    private struct Draw { var cell: StandingCell, level: BuildingLevel, shown: Float }
    private var draws: [Draw] = []

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        let now = frame.time, feed = world.feed, gpu = world.gpu
        if let old = moved { feed.want(old, []); moved = nil }
        if source == nil {
            let sets = store.sets, fetch = feed.fetch
            source = feed.add(BuildingSource(sets: sets, lost: { [weak self] in Task { @MainActor in await self?.lost(sets, fetch) } })) { [weak self, weak world] key, blob in
                guard let self, store.sets == sets else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if WorldLoadMode.legacy {
                    if !store.put(key, blob, gpu, now: now) { full = now; world?.soon(2.1) }
                    isStale = true
                } else {
                    if !store.put(key, blob, gpu, now: now, done: { [weak self] in
                        self?.arrivedNew = true
                        self?.isStale = true
                        feed.arrived()
                    }) { full = now; world?.soon(2.1) }
                    if blob == nil { isStale = true }
                }
            }
        }
        if !WorldLoadMode.legacy { updateMotion(frame) }
        if replacings != world.replacings { (replacings, store.replacing) = (world.replacings, world.replacing) }
        let has = chosen.map { simd_distance($0.eye, frame.eye) > 2 || simd_dot($0.look, frame.look) < 0.99995 } ?? true || quality != world.quality
        var waits = has || isStale
        let landVersion = (world.ground as? LandPart)?.store.version ?? -1
        let groundReady = waitingGround > 0 && (landVersion != lastLandVersion || !world.feed.isBusy)
        let immediate = !WorldLoadMode.legacy && (chosen == nil || arrivedNew || groundReady)
        // (ten times a second is often enough while moving; new arrivals are taken in at once)
        if waits, immediate || now - (chosen?.at ?? -1) >= 0.1 {
            lastLandVersion = landVersion
            choose(frame, world)
            if immediate { wish(frame, world); waits = false } else { waits = true }
        } else {
            if isWishing { wish(frame, world) }
            if waits, !has { world.soon(0.1); waits = false }
        }

        draws.removeAll(keepingCapacity: true)
        var moving = false, triangles = 0, calls = 0
        for c in store.cells.values {
            if c.fade.isGone(now) { continue }
            let changes = c.fade.isMoving(now)
            moving = moving || changes
            let box = c.box(frame)
            guard frame.sees(low: box.low, high: box.high) else { continue }
            let t = Float(c.fade.share(now))
            let each = c.canopies.reduce(c.parts.count) { $0 + ($1 ? 2 : 0) }
            if let l = c.fade.level { calls += each; draws.append(Draw(cell: c, level: l, shown: changes ? t : 1)); triangles += Int(c.triangles[l.rawValue]) }
            if changes, let l = c.fade.before { calls += each; draws.append(Draw(cell: c, level: l, shown: t - 1)); triangles += Int(c.triangles[l.rawValue]) }
        }
        world.triangles += triangles
        world.calls += calls
        // (a level that was due during another change comes after it)
        if moving { isStale = true }
        return moving || waits
    }

    /// The folder with the tiles is gone: swisstopo has made its buildings anew. They are taken from where they are now, at once.
    private func lost(_ sets: BuildingSets, _ fetch: @escaping TileFeed.Fetch) async {
        let now = ProcessInfo.processInfo.systemUptime
        guard sets == store.sets, now - asked > 60 else { return }
        asked = now
        guard let new = await BuildingSets.ask(fetch), new != store.sets, let gpu else { return }
        if let source { moved = source }
        (source, isStale) = (nil, true)
        store.move(to: new, gpu)
    }

    /// What the trees need of the draws, who come after.
    private static let after = 60

    private func updateMotion(_ f: WorldFrame) {
        let x = f.anchor.x + f.eye.x * f.anchor.metre, y = f.anchor.y - f.eye.y * f.anchor.metre, dt = f.time - lastMotion.time
        if dt > 0.25 || lastMotion.time < 0 {
            panVel = .zero
        } else if dt > 0.001 {
            let v = SIMD2((x - lastMotion.x) / f.anchor.metre / dt, -(y - lastMotion.y) / f.anchor.metre / dt)
            panVel = panVel * 0.75 + v * 0.25
        } else { return }
        lastMotion = (x, y, f.time)
    }

    private func choose(_ frame: WorldFrame, _ world: WorldContext) {
        let now = frame.time
        chosen = (frame.eye, frame.look, now)
        isStale = false
        arrivedNew = false
        quality = world.quality
        let isOn = frame.zoom >= BuildingChoice.zoom, limits = world.lean ? BuildingChoice.Limits.lean : BuildingChoice.Limits()
        let reach = limits.reach * world.quality.radius
        let isLoading = world.feed.isBusy
        var seen: [(away: Double, triangles: SIMD4<Int32>)] = [], near: [Double] = []
        for c in store.cells.values {
            let box = c.box(frame)
            c.away = simd_distance(simd_clamp(frame.eye, box.low, box.high), frame.eye)
            // (also those that are left out for being too many: there may be room for them again)
            guard frame.sees(low: box.low, high: box.high) else { continue }
            if c.away <= reach { near.append(c.away) }
            if !c.fade.isGone(now) { seen.append((c.away, c.triangles)) }
        }
        crowd = BuildingDetail.within(near, most: max(80, (world.quality.isLight ? Budget.light.calls : Budget.calls) - world.calls - Self.after), now: crowd)
        // (the land and the landmarks are counted by now; the trees come after)
        let most = max(100_000, min(Budget.triangles.buildings, Budget.triangles.all - Budget.triangles.trees - world.triangles))
        tight = BuildingDetail.tight(seen, focal: frame.focal, most: most, now: tight)
        waitingGround = 0
        for c in store.cells.values {
            let stands = c.fade.level != nil
            // (what is there stays a little longer than what is not there comes)
            var isNear = isOn && c.away <= min(reach * (stands ? 1.1 : 1), crowd)
            // (sharp houses on land that is still coarse would stand in it or over it: they come once it is right to some points)
            if isNear, !stands, isLoading, (world.ground?.off(at: c.cell.middle) ?? 0) * frame.focal > 8 * max(c.away, 1) { isNear = false; isStale = true; c.wanted = now; waitingGround += 1 }
            if isNear { c.wanted = now }
            c.fade.go(to: isNear ? BuildingDetail.level(away: c.away, focal: frame.focal, tight: tight, now: c.fade.level) : nil, at: now)
        }

        isWishing = true
    }

    /// In the frame after `choose`: over a town nobody has been to, there is much to ask for.
    private func wish(_ frame: WorldFrame, _ world: WorldContext) {
        isWishing = false
        guard let source else { return }
        // No room a moment ago: nothing new until some of it is free again.
        guard frame.zoom >= BuildingChoice.zoom, frame.time - full > 2 else { world.feed.want(source, []); return }
        let limits = world.lean ? BuildingChoice.Limits.lean : BuildingChoice.Limits()
        world.feed.want(source, BuildingChoice.wishes(frame, store.sets.sets, limits, reach: min(crowd, limits.reach * world.quality.radius), land: world.height(at: frame.middle) ?? frame.shift, panVel: panVel, lean: world.lean, isKnown: store.isKnown))
    }

    // MARK: Drawn

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        switch pass {
        case .solid: if let solid { faces(e, frame, solid, fading: false) }
        case .fading:
            if let fading { faces(e, frame, fading, fading: true) }
            if let canopy { canopies(e, frame, canopy, copies: 1) }
        case .decal: if let shadow { canopies(e, frame, shadow, copies: 4) }
        case .glass: break
        }
    }

    private func faces(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ pipeline: any MTLRenderPipelineState, fading: Bool) {
        var isSet = false
        for d in draws where (d.shown != 1) == fading {
            if !isSet { e.setRenderPipelineState(pipeline); isSet = true }
            bind(e, frame, d.cell, shown: d.shown)
            if fading { var shown = d.shown; e.setFragmentBytes(&shown, length: 4, index: 2) }
            for p in d.cell.parts {
                let s = d.cell.span(p, d.level)
                guard s.count > 0 else { continue }
                part(e, d.cell, p)
                e.drawIndexedPrimitives(type: .triangle, indexCount: Int(s.count), indexType: .uint16, indexBuffer: d.cell.slice.buffer, indexBufferOffset: d.cell.indices + Int(s.start) * 2)
            }
        }
    }

    /// Only the roofs without walls: few cells have any.
    private func canopies(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ pipeline: any MTLRenderPipelineState, copies: Int) {
        var isSet = false
        for d in draws where d.cell.canopies.contains(true) {
            if !isSet { e.setRenderPipelineState(pipeline); isSet = true }
            bind(e, frame, d.cell, shown: d.shown)
            var shown = d.shown
            e.setFragmentBytes(&shown, length: 4, index: 2)
            for (p, has) in zip(d.cell.parts, d.cell.canopies) where has {
                let s = d.cell.span(p, d.level)
                guard s.count > 0 else { continue }
                part(e, d.cell, p)
                e.drawIndexedPrimitives(type: .triangle, indexCount: Int(s.count), indexType: .uint16, indexBuffer: d.cell.slice.buffer, indexBufferOffset: d.cell.indices + Int(s.start) * 2, instanceCount: copies)
            }
        }
    }

    private func bind(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ c: StandingCell, shown: Float) {
        var place = frame.place(c.frame, height: c.head.level)
        place.a = shown
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(c.slice.buffer, offset: c.vertices, index: 3)
        e.setVertexBuffer(c.slice.buffer, offset: c.infos, index: 4)
    }

    private func part(_ e: any MTLRenderCommandEncoder, _ c: StandingCell, _ p: BuildingMesh.Part) {
        guard c.parts.count > 1 else { return }
        e.setVertexBufferOffset(c.vertices + Int(p.vertices.start) * MemoryLayout<BuildingVertex>.stride, index: 3)
        e.setVertexBufferOffset(c.infos + Int(p.infos.start) * MemoryLayout<BuildingInfo>.stride, index: 4)
    }

    func shrink() { if let gpu { store.shrink(gpu, now: ProcessInfo.processInfo.systemUptime) } }

    var numbers: (cells: Int, drawn: Int, bytes: Int, tight: Double) { (store.cells.count, draws.count, store.bytes, tight) }
    var loadState: (drawn: Set<TileKey>, stale: Bool, waitingGround: Int) { (Set(draws.map(\.cell.key)), isStale || isWishing || store.hasPending, waitingGround) }
}
