import CoreLocation
import Foundation
import Metal
import simd

/// The trees: each one swisstopo's laser scan has found, where it stands and as tall as it is, as a model maker has them: balls and cones. Near and middle distance
/// only; further out the woods are in the ground's picture. A tree grows out of the ground as one comes nearer, each at a distance of its own, so none ever appears.
final class TreePart: WorldPart {
    private final class Grove {
        let slice: WorldArena.Slice, count: Int, low: Float, range: Float, tallest: Float, born: Double
        var used: Int
        init(slice: WorldArena.Slice, count: Int, low: Float, range: Float, tallest: Float, born: Double, used: Int) {
            (self.slice, self.count, self.low, self.range, self.tallest, self.born, self.used) = (slice, count, low, range, tallest, born, used)
        }
    }
    /// A tile that may be on the screen: its nearest point is `away` from the eye.
    private struct Seen { var grove: Grove, away: Double, place: SIMD4<Float> }
    private struct Draw { var grove: Grove, uniform: Int, count: Int, form: Int }

    /// Metres from the eye within which there are trees, at the best quality.
    static let reach = 2400.0
    /// Triangles of trees: what land and buildings leave of all there may be, between these.
    static let share = 60_000...260_000
    /// Metres from the eye up to which a tile's trees have the first and the second form.
    static let forms = [260.0, 850.0]

    private var groves: [TileKey: Grove] = [:], bytes = 0
    private var nothing: Set<TileKey> = []
    private var pipeline: (any MTLRenderPipelineState)?
    private var shapes: (any MTLBuffer)?, corners: (any MTLBuffer)?
    /// Where each form's triangles are.
    private var spans: [(first: Int, count: Int)] = []
    private var source: Int?
    private var wishes: [TileQueue.Wish] = [], wanted: Set<TileKey> = [], told = 0.0
    private var seen: [Seen] = [], draws: [Draw] = []
    private weak var gpu: WorldGPU?
    private(set) var triangles = 0
    /// Below 1 while there are too many trees: they are seen from nearer then.
    private(set) var thin = 1.0
    var limit = 24 << 20

    func build(_ gpu: WorldGPU) async throws {
        self.gpu = gpu
        pipeline = try await gpu.pipeline(try await gpu.library(GroundShader.source + TreeShader.source), "treeVertex", "treeFragment")
        var points: [SIMD4<Float>] = [], triangles: [UInt16] = []
        for (sides, isNear) in [(18, true), (14, false), (9, false)] {
            let s = TreeShader.shape(sides: sides, isNear: isNear)
            spans.append((triangles.count, s.triangles.count))
            triangles += s.triangles.map { $0 + UInt16(points.count) }
            points += s.points
        }
        shapes = gpu.device.makeBuffer(bytes: points, length: points.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
        corners = gpu.device.makeBuffer(bytes: triangles, length: triangles.count * 2, options: .storageModeShared)
        guard shapes != nil, corners != nil else { throw CocoaError(.featureUnsupported) }
    }

    /// How many of a tile's trees there can be at a distance: they are sorted by how far each is seen.
    private static func count(_ s: Seen, _ reach: Double) -> Int { s.away >= reach ? 0 : min(s.grove.count, Int(Double(s.grove.count) * min(1, (1 - s.away / reach) / 0.7 + 0.02)) + 1) }
    private static func form(_ away: Double) -> Int { away < forms[0] ? 0 : away < forms[1] ? 1 : 2 }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        let feed = world.feed, gpu = world.gpu
        if source == nil {
            source = feed.add(TreeSource()) { [weak self] key, blob in
                guard let self else { return }
                if let blob { put(key, blob, gpu) } else { nothing.insert(key) }
            }
        }
        draws.removeAll(keepingCapacity: true)
        seen.removeAll(keepingCapacity: true)
        wishes.removeAll(keepingCapacity: true)
        triangles = 0
        let full = Self.reach, top = world.quality.farTrees ? 1 : 0.55
        let ground = world.height(at: frame.middle) ?? 0
        // (from high above there is none near enough)
        if frame.rise > 0.01, frame.eye.z - frame.up(ground) < full { look(frame, ground, full, gpu.ring.frame) }

        // As far as there is room for them, a little nearer or further in each frame.
        let most = min(Self.share.upperBound, max(Self.share.lowerBound, Budget.triangles.all - 20_000 - world.triangles))
        func cost(_ t: Double) -> Int { seen.reduce(0) { $0 + Self.count($1, full * t) * spans[Self.form($1.away)].count / 3 } }
        var goal = top
        if cost(top) > most {
            var low = 0.2
            for _ in 0..<7 { let m = (low + goal) / 2; if cost(m) > most { goal = m } else { low = m } }
            goal = low
        }
        // (over what there is room for at once; back only when it is worth it)
        if goal < thin { thin = max(goal, thin * 0.96) } else if goal > thin * 1.05 || goal == top { thin = min(goal, thin * 1.02) }
        var moving = goal < thin || goal > thin * 1.05 || goal == top && thin < top

        if !seen.isEmpty, let room = gpu.ring.room(seen.count, of: TreeShader.Grove.self) {
            let reach = full * thin
            for s in seen {
                let n = Self.count(s, reach), g = s.grove, form = Self.form(s.away)
                guard n > 0 else { continue }
                let shown = min(1, max(0, (frame.time - g.born) / 0.5))
                if shown < 1 { moving = true }
                room.values[draws.count] = TreeShader.Grove(place: s.place, heights: SIMD4(Float(frame.up(Double(g.low)) - frame.eye.z), g.range * Float(frame.rise), Float(frame.rise), Float(reach)),
                                                            shown: Float(shown * shown * (3 - 2 * shown)), low: g.low, range: g.range)
                draws.append(Draw(grove: g, uniform: room.offset + draws.count * MemoryLayout<TreeShader.Grove>.stride, count: n, form: form))
                triangles += n * spans[form].count / 3
            }
        }
        world.triangles += triangles

        let same = wishes.count == wanted.count && wishes.allSatisfy { wanted.contains($0.key) }
        if let source, !same || (!wishes.isEmpty && frame.time - told > 1) { (wanted, told) = (Set(wishes.map(\.key)), frame.time); feed.want(source, wishes) }
        return moving
    }

