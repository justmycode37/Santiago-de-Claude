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
        solid = try await gpu.pipeline(l, "buildingVertex", "buildingFragment", indirect: true)
        fading = try await gpu.pipeline(l, "buildingVertex", "buildingFading", indirect: true)
        canopy = try await gpu.pipeline(l, "canopyVertex", "canopyFragment", indirect: true)
        shadow = try await gpu.pipeline(l, "canopyShadowVertex", "canopyShadowFragment", blend: .over, indirect: true)
        store.stations = await Self.read(stations)
        self.gpu = gpu
    }
    @concurrent private nonisolated static func read(_ list: @Sendable () -> StationBuildings?) async -> StationBuildings? { list() }

    // MARK: Which

    /// The camera the choice was last made for, and when. New tiles: it is made again.
    private var chosen: (eye: SIMD3<Double>, look: SIMD3<Double>, at: Double)?, isStale = true
    private var quality = Budget.Quality(), moved: Int?
    private var tight = 1.0, full = -Double.infinity
    /// Farther away nothing is drawn when indirect draws are unavailable and too many cells are in view. And whether the choice made is still to be asked for.
    private var crowd = Double.infinity, isWishing = false
    private struct Draw { var cell: StandingCell, level: BuildingLevel, shown: Float, uniformOffset: Int, away: Double }
    private var solidDraws: [Draw] = [], fadingDraws: [Draw] = [], canopyDraws: [Draw] = []
    private var icbRanges = (solid: 0..<0, fading: 0..<0, canopy: 0..<0, shadow: 0..<0)

    /// Compact canopy-only index ranges keyed by live `StandingCell` identity, holding a weak ref so freed/reused addresses never alias.
    private struct CanopyMesh {
        struct PartSpan { var partIndex: Int; var spans: (Range<Int>, Range<Int>, Range<Int>, Range<Int>) }
        weak var cell: StandingCell?
        var slice: WorldArena.Slice?
        var parts: [PartSpan]
        func span(_ p: PartSpan, _ l: BuildingLevel) -> Range<Int> {
            switch l { case .near: p.spans.0; case .middle: p.spans.1; case .far: p.spans.2; case .block: p.spans.3 }
        }
    }
    private var canopyCache: [ObjectIdentifier: CanopyMesh] = [:]

    private func canopyMesh(for c: StandingCell, _ gpu: WorldGPU) -> CanopyMesh {
        let id = ObjectIdentifier(c)
        if let existing = canopyCache[id] {
            if existing.cell === c { return existing }
            if let slice = existing.slice { gpu.arena.give(slice, after: gpu.ring.frame) }
            canopyCache.removeValue(forKey: id)
        }
        let base = c.slice.buffer.contents()
        let vStride = MemoryLayout<BuildingVertex>.stride, iStride = MemoryLayout<BuildingInfo>.stride
        var packed: [UInt16] = [], partSpans: [CanopyMesh.PartSpan] = []
        for (pi, p) in c.parts.enumerated() where c.canopies[pi] {
            let verts = (base + c.vertices + Int(p.vertices.start) * vStride).assumingMemoryBound(to: BuildingVertex.self)
            let infos = (base + c.infos + Int(p.infos.start) * iStride).assumingMemoryBound(to: BuildingInfo.self)
            func filter(_ s: BuildingMesh.Span) -> Range<Int> {
                let start = packed.count, n = Int(s.count)
                if n >= 3 {
                    let idx = (base + c.indices + Int(s.start) * 2).assumingMemoryBound(to: UInt16.self)
                    var k = 0
                    while k + 2 < n {
                        let i0 = idx[k], i1 = idx[k + 1], i2 = idx[k + 2]
                        if infos[Int(verts[Int(i0)].building & 0x7fff)].flags & BuildingInfo.canopy != 0 {
                            packed.append(i0); packed.append(i1); packed.append(i2)
                        }
                        k += 3
                    }
                }
                return start..<packed.count
            }
            let r = (filter(p.near), filter(p.middle), filter(p.far), filter(p.block))
            if !r.0.isEmpty || !r.1.isEmpty || !r.2.isEmpty || !r.3.isEmpty { partSpans.append(.init(partIndex: pi, spans: r)) }
        }
        let mesh = (!packed.isEmpty ? gpu.arena.take(packed.count * 2) : nil).map { slice -> CanopyMesh in
            packed.withUnsafeBytes { if let src = $0.baseAddress { slice.contents.copyMemory(from: src, byteCount: $0.count) } }
            return CanopyMesh(cell: c, slice: slice, parts: partSpans)
        } ?? CanopyMesh(cell: c, slice: nil, parts: partSpans)
        canopyCache[id] = mesh
        return mesh
    }

    private func pruneCanopyCache(_ gpu: WorldGPU) {
        guard !canopyCache.isEmpty else { return }
        let live = Set(store.cells.values.map(ObjectIdentifier.init))
        for (id, cm) in canopyCache where cm.cell == nil || !live.contains(id) {
            if let slice = cm.slice { gpu.arena.give(slice, after: gpu.ring.frame) }
            canopyCache.removeValue(forKey: id)
        }
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        let now = frame.time, feed = world.feed, gpu = world.gpu
        if let old = moved { feed.want(old, []); moved = nil }
        if source == nil {
            let sets = store.sets, fetch = feed.fetch
            source = feed.add(BuildingSource(sets: sets, lost: { [weak self] in Task { @MainActor in await self?.lost(sets, fetch) } })) { [weak self, weak world] key, blob in
                guard let self, store.sets == sets else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if !store.put(key, blob, gpu, now: now) { full = now; world?.soon(2.1) }
                pruneCanopyCache(gpu)
                isStale = true
            }
        }
        if replacings != world.replacings { (replacings, store.replacing) = (world.replacings, world.replacing) }
        let has = chosen.map { simd_distance_squared($0.eye, frame.eye) > 4 || simd_dot($0.look, frame.look) < 0.99995 } ?? true || quality != world.quality
        var waits = has || isStale
        // (ten times a second is often enough; in between the same cells are drawn from where the camera is)
        if waits, now - (chosen?.at ?? -1) >= 0.1 { choose(frame, world); waits = true } else {
            if isWishing { wish(frame, world) }
            if waits, !has { world.soon(0.1); waits = false }
        }

        solidDraws.removeAll(keepingCapacity: true)
        fadingDraws.removeAll(keepingCapacity: true)
        canopyDraws.removeAll(keepingCapacity: true)
        var moving = false, triangles = 0, calls = 0
        for c in store.cells.values {
            if c.fade.isGone(now) { continue }
            let changes = c.fade.isMoving(now)
            moving = moving || changes
            let box = c.box(frame)
            guard frame.sees(low: box.low, high: box.high) else { continue }
            let t = Float(c.fade.share(now))
            let hasCanopy = c.canopies.contains(true)
            let each = hasCanopy ? c.canopies.reduce(c.parts.count) { $0 + ($1 ? 2 : 0) } : c.parts.count
            if let l = c.fade.level {
                let shown: Float = changes ? t : 1
                let d = Draw(cell: c, level: l, shown: shown, uniformOffset: 0, away: c.away)
                if shown == 1 { solidDraws.append(d) } else { fadingDraws.append(d) }
                if hasCanopy { canopyDraws.append(d) }
                triangles += Int(c.triangles[l.rawValue])
                calls += each
            }
            if changes, let l = c.fade.before {
                let d = Draw(cell: c, level: l, shown: t - 1, uniformOffset: 0, away: c.away)
                fadingDraws.append(d)
                if hasCanopy { canopyDraws.append(d) }
                triangles += Int(c.triangles[l.rawValue])
                calls += each
            }
        }
        // Sort solid buildings front-to-back for early-Z / HSR efficiency.
        if solidDraws.count > 1 { solidDraws.sort { $0.away < $1.away } }
        let total = solidDraws.count + fadingDraws.count
        if total > 0, let room = gpu.ring.room(total, of: WorldPlace.self) {
            let stride = MemoryLayout<WorldPlace>.stride
            var slot = 0
            for i in solidDraws.indices {
                var p = frame.place(solidDraws[i].cell.frame, height: solidDraws[i].cell.head.level)
                p.a = solidDraws[i].shown
                room.values[slot] = p
                solidDraws[i].uniformOffset = room.offset + slot * stride
                slot += 1
            }
            for i in fadingDraws.indices {
                var p = frame.place(fadingDraws[i].cell.frame, height: fadingDraws[i].cell.head.level)
                p.a = fadingDraws[i].shown
                room.values[slot] = p
                fadingDraws[i].uniformOffset = room.offset + slot * stride
                slot += 1
            }
            for i in canopyDraws.indices {
                let cd = canopyDraws[i]
                if cd.shown == 1 {
                    if let m = solidDraws.first(where: { $0.cell === cd.cell && $0.level == cd.level }) { canopyDraws[i].uniformOffset = m.uniformOffset }
                } else if let m = fadingDraws.first(where: { $0.cell === cd.cell && $0.level == cd.level && $0.shown == cd.shown }) {
                    canopyDraws[i].uniformOffset = m.uniformOffset
                }
            }
        }
        world.triangles += triangles
        let icbCalls = (solidDraws.isEmpty ? 0 : 1) + (fadingDraws.isEmpty ? 0 : 1) + (canopyDraws.isEmpty ? 0 : 2)
        world.calls += gpu.icb != nil ? icbCalls : calls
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
        (source, isStale) = (nil, true)
        store.move(to: new, gpu)
        pruneCanopyCache(gpu)
    }

    /// What the trees need of the draws, who come after.
    private static let after = 60

    private func choose(_ frame: WorldFrame, _ world: WorldContext) {
        let now = frame.time
        chosen = (frame.eye, frame.look, now)
        isStale = false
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
        // With indirect command buffers, hundreds of cells execute in a single draw call; cap only at ICB capacity.
        let maxCells = world.gpu.icb != nil ? WorldICB.capacity - 512 : max(80, (world.quality.isLight ? Budget.light.calls : Budget.calls) - world.calls - Self.after)
        crowd = BuildingDetail.within(near, most: maxCells, now: crowd)
        // (the land and the landmarks are counted by now; the trees come after)
        let most = max(100_000, min(Budget.triangles.buildings, Budget.triangles.all - Budget.triangles.trees - world.triangles))
        tight = BuildingDetail.tight(seen, focal: frame.focal, most: most, now: tight)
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
        isWishing = false
        guard let source else { return }
        // No room a moment ago: nothing new until some of it is free again.
        guard frame.zoom >= BuildingChoice.zoom, frame.time - full > 2 else { world.feed.want(source, []); return }
        let limits = world.lean ? BuildingChoice.Limits.lean : BuildingChoice.Limits()
        world.feed.want(source, BuildingChoice.wishes(frame, store.sets.sets, limits, reach: min(crowd, limits.reach * world.quality.radius), land: world.height(at: frame.middle) ?? frame.shift, isKnown: store.isKnown))
    }

    // MARK: Drawn

    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        icbRanges = (0..<0, 0..<0, 0..<0, 0..<0)
        guard let icb = world.gpu.icb else { return }
        let wAddr = icb.worldAddress, ringBase = world.gpu.ring.buffer.gpuAddress
        let vStride = UInt64(MemoryLayout<BuildingVertex>.stride), iStride = UInt64(MemoryLayout<BuildingInfo>.stride)

        func recordFaces(_ list: [Draw], fading: Bool) -> Range<Int> {
            let start = icb.count
            for d in list {
                let c = d.cell, bufAddr = c.slice.buffer.gpuAddress, placeAddr = ringBase + UInt64(d.uniformOffset)
                for p in c.parts {
                    let s = c.span(p, d.level)
                    guard s.count > 0 else { continue }
                    icb.add(WorldICB.Command(
                        vb0: wAddr, vb2: placeAddr,
                        vb3: bufAddr + UInt64(c.vertices) + UInt64(p.vertices.start) * vStride,
                        vb4: bufAddr + UInt64(c.infos) + UInt64(p.infos.start) * iStride,
                        fb0: wAddr, fb2: fading ? placeAddr : 0,
                        indexBuffer: bufAddr + UInt64(c.indices + Int(s.start) * 2),
                        indexCount: s.count, instanceCount: 1, indexType: 0
                    ))
                }
            }
            return start..<icb.count
        }

        func recordCanopies(copies: UInt32) -> Range<Int> {
            let start = icb.count
            for d in canopyDraws {
                let c = d.cell, bufAddr = c.slice.buffer.gpuAddress, placeAddr = ringBase + UInt64(d.uniformOffset)
                let cm = canopyMesh(for: c, world.gpu)
                if let cSlice = cm.slice {
                    let cIdxBase = cSlice.buffer.gpuAddress + UInt64(cSlice.offset)
                    for ps in cm.parts {
                        let r = cm.span(ps, d.level)
                        guard !r.isEmpty else { continue }
                        let p = c.parts[ps.partIndex]
                        icb.add(WorldICB.Command(
                            vb0: wAddr, vb2: placeAddr,
                            vb3: bufAddr + UInt64(c.vertices) + UInt64(p.vertices.start) * vStride,
                            vb4: bufAddr + UInt64(c.infos) + UInt64(p.infos.start) * iStride,
                            fb0: copies == 1 ? wAddr : 0, fb2: copies == 1 ? placeAddr : 0,
                            indexBuffer: cIdxBase + UInt64(r.lowerBound * 2),
                            indexCount: UInt32(r.count), instanceCount: copies, indexType: 0
                        ))
                    }
                } else {
                    for (p, has) in zip(c.parts, c.canopies) where has {
                        let s = c.span(p, d.level)
                        guard s.count > 0 else { continue }
                        icb.add(WorldICB.Command(
                            vb0: wAddr, vb2: placeAddr,
                            vb3: bufAddr + UInt64(c.vertices) + UInt64(p.vertices.start) * vStride,
                            vb4: bufAddr + UInt64(c.infos) + UInt64(p.infos.start) * iStride,
                            fb0: copies == 1 ? wAddr : 0, fb2: copies == 1 ? placeAddr : 0,
                            indexBuffer: bufAddr + UInt64(c.indices + Int(s.start) * 2),
                            indexCount: s.count, instanceCount: copies, indexType: 0
                        ))
                    }
                }
            }
            return start..<icb.count
        }

        icbRanges = (recordFaces(solidDraws, fading: false), recordFaces(fadingDraws, fading: true),
                     recordCanopies(copies: 1), recordCanopies(copies: 4))
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        if let icb = world.gpu.icb {
            func exec(_ range: Range<Int>, _ pso: (any MTLRenderPipelineState)?) {
                guard !range.isEmpty, let pso else { return }
                e.setRenderPipelineState(pso)
                e.executeCommandsInBuffer(icb.buffer, range: range)
                world.draws += 1
            }
            switch pass {
            case .solid: exec(icbRanges.solid, solid)
            case .fading:
                exec(icbRanges.fading, fading)
                exec(icbRanges.canopy, canopy)
            case .decal: exec(icbRanges.shadow, shadow)
            case .glass: break
            }
            return
        }
        switch pass {
        case .solid: if let solid, !solidDraws.isEmpty { faces(e, world, solid, solidDraws, fading: false) }
        case .fading:
            if let fading, !fadingDraws.isEmpty { faces(e, world, fading, fadingDraws, fading: true) }
            if let canopy, !canopyDraws.isEmpty { canopies(e, world, canopy, copies: 1) }
        case .decal: if let shadow, !canopyDraws.isEmpty { canopies(e, world, shadow, copies: 4) }
        case .glass: break
        }
    }

    private func faces(_ e: any MTLRenderCommandEncoder, _ world: WorldContext, _ pipeline: any MTLRenderPipelineState, _ list: [Draw], fading: Bool) {
        e.setRenderPipelineState(pipeline)
        let ringBuf = world.gpu.ring.buffer
        e.setVertexBuffer(ringBuf, offset: 0, index: 2)
        if fading { e.setFragmentBuffer(ringBuf, offset: 0, index: 2) }
        var lastBuf: ObjectIdentifier?
        for d in list {
            let c = d.cell, buf = c.slice.buffer, id = ObjectIdentifier(buf)
            e.setVertexBufferOffset(d.uniformOffset, index: 2)
            if fading { e.setFragmentBufferOffset(d.uniformOffset, index: 2) }
            if id != lastBuf {
                lastBuf = id
                e.setVertexBuffer(buf, offset: c.vertices, index: 3)
                e.setVertexBuffer(buf, offset: c.infos, index: 4)
            } else {
                e.setVertexBufferOffset(c.vertices, index: 3)
                e.setVertexBufferOffset(c.infos, index: 4)
            }
            let multi = c.parts.count > 1
            for p in c.parts {
                let s = c.span(p, d.level)
                guard s.count > 0 else { continue }
                if multi {
                    e.setVertexBufferOffset(c.vertices + Int(p.vertices.start) * MemoryLayout<BuildingVertex>.stride, index: 3)
                    e.setVertexBufferOffset(c.infos + Int(p.infos.start) * MemoryLayout<BuildingInfo>.stride, index: 4)
                }
                e.drawIndexedPrimitives(type: .triangle, indexCount: Int(s.count), indexType: .uint16, indexBuffer: buf, indexBufferOffset: c.indices + Int(s.start) * 2)
                world.draws += 1
            }
        }
    }

    /// Only the roofs without walls: few cells have any.
    private func canopies(_ e: any MTLRenderCommandEncoder, _ world: WorldContext, _ pipeline: any MTLRenderPipelineState, copies: Int) {
        e.setRenderPipelineState(pipeline)
        let ringBuf = world.gpu.ring.buffer
        e.setVertexBuffer(ringBuf, offset: 0, index: 2)
        if copies == 1 { e.setFragmentBuffer(ringBuf, offset: 0, index: 2) }
        var lastBuf: ObjectIdentifier?
        for d in canopyDraws {
            let c = d.cell, buf = c.slice.buffer, id = ObjectIdentifier(buf)
            let cm = canopyMesh(for: c, world.gpu)
            if let cSlice = cm.slice {
                var bound = false
                for ps in cm.parts {
                    let r = cm.span(ps, d.level)
                    guard !r.isEmpty else { continue }
                    if !bound {
                        e.setVertexBufferOffset(d.uniformOffset, index: 2)
                        if copies == 1 { e.setFragmentBufferOffset(d.uniformOffset, index: 2) }
                        if id != lastBuf {
                            lastBuf = id
                            e.setVertexBuffer(buf, offset: c.vertices, index: 3)
                            e.setVertexBuffer(buf, offset: c.infos, index: 4)
                        }
                        bound = true
                    }
                    let p = c.parts[ps.partIndex]
                    e.setVertexBufferOffset(c.vertices + Int(p.vertices.start) * MemoryLayout<BuildingVertex>.stride, index: 3)
                    e.setVertexBufferOffset(c.infos + Int(p.infos.start) * MemoryLayout<BuildingInfo>.stride, index: 4)
                    e.drawIndexedPrimitives(type: .triangle, indexCount: r.count, indexType: .uint16, indexBuffer: cSlice.buffer, indexBufferOffset: cSlice.offset + r.lowerBound * 2, instanceCount: copies)
                    world.draws += 1
                }
                continue
            }
            e.setVertexBufferOffset(d.uniformOffset, index: 2)
            if copies == 1 { e.setFragmentBufferOffset(d.uniformOffset, index: 2) }
            if id != lastBuf {
                lastBuf = id
                e.setVertexBuffer(buf, offset: c.vertices, index: 3)
                e.setVertexBuffer(buf, offset: c.infos, index: 4)
            } else {
                e.setVertexBufferOffset(c.vertices, index: 3)
                e.setVertexBufferOffset(c.infos, index: 4)
            }
            let multi = c.parts.count > 1
            for (p, has) in zip(c.parts, c.canopies) where has {
                let s = c.span(p, d.level)
                guard s.count > 0 else { continue }
                if multi {
                    e.setVertexBufferOffset(c.vertices + Int(p.vertices.start) * MemoryLayout<BuildingVertex>.stride, index: 3)
                    e.setVertexBufferOffset(c.infos + Int(p.infos.start) * MemoryLayout<BuildingInfo>.stride, index: 4)
                }
                e.drawIndexedPrimitives(type: .triangle, indexCount: Int(s.count), indexType: .uint16, indexBuffer: buf, indexBufferOffset: c.indices + Int(s.start) * 2, instanceCount: copies)
                world.draws += 1
            }
        }
    }

    func shrink() {
        if let gpu {
            store.shrink(gpu, now: ProcessInfo.processInfo.systemUptime)
            pruneCanopyCache(gpu)
        }
    }

    var numbers: (cells: Int, drawn: Int, bytes: Int, tight: Double) { (store.cells.count, solidDraws.count + fadingDraws.count, store.bytes, tight) }
}
