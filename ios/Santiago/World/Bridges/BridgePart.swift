import CoreLocation
import Metal
import simd

/// The bridges: decks at their measured height with what they stand on (`BridgeMesh`), and that height for all that runs on them. The ground's picture leaves the same bridges
/// out of its near pages (`GroundDrawing`), so a road is on its deck and what is under the bridge stays to be seen.
final class BridgePart: WorldPart, WorldDecks {
    /// The bridges of a square: the long ones, seen from far away, or the others.
    private struct Name: Hashable { var key: TileKey, isLong: Bool }
    private final class Standing {
        let frame: LocalFrame
        var slice: WorldArena.Slice?, vertices = 0, count = 0, base = 0.0, step = 0.0, low = SIMD3<Double>.zero, high = SIMD3<Double>.zero
        /// The land it was made for, and when.
        var land: [TileKey] = [], version = -1, made = 0.0, without = 0
        /// How much of it is there, 0…1.
        var shown = 0.0
        var isMaking = false, isGone = false, away = 0.0, used = 0
        init(_ f: LocalFrame) { frame = f }
    }
    private struct Draw { var it: Standing, shown: Float }

    private let file: @Sendable () -> BridgeFile?
    private(set) var index: BridgeIndex?
    private var solid: (any MTLRenderPipelineState)?, fading: (any MTLRenderPipelineState)?
    private var standing: [Name: Standing] = [:], draws: [Draw] = [], near: [(name: Name, away: Double)] = []
    private var making = 0, without: Set<UInt32> = [], given = 0, turn = 0
    private weak var world: WorldContext?

    /// Metres from the eye the long ones are seen to, and those of lighter land.
    static let far = (all: 6000.0, light: 3500.0)
    /// The coarsest level of the ground's pages without bridges.
    nonisolated static let level = 17
    /// Seconds one takes to come or go.
    private static let fade = 0.3

    init(file: @escaping @Sendable () -> BridgeFile? = { BridgeFile.app() }) { self.file = file }

