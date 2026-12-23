import CoreLocation
import Metal
import simd

/// The land: swisstopo's terrain, from the horizon to the pavement.
final class LandPart: WorldPart, WorldGround {
    let store = LandStore()
    private var tree = LandTree()
    private var pipeline: (any MTLRenderPipelineState)?
    private var source: Int?
    private var uniforms = 0
    private var asked = 0.0, seen = -1
    /// Points the land may be off when there is room for all of it.
    var finest = 0.5

    var isThere: Bool { !tree.runs.isEmpty }
    func height(at p: CLLocationCoordinate2D) -> Double? { store.height(at: p) }
    func off(at p: CLLocationCoordinate2D) -> Double? { store.off(at: p) }

    func build(_ gpu: WorldGPU) async throws {
        pipeline = try await gpu.pipeline(try await gpu.library(LandShader.source), "landVertex", "landFragment")
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        let feed = world.feed, gpu = world.gpu
        if source == nil {
            source = feed.add(LandSource()) { [weak self] key, blob in
                guard let self else { return }
                if let blob { store.put(key, blob, gpu, now: { ProcessInfo.processInfo.systemUptime }) { feed.arrived() } } else { store.nothing(at: key) }
            }
        }
        tree.choose(frame, error: finest * world.quality.error / 2, count: gpu.ring.frame, slots: &store.slots, empty: store.empty)
        // (what is wanted changes slowly: asked ten times a second, or when something came; never left out at the end)
        let due = frame.time - asked > 0.1 || seen != store.version
        if let source, due {
            (asked, seen) = (frame.time, store.version)
            feed.want(source, tree.wishes.filter { !store.isComing($0.key) })
        }
        guard let room = gpu.ring.room(tree.places.count, of: LandPlace.self) else { return false }
        tree.places.withUnsafeBufferPointer { if let from = $0.baseAddress { room.values.update(from: from, count: $0.count) } }
        uniforms = room.offset
        world.triangles += tree.triangles
        return tree.moving || (!due && !tree.wishes.isEmpty)
    }

    func bind(_ encoder: any MTLRenderCommandEncoder) {}

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid, let pipeline, !tree.runs.isEmpty else { return }
        var plain = world.look.isDark ? SIMD4(WorldLook.rgb(0x151515), 1) : SIMD4(WorldLook.rgb(0xF8F8F8), 1)
        e.setRenderPipelineState(pipeline)
        e.setFragmentBytes(&plain, length: 16, index: 1)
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

    func shrink() { }

    var numbers: (tiles: Int, triangles: Int, draws: Int, bytes: Int, strain: Double) { (tree.tiles, tree.triangles, tree.runs.count, store.bytes, tree.strain) }
}
