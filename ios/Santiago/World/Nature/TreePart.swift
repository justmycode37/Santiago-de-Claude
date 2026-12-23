import CoreLocation
import Foundation
import Metal
import simd

/// The trees: each one swisstopo's laser scan has found, where it stands and as tall as it is, in three simple shapes. Near and middle distance only;
/// further out the woods are in the ground's picture. A tree grows out of the ground as one comes nearer, each at a distance of its own, so none ever appears.
final class TreePart: WorldPart {
    private struct Grove { var slice: WorldArena.Slice, count: Int, rect: MercatorRect, low: Float, range: Float, tallest: Float, born: Double, used: Int }

    /// Metres from the eye within which there are trees, at the best quality.
    static let reach = 2400.0
    /// Triangles of trees at most.
    static let most = 160_000

    private var groves: [TileKey: Grove] = [:], bytes = 0
    private var nothing: Set<TileKey> = []
    private var pipeline: (any MTLRenderPipelineState)?
    private var shapes: (any MTLBuffer)?, corners: (any MTLBuffer)?
    private var source: Int?
    private var wishes: [TileQueue.Wish] = [], wanted: Set<TileKey> = [], told = 0.0
    private var draws: [(key: TileKey, uniform: Int, count: Int, near: Bool)] = []
    private weak var gpu: WorldGPU?
    private(set) var triangles = 0
    /// Below 1 while there are too many trees: they are seen from nearer then.
    private var thin = 1.0
    var limit = 24 << 20

    func build(_ gpu: WorldGPU) async throws {
        self.gpu = gpu
        pipeline = try await gpu.pipeline(try await gpu.library(GroundShader.source + TreeShader.source), "treeVertex", "treeFragment")
        let near = TreeShader.shapes(sides: 7, rings: 4), far = TreeShader.shapes(sides: 4, rings: 2)
        nearCount = near.triangles.count
        farCount = far.triangles.count
        farFirst = near.triangles.count
        let points = near.points + far.points, triangles = near.triangles + far.triangles.map { $0 + UInt16(near.points.count) }
        shapes = gpu.device.makeBuffer(bytes: points, length: points.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
        corners = gpu.device.makeBuffer(bytes: triangles, length: triangles.count * 2, options: .storageModeShared)
        guard shapes != nil, corners != nil else { throw CocoaError(.featureUnsupported) }
    }
    private var nearCount = 0, farCount = 0, farFirst = 0

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        let feed = world.feed, gpu = world.gpu
        if source == nil {
            source = feed.add(TreeSource()) { [weak self] key, blob in
                guard let self else { return }
                if let blob { put(key, blob, gpu) } else { nothing.insert(key) }
            }
        }
        draws.removeAll(keepingCapacity: true)
        wishes.removeAll(keepingCapacity: true)
        triangles = 0
        let reach = Self.reach * world.quality.radius * (world.quality.farTrees ? 1 : 0.4) * thin, anchor = frame.anchor, eye = frame.eye
        // (from high above there is none near enough)
        let ground = world.height(at: frame.middle) ?? 0
        var moving = false
        if frame.rise > 0.01, eye.z - frame.up(ground) < reach, let gone = gpu.ring.room(256, of: TreeShader.Grove.self) {
            let at = anchor.place(SIMD2(eye.x, eye.y)), k = TreeGrid.key(at), r = TreeGrid.rect(k)
            let wide = max(1, Int((reach / (r.width / anchor.metre)).rounded(.up))), tall = max(1, Int((reach / (r.height / anchor.metre)).rounded(.up)))
            for y in Int(k.y) - tall...Int(k.y) + tall { for x in Int(k.x) - wide...Int(k.x) + wide {
                let key = TileKey(TreeGrid.level, x, y)
                guard TreeGrid.exists(key), !nothing.contains(key) else { continue }
                let r = TreeGrid.rect(key), g = groves[key]
                let west = (r.west - anchor.x) / anchor.metre, north = (anchor.y - r.north) / anchor.metre, w = r.width / anchor.metre, h = r.height / anchor.metre
                // (before a tile is there its height is not known: that of the land in its middle)
                let low = g.map { Double($0.low) } ?? ground - 200, high = g.map { Double($0.low + $0.range + $0.tallest) } ?? ground + 400
                let b = (SIMD3(west, north - h, frame.up(low)), SIMD3(west + w, north, frame.up(high)))
                let away = simd_length(simd_max(simd_max(b.0 - eye, eye - b.1), .zero))
                guard away < reach, frame.sees(low: b.0, high: b.1) else { continue }
                guard let g else { wishes.append(TileQueue.Wish(key: key, rank: TileQueue.rank(away: away) * 1.5)); continue }
                groves[key]!.used = gpu.ring.frame
                guard draws.count < 256 else { continue }
                // Trees are sorted by how far they are seen: the first so many of a tile are all there can be at this distance.
                let share = min(1, max(0, (1 - away / reach) / 0.7 + 0.02)), count = min(g.count, Int(Double(g.count) * share) + 1), near = away < 420
                let shown = min(1, (frame.time - g.born) / 0.5)
                if shown < 1 { moving = true }
                gone.values[draws.count] = TreeShader.Grove(place: SIMD4(Float(west - eye.x), Float(north - eye.y), Float(w), Float(h)),
                                                            heights: SIMD4(Float(frame.up(Double(g.low)) - eye.z), g.range * Float(frame.rise), Float(frame.rise), Float(reach)), shown: Float(shown))
                draws.append((key, gone.offset + draws.count * MemoryLayout<TreeShader.Grove>.stride, count, near))
                triangles += count * (near ? nearCount : farCount) / 3
            } }
        }
        let load = Double(triangles) / Double(Self.most)
        if load > 1 { thin = max(0.3, thin * 0.97); moving = true } else if load < 0.75, thin < 1 { thin = min(1, thin * 1.01) }
        world.triangles += triangles
        let keys = Set(wishes.map(\.key))
        if let source, keys != wanted || (!keys.isEmpty && frame.time - told > 1) { (wanted, told) = (keys, frame.time); feed.want(source, wishes) }
        return moving
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid, let pipeline, let shapes, let corners, !draws.isEmpty else { return }
        e.setRenderPipelineState(pipeline)
        e.setVertexBuffer(shapes, offset: 0, index: 2)
        for d in draws {
            guard let g = groves[d.key] else { continue }
            e.setVertexBuffer(world.gpu.ring.buffer, offset: d.uniform, index: 3)
            e.setVertexBuffer(g.slice.buffer, offset: g.slice.offset, index: 4)
            e.drawIndexedPrimitives(type: .triangle, indexCount: d.near ? nearCount : farCount, indexType: .uint16, indexBuffer: corners, indexBufferOffset: d.near ? 0 : farFirst * 2, instanceCount: d.count)
        }
    }