    func build(_ gpu: WorldGPU) async throws {
        let l = try await gpu.library(GroundShader.source + BridgeShader.source)
        solid = try await gpu.pipeline(l, "bridgeVertex", "bridgeFragment")
        fading = try await gpu.pipeline(l, "bridgeVertex", "bridgeFading")
        index = await Self.open(file)
    }
    @concurrent private nonisolated static func open(_ file: @Sendable () -> BridgeFile?) async -> BridgeIndex? { file().map(BridgeIndex.init) }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        draws.removeAll(keepingCapacity: true)
        guard let index, let land = world.ground as? LandPart else { return false }
        if self.world == nil { (self.world, world.decks) = (world, self) }
        turn += 1
        if given != world.replaced.count { given = world.replaced.count; without = Set(world.replaced.map { UInt32(truncatingIfNeeded: $0 >> 16) }) }
        // (where the ground's picture is without them, all of them have to be there)
        let short = GroundPages.distance(frame, sharp: land.picture.sharp) / Double(1 << Self.level) * 1.1, far = max(short, world.quality.isLight ? Self.far.light : Self.far.all)
        choose(frame, index, short: short, far: far)
        var moving = false
        let step = min(frame.step, 0.05) / Self.fade
        for n in near {
            let s = standing[n.name] ?? { let s = Standing(LocalFrame(Self.middle(n.name.key))); standing[n.name] = s; return s }()
            (s.away, s.used) = (n.away, turn)
            if making < 1, !s.isMaking { make(n.name, s, land.store, frame, world) }
        }
        for (name, s) in standing {
            let goal = s.used == turn && s.slice != nil ? 1.0 : 0.0
            if s.shown != goal { s.shown = goal > s.shown ? min(1, s.shown + step) : max(0, s.shown - step); moving = true }
            if s.used != turn, s.shown == 0 {
                if let slice = s.slice { world.gpu.arena.give(slice, after: world.gpu.ring.frame) }
                s.isGone = true
                standing[name] = nil
                continue
            }
            guard s.shown > 0, s.count > 0 else { continue }
            let at = SIMD2(s.frame.x - frame.anchor.x, frame.anchor.y - s.frame.y) / frame.anchor.metre, k = s.frame.metre / frame.anchor.metre
            guard frame.sees(low: SIMD3(at.x + s.low.x * k, at.y + s.low.y * k, frame.up(s.low.z)), high: SIMD3(at.x + s.high.x * k, at.y + s.high.y * k, frame.up(s.high.z))) else { continue }
            draws.append(Draw(it: s, shown: Float(s.shown)))
            world.triangles += s.count / 3
            world.calls += 1
        }
        return moving
    }

    private static func middle(_ k: TileKey) -> CLLocationCoordinate2D {
        let r = GroundPages.rect(k)
        return CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - (r.north + r.south)))) * 180 / .pi, longitude: (r.west + r.east) * 180 - 180)
    }

    /// The squares there should be, the nearest first.
    private func choose(_ frame: WorldFrame, _ index: BridgeIndex, short: Double, far: Double) {
        near.removeAll(keepingCapacity: true)
        let n = Double(1 << BridgeIndex.level), a = frame.anchor, side = 1 / n / a.metre
        let x = (a.x + frame.eye.x * a.metre) * n, y = (a.y - frame.eye.y * a.metre) * n, reach = far / side
        guard reach < 12 else { return }
        // (the land in the middle of the map is as high as the plane: good enough to say how far away a square is)
        let down = max(0, frame.eye.z - 300)
        for j in Int(floor(y - reach))...Int(floor(y + reach)) { for i in Int(floor(x - reach))...Int(floor(x + reach)) {
            let k = TileKey(BridgeIndex.level, i, j)
            guard index.cells[k] != nil else { continue }
            let dx = max(0, max(Double(i) - x, x - Double(i + 1))) * side, dy = max(0, max(Double(j) - y, y - Double(j + 1))) * side
            let away = (dx * dx + dy * dy + down * down).squareRoot(), low = SIMD3((Double(i) / n - a.x) / a.metre, (a.y - Double(j + 1) / n) / a.metre, frame.up(150)), high = SIMD3((Double(i + 1) / n - a.x) / a.metre, (a.y - Double(j) / n) / a.metre, frame.up(3000))
            guard away < far else { continue }
            // (what is behind the camera stays, but is not made for it)
            let isSeen = frame.sees(low: low, high: high)
            for isLong in [true, false] where away < (isLong ? far : short) {
                let name = Name(key: k, isLong: isLong)
                if isSeen || standing[name] != nil { near.append((name, away)) }
            }
        } }
        near.sort { $0.away < $1.away }
    }

    /// Makes a square's bridges on the land that is there, away from the main thread, and again when there is finer land under them.
    private func make(_ name: Name, _ s: Standing, _ store: LandStore, _ frame: WorldFrame, _ world: WorldContext) {
        guard let index, s.version != store.version || s.without != given, frame.time - s.made > (s.slice == nil ? 0 : 1) else { return }
        let rect = GroundPages.rect(name.key), wide = rect.width * 0.3
        let sheets = store.sheets(in: MercatorRect(west: rect.west - wide, north: rect.north - wide, east: rect.east + wide, south: rect.south + wide)), keys = sheets.map(\.key), version = store.version
        guard !sheets.isEmpty else { return }
        if keys == s.land, s.without == given { s.version = version; return }
        (s.isMaking, making) = (true, making + 1)
        let without = without, count = given, gpu = world.gpu, feed = world.feed
        Task {
            let mesh = await Self.mesh(index, name.key, isLong: name.isLong, without, sheets)
            (s.isMaking, making) = (false, making - 1)
            (s.version, s.land, s.without, s.made) = (version, keys, count, ProcessInfo.processInfo.systemUptime)
            if !s.isGone { write(mesh, s, gpu) }
            feed.arrived()
        }
    }
    @concurrent private nonisolated static func mesh(_ index: BridgeIndex, _ key: TileKey, isLong: Bool, _ without: Set<UInt32>, _ sheets: [LandSheet]) async -> BridgeMesh {
        BridgeMesh(index, key, isLong: isLong, without: without, land: BridgeLand(sheets).height)
    }

    private func write(_ m: BridgeMesh, _ s: Standing, _ gpu: WorldGPU) {
        let vertices = m.vertices.count * MemoryLayout<BridgeMesh.Vertex>.stride
        guard let slice = gpu.arena.take(max(16, vertices + m.indices.count * 4)) else { return }
        m.vertices.withUnsafeBytes { if let from = $0.baseAddress { slice.contents.copyMemory(from: from, byteCount: $0.count) } }
        m.indices.withUnsafeBytes { if let from = $0.baseAddress { (slice.contents + vertices).copyMemory(from: from, byteCount: $0.count) } }
        if let old = s.slice { gpu.arena.give(old, after: gpu.ring.frame) }
        (s.slice, s.vertices, s.count, s.base, s.step, s.low, s.high) = (slice, vertices, m.indices.count, m.base, m.step, m.low, m.high)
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
            e.drawIndexedPrimitives(type: .triangle, indexCount: d.it.count, indexType: .uint32, indexBuffer: slice.buffer, indexBufferOffset: slice.offset + d.it.vertices)
            world.draws += 1
        }
    }

    // MARK: How high one is on them

    func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>, on way: WorldWay) -> (height: Double, before: Float)? {
        guard let index else { return nil }
        guard let s = index.on(way == .rail ? .rails : way == .road ? .roads : .paths, at: p, toward: toward) else { return nil }
        return (s.height + index.gap(s) { self.world?.height(at: $0) }, 0.7)
    }

    /// Squares: how many are there, and their triangles and bytes.
    var numbers: (squares: Int, triangles: Int, bytes: Int, making: Int) {
        (standing.count, draws.reduce(0) { $0 + $1.it.count / 3 }, standing.values.reduce(0) { $0 + ($1.slice?.bytes ?? 0) }, making)
    }
}
