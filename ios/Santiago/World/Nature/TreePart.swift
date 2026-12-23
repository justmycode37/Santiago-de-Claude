import CoreLocation
import Foundation
import Metal
import simd

/// The trees: each one swisstopo's laser scan has found, as tall as it is, a soft figure as if of clay (`TreeShape`). It stands on the land that is drawn there, clear of the
/// houses (`TreeStand`), with a soft shade round its foot. Near and middle distance only; further out the woods are in the ground's picture. A tree grows out of the ground as
/// one comes nearer, each at a distance of its own, so none ever appears.
final class TreePart: WorldPart {
    private final class Grove {
        let key: TileKey, trees: [TreeFile.Tree], low: Float, range: Float, tallest: Float, rect: MercatorRect
        /// Heights of the feet are written within these, metres above the sea.
        let span: (low: Double, high: Double)
        var used: Int
        /// The trees as they are drawn; nil: not placed yet.
        var slice: WorldArena.Slice?, count = 0, born = 0.0, placed = 0.0
        /// What they were placed on: the version of the land, its tiles, and the houses once all of them are known.
        var version = -1, land: [TileKey] = [], houses: [TreeHouses]?, isPlacing = false, asked: Double
        /// It was given up: what is still being placed for it is of no use.
        var isGone = false
        init(_ key: TileKey, _ trees: [TreeFile.Tree], _ head: [Float], _ rect: MercatorRect, used: Int, asked: Double) {
            (self.key, self.trees, low, range, tallest, self.rect, self.used, self.asked) = (key, trees, head[0], head[1], head[2], rect, used, asked)
            span = (Double(head[0]) - 80, Double(head[0] + head[1]) + 80)
        }
    }
    /// A tile that may be on the screen: its nearest point is `away` from the eye.
    private struct Seen { var grove: Grove, away: Double, place: SIMD4<Float> }
    private struct Draw { var grove: Grove, uniform: Int, count: Int, form: Int }

    /// Metres from the eye within which there are trees, at the best quality.
    static let reach = 2400.0
    /// Triangles of trees: what land and buildings leave of all there may be, between these.
    static let share = 60_000...150_000
    /// Metres from the eye up to which a tile's trees have the first, second and third fineness; beyond, each is a lid.
    static let forms = [150.0, 320, 1000]
    /// The least of these distances, as a share: only then are trees seen from less far. And the most, where few trees are in view.
    static let coarsest = 0.35, finest = 2.0

    private var groves: [TileKey: Grove] = [:], bytes = 0
    private var nothing: Set<TileKey> = []
    /// The houses by swisstopo's map tiles; one without any: nothing there, or it could not be read.
    private var houses: [TileKey: TreeHouses] = [:], housesUsed: [TileKey: Int] = [:]
    private var near: (any MTLRenderPipelineState)?, far: (any MTLRenderPipelineState)?, shade: (any MTLRenderPipelineState)?
    private var shapes: (any MTLBuffer)?, corners: (any MTLBuffer)?
    /// Where each fineness has its triangles and its points.
    private var spans: [(first: Int, count: Int, points: Int, each: Int)] = []
    private var source: Int?, map: Int?
    private var wishes: [TileQueue.Wish] = [], wanted: Set<TileKey> = [], told = 0.0
    private var mapWishes: [TileKey: Float] = [:], mapWanted: Set<TileKey> = [], mapTold = 0.0
    private var seen: [Seen] = [], draws: [Draw] = []
    private var placing = 0
    private var lastMotion: (x: Double, y: Double, time: Double) = (0, 0, -1), panDir = SIMD2<Double>.zero
    private weak var gpu: WorldGPU?
    private(set) var triangles = 0
    /// Less while there are too many trees: first they are coarser from nearer on, then they are seen from less far.
    private(set) var fine = 1.0, thin = 1.0
    var limit = 24 << 20
    /// For the tests: placing a tile's trees takes until this returns.
    var slowly: (() async -> Void)?

