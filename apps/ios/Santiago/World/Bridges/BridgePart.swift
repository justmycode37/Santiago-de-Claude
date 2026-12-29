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
        var slice: WorldArena.Slice?, vertices = 0, runs: [[Range<Int>]] = [], swaps: [BridgeMesh.Swap] = [],
            base = 0.0,
            step = 0.0, low = SIMD3<Double>.zero, high = SIMD3<Double>.zero
        var upkeep = BridgeUpkeep()
        /// How much of it is there, 0…1.
        var shown = 0.0
        var isGone = false, isMaking = false, away = 0.0, used = 0
        init(_ f: LocalFrame) {
            frame = f
        }
        /// Which of its `runs` are drawn: of a bridge a landmark stands for only its road's way over into the land.
        private(set) var drawn: [[Range<Int>]] = []
        func choose(without: Set<UInt32>) {
            drawn = BridgeMesh.shown(runs, swaps, without: without)
        }
    }
    private struct Draw {
        var it: Standing, shown: Float, isNear: Bool, isVeiled: Bool, isLaid: Bool, isCut: Bool
        /// Calls `body` with what is drawn of it in a pass, as places in its indices: once, and once more for each bridge a landmark may stand for.
        func parts(_ pass: WorldPass, _ body: (Range<Int>) -> Void) {
            for run in it.drawn {
                func part(_ l: BridgeMesh.Layer) -> Range<Int> {
                    run[l.rawValue]
                }
                let r = switch pass {
                // (parapets come right after what is always there: one call for both)
                case .solid, .fading: isNear ? part(.solid).lowerBound ..< part(.near).upperBound : part(.solid)
                case .decal: isLaid ? part(.laid) : 0 ..< 0
                case .glass: isVeiled ? part(.veil) : 0 ..< 0
                case .moving: 0 ..< 0
                }
                if !r.isEmpty { body(r) }
            }
        }
    }

    private let file: @Sendable () -> BridgeFile?, stands: @Sendable () -> Set<UInt64>,
                openings: @Sendable () -> BridgeMouths
    private var mouths = BridgeMouths("")
    private(set) var index: BridgeIndex?
    /// 0: there are none yet; more: which of its indexes this is. (For who keeps what follows from the heights on them.)
    var version: Int { index == nil ? 0 : 1 + unchained }
    /// How many times a landmark nobody told of before has changed how a bridge comes to the land.
    private var unchained = 0
    private var solid: (any MTLRenderPipelineState)?, fading: (any MTLRenderPipelineState)?,
                laid: (any MTLRenderPipelineState)?, veil: (any MTLRenderPipelineState)?
    private var standing: [Name: Standing] = [:], draws: [Draw] = [], near: [(name: Name, away: Double)] = []
    private var due: [(name: Name, standing: Standing, away: Double, isLess: Bool)] = [],
                settledCache: [TileKey: Bool] = [:]
    /// What something else may stand for: the landmarks' bridges, and whatever anything ever stood for; by square, the first eight digits of their ids.
    private var known: Set<UInt64> = [], swaps: [TileKey: Set<UInt32>] = [:]
    /// What something does stand for now, as of which of `WorldContext.replacings`.
    private var without: Set<UInt32> = [], replacings = 0
    private var making = 0, turn = 0
    /// Total meshes built across squares (for tests and measuring re-mesh counts).
    private(set) var builds = 0
    /// For tests: optional hook awaited inside the background mesh task before building geometry.
    var beforeMesh: (@Sendable () async -> Void)?
    private static let parallel = 2, maxScans = 16
    private weak var world: WorldContext?

    /// Metres from the eye the long ones are seen to, and those of lighter land.
    static let far = (all: 6000.0, light: 3500.0)
    /// … and parapets, which grow out of the deck on the way, and railings; and how a road goes over into the land's, and the shade under a deck. (A metre is 4 pixels wide 1,000 m away.)
    nonisolated static let near = 1800.0, veil = 1100.0, laid = 1800.0
    /// Metres round a square of which the land has to be there: a slip road runs out as far (`BridgeJoints.runsOut`).
    private static let round = 120.0
    /// The coarsest level of the ground's pages without bridges.
    nonisolated static let level = 17
    /// Seconds one takes to come or go.
    private static let fade = 0.3

    /// For films made frame by frame: arches as round as one sees from near.
    var isFilm = false
    /// - Parameters:
    ///   - stands: what the landmarks stand for (`BuildingMesh.key` of the ids)
    ///   - openings: where a way goes into a covered bridge
    init(
        file: @escaping @Sendable () -> BridgeFile? = { BridgeFile.app() },
        stands: @escaping @Sendable ()
            -> Set<UInt64> = { Set(LandmarkPart.app?.landmarks.flatMap(\.replaces).map(BuildingMesh.key) ?? []) },
        openings: @escaping @Sendable () -> BridgeMouths = { .app }
    ) {
        (self.file, self.stands, self.openings) = (file, stands, openings)
    }

    func build(_ gpu: WorldGPU) async throws {
        async let read = Self.open(file, stands, openings)
        let l = try await gpu.library(GroundShader.source + BridgeShader.source)
        async let solid = gpu.pipeline(l, "bridgeVertex", "bridgeFragment"), fading = gpu.pipeline(
            l,
            "bridgeVertex",
            "bridgeFading"
        )
        async let laid = gpu.pipeline(l, "bridgeVertex", "bridgeLaid", blend: .over), veil = gpu.pipeline(
            l,
            "bridgeVertex",
            "bridgeVeil",
            blend: .over
        )
        (self.solid, self.fading, self.laid, self.veil) = try await (solid, fading, laid, veil)
        if let r = await read { (index, known, swaps, mouths) = r }
    }
    @concurrent private nonisolated static func open(
        _ file: @Sendable () -> BridgeFile?,
        _ stands: @Sendable () -> Set<UInt64>,
        _ openings: @Sendable () -> BridgeMouths
    ) async -> (BridgeIndex, Set<UInt64>, [TileKey: Set<UInt32>], BridgeMouths)? {
        file().map { f in let all = stands(), i = BridgeIndex(f, modelled: all), m = openings(); return (
            i,
            all,
            i.squares(of: all).merging(m.squares(of: all)) { $0.union($1) },
            m
        ) }
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        draws.removeAll(keepingCapacity: true)
        guard let index, let land = world.ground as? LandPart else { return false }
        if self.world == nil { (self.world, world.decks) = (world, self) }
        turn += 1
        if replacings != world.replacings {
            replacings = world.replacings
            // (one nobody told of before is not in its square's mesh yet as one that may go: that is made again, and once is enough)
            let new = world.replaced.subtracting(known)
            if !new.isEmpty {
                known.formUnion(new)
                let others = self.index?.unchain(new) ?? [:]
                if !others.isEmpty { unchained += 1 }
                for (k, ids) in index.squares(of: new).merging(others, uniquingKeysWith: { $0.union($1) }).merging(
                    mouths.squares(of: new),
                    uniquingKeysWith: { $0.union($1) }
                ) { swaps[k, default: []].formUnion(ids) }
            }
            without = Set(world.replaced.map { UInt32(truncatingIfNeeded: $0 >> 16) })
            for s in standing.values where !s.swaps.isEmpty { s.choose(without: without) }
        }
        // (where the ground's picture is without them, all of them have to be there)
        // (a page of that level is drawn where one above it is not sharp enough any more, and reaches some 300 m further)
        let short = GroundPages.distance(frame, sharp: land.picture.sharp) / Double(1 << (Self.level - 1)) + 300,
            far = max(
                short,
                world.quality.isLight ? Self.far.light : Self.far.all
            )
        choose(frame, index, short: short, far: far)
        // (up to two squares at a time; longest-waiting due first so near settled squares never starve farther ones)
        var moving = false
        let step = min(frame.step, 0.05) / Self.fade, wide = Self.round * frame.anchor.metre
        due.removeAll(keepingCapacity: true)
        settledCache.removeAll(keepingCapacity: true)
        for n in near {
            let s = standing[n.name] ??
                { let s = Standing(LocalFrame(Self.middle(n.name.key))); standing[n.name] = s; return s }()
            (s.away, s.used) = (n.away, turn)
            guard !s.isMaking else { continue }
            let may = swaps[n.name.key] ?? [], isWhole = s.upkeep.wantsAll(n.away)
            guard var wait = s.upkeep.wait(land.store.version, may, isWhole: isWhole, now: frame.time) else { continue }
            let rect = index.cells[n.name.key]?.rect
            let padded = rect.map { MercatorRect(
                west: $0.west - wide,
                north: $0.north - wide,
                east: $0.east + wide,
                south: $0.south + wide
            ) }
            if let padded, !s.upkeep.isOther(may, isWhole: isWhole), !land.store.changed(
                since: s.upkeep.version,
                in: padded
            ) {
                s.upkeep.catchUp(to: land.store.version)
                continue
            }
            guard making < Self.parallel else { continue }
            if wait > 0, !s.upkeep.isBackedOff, let padded {
                let isSettled: Bool
                if let cached = settledCache[n.name.key] {
                    isSettled = cached
                } else {
                    isSettled = land.isSettled(in: padded, feed: world.feed)
                    settledCache[n.name.key] = isSettled
                }
                if isSettled {
                    wait = s.upkeep
                        .wait(land.store.version, may, isWhole: isWhole, now: frame.time, isSettled: true) ?? wait
                }
            }
            if wait > 0 { world.soon(wait) } else { due.append((n.name, s, n.away, s.upkeep.isWhole && !isWhole)) }
        }
        if !due.isEmpty {
            // (one that only gets plainer has time)
            due.sort { $0.isLess == $1.isLess ? ($0.standing.upkeep.looked, $0.away) < (
                $1.standing.upkeep.looked,
                $1.away
            ) : $1.isLess }
            var scans = 0
            for item in due {
                guard making < Self.parallel else { break }
                if scans >= Self.maxScans { moving = true; break }
                scans += 1
                _ = make(item.name, item.standing, land.store, frame, world)
            }
        }
        for (name, s) in standing {
            let goal = s.used == turn && s.slice != nil ? 1.0 : 0.0
            if s
                .shown !=
                goal { s.shown = goal > s.shown ? min(1, s.shown + step) : max(0, s.shown - step); moving = true }
            if s.used != turn, s.shown == 0 {
                if let slice = s.slice { world.gpu.arena.give(slice, after: world.gpu.ring.frame) }
                s.isGone = true
                standing[name] = nil
                continue
            }
            guard s.shown > 0, !s.drawn.isEmpty else { continue }
            let at = SIMD2(s.frame.x - frame.anchor.x, frame.anchor.y - s.frame.y) / frame.anchor.metre,
                k = s.frame.metre / frame.anchor.metre
            let low = SIMD3(at.x + s.low.x * k, at.y + s.low.y * k, frame.up(s.low.z)), high = SIMD3(
                at.x + s.high.x * k,
                at.y + s.high.y * k,
                frame.up(s.high.z)
            )
            guard frame.sees(low: low, high: high) else { continue }
            // (one that goes lies where it lay last)
            let d = Draw(
                it: s,
                shown: Float(s.shown),
                isNear: s.away < Self.near,
                isVeiled: s.away < Self.veil,
                isLaid: s.away < Self.laid,
                isCut: world.isCut(low, high)
            )
            draws.append(d)
            for pass in [WorldPass.solid, .decal, .glass] { d.parts(pass) { (world.triangles, world.calls) = (
                world.triangles + $0.count / 3,
                world.calls + 1
            ) } }
        }
        return moving
    }

    private static func middle(_ k: TileKey) -> CLLocationCoordinate2D {
        let r = GroundPages.rect(k)
        return CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - (r.north + r.south)))) * 180 / .pi,
            longitude: (r.west + r.east) * 180 - 180
        )
    }

    /// Metres from the eye to a box: beside it, and over or under it.
    nonisolated static func away(_ dx: Double, _ dy: Double, _ eye: Double, _ low: Double,
                                 _ high: Double) -> Double
    {
        let dz = max(
            0,
            eye - high,
            low - eye
        ); return (dx * dx + dy * dy + dz * dz).squareRoot()
    }

    /// The squares there should be, the nearest first.
    private func choose(_ frame: WorldFrame, _ index: BridgeIndex, short: Double, far: Double) {
        near.removeAll(keepingCapacity: true)
        let n = Double(1 << BridgeIndex.level), a = frame.anchor, side = 1 / n / a.metre
        let x = (a.x + frame.eye.x * a.metre) * n, y = (a.y - frame.eye.y * a.metre) * n, reach = far / side
        guard reach < 12 else { return }
        let down = max(0, frame.eye.z - 300)
        // (a long one reaches out of its square)
        for j in Int(floor(y - reach)) - 1 ... Int(floor(y + reach)) +
            1
        { for i in Int(floor(x - reach)) - 1 ... Int(floor(x + reach)) + 1 {
            let k = TileKey(BridgeIndex.level, i, j)
            guard let c = index.cells[k] else { continue }
            let r = c.rect, dx = max(0, max(r.west * n - x, x - r.east * n)) * side, dy = max(
                0,
                max(r.north * n - y, y - r.south * n)
            ) * side
            // (its decks may well be high over the middle of the map, or over the eye)
            let away = Self.away(dx, dy, frame.eye.z, frame.up(c.low), frame.up(c.high))
            // (where the ground's picture is without them they are there: that takes all land to be as high as the middle of the map is, or a little higher)
            let there = min(away, (dx * dx + dy * dy + down * down).squareRoot())
            let low = SIMD3((r.west - a.x) / a.metre, (a.y - r.south) / a.metre, frame.up(c.low - 200)), high = SIMD3(
                (r.east - a.x) / a.metre,
                (a.y - r.north) / a.metre,
                frame.up(c.high + 10)
            )
            guard there < far else { continue }
            // (what is behind the camera stays, but is not made for it)
            let isSeen = frame.sees(low: low, high: high)
            for isLong in [true, false] where there < (isLong ? far : short) {
                let name = Name(key: k, isLong: isLong)
                if isSeen || standing[name] != nil { near.append((name, away)) }
            }
        } }
        near.sort { $0.away < $1.away }
    }

    /// Makes a square's bridges on the land that is there, away from the main thread, unless they stand on just that.
    /// - Returns: whether a background mesh build was started
    private func make(_ name: Name, _ s: Standing, _ store: LandStore, _ frame: WorldFrame,
                      _ world: WorldContext) -> Bool
    {
        guard let index, let rect = index.cells[name.key]?.rect else { return false }
        let wide = Self.round * frame.anchor.metre
        let sheets = store.sheets(in: MercatorRect(
            west: rect.west - wide,
            north: rect.north - wide,
            east: rect.east + wide,
            south: rect.south + wide
        )), keys = sheets.map(\.key), version = store.version
        let swaps = swaps[name.key] ?? [], isWhole = s.upkeep.wantsAll(s.away), gpu = world.gpu, feed = world.feed
        guard s.upkeep.look(version, keys, swaps, isWhole: isWhole, now: frame.time) else { return false }
        s.isMaking = true
        making += 1
        builds += 1
        // (with the long ones: the others may be gone from 1,000 m on, `short`, and the openings are seen as far as the parapets)
        let hook = beforeMesh, mouths = name.isLong ? mouths[name.key] : []
        Task {
            if let hook { await hook() }
            let mesh = await Self.mesh(
                index,
                name.key,
                isLong: name.isLong,
                swaps,
                isWhole: isWhole,
                mouths,
                sheets,
                arcs: isFilm ? 48 : nil
            )
            s.isMaking = false
            making -= 1
            if s.isGone {} else if write(mesh, s, gpu) { s.upkeep.made(version, keys, swaps, isWhole: isWhole) }
            else { s.upkeep.failed(now: ProcessInfo.processInfo.systemUptime) }
            feed.arrived()
        }
        return true
    }
    @concurrent private nonisolated static func mesh(
        _ index: BridgeIndex,
        _ key: TileKey,
        isLong: Bool,
        _ swaps: Set<UInt32>,
        isWhole: Bool,
        _ mouths: [BridgeMouths.Mouth],
        _ sheets: [LandSheet],
        arcs: Int?
    ) async -> BridgeMesh {
        let land = BridgeLand(sheets)
        return BridgeMesh(
            index,
            key,
            isLong: isLong,
            swaps: swaps,
            ends: LandmarkPart.ends,
            isWhole: isWhole,
            arcs: arcs,
            tunnels: TunnelIndex.app,
            rough: land.off,
            mouths: mouths,
            land: land.reader()
        )
    }

    /// - Returns: false when there is no room: then what was there stays
    private func write(_ m: BridgeMesh, _ s: Standing, _ gpu: WorldGPU) -> Bool {
        let vertices = m.vertices.count * MemoryLayout<BridgeMesh.Vertex>.stride
        guard let slice = gpu.arena.take(max(16, vertices + m.indices.count * 4)) else { return false }
        m.vertices.withUnsafeBytes { if let from = $0.baseAddress { slice.contents.copyMemory(
            from: from,
            byteCount: $0.count
        ) } }
        m.indices.withUnsafeBytes { if let from = $0.baseAddress { (slice.contents + vertices).copyMemory(
            from: from,
            byteCount: $0.count
        ) } }
        if let old = s.slice { gpu.arena.give(old, after: gpu.ring.frame) }
        (s.slice, s.vertices, s.runs, s.swaps, s.base, s.step, s.low, s.high) = (
            slice,
            vertices,
            m.isEmpty ? [] : m.runs,
            m.swaps,
            m.base,
            m.step,
            m.low,
            m.high
        )
        s.choose(without: without)
        return true
    }

    /// Squares that were not drawn last, or all of them when nobody sees the world; they are made again when they come into the picture.
    func shrink() {
        guard let world else { return }
        if !world.isSeen { draws.removeAll() }
        let kept = Set(draws.map { ObjectIdentifier($0.it) })
        for (name, s) in standing where !kept.contains(ObjectIdentifier(s)) {
            if let slice = s.slice { world.gpu.arena.give(slice, after: world.gpu.ring.frame) }
            s.isGone = true
            standing[name] = nil
        }
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass != .moving, let solid, let fading, let laid, let veil else { return }
        var isSet = false
        for d in draws where pass == .decal || pass == .glass || (d.shown < 1 || d.isCut) == (pass == .fading) {
            guard let slice = d.it.slice else { continue }
            var isPlaced = false
            d.parts(pass) { part in
                if !isSet {
                    e
                        .setRenderPipelineState(pass == .solid ? solid : pass == .fading ? fading : pass == .decal ?
                            laid :
                            veil); isSet = true
                }
                if !isPlaced {
                    isPlaced = true
                    var place = frame.place(d.it.frame, height: d.it.base), shown = d.shown
                    place.a = Float(d.it.step)
                    e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
                    e.setVertexBuffer(slice.buffer, offset: slice.offset, index: 3)
                    if pass != .solid { e.setFragmentBytes(&shown, length: 4, index: 2) }
                }
                e.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: part.count,
                    indexType: .uint32,
                    indexBuffer: slice.buffer,
                    indexBufferOffset: slice.offset + d.it.vertices + part.lowerBound * 4
                )
            }
        }
    }

    // MARK: How high one is on them

    func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>,
              on way: WorldWay) -> (height: Double, before: Float)?
    {
        guard let index else { return nil }
        guard let s = index.carries(way == .rail ? .rails : way == .road ? .roads : .paths, at: p, toward: toward)
        else { return nil }
        return (index.height(s, at: p) { self.world?.height(at: $0) }, 0.7)
    }

    /// Squares: how many are there, and their triangles and bytes.
    var numbers: (squares: Int, triangles: Int, bytes: Int, making: Int) {
        (
            standing.count,
            draws
                .reduce(0) { n, d in
                    var n = n; for pass in [WorldPass.solid, .decal, .glass] { d.parts(pass) { n += $0.count / 3 }
                    }; return n
                },
            standing.values.reduce(0) { $0 + ($1.slice?.bytes ?? 0) },
            making
        )
    }
}
