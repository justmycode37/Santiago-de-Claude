import CoreLocation
import Metal
import simd

/// The land: swisstopo's terrain, from the horizon to the pavement.
final class LandPart: WorldPart, WorldGround {
    let store = LandStore(), picture: GroundPicture
    private var tree = LandTree()
    private var pipeline: (any MTLRenderPipelineState)?, cutPipeline: (any MTLRenderPipelineState)?
    private var source: Int?
    private var uniforms = 0
    private var icbRanges = (surface: 0..<0, cutSurface: 0..<0, skirt: 0..<0, cutSkirt: 0..<0)
    private var wanted: Set<TileKey> = [], told = 0.0
    private var asked = 0.0, seen = -1
    /// Points the land may be off when there is room for all of it.
    var finest = 0.5

    private weak var gpu: WorldGPU?

    /// - Parameter pictures: bytes for the ground's pictures: 64 MB on phones with 6 GB or more (they say a little less), 48 on others
    init(pictures: Int = ProcessInfo.processInfo.physicalMemory > 5_300_000_000 ? 64 << 20 : 48 << 20) { picture = GroundPicture(memory: pictures) }

    var isThere: Bool { !tree.runs.isEmpty }
    /// How far the land that is drawn may be from the finest that is there: metres for each metre from the eye.
    private(set) var slack = 0.0
    func height(at p: CLLocationCoordinate2D) -> Double? { store.height(at: p) }
    var version: Int { store.version }
    func off(at p: CLLocationCoordinate2D) -> Double? { store.off(at: p) }

    func build(_ gpu: WorldGPU) async throws {
        self.gpu = gpu
        try picture.build(gpu)
        let bindless = gpu.icb != nil
        let lib = try await gpu.library(GroundShader.source(bindless: bindless) + LandShader.source(bindless: bindless))
        pipeline = try await gpu.pipeline(lib, "landVertex", "landFragment", indirect: true)
        cutPipeline = try await gpu.pipeline(lib, "landCutVertex", "landFragment", indirect: true)
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        let feed = world.feed, gpu = world.gpu
        if source == nil {
            source = feed.add(LandSource()) { [weak self] key, blob in
                guard let self else { return }
                if let blob { store.put(key, blob, gpu, now: { ProcessInfo.processInfo.systemUptime }) { feed.arrived() } } else { store.nothing(at: key) }
            }
        }
        tree.choose(frame, error: finest * world.quality.error / 2, isLight: world.quality.isLight, slots: store.slots, empty: store.empty)
        store.used(tree.visited, gpu.ring.frame)
        slack = finest * world.quality.error / 2 * tree.strain / frame.focal
        // (what is wanted changes slowly: asked ten times a second, or when something came; never left out at the end)
        let due = frame.time - asked > 0.1 || seen != store.version
        if let source, due {
            (asked, seen) = (frame.time, store.version)
            if tree.wishes.isEmpty {
                if !wanted.isEmpty { wanted.removeAll(keepingCapacity: true); told = frame.time; feed.want(source, []) }
            } else {
                let list = tree.wishes.filter { !store.isComing($0.key) }
                let same = list.count == wanted.count && list.allSatisfy { wanted.contains($0.key) }
                if !same || frame.time - told > 1 { (wanted, told) = (Set(list.map(\.key)), frame.time); feed.want(source, list) }
            }
        }
        let paints = picture.prepare(frame, world, store, isBusy: due)
        guard let room = gpu.ring.room(tree.places.count, of: LandPlace.self) else { return false }
        tree.places.withUnsafeBufferPointer { if let from = $0.baseAddress { room.values.update(from: from, count: $0.count) } }
        uniforms = room.offset
        world.triangles += tree.triangles
        world.calls += gpu.icb != nil ? (tree.runs.isEmpty ? 0 : 4) : tree.runs.count
        // (only for what was not asked for yet: what is on its way wakes the map when it comes, and what cannot be had lets it rest)
        if !due, tree.wishes.contains(where: { !wanted.contains($0.key) && !store.isComing($0.key) }) { world.soon(0.11) }
        return paints || tree.moving
    }