    private func put(_ key: TileKey, _ blob: TileBlob, _ gpu: WorldGPU) {
        let head = blob.array(0, as: Float.self), size = blob.size(1), count = size / MemoryLayout<TreeFile.Tree>.stride
        guard groves[key] == nil, head.count == 4, count > 0 else { return }
        while bytes + size > limit, let old = groves.min(by: { $0.value.used < $1.value.used }), old.value.used < gpu.ring.frame - 8 { drop(old.key, gpu) }
        guard bytes + size <= limit, let slice = gpu.arena.take(size) else { return }
        blob.read(1, as: UInt8.self) { slice.contents.copyMemory(from: $0.baseAddress!, byteCount: size) }
        bytes += slice.bytes
        groves[key] = Grove(slice: slice, count: count, rect: TreeGrid.rect(key), low: head[0], range: head[1], tallest: head[2], born: ProcessInfo.processInfo.systemUptime, used: gpu.ring.frame)
    }

    private func drop(_ key: TileKey, _ gpu: WorldGPU) {
        guard let g = groves.removeValue(forKey: key) else { return }
        gpu.arena.give(g.slice, after: gpu.ring.frame)
        bytes -= g.slice.bytes
    }

    func shrink() {
        guard let gpu else { return }
        for (k, g) in groves where g.used < gpu.ring.frame - 8 { drop(k, gpu) }
    }
}

/// swisstopo's vegetation: every tree of Switzerland, from its laser scan.
nonisolated struct TreeSource: TileSource {
    let name = "trees", version = 1
    let limit = 60_000_000
    func proof(_ key: TileKey) -> URL? { URL(string: "https://3d.geo.admin.ch/ch.swisstopo.vegetation.3d/v1/20250728/tileset.json") }
    func url(_ k: TileKey) -> URL? { URL(string: "https://3d.geo.admin.ch/ch.swisstopo.vegetation.3d/v1/20250728/10/\(k.x)/\(k.y).i3dm") }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? { try TreeFile(data, key).blob() }
}