    /// The tiles within `reach` that may be on the screen: those that are there, and those to be loaded.
    private func look(_ frame: WorldFrame, _ ground: Double, _ reach: Double, _ count: Int) {
        let anchor = frame.anchor, eye = frame.eye, k = TreeGrid.key(anchor.place(SIMD2(eye.x, eye.y))), size = TreeGrid.rect(k)
        let across = max(1, Int((reach / (size.width / anchor.metre)).rounded(.up))), down = max(1, Int((reach / (size.height / anchor.metre)).rounded(.up)))
        for y in Int(k.y) - down...Int(k.y) + down {
            let row = TreeGrid.rect(TileKey(TreeGrid.level, Int(k.x), y)), north = (anchor.y - row.north) / anchor.metre, h = row.height / anchor.metre
            let dy = max(0, north - h - eye.y, eye.y - north)
            guard dy < reach else { continue }
            for x in Int(k.x) - across...Int(k.x) + across {
                let w = row.width / anchor.metre, west = (row.west - anchor.x) / anchor.metre + Double(x - Int(k.x)) * w, dx = max(0, west - eye.x, eye.x - west - w)
                let key = TileKey(TreeGrid.level, x, y)
                guard dx * dx + dy * dy < reach * reach, TreeGrid.exists(key) else { continue }
                let g = groves[key]
                // (before a tile is there its height is not known: that of the land in its middle)
                let low = g.map { Double($0.low) } ?? ground - 200, high = g.map { Double($0.low + $0.range + $0.tallest) } ?? ground + 400
                let a = SIMD3(west, north - h, frame.up(low)), b = SIMD3(west + w, north, frame.up(high)), away = simd_length(simd_max(simd_max(a - eye, eye - b), .zero))
                guard away < reach, frame.sees(low: a, high: b) else { continue }
                if let g {
                    g.used = count
                    seen.append(Seen(grove: g, away: away, place: SIMD4(Float(west - eye.x), Float(north - eye.y), Float(w), Float(h))))
                } else if !nothing.contains(key) { wishes.append(TileQueue.Wish(key: key, rank: TileQueue.rank(away: away) * 1.5)) }
            }
        }
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid, let pipeline, let shapes, let corners, !draws.isEmpty else { return }
        e.setRenderPipelineState(pipeline)
        e.setVertexBuffer(shapes, offset: 0, index: 2)
        e.setVertexBuffer(world.gpu.ring.buffer, offset: 0, index: 3)
        for d in draws {
            e.setVertexBufferOffset(d.uniform, index: 3)
            e.setVertexBuffer(d.grove.slice.buffer, offset: d.grove.slice.offset, index: 4)
            e.drawIndexedPrimitives(type: .triangle, indexCount: spans[d.form].count, indexType: .uint16, indexBuffer: corners, indexBufferOffset: spans[d.form].first * 2, instanceCount: d.count)
        }
    }

    private func put(_ key: TileKey, _ blob: TileBlob, _ gpu: WorldGPU) {
        let head = blob.array(0, as: Float.self), size = blob.size(1), count = size / MemoryLayout<TreeFile.Tree>.stride
        guard groves[key] == nil, head.count == 4, count > 0 else { nothing.insert(key); return }
        while bytes + size > limit, let old = groves.min(by: { $0.value.used < $1.value.used }), old.value.used < gpu.ring.frame - 8 { drop(old.key, gpu) }
        guard bytes + size <= limit, let slice = gpu.arena.take(size) else { return }
        blob.read(1, as: UInt8.self) { slice.contents.copyMemory(from: $0.baseAddress!, byteCount: size) }
        bytes += slice.bytes
        groves[key] = Grove(slice: slice, count: count, low: head[0], range: head[1], tallest: head[2], born: ProcessInfo.processInfo.systemUptime, used: gpu.ring.frame)
    }

    private func drop(_ key: TileKey, _ gpu: WorldGPU) {
        guard let g = groves.removeValue(forKey: key) else { return }
        gpu.arena.give(g.slice, after: gpu.ring.frame)
        bytes -= g.slice.bytes
    }

    var numbers: (tiles: Int, nothing: Int, wishes: Int, seen: Int, triangles: Int, bytes: Int, thin: Double) { (groves.count, nothing.count, wishes.count, seen.count, triangles, bytes, thin) }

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