    var groundAddress: UInt64 { gpu.map { picture.bufferAddress($0) } ?? 0 }
    func useResources(_ encoder: any MTLRenderCommandEncoder) { picture.useResources(encoder) }
    func bind(_ encoder: any MTLRenderCommandEncoder) { if let gpu { picture.bind(encoder, gpu) } }

    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        picture.before(commands, frame, world)
        icbRanges = (0..<0, 0..<0, 0..<0, 0..<0)
        guard let icb = world.gpu.icb, !tree.runs.isEmpty else { return }
        let ringBase = world.gpu.ring.buffer.gpuAddress + UInt64(uniforms)
        let stride = UInt64(MemoryLayout<LandPlace>.stride)
        let wAddr = icb.worldAddress, gAddr = icb.groundAddress
        func record(_ cut: Bool, _ skirt: Bool) -> Range<Int> {
            let start = icb.count
            for r in tree.runs where r.isCut == cut && r.isSkirt == skirt {
                guard let place = store.places[r.place] else { continue }
                let bufAddr = place.slice.buffer.gpuAddress + UInt64(place.slice.offset)
                let idxAddr = bufAddr + UInt64(place.triangles + r.first * (place.short ? 2 : 4))
                icb.add(WorldICB.Command(
                    vb0: wAddr, vb1: gAddr, vb2: ringBase + UInt64(r.uniform) * stride, vb3: bufAddr,
                    fb0: wAddr, fb1: gAddr, indexBuffer: idxAddr, indexCount: UInt32(r.count),
                    instanceCount: 1, indexType: place.short ? 0 : 1
                ))
            }
            return start..<icb.count
        }
        icbRanges = (record(false, false), record(true, false), record(false, true), record(true, true))
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid, let pipeline, let cutPipeline, !tree.runs.isEmpty else { return }
        if let icb = world.gpu.icb {
            func exec(_ range: Range<Int>, _ pso: any MTLRenderPipelineState, _ cull: MTLCullMode) {
                guard !range.isEmpty else { return }
                e.setRenderPipelineState(pso)
                e.setCullMode(cull)
                e.executeCommandsInBuffer(icb.buffer, range: range)
                world.draws += 1
            }
            exec(icbRanges.surface, pipeline, .back)
            exec(icbRanges.cutSurface, cutPipeline, .back)
            exec(icbRanges.skirt, pipeline, .none)
            exec(icbRanges.cutSkirt, cutPipeline, .none)
            e.setCullMode(.none)
            return
        }
        e.setVertexBuffer(world.gpu.ring.buffer, offset: uniforms, index: 2)
        var lastBuf: ObjectIdentifier?
        func drawRuns(_ wantCut: Bool, _ wantSkirt: Bool, _ pso: any MTLRenderPipelineState, _ cull: MTLCullMode) {
            var set = false, last = -1
            for r in tree.runs where r.isCut == wantCut && r.isSkirt == wantSkirt {
                guard let place = store.places[r.place] else { continue }
                if !set { e.setRenderPipelineState(pso); e.setCullMode(cull); set = true }
                if last != r.uniform {
                    last = r.uniform
                    e.setVertexBufferOffset(uniforms + r.uniform * MemoryLayout<LandPlace>.stride, index: 2)
                    let id = ObjectIdentifier(place.slice.buffer)
                    if id != lastBuf { lastBuf = id; e.setVertexBuffer(place.slice.buffer, offset: place.slice.offset, index: 3) } else { e.setVertexBufferOffset(place.slice.offset, index: 3) }
                }
                e.drawIndexedPrimitives(type: .triangle, indexCount: r.count, indexType: place.short ? .uint16 : .uint32, indexBuffer: place.slice.buffer,
                                        indexBufferOffset: place.slice.offset + place.triangles + r.first * (place.short ? 2 : 4))
                world.draws += 1
            }
        }
        drawRuns(false, false, pipeline, .back)
        drawRuns(true, false, cutPipeline, .back)
        drawRuns(false, true, pipeline, .none)
        drawRuns(true, true, cutPipeline, .none)
        e.setCullMode(.none)
    }

    /// What is on the screen stays, and half of the rest.
    func shrink() {
        if let gpu { store.shrink(to: store.limit / 2, gpu) }
        picture.shrink()
    }

    var numbers: (tiles: Int, triangles: Int, draws: Int, bytes: Int, strain: Double) { (tree.tiles, tree.triangles, tree.runs.count, store.bytes, tree.strain) }
}
