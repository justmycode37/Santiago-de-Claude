import CoreLocation
import Foundation
import Metal
import simd

/// The trees: each one swisstopo's laser scan has found, as tall as it is, a soft figure as if of clay (`TreeShape`). It stands on the land that is drawn there, clear of the
/// houses (`TreeStand`), with a soft shade round its foot. Near and middle distance only; further out the woods are in the ground's picture. A tree grows out of the ground as
/// one comes nearer, each at a distance of its own, so none ever appears.
final class TreePart: WorldPart {
    private final class Grove {
        let trees: [TreeFile.Tree], low: Float, range: Float, tallest: Float, rect: MercatorRect
        /// Heights of the feet are written within these, metres above the sea.
        let span: (low: Double, high: Double)
        var used: Int
        /// The trees as they are drawn; nil: not placed yet.
        var slice: WorldArena.Slice?, count = 0, born = 0.0, placed = 0.0
        /// What they were placed on: the version of the land, its tiles, and the houses once all of them are known.
        var version = -1, land: [TileKey] = [], houses: [TreeHouses]?, isPlacing = false, asked: Double
        init(_ trees: [TreeFile.Tree], _ head: [Float], _ rect: MercatorRect, used: Int, asked: Double) {
            (self.trees, low, range, tallest, self.rect, self.used, self.asked) = (trees, head[0], head[1], head[2], rect, used, asked)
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

    private struct GroveEntry { var grove: Grove, west: Double, north: Double, w: Double, h: Double, low: Double, high: Double }
    private var groves: [TileKey: Grove] = [:], groveList: [GroveEntry] = [], grovesDirty = true, cachedAnchor: LocalFrame?
    private var lastWishEye = SIMD3<Double>(repeating: .nan), lastWishLook = SIMD3<Double>.zero, lastWishAt = -Double.infinity
    private var bytes = 0
    private var nothing: Set<TileKey> = []
    /// The houses by swisstopo's map tiles; one without any: nothing there, or it could not be read.
    private var houses: [TileKey: TreeHouses] = [:]
    private var near: (any MTLRenderPipelineState)?, far: (any MTLRenderPipelineState)?, shade: (any MTLRenderPipelineState)?
    private var shapes: (any MTLBuffer)?, corners: (any MTLBuffer)?
    /// Where each fineness has its triangles and its points, plus the shade quad index offset.
    private var spans: [(first: Int, count: Int, points: Int, each: Int)] = []
    private var shadeFirst = 0
    private var icbRanges = (near: 0..<0, far: 0..<0, shade: 0..<0)
    private var source: Int?, map: Int?
    private var wishes: [TileQueue.Wish] = [], wanted: Set<TileKey> = [], told = 0.0
    private var mapWishes: [TileKey: Float] = [:], mapWanted: Set<TileKey> = [], mapTold = 0.0
    private var seen: [Seen] = [], draws: [Draw] = []
    private var placing = 0
    private weak var gpu: WorldGPU?
    private(set) var triangles = 0
    /// Less while there are too many trees: first they are coarser from nearer on, then they are seen from less far.
    private(set) var fine = 1.0, thin = 1.0
    var limit = 24 << 20

    func build(_ gpu: WorldGPU) async throws {
        self.gpu = gpu
        let bindless = gpu.icb != nil
        let l = try await gpu.library(GroundShader.source(bindless: bindless) + TreeShader.source(bindless: bindless))
        near = try await gpu.pipeline(l, "treeVertex", "treeFragment", indirect: true)
        far = try await gpu.pipeline(l, "treeFarVertex", "treeFragment", indirect: true)
        shade = try await gpu.pipeline(l, "treeShadeVertex", "treeShadeFragment", blend: .over, indirect: true)
        let (points, triangles, spans, shadeStart) = await Self.meshes()
        self.spans = spans
        shadeFirst = shadeStart
        shapes = gpu.device.makeBuffer(bytes: points, length: points.count * MemoryLayout<TreeShape.Point>.stride, options: .storageModeShared)
        corners = gpu.device.makeBuffer(bytes: triangles, length: triangles.count * 2, options: .storageModeShared)
        guard shapes != nil, corners != nil else { throw CocoaError(.featureUnsupported) }
    }
    @concurrent private nonisolated static func meshes() async -> ([TreeShape.Point], [UInt16], [(first: Int, count: Int, points: Int, each: Int)], Int) {
        var points: [TreeShape.Point] = [], triangles: [UInt16] = [], spans: [(first: Int, count: Int, points: Int, each: Int)] = []
        for m in [TreeShape.near, TreeShape.middle, TreeShape.coarse].map({ TreeShape.mesh(sides: $0.sides, at: $0.rings, trunk: $0.trunk) }) {
            spans.append((triangles.count, m.triangles.count, points.count, m.each))
            points += m.points
            triangles += m.triangles
        }
        // (far away: a round lid that always looks at the eye)
        spans.append((triangles.count, TreeShader.lid * 3, 0, 0))
        for s in 0..<TreeShader.lid { triangles += [0, UInt16(s + 1), UInt16((s + 1) % TreeShader.lid + 1)] }
        let shadeStart = triangles.count
        triangles += [0, 1, 2, 2, 1, 3]
        return (points, triangles, spans, shadeStart)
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
        // (from high above there is none near enough)
        if frame.rise > 0.01, frame.eye.z - frame.up(ground) < full { look(frame, ground, full, gpu.ring.frame) }
        var moving = false
        if let land { for s in seen where settle(s, land.store, frame.time, gpu, feed) { moving = true } }

        // As far and as fine as there is room for them, a little more or less in each frame.
        let most = min(world.quality.isLight ? Budget.light.trees : Self.share.upperBound, max(Self.share.lowerBound, Budget.triangles.all - 20_000 - world.triangles))
        let trisPerForm = (spans[0].count / 3 + 2, spans[1].count / 3 + 2, spans[2].count / 3 + 2, spans[3].count / 3)
        func cost(_ thin: Double, _ fine: Double) -> Int {
            let reach = full * thin, f0 = Self.forms[0] * fine, f1 = Self.forms[1] * fine, f2 = Self.forms[2] * fine
            var sum = 0
            for s in seen {
                guard s.away < reach else { continue }
                let n = Self.count(s, reach)
                let per = s.away < f0 ? trisPerForm.0 : s.away < f1 ? trisPerForm.1 : s.away < f2 ? trisPerForm.2 : trisPerForm.3
                sum += n * per
            }
            return sum
        }
        func fit(_ low: Double, _ high: Double, _ cost: (Double) -> Int) -> Double {
            if seen.isEmpty || cost(high) <= most { return high }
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
        world.calls += gpu.icb != nil ? (draws.isEmpty ? 0 : 3) : draws.reduce(0) { $0 + ($1.form < Self.forms.count ? 2 : 1) }

        if !wishes.isEmpty || lastWishAt == frame.time {
            let same = wishes.count == wanted.count && wishes.allSatisfy { wanted.contains($0.key) }
            if let source, !same || (!wishes.isEmpty && frame.time - told > 1) { (wanted, told) = (Set(wishes.map(\.key)), frame.time); feed.want(source, wishes) }
        }
        let known = mapWishes.count == mapWanted.count && mapWishes.keys.allSatisfy { mapWanted.contains($0) }
        if let map, !known || (!mapWishes.isEmpty && frame.time - mapTold > 1) { (mapWanted, mapTold) = (Set(mapWishes.keys), frame.time); feed.want(map, mapWishes.map { TileQueue.Wish(key: $0.key, rank: $0.value) }) }
        return moving
    }

    private func syncGroves(_ frame: WorldFrame) {
        if grovesDirty {
            groveList.removeAll(keepingCapacity: true)
            groveList.reserveCapacity(groves.count)
            for g in groves.values {
                groveList.append(GroveEntry(grove: g, west: 0, north: 0, w: 0, h: 0, low: Double(g.low), high: Double(g.low + g.range + g.tallest)))
            }
            grovesDirty = false
            cachedAnchor = nil
        }
        if cachedAnchor != frame.anchor {
            cachedAnchor = frame.anchor
            let ax = frame.anchor.x, ay = frame.anchor.y, invM = 1.0 / frame.anchor.metre
            for i in groveList.indices {
                let r = groveList[i].grove.rect
                groveList[i].west = (r.west - ax) * invM
                groveList[i].north = (ay - r.north) * invM
                groveList[i].w = r.width * invM
                groveList[i].h = r.height * invM
            }
        }
    }

    /// The tiles within `reach` that may be on the screen: loaded groves from a flat array every frame; missing-tile grid scan throttled.
    private func look(_ frame: WorldFrame, _ ground: Double, _ reach: Double, _ count: Int) {
        syncGroves(frame)
        let eye = frame.eye, shift = frame.shift, rise = frame.rise, reachSq = reach * reach
        for e in groveList {
            let dx = max(0, e.west - eye.x, eye.x - e.west - e.w)
            let dy = max(0, e.north - e.h - eye.y, eye.y - e.north)
            guard dx * dx + dy * dy < reachSq else { continue }
            let a = SIMD3(e.west, e.north - e.h, (e.low - shift) * rise), b = SIMD3(e.west + e.w, e.north, (e.high - shift) * rise)
            let away = simd_length(simd_max(simd_max(a - eye, eye - b), .zero))
            guard away < reach, frame.sees(low: a, high: b) else { continue }
            e.grove.used = count
            seen.append(Seen(grove: e.grove, away: away, place: SIMD4(Float(e.west - eye.x), Float(e.north - eye.y), Float(e.w), Float(e.h))))
        }

        // Only scan the 2D `TreeGrid` for missing tiles when the camera moved or periodically (avoids ~350 hash + trig lookups per frame).
        let moved = lastWishEye.x.isNaN || simd_distance_squared(lastWishEye, eye) > 400 || simd_dot(lastWishLook, frame.look) < 0.999
        guard moved || frame.step == 0 || frame.time - lastWishAt >= 0.15 else { return }
        lastWishEye = eye; lastWishLook = frame.look; lastWishAt = frame.time

        let anchor = frame.anchor, k = TreeGrid.key(anchor.place(SIMD2(eye.x, eye.y))), size = TreeGrid.rect(k)
        let across = max(1, Int((reach / (size.width / anchor.metre)).rounded(.up))), down = max(1, Int((reach / (size.height / anchor.metre)).rounded(.up)))
        let lowZ = frame.up(ground - 200), highZ = frame.up(ground + 400)
        for y in Int(k.y) - down...Int(k.y) + down {
            let row = TreeGrid.rect(TileKey(TreeGrid.level, Int(k.x), y)), north = (anchor.y - row.north) / anchor.metre, h = row.height / anchor.metre
            let dy = max(0, north - h - eye.y, eye.y - north)
            guard dy < reach else { continue }
            let w = row.width / anchor.metre, baseWest = (row.west - anchor.x) / anchor.metre
            for x in Int(k.x) - across...Int(k.x) + across {
                let key = TileKey(TreeGrid.level, x, y)
                guard groves[key] == nil, !nothing.contains(key), TreeGrid.exists(key) else { continue }
                let west = baseWest + Double(x - Int(k.x)) * w, dx = max(0, west - eye.x, eye.x - west - w)
                guard dx * dx + dy * dy < reachSq else { continue }
                let a = SIMD3(west, north - h, lowZ), b = SIMD3(west + w, north, highZ), away = simd_length(simd_max(simd_max(a - eye, eye - b), .zero))
                guard away < reach, frame.sees(low: a, high: b) else { continue }
                wishes.append(TileQueue.Wish(key: key, rank: TileQueue.rank(away: away) * 1.5))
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
    /// - Returns: whether it waits for something
    private func settle(_ s: Seen, _ store: LandStore, _ now: Double, _ gpu: WorldGPU, _ feed: TileFeed) -> Bool {
        let g = s.grove
        guard g.version != store.version || g.houses == nil else { return false }
        var all = g.houses ?? [], hasAll = true
        if g.houses == nil {
            let m = Self.maps(g.rect)
            for y in m.y { for x in m.x {
                let k = TileKey(Self.mapLevel, x, y)
                if let h = houses[k] { all.append(h) } else { hasAll = false; mapWishes[k] = min(mapWishes[k] ?? .infinity, TileQueue.rank(away: s.away) * 1.4) }
            } }
            // (without a connection they come without: later is better than never)
            if !hasAll, now - g.asked < 4 || g.slice != nil && g.version == store.version { return g.slice == nil }
        }
        guard !g.isPlacing, placing < 2 else { return true }
        let sheets = store.sheets(in: g.rect), keys = sheets.map(\.key), version = store.version
        guard !sheets.isEmpty else { return true }
        if keys == g.land, g.houses != nil || !hasAll { g.version = version; return false }
        g.isPlacing = true
        placing += 1
        Task {
            let stands = await Self.place(g.trees, g.low, g.range, g.rect, g.span, sheets, all)
            placing -= 1
            g.isPlacing = false
            (g.version, g.land) = (version, keys)
            if hasAll { g.houses = all }
            write(stands, g, gpu)
            feed.arrived()
        }
        return true
    }
    @concurrent private nonisolated static func place(_ trees: [TreeFile.Tree], _ low: Float, _ range: Float, _ rect: MercatorRect, _ span: (low: Double, high: Double), _ sheets: [LandSheet], _ houses: [TreeHouses]) async -> [TreeStand] {
        TreeStand.place(trees, low: low, range: range, rect: rect, span: span, sheets: sheets, houses: houses)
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

    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        icbRanges = (0..<0, 0..<0, 0..<0)
        guard let icb = world.gpu.icb, let shapes, let corners, !draws.isEmpty else { return }
        let wAddr = icb.worldAddress, gAddr = icb.groundAddress
        let ringBase = world.gpu.ring.buffer.gpuAddress, shapeAddr = shapes.gpuAddress, idxBase = corners.gpuAddress

        let nearStart = icb.count
        for d in draws where d.form < Self.forms.count {
            guard let slice = d.grove.slice else { continue }
            let sp = spans[d.form]
            icb.add(WorldICB.Command(
                vb0: wAddr, vb1: gAddr, vb2: shapeAddr, vb3: ringBase + UInt64(d.uniform),
                vb4: slice.buffer.gpuAddress + UInt64(slice.offset),
                indexBuffer: idxBase + UInt64(sp.first * 2), indexCount: UInt32(sp.count),
                instanceCount: UInt32(d.count), indexType: 0
            ))
        }
        let nearRange = nearStart..<icb.count

        let farStart = icb.count
        for d in draws where d.form == Self.forms.count {
            guard let slice = d.grove.slice else { continue }
            let sp = spans[d.form]
            icb.add(WorldICB.Command(
                vb0: wAddr, vb1: gAddr, vb3: ringBase + UInt64(d.uniform),
                vb4: slice.buffer.gpuAddress + UInt64(slice.offset),
                indexBuffer: idxBase + UInt64(sp.first * 2), indexCount: UInt32(sp.count),
                instanceCount: UInt32(d.count), indexType: 0
            ))
        }
        let farRange = farStart..<icb.count

        let shadeStart = icb.count
        for d in draws where d.form < Self.forms.count {
            guard let slice = d.grove.slice else { continue }
            icb.add(WorldICB.Command(
                vb0: wAddr, vb3: ringBase + UInt64(d.uniform),
                vb4: slice.buffer.gpuAddress + UInt64(slice.offset),
                indexBuffer: idxBase + UInt64(shadeFirst * 2), indexCount: 6,
                instanceCount: UInt32(d.count), indexType: 0
            ))
        }
        icbRanges = (nearRange, farRange, shadeStart..<icb.count)
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid || pass == .decal, let near, let far, let shade, let shapes, let corners, !draws.isEmpty else { return }
        if let icb = world.gpu.icb {
            if pass == .solid {
                e.useResources([shapes, corners], usage: .read, stages: .vertex)
                if !icbRanges.near.isEmpty {
                    e.setRenderPipelineState(near)
                    e.setCullMode(.back)
                    e.executeCommandsInBuffer(icb.buffer, range: icbRanges.near)
                    e.setCullMode(.none)
                    world.draws += 1
                }
                if !icbRanges.far.isEmpty {
                    e.setRenderPipelineState(far)
                    e.executeCommandsInBuffer(icb.buffer, range: icbRanges.far)
                    world.draws += 1
                }
            } else if !icbRanges.shade.isEmpty {
                e.setRenderPipelineState(shade)
                e.executeCommandsInBuffer(icb.buffer, range: icbRanges.shade)
                world.draws += 1
            }
            return
        }
        e.setVertexBuffer(shapes, offset: 0, index: 2)
        e.setVertexBuffer(world.gpu.ring.buffer, offset: 0, index: 3)
        var now = -1
        var lastBuf: ObjectIdentifier?
        for d in draws {
            guard let slice = d.grove.slice, pass == .solid || d.form < Self.forms.count else { continue }
            let kind = pass == .decal ? 2 : d.form == Self.forms.count ? 1 : 0
            if kind != now {
                e.setRenderPipelineState([near, far, shade][kind])
                e.setCullMode(kind == 0 ? .back : .none)
                now = kind
            }
            e.setVertexBufferOffset(d.uniform, index: 3)
            let id = ObjectIdentifier(slice.buffer)
            if id != lastBuf { lastBuf = id; e.setVertexBuffer(slice.buffer, offset: slice.offset, index: 4) } else { e.setVertexBufferOffset(slice.offset, index: 4) }
            if pass == .decal { e.drawIndexedPrimitives(type: .triangle, indexCount: 6, indexType: .uint16, indexBuffer: corners, indexBufferOffset: shadeFirst * 2, instanceCount: d.count); world.draws += 1; continue }
            e.drawIndexedPrimitives(type: .triangle, indexCount: spans[d.form].count, indexType: .uint16, indexBuffer: corners, indexBufferOffset: spans[d.form].first * 2, instanceCount: d.count)
            world.draws += 1
        }
        if now == 0 { e.setCullMode(.none) }
    }

    private func put(_ key: TileKey, _ blob: TileBlob, _ gpu: WorldGPU) {
        let head = blob.array(0, as: Float.self), trees = blob.array(1, as: TreeFile.Tree.self)
        guard groves[key] == nil, head.count == 4, !trees.isEmpty else { nothing.insert(key); return }
        while bytes + trees.count * MemoryLayout<TreeStand>.stride > limit, let old = groves.min(by: { $0.value.used < $1.value.used }), old.value.used < gpu.ring.frame - 8 { drop(old.key, gpu) }
        groves[key] = Grove(trees, head, TreeGrid.rect(key), used: gpu.ring.frame, asked: ProcessInfo.processInfo.systemUptime)
        grovesDirty = true
        if groves.count > 700 { shrink() }
        if houses.count > 60 { houses.removeAll() }
    }

    private func drop(_ key: TileKey, _ gpu: WorldGPU) {
        guard let g = groves.removeValue(forKey: key), let s = g.slice else { return }
        grovesDirty = true
        gpu.arena.give(s, after: gpu.ring.frame)
        bytes -= s.bytes
        g.slice = nil
    }

    var numbers: (tiles: Int, seen: Int, placed: Int, houses: Int, triangles: Int, bytes: Int, fine: Double, thin: Double) {
        (groves.count, seen.count, groves.values.count { $0.slice != nil }, houses.count, triangles, bytes, fine, thin)
    }

    func shrink() {
        guard let gpu else { return }
        for (k, g) in groves where g.used < gpu.ring.frame - 8 && !g.isPlacing { drop(k, gpu) }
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
