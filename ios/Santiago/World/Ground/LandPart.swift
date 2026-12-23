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
    func off(at p: CLLocationCoordinate2D) -> Double? { store.off(at: p) }

    func build(_ gpu: WorldGPU) async throws {
        self.gpu = gpu
        try picture.build(gpu)
        let lib = try await gpu.library(GroundShader.source + LandShader.source)
        pipeline = try await gpu.pipeline(lib, "landVertex", "landFragment")
        cutPipeline = try await gpu.pipeline(lib, "landCutVertex", "landFragment")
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
        world.calls += tree.runs.count
        return paints || tree.moving || (!due && !tree.wishes.isEmpty)
    }

    func bind(_ encoder: any MTLRenderCommandEncoder) { if let gpu { picture.bind(encoder, gpu) } }

    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) { picture.before(commands, frame, world) }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid, let pipeline, let cutPipeline, !tree.runs.isEmpty else { return }
        e.setVertexBuffer(world.gpu.ring.buffer, offset: uniforms, index: 2)
        var lastBuf: ObjectIdentifier?
        func drawRuns(_ wantCut: Bool, _ pso: any MTLRenderPipelineState) {
            var set = false, last = -1
            for r in tree.runs where r.isCut == wantCut {
                guard let place = store.places[r.place] else { continue }
                if !set { e.setRenderPipelineState(pso); set = true }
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
        drawRuns(false, pipeline)
        drawRuns(true, cutPipeline)
    }

    /// What is on the screen stays, and half of the rest.
    func shrink() {
        if let gpu { store.shrink(to: store.limit / 2, gpu) }
        picture.shrink()
    }

    var numbers: (tiles: Int, triangles: Int, draws: Int, bytes: Int, strain: Double) { (tree.tiles, tree.triangles, tree.runs.count, store.bytes, tree.strain) }
}
