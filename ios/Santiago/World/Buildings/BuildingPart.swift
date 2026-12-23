import CoreLocation
import Metal
import simd

/// swisstopo's buildings: real walls and roofs, at their true height, to scale.
final class BuildingPart: WorldPart {
    let store: BuildingStore
    private var solid: (any MTLRenderPipelineState)?, fading: (any MTLRenderPipelineState)?, edge: (any MTLRenderPipelineState)?
    private var source: Int?, gpu: WorldGPU?

    init(sets: BuildingSets = .last(), stations: StationBuildings? = nil) {
        store = BuildingStore(sets: sets)
        store.stations = stations
    }

    /// The app's own list of the stations' buildings.
    static func stations() -> StationBuildings? {
        (Bundle.main.url(forResource: "station-buildings", withExtension: "bin") ?? Bundle.main.url(forResource: "station-buildings", withExtension: "bin", subdirectory: "Data/Map"))
            .flatMap { try? Data(contentsOf: $0) }.map(StationBuildings.init)
    }

    func build(_ gpu: WorldGPU) async throws {
        let l = try await gpu.library(BuildingShader.source)
        solid = try await gpu.pipeline(l, "buildingVertex", "buildingFragment")
        fading = try await gpu.pipeline(l, "buildingVertex", "buildingFading")
        edge = try await gpu.pipeline(l, "edgeVertex", "edgeFragment", blend: .over)
        self.gpu = gpu
    }

    // MARK: Which

    /// The cells round the map's middle, worked out anew when it has moved.
    private var around: [(cell: BuildingCell, key: TileKey)] = [], aroundAt: (place: CLLocationCoordinate2D, radius: Double)?
    /// The camera the choice was last made for, and when. New tiles: it is made again.
    private var chosen: (eye: SIMD3<Double>, look: SIMD3<Double>, at: Double)?, isStale = true
    private var tight = 1.0, full = -Double.infinity
    private struct Draw { var cell: StandingCell, level: BuildingLevel, shown: Float }
    private var draws: [Draw] = []

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        let now = frame.time, feed = world.feed, gpu = world.gpu
        if source == nil {
            source = feed.add(BuildingSource(sets: store.sets)) { [weak self] key, blob in
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if !store.put(key, blob, gpu, now: now) { full = now }
                isStale = true
            }
        }
        if store.replaced != world.replaced { store.replaced = world.replaced }
        let has = chosen.map { simd_distance($0.eye, frame.eye) > 2 || simd_dot($0.look, frame.look) < 0.99995 } ?? true
        var waits = has || isStale
        // (ten times a second is often enough; in between the same cells are drawn from where the camera is)
        if waits, now - (chosen?.at ?? -1) >= 0.1 { choose(frame, world); waits = false }

