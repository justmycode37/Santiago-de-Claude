import CoreLocation
import Metal
import simd

/// The mouths of tunnels (`TunnelMesh`). The land opens before them and behind them (`TunnelCuts`): that is in the land's own tiles, so nothing here waits for it but to come into the picture.
final class TunnelPart: WorldPart {
    private final class Standing {
        let frame: LocalFrame
        var slice: WorldArena.Slice?, vertices = 0, count = 0, few = 0, base = 0.0, step = 0.0, low = SIMD3<Double>.zero, high = SIMD3<Double>.zero
        /// How much of it is there, 0…1.
        var shown = 0.0
        /// Since when its land has been there, by the frames' clock.
        var known: Double?
        var isGone = false, isMaking = false, isEmpty = false, used = 0
        init(_ f: LocalFrame) { frame = f }
    }
    private struct Draw { var it: Standing, shown: Float, count: Int }

    private let open: @Sendable () -> TunnelIndex?
    private(set) var index: TunnelIndex?
    private var solid: (any MTLRenderPipelineState)?, fading: (any MTLRenderPipelineState)?
    private var standing: [TileKey: Standing] = [:], draws: [Draw] = [], near: [(key: TileKey, away: Double)] = []
    private var making = 0, turn = 0
    private weak var world: WorldContext?

    /// Metres from the eye they are seen to, and those of lighter land. At 4.5 km a front is two points high.
    static let far = (all: 4500.0, light: 3000.0)
    /// Metres to a square whose underpasses are drawn, too.
    static let near = 2000.0
    /// Metres the land may be off before a square's fronts come: on coarser land, which is not cut for them, they would hang in the air.
    private static let rough = 5.0
    /// Seconds one takes to come or go.
    private static let fade = 0.3
    private static let parallel = 2

    init(_ open: @escaping @Sendable () -> TunnelIndex? = { TunnelIndex.app }) { self.open = open }