    func build(_ gpu: WorldGPU) async throws {
        self.gpu = gpu
        let l = try await gpu.library(GroundShader.source + TreeShader.source)
        near = try await gpu.pipeline(l, "treeVertex", "treeFragment")
        far = try await gpu.pipeline(l, "treeFarVertex", "treeFragment")
        shade = try await gpu.pipeline(l, "treeShadeVertex", "treeShadeFragment", blend: .over)
        let (points, triangles, spans) = await Self.meshes()
        self.spans = spans
        shapes = gpu.device.makeBuffer(bytes: points, length: points.count * MemoryLayout<TreeShape.Point>.stride, options: .storageModeShared)
        corners = gpu.device.makeBuffer(bytes: triangles, length: triangles.count * 2, options: .storageModeShared)
        guard shapes != nil, corners != nil else { throw CocoaError(.featureUnsupported) }
    }
    @concurrent private nonisolated static func meshes() async -> ([TreeShape.Point], [UInt16], [(first: Int, count: Int, points: Int, each: Int)]) {
        var points: [TreeShape.Point] = [], triangles: [UInt16] = [], spans: [(first: Int, count: Int, points: Int, each: Int)] = []
        for m in [TreeShape.near, TreeShape.middle, TreeShape.coarse].map({ TreeShape.mesh(sides: $0.sides, at: $0.rings, trunk: $0.trunk) }) {
            spans.append((triangles.count, m.triangles.count, points.count, m.each))
            points += m.points
            triangles += m.triangles
        }
        // (far away: a round lid that always looks at the eye)
        spans.append((triangles.count, TreeShader.lid * 3, 0, 0))
        for s in 0..<TreeShader.lid { triangles += [0, UInt16(s + 1), UInt16((s + 1) % TreeShader.lid + 1)] }
        return (points, triangles, spans)
    }

    /// How many of a tile's trees there can be at a distance: they are sorted by how far each is seen.
    private static func count(_ s: Seen, _ reach: Double) -> Int { s.away >= reach ? 0 : min(s.grove.count, Int(Double(s.grove.count) * min(1, (1 - s.away / reach) / 0.7 + 0.02)) + 1) }
    private static func form(_ away: Double, _ fine: Double) -> Int { forms.firstIndex { away < $0 * fine } ?? forms.count }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        let feed = world.feed, gpu = world.gpu
        if source == nil {
            source = feed.add(TreeSource()) { [weak self] key, blob in
                guard let self else { return }
                if let blob { put(key, blob, gpu) } else { nothing.insert(key) }
            }
            // (the same source as the ground's: what one of them has loaded is on the disk for the other)
            map = feed.add(VectorSource(name: "base")) { [weak self] key, blob in
                guard let blob else { self?.houses[key] = TreeHouses(); return }
                Task { let h = await Self.outlines(blob, key); self?.houses[key] = h; feed.arrived() }
            }
        }
        draws.removeAll(keepingCapacity: true)
        seen.removeAll(keepingCapacity: true)
        wishes.removeAll(keepingCapacity: true)
        mapWishes.removeAll(keepingCapacity: true)
        triangles = 0
        let full = Self.reach, top = world.quality.isLight ? 0.6 : 1, land = world.ground as? LandPart
        let ground = world.height(at: frame.middle) ?? 0
        if !WorldLoadMode.legacy { updateMotion(frame) }
        // (from high above there is none near enough)
        if frame.rise > 0.01, frame.eye.z - frame.up(ground) < full { look(frame, ground, full, gpu.ring.frame) }
        var moving = false
        if let land { for s in seen { if let wait = settle(s, land.store, frame.time, gpu, feed) { world.soon(wait) } } }