        draws.removeAll(keepingCapacity: true)
        var moving = false, triangles = 0
        for c in store.cells.values {
            if c.fade.isGone(now) { continue }
            let changes = c.fade.isMoving(now)
            moving = moving || changes
            let box = c.box(frame)
            guard frame.sees(low: box.low, high: box.high) else { continue }
            let t = Float(c.fade.share(now))
            if let l = c.fade.level { draws.append(Draw(cell: c, level: l, shown: changes ? t : 1)); triangles += Int(c.triangles[l.rawValue]) }
            if changes, let l = c.fade.before { draws.append(Draw(cell: c, level: l, shown: t - 1)); triangles += Int(c.triangles[l.rawValue]) }
        }
        world.triangles += triangles
        // (a level that was due during another change comes after it)
        if moving { isStale = true }
        return moving || waits
    }

    private func choose(_ frame: WorldFrame, _ world: WorldContext) {
        let now = frame.time
        chosen = (frame.eye, frame.look, now)
        isStale = false
        let isOn = frame.zoom >= BuildingChoice.zoom - 0.5
        let radius = BuildingChoice.radius(zoom: frame.zoom, lean: world.lean) * world.quality.radius
        if isOn, aroundAt.map({ simd_length(LocalFrame($0.place).metres(frame.middle)) > 40 || abs($0.radius / radius - 1) > 0.05 }) ?? true {
            around = store.sets.sets.flatMap { s in s.cells(round: frame.middle, radius: radius).map { ($0, TileKey(s.level, Int($0.key.x), Int($0.key.y))) } }
            aroundAt = (frame.middle, radius)
        }

        let limits = world.lean ? BuildingChoice.Limits.lean : BuildingChoice.Limits()
        var seen: [(away: Double, triangles: SIMD3<Int32>)] = []
        for c in store.cells.values {
            let box = c.box(frame)
            c.away = simd_distance(simd_clamp(frame.eye, box.low, box.high), frame.eye)
            if !c.fade.isGone(now), frame.sees(low: box.low, high: box.high) { seen.append((c.away, c.triangles)) }
        }
        tight = BuildingDetail.tight(seen, focal: frame.focal, most: Budget.triangles.buildings, now: tight)
        for c in store.cells.values {
            let stands = c.fade.level != nil
            // (what is there stays a little longer than what is not there comes)
            let isNear = isOn && c.cell.distance(to: frame.middle) <= radius * (stands ? 1.12 : 1) && c.cell.size * frame.focal / max(1, c.away) >= limits.smallest * (stands ? 0.9 : 1)
            if isNear { c.wanted = now }
            c.fade.go(to: isNear ? BuildingDetail.level(away: c.away, focal: frame.focal, tight: tight, now: c.fade.level) : nil, at: now)
        }

        guard let source else { return }
        // No room a moment ago: nothing new until some of it is free again.
        guard isOn, now - full > 2 else { world.feed.want(source, []); return }
        let missing = around.filter { !store.isKnown($0.key) }, land = world.height(at: frame.middle) ?? frame.shift
        var wishes: [TileQueue.Wish] = []
        wishes.reserveCapacity(missing.count)
        for m in missing {
            let low = frame.anchor.metres(CLLocationCoordinate2D(latitude: m.cell.south, longitude: m.cell.west))
            let high = frame.anchor.metres(CLLocationCoordinate2D(latitude: m.cell.north, longitude: m.cell.east)), ground = frame.up(world.height(at: m.cell.middle) ?? land)
            let near = simd_clamp(SIMD2(frame.eye.x, frame.eye.y), low, high), away = simd_length(SIMD3(near.x, near.y, ground) - frame.eye)
            guard m.cell.size * frame.focal / max(1, away) >= limits.smallest else { continue }
            let isSeen = frame.sees(low: SIMD3(low.x - 20, low.y - 20, ground - 40), high: SIMD3(high.x + 20, high.y + 20, ground + 80))
            // (what is just beside the picture comes after what is in it: the map may turn)
            guard isSeen || m.cell.distance(to: frame.middle) < min(radius, 500) else { continue }
            wishes.append(.init(key: m.key, rank: TileQueue.rank(away: away) * (isSeen ? 1 : 4)))
        }
        world.feed.want(source, Array(wishes.sorted { $0.rank < $1.rank }.prefix(limits.most)))
    }

    // MARK: Drawn

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        switch pass {
        case .solid: if let solid { faces(e, frame, solid, fading: false) }
        case .fading: if let fading { faces(e, frame, fading, fading: true) }
        case .decal:
            guard let edge else { return }
            var isSet = false
            for d in draws where d.level == .near && d.cell.away < (d.cell.hasStation ? 1560 : 780) {
                if !isSet { e.setRenderPipelineState(edge); isSet = true }
                bind(e, frame, d.cell, shown: abs(d.shown))
                for p in d.cell.parts where p.edges.count > 0 {
                    part(e, d.cell, p)
                    e.drawIndexedPrimitives(type: .line, indexCount: Int(p.edges.count), indexType: .uint16, indexBuffer: d.cell.slice.buffer, indexBufferOffset: d.cell.edges + Int(p.edges.start) * 2)
                }
            }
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
}