    func build(_ gpu: WorldGPU) async throws {
        async let read = Self.read(open)
        let l = try await gpu.library(GroundShader.source + BridgeShader.source + TunnelShader.source)
        async let solid = gpu.pipeline(l, "tunnelVertex", "tunnelFragment"), fading = gpu.pipeline(l, "tunnelVertex", "tunnelFading")
        (self.solid, self.fading) = try await (solid, fading)
        index = await read
    }
    @concurrent private nonisolated static func read(_ open: @Sendable () -> TunnelIndex?) async -> TunnelIndex? { open() }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        draws.removeAll(keepingCapacity: true)
        guard let index else { return false }
        if self.world == nil { (self.world, world.tunnels) = (world, self) }
        turn += 1
        choose(frame, index, far: world.quality.isLight ? Self.far.light : Self.far.all)
        for n in near {
            let s = standing[n.key] ?? { let s = Standing(LocalFrame(Self.middle(n.key))); standing[n.key] = s; return s }()
            s.used = turn
            if s.slice == nil, !s.isMaking, !s.isEmpty, making < Self.parallel { make(n.key, s, index, world) }
        }
        var moving = false
        let step = min(frame.step, 0.05) / Self.fade
        for (key, s) in standing {
            let isWanted = s.used == turn && s.slice != nil && (s.shown > 0 || isKnown(key, index, frame, world))
            // (new land takes a moment to come to its shape: a front does not stand in the air or in the slope meanwhile)
            s.known = isWanted ? s.known ?? frame.time : nil
            let isEarly = s.shown == 0 && s.known.map { frame.time - $0 < LandTree.fade } ?? false
            if isEarly { moving = true }
            let goal = isWanted && !isEarly ? 1.0 : 0.0
            if s.shown != goal { s.shown = goal > s.shown ? min(1, s.shown + step) : max(0, s.shown - step); moving = true }
            if s.used != turn, s.shown == 0 {
                give(s, world)
                standing[key] = nil
                continue
            }
            guard s.shown > 0, s.count > 0 else { continue }
            let at = SIMD2(s.frame.x - frame.anchor.x, frame.anchor.y - s.frame.y) / frame.anchor.metre, k = s.frame.metre / frame.anchor.metre
            let low = SIMD3(at.x + s.low.x * k, at.y + s.low.y * k, frame.up(s.low.z)), high = SIMD3(at.x + s.high.x * k, at.y + s.high.y * k, frame.up(s.high.z))
            let count = Self.count(s.count, few: s.few, low: low, high: high, frame)
            guard count > 0 else { continue }
            draws.append(Draw(it: s, shown: Float(s.shown), count: count))
            world.triangles += count / 3
            world.calls += 1
        }
        return moving
    }

    /// How many of a square's indices are drawn, which lies in this box: none, those without underpasses, or all.
    static func count(_ all: Int, few: Int, low: SIMD3<Double>, high: SIMD3<Double>, _ frame: WorldFrame) -> Int {
        guard frame.sees(low: low, high: high) else { return 0 }
        return simd_length(simd_max(.zero, simd_max(low - frame.eye, frame.eye - high))) < near ? all : few
    }

    private static func middle(_ k: TileKey) -> CLLocationCoordinate2D {
        let r = GroundPages.rect(k)
        return CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - (r.north + r.south)))) * 180 / .pi, longitude: (r.west + r.east) * 180 - 180)
    }

    /// Whether the land is there, finely enough, at the front of a square that is nearest to the eye.
    private func isKnown(_ k: TileKey, _ index: TunnelIndex, _ frame: WorldFrame, _ world: WorldContext) -> Bool {
        let eye = SIMD2(frame.anchor.x + frame.eye.x * frame.anchor.metre, frame.anchor.y - frame.eye.y * frame.anchor.metre)
        func away(_ i: Int32) -> Double { let p = index.file.fronts[Int(i)].place; return simd_distance_squared(SIMD2(LocalFrame.x(p.longitude), LocalFrame.y(p.latitude)), eye) }
        guard let i = index.cells[k]?.fronts.min(by: { away($0) < away($1) }), let off = world.ground?.off(at: index.file.fronts[Int(i)].place) else { return false }
        return off < Self.rough
    }

    /// The squares there should be, the nearest first.
    private func choose(_ frame: WorldFrame, _ index: TunnelIndex, far: Double) {
        near.removeAll(keepingCapacity: true)
        let n = Double(1 << TunnelIndex.level), a = frame.anchor, side = 1 / n / a.metre
        let x = (a.x + frame.eye.x * a.metre) * n, y = (a.y - frame.eye.y * a.metre) * n, reach = far / side
        guard reach < 6 else { return }
        // (the land in the middle of the map is as high as the plane: good enough to say how far away a square is)
        let down = max(0, frame.eye.z - 300)
        for j in Int(floor(y - reach))...Int(floor(y + reach)) { for i in Int(floor(x - reach))...Int(floor(x + reach)) {
            let k = TileKey(TunnelIndex.level, i, j)
            guard let c = index.cells[k] else { continue }
            let dx = max(0, max(Double(i) - x, x - Double(i + 1))) * side, dy = max(0, max(Double(j) - y, y - Double(j + 1))) * side
            let away = (dx * dx + dy * dy + down * down).squareRoot()
            guard away < far else { continue }
            let west = (Double(i) / n - a.x) / a.metre, north = (a.y - Double(j) / n) / a.metre
            // (what is behind the camera stays, but is not made for it)
            if standing[k] != nil || frame.sees(low: SIMD3(west, north - side, frame.up(c.low)), high: SIMD3(west + side, north, frame.up(c.high))) { near.append((k, away)) }
        } }
        near.sort { $0.away < $1.away }
    }

    private func make(_ key: TileKey, _ s: Standing, _ index: TunnelIndex, _ world: WorldContext) {
        let gpu = world.gpu, feed = world.feed
        s.isMaking = true
        making += 1
        Task {
            let mesh = await Self.mesh(index, key)
            s.isMaking = false
            making -= 1
            s.isEmpty = mesh.isEmpty
            if !s.isGone, !mesh.isEmpty { write(mesh, s, gpu) }
            feed.arrived()
        }
    }
    @concurrent private nonisolated static func mesh(_ index: TunnelIndex, _ key: TileKey) async -> TunnelMesh { TunnelMesh(index, key) }

    /// (Without room for it there is none: it is tried again in the next frame.)
    private func write(_ m: TunnelMesh, _ s: Standing, _ gpu: WorldGPU) {
        let vertices = m.vertices.count * MemoryLayout<TunnelMesh.Vertex>.stride
        guard let slice = gpu.arena.take(vertices + m.indices.count * 4) else { return }
        m.vertices.withUnsafeBytes { if let from = $0.baseAddress { slice.contents.copyMemory(from: from, byteCount: $0.count) } }
        m.indices.withUnsafeBytes { if let from = $0.baseAddress { (slice.contents + vertices).copyMemory(from: from, byteCount: $0.count) } }
        (s.slice, s.vertices, s.count, s.few, s.base, s.step, s.low, s.high) = (slice, vertices, m.indices.count, m.few, m.base, m.step, m.low, m.high)
    }

    private func give(_ s: Standing, _ world: WorldContext) {
        if let slice = s.slice { world.gpu.arena.give(slice, after: world.gpu.ring.frame) }
        (s.slice, s.isGone) = (nil, true)
    }

    /// Squares that were not drawn last, or all of them when nobody sees the world; they are made again when they come into the picture.
    func shrink() {
        guard let world else { return }
        if !world.isSeen { draws.removeAll() }
        let kept = Set(draws.map { ObjectIdentifier($0.it) })
        for (key, s) in standing where !kept.contains(ObjectIdentifier(s)) { give(s, world); standing[key] = nil }
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid || pass == .fading, let solid, let fading else { return }
        var isSet = false
        for d in draws where (d.shown < 1) == (pass == .fading) {
            guard let slice = d.it.slice else { continue }
            if !isSet { e.setRenderPipelineState(pass == .solid ? solid : fading); isSet = true }
            var place = frame.place(d.it.frame, height: d.it.base), shown = d.shown
            place.a = Float(d.it.step)
            e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
            e.setVertexBuffer(slice.buffer, offset: slice.offset, index: 3)
            if pass == .fading { e.setFragmentBytes(&shown, length: 4, index: 2) }
            e.drawIndexedPrimitives(type: .triangle, indexCount: d.count, indexType: .uint32, indexBuffer: slice.buffer, indexBufferOffset: slice.offset + d.it.vertices)
        }
    }

    /// Squares: how many are there, how many are drawn, and their triangles and bytes.
    var numbers: (squares: Int, drawn: Int, triangles: Int, bytes: Int) {
        (standing.count, draws.count, draws.reduce(0) { $0 + $1.count / 3 }, standing.values.reduce(0) { $0 + ($1.slice?.bytes ?? 0) })
    }
}