        // As far and as fine as there is room for them, a little more or less in each frame.
        let most = min(world.quality.isLight ? Budget.light.trees : Self.share.upperBound, max(Self.share.lowerBound, Budget.triangles.all - 20_000 - world.triangles))
        func cost(_ thin: Double, _ fine: Double) -> Int { seen.reduce(0) { let f = Self.form($1.away, fine); return $0 + Self.count($1, full * thin) * (spans[f].count / 3 + (f < Self.forms.count ? 2 : 0)) } }
        func fit(_ low: Double, _ high: Double, _ cost: (Double) -> Int) -> Double {
            if cost(high) <= most { return high }
            var (low, high) = (low, high)
            for _ in 0..<7 { let m = (low + high) / 2; if cost(m) > most { high = m } else { low = m } }
            return low
        }
        let sharp = fit(Self.coarsest, Self.finest) { cost(top, $0) }, goal = sharp > Self.coarsest * 1.02 ? top : fit(0.2, top) { cost($0, sharp) }
        // (over what there is room for at once; back only when it is worth it)
        func ease(_ v: inout Double, _ goal: Double, _ top: Double) {
            if goal < v { v = max(goal, v * 0.96); moving = moving || goal < v } else if goal > v * 1.05 || goal == top { v = min(goal, v * 1.02); moving = moving || v < goal }
        }
        ease(&fine, sharp, Self.finest)
        ease(&thin, goal, top)

        if !seen.isEmpty, let room = gpu.ring.room(seen.count, of: TreeShader.Grove.self) {
            let reach = full * thin, slack = land?.slack ?? 0
            for s in seen {
                let n = Self.count(s, reach), g = s.grove, form = Self.form(s.away, fine)
                guard n > 0, g.slice != nil else { continue }
                let shown = min(1, max(0, (frame.time - g.born) / 0.5)), t = min(1, max(0, (frame.time - g.placed) / LandTree.fade))
                if shown < 1 || t < 1 { moving = true }
                var u = TreeShader.Grove(place: s.place, heights: SIMD4(Float(frame.up(g.span.low) - frame.eye.z), Float((g.span.high - g.span.low) * frame.rise), Float(frame.rise), Float(reach)))
                (u.shown, u.settled, u.slack) = (Float(shown * shown * (3 - 2 * shown)), Float(t * t * (3 - 2 * t)), Float(slack))
                (u.points, u.each) = (UInt32(spans[form].points), UInt32(spans[form].each))
                u.shade = Float(1 / (Self.forms[2] * fine))
                room.values[draws.count] = u
                draws.append(Draw(grove: g, uniform: room.offset + draws.count * MemoryLayout<TreeShader.Grove>.stride, count: n, form: form))
                triangles += n * (spans[form].count / 3 + (form < Self.forms.count ? 2 : 0))
            }
        }
        world.triangles += triangles
        world.calls += draws.reduce(0) { $0 + ($1.form < Self.forms.count ? 2 : 1) }

        let same = wishes.count == wanted.count && wishes.allSatisfy { wanted.contains($0.key) }
        if let source, !same || (!wishes.isEmpty && frame.time - told > 1) { (wanted, told) = (Set(wishes.map(\.key)), frame.time); feed.want(source, wishes) }
        let known = mapWishes.count == mapWanted.count && mapWishes.keys.allSatisfy { mapWanted.contains($0) }
        if let map, !known || (!mapWishes.isEmpty && frame.time - mapTold > 1) { (mapWanted, mapTold) = (Set(mapWishes.keys), frame.time); feed.want(map, mapWishes.map { TileQueue.Wish(key: $0.key, rank: $0.value) }) }
        return moving
    }

    private func updateMotion(_ f: WorldFrame) {
        let x = f.anchor.x + f.eye.x * f.anchor.metre, y = f.anchor.y - f.eye.y * f.anchor.metre, dt = f.time - lastMotion.time
        if dt > 0.25 || lastMotion.time < 0 {
            panDir = .zero
        } else if dt > 0.001 {
            let d = SIMD2((x - lastMotion.x) / f.anchor.metre, -(y - lastMotion.y) / f.anchor.metre)
            let len = simd_length(d)
            if len / dt > 15 {
                let dir = d / max(len, 1e-6)
                panDir = simd_length_squared(panDir) < 0.01 ? dir : simd_normalize(panDir * 0.8 + dir * 0.2)
            } else { panDir *= 0.85 }
        } else { return }
        lastMotion = (x, y, f.time)
    }

    /// The tiles within `reach` that may be on the screen: those that are there, and those to be loaded.
    private func look(_ frame: WorldFrame, _ ground: Double, _ reach: Double, _ count: Int) {
        let anchor = frame.anchor, eye = frame.eye, k = TreeGrid.key(anchor.place(SIMD2(eye.x, eye.y))), size = TreeGrid.rect(k)
        let across = max(1, Int((reach / (size.width / anchor.metre)).rounded(.up))), down = max(1, Int((reach / (size.height / anchor.metre)).rounded(.up)))
        let index = WorldLoadMode.legacy ? nil : WorldIndex.app
        let hasPan = simd_length_squared(panDir) > 0.04
        for y in Int(k.y) - down...Int(k.y) + down {
            let row = TreeGrid.rect(TileKey(TreeGrid.level, Int(k.x), y)), north = (anchor.y - row.north) / anchor.metre, h = row.height / anchor.metre
            let dy = max(0, north - h - eye.y, eye.y - north)
            guard dy < reach else { continue }
            for x in Int(k.x) - across...Int(k.x) + across {
                let w = row.width / anchor.metre, west = (row.west - anchor.x) / anchor.metre + Double(x - Int(k.x)) * w, dx = max(0, west - eye.x, eye.x - west - w)
                let key = TileKey(TreeGrid.level, x, y)
                guard dx * dx + dy * dy < reach * reach, TreeGrid.exists(key) else { continue }
                let g = groves[key]
                if g == nil, let index, index.hasTree(x: x, y: y) == false { continue }
                // (before a tile is there its height is not known: that of the land in its middle)
                let low = g.map { Double($0.low) } ?? ground - 200, high = g.map { Double($0.low + $0.range + $0.tallest) } ?? ground + 400
                let a = SIMD3(west, north - h, frame.up(low)), b = SIMD3(west + w, north, frame.up(high)), away = simd_length(simd_max(simd_max(a - eye, eye - b), .zero))
                guard away < reach, frame.sees(low: a, high: b) else { continue }
                if let g {
                    g.used = count
                    seen.append(Seen(grove: g, away: away, place: SIMD4(Float(west - eye.x), Float(north - eye.y), Float(w), Float(h))))
                } else if !nothing.contains(key) {
                    if WorldLoadMode.legacy {
                        wishes.append(TileQueue.Wish(key: key, rank: TileQueue.rank(away: away) * 1.5))
                    } else {
                        let mid = (a + b) * 0.5
                        let side: Double
                        if let p = frame.point(mid) {
                            let nx = abs(Double(p.x) / Double(frame.size.width) * 2 - 1)
                            let ny = abs(Double(p.y) / Double(frame.size.height) * 2 - 1)
                            side = min(1, max(nx, ny))
                        } else { side = 1 }
                        var ahead = 0.0
                        if hasPan {
                            let to = SIMD2(mid.x - eye.x, mid.y - eye.y), len = simd_length(to)
                            if len > 1 { ahead = simd_dot(to / len, panDir) }
                        }
                        wishes.append(TileQueue.Wish(key: key, rank: 1600 + TileQueue.rank(away: away, side: side, ahead: ahead) * 1.4))
                    }
                }
            }
        }
    }

    // MARK: On the land

    static let mapLevel = 14
    private static func maps(_ r: MercatorRect) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        let n = Double(1 << mapLevel), m = 20 / LocalFrame.equatorM * 1.5
        return (Int((r.west - m) * n)...Int((r.east + m) * n), Int((r.north - m) * n)...Int((r.south + m) * n))
    }

    /// Puts a tile's trees on the land and beside the houses, away from the main thread, again when finer land has come.
    /// - Returns: the seconds until it has to be looked at again although nothing has come. (All else it waits for wakes the map.)
    private func settle(_ s: Seen, _ store: LandStore, _ now: Double, _ gpu: WorldGPU, _ feed: TileFeed) -> Double? {
        let g = s.grove
        guard g.version != store.version || g.houses == nil else { return nil }
        var all = g.houses ?? [], hasAll = true
        if g.houses == nil {
            let m = Self.maps(g.rect)
            for y in m.y { for x in m.x {
                let k = TileKey(Self.mapLevel, x, y)
                if let h = houses[k] {
                    housesUsed[k] = gpu.ring.frame
                    all.append(h)
                } else {
                    hasAll = false
                    mapWishes[k] = min(mapWishes[k] ?? .infinity, TileQueue.rank(away: s.away) * 1.4)
                }
            } }
            // (without a connection they come without: later is better than never)
            if !hasAll {
                if now - g.asked < 4 { return g.slice == nil ? 4.01 - (now - g.asked) : nil }
                if g.slice != nil, g.version == store.version { return nil }
            }
        }
        // If already placed once and finer land is still cascading in rapidly, coalesce intermediate placements.
        if !WorldLoadMode.legacy, g.slice != nil, g.houses != nil, store.hasPending, now - g.placed < 0.2 { return 0.21 - (now - g.placed) }
        let maxPlacing = WorldLoadMode.legacy ? 2 : 4
        guard !g.isPlacing, placing < maxPlacing else { return nil }
        let slots = store.slots(in: g.rect), keys = slots.map(\.key), version = store.version
        guard !slots.isEmpty else { return nil }
        if keys == g.land, g.houses != nil || !hasAll { g.version = version; return nil }
        g.isPlacing = true
        placing += 1
        Task {
            await slowly?()
            let stands = await Self.place(g.trees, g.low, g.range, g.rect, g.span, slots, all)
            placing -= 1
            g.isPlacing = false
            if !g.isGone {
                (g.version, g.land) = (version, keys)
                if hasAll { g.houses = all }
                write(stands, g, gpu)
            }
            // (the next one's turn)
            feed.arrived()
        }
        return nil
    }
    @concurrent private nonisolated static func place(_ trees: [TreeFile.Tree], _ low: Float, _ range: Float, _ rect: MercatorRect, _ span: (low: Double, high: Double), _ slots: [LandSlot], _ houses: [TreeHouses]) async -> [TreeStand] {
        TreeStand.place(trees, low: low, range: range, rect: rect, span: span, sheets: slots.map(\.sheet), houses: houses)
    }
    @concurrent private nonisolated static func outlines(_ blob: TileBlob, _ key: TileKey) async -> TreeHouses {
        VectorSource.tile(blob, names: ["building", "transportation"]).map { TreeHouses($0, key) } ?? TreeHouses()
    }

    /// The new places, in memory of their own: the last frames still read the old ones.
    private func write(_ stands: [TreeStand], _ g: Grove, _ gpu: WorldGPU) {
        let now = ProcessInfo.processInfo.systemUptime, old = g.slice, size = max(1, stands.count) * MemoryLayout<TreeStand>.stride
        guard let slice = gpu.arena.take(size) else { return }
        let to = slice.contents.bindMemory(to: TreeStand.self, capacity: max(1, stands.count))
        // (they glide from where they stood, as the land does)
        let from = old.map { $0.contents.bindMemory(to: TreeStand.self, capacity: max(1, g.count)) }, same = g.count == stands.count
        for (i, s) in stands.enumerated() { var s = s; if let from, same { s.before = from[i].foot }; to[i] = s }
        bytes += slice.bytes - (old?.bytes ?? 0)
        if let old { gpu.arena.give(old, after: gpu.ring.frame) } else { g.born = now }
        (g.slice, g.count, g.placed) = (slice, stands.count, now)
    }

    // MARK: Drawn

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid || pass == .decal, let near, let far, let shade, let shapes, let corners, !draws.isEmpty else { return }
        e.setVertexBuffer(shapes, offset: 0, index: 2)
        e.setVertexBuffer(world.gpu.ring.buffer, offset: 0, index: 3)
        var now = -1
        for d in draws {
            guard let slice = d.grove.slice, pass == .solid || d.form < Self.forms.count else { continue }
            let kind = pass == .decal ? 2 : d.form == Self.forms.count ? 1 : 0
            if kind != now { e.setRenderPipelineState([near, far, shade][kind]); now = kind }
            e.setVertexBufferOffset(d.uniform, index: 3)
            e.setVertexBuffer(slice.buffer, offset: slice.offset, index: 4)
            if pass == .decal { e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: d.count); continue }
            e.drawIndexedPrimitives(type: .triangle, indexCount: spans[d.form].count, indexType: .uint16, indexBuffer: corners, indexBufferOffset: spans[d.form].first * 2, instanceCount: d.count)
        }
    }

    private func put(_ key: TileKey, _ blob: TileBlob, _ gpu: WorldGPU) {
        let head = blob.array(0, as: Float.self), trees = blob.array(1, as: TreeFile.Tree.self)
        guard groves[key] == nil, head.count == 4, !trees.isEmpty else { nothing.insert(key); return }
        while bytes + trees.count * MemoryLayout<TreeStand>.stride > limit, let old = groves.min(by: { $0.value.used < $1.value.used }), old.value.used < gpu.ring.frame - 8 { drop(old.key, gpu) }
        groves[key] = Grove(key, trees, head, TreeGrid.rect(key), used: gpu.ring.frame, asked: ProcessInfo.processInfo.systemUptime)
        if groves.count > 700 { shrink() }
        if houses.count > 120 {
            for (k, _) in housesUsed.sorted(by: { $0.value < $1.value }).prefix(houses.count - 80) {
                houses[k] = nil
                housesUsed[k] = nil
            }
        }
    }

    private func drop(_ key: TileKey, _ gpu: WorldGPU) {
        guard let g = groves.removeValue(forKey: key) else { return }
        g.isGone = true
        guard let s = g.slice else { return }
        gpu.arena.give(s, after: gpu.ring.frame)
        bytes -= s.bytes
        g.slice = nil
    }

    var numbers: (tiles: Int, seen: Int, placed: Int, houses: Int, triangles: Int, bytes: Int, fine: Double, thin: Double) {
        (groves.count, seen.count, groves.values.count { $0.slice != nil }, houses.count, triangles, bytes, fine, thin)
    }
    var loadState: (wishes: Int, mapWishes: Int, placing: Int, drawn: Set<TileKey>, pendingSeen: Int) {
        (wishes.count, mapWishes.count, placing, Set(draws.map(\.grove.key)), seen.count { $0.grove.slice == nil || $0.grove.houses == nil || $0.grove.isPlacing })
    }

    func shrink() {
        guard let gpu else { return }
        for (k, g) in groves where g.used < gpu.ring.frame - 8 && !g.isPlacing { drop(k, gpu) }
    }
}

/// swisstopo's vegetation: every tree of Switzerland, from its laser scan.
nonisolated struct TreeSource: TileSource {
    var dated = DatedSet.trees, web = TileFeed.web
    let name = "trees", limit = 60_000_000
    var version: Int { dated.start.day * 100 + 1 }
    func proof(_ key: TileKey) -> URL? { dated.proof }
    func refused(_ key: TileKey) { dated.lost(web) }
    func url(_ k: TileKey) -> URL? {
        let day = dated.now.day
        if !WorldLoadMode.legacy, WorldIndex.app?.hasTree(x: Int(k.x), y: Int(k.y), day: day) == false { return nil }
        return URL(string: "https://3d.geo.admin.ch/ch.swisstopo.vegetation.3d/v1/\(day)/10/\(k.x)/\(k.y).i3dm")
    }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? { try TreeFile(data, key).blob() }
}
