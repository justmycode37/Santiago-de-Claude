import CoreLocation
import Metal
import simd

/// The mouths of tunnels (`TunnelMesh`). The land opens before them and behind them (`TunnelCuts`): that is in the land's own tiles, so nothing here waits for it but to come into the picture.
/// What the land leaves out at a mouth it leaves out only once the front is there (`isOpen`): so this part may be built after the first picture (`isFirst`), late, or not at all.
final class TunnelPart: WorldPart {
    /// Something that comes and goes softly.
    private struct Fade {
        /// How much of it is there, 0…1.
        var shown = 0.0
        /// Since when its land has been there, by the frames' clock.
        private var known: Double?
        /// One frame on.
        /// - Returns: whether it moves
        mutating func go(_ isWanted: Bool, _ time: Double, _ step: Double) -> Bool {
            known = isWanted ? known ?? time : nil
            // (new land takes a moment to come to its shape: a front does not stand in the air or in the slope meanwhile)
            let isEarly = shown == 0 && known.map { time - $0 < LandTree.fade } ?? false,
                goal = isWanted && !isEarly ? 1.0 : 0.0
            guard shown != goal else { return isEarly }
            shown = goal > shown ? min(1, shown + step) : max(0, shown - step)
            return true
        }
    }
    private final class Standing {
        let frame: LocalFrame
        /// Made, and without room so far.
        var waiting: TunnelMesh?
        var slice: WorldArena.Slice?, vertices = 0, count = 0, plain = 0, few = 0, base = 0.0, step = 0.0,
            low = SIMD3<Double>.zero, high = SIMD3<Double>.zero
        /// The tunnels' fronts; and the galleries and underpasses, for which the land opens later.
        var fronts = Fade(), others = Fade()
        /// What of it the land is ready for, and of which land and from where that was asked.
        var land = (fronts: Ready.nowhere, others: Ready.nowhere), asked: (version: Int, eye: SIMD2<Int32>)?
        /// What of it is all there and drawn: the land is open for that.
        var open = (tunnels: false, galleries: false, underpasses: false)
        /// Its underpasses are drawn, too (`TunnelPart.near`).
        var isNear = false
        var isGone = false, isMaking = false, isEmpty = false, used = 0
        init(_ f: LocalFrame) {
            frame = f
        }
    }
    private struct Draw { var it: Standing, shown: Float, first: Int, count: Int, isCut: Bool }

    private let open: @Sendable () -> TunnelIndex?
    private(set) var index: TunnelIndex?
    private var solid: (any MTLRenderPipelineState)?, fading: (any MTLRenderPipelineState)?
    private var standing: [TileKey: Standing] = [:], draws: [Draw] = [], near: [(key: TileKey, away: Double)] = []
    /// Squares that are not in the picture, but leave something out of a tile that is: they are made, too, or that tile would never open.
    private var wished: [TileKey] = []
    /// Whose openings the land's tiles have (`TunnelIndex.openings`), as they were asked for.
    private var openings: [TileKey: [TunnelIndex.Opening]] = [:]
    private var making = 0, turn = 0
    /// When there was no room for a square.
    private var full = -Double.infinity
    /// How many squares were made so far.
    private(set) var made = 0
    private weak var world: WorldContext?

    /// Metres from the eye they are seen to, and those of lighter land. At 4.5 km a front is two points high.
    static let far = (all: 4500.0, light: 3000.0)
    /// Metres to a square whose underpasses are drawn, too.
    static let near = 2000.0
    /// What share of these a square has to be near to come; it goes at the whole. On a border that is one and the same it would come and go, and the land close and open, with every step to and fro.
    static let come = 0.9
    static func isWithin(_ away: Double, _ reach: Double, was: Bool) -> Bool {
        away < (was ? reach : reach * come)
    }
    /// Metres the land may be off before a square's fronts come, and before its galleries and underpasses do: on coarser land, which is not cut for them (`TunnelIndex.from`, `fineFrom`), they would hang in the air or stand in the slope.
    static let rough = (fronts: 5.0, others: 2.0)
    /// Metres round the eye within which the land has to be as good at each of them, not only at the nearest: a square is 3.3 km wide, and further off its land may still be on its way. (So near it comes to that at every quality, if it is in the picture.)
    static let sure = (fronts: 1000.0, others: 500.0)
    /// Seconds one takes to come or go.
    private static let fade = 0.3
    private static let parallel = 2

    init(_ open: @escaping @Sendable () -> TunnelIndex? = { TunnelIndex.app }) {
        self.open = open
    }

    func build(_ gpu: WorldGPU) async throws {
        async let read = Self.read(open)
        let l = try await gpu.library(GroundShader.source + BridgeShader.source + TunnelShader.source)
        async let solid = gpu.pipeline(l, "tunnelVertex", "tunnelFragment"), fading = gpu.pipeline(
            l,
            "tunnelVertex",
            "tunnelFading"
        )
        (self.solid, self.fading) = try await (solid, fading)
        index = await read
    }
    @concurrent private nonisolated static func read(_ open: @Sendable () -> TunnelIndex?) async
        -> TunnelIndex?
    {
        open()
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        draws.removeAll(keepingCapacity: true)
        guard let index else { return false }
        if self.world == nil { (self.world, world.tunnels) = (world, self) }
        turn += 1
        choose(frame, index, far: world.quality.isLight ? Self.far.light : Self.far.all)
        // (without room nothing is made: it is asked for again after a while, and what was made is kept until then)
        let gpu = world.gpu
        for n in near {
            let s = standing[n.key] ??
                { let s = Standing(LocalFrame(Self.middle(n.key))); standing[n.key] = s; return s }()
            s.used = turn
            guard s.slice == nil, !s.isMaking, !s.isEmpty else { continue }
            let left = full + gpu.arena.pause - frame.time
            if left > 0 { world.soon(left); continue }
            if let mesh = s.waiting { write(mesh, s, world, frame.time) } else if making < Self.parallel { make(
                n.key,
                s,
                index,
                world
            ) }
        }
        var moving = false
        let step = min(frame.step, 0.05) / Self.fade
        // (the eye on Mercator's square, and by squares of some 100 m of that)
        let from = SIMD2(
            frame.anchor.x + frame.eye.x * frame.anchor.metre,
            frame.anchor.y - frame.eye.y * frame.anchor.metre
        ), eye = SIMD2<Int32>((from * Double(1 << 18)).rounded(.down))
        for (key, s) in standing {
            let isThere = s.used == turn && s.slice != nil
            // (asked again once there is other land, or the eye is some hundred metres on; and as long as it is not ready, since others come into the picture as one turns)
            if isThere, let ground = world.ground, let c = index.cells[key],
               s.asked?.version != ground.version || s.asked?.eye != eye || s.land.fronts != .everywhere && !c.plain
                   .isEmpty || s.land.others != .everywhere && !c.others.isEmpty
            {
                let now = Self.ready(c, from, sees: { spot, room in
                    let p = SIMD3(
                        (spot.at.x - frame.anchor.x) / frame.anchor.metre,
                        (frame.anchor.y - spot.at.y) / frame.anchor.metre,
                        frame.up(spot.sea)
                    )
                    return frame.sees(low: p - room, high: p + room)
                }) { ground.off(at: $0) }
                (s.land, s.asked) = ((now.fronts ?? s.land.fronts, now.others ?? s.land.others), (ground.version, eye))
            }
            // (a front that is there stays; a gallery is a part of coarser land, and goes when that is all there is)
            if s.fronts
                .go(isThere && (s.fronts.shown > 0 || s.land.fronts == .everywhere), frame.time, step) { moving = true }
            if s.others.go(
                isThere && (s.land.others == .everywhere || s.others.shown > 0 && s.land.others == .partly),
                frame.time,
                step
            ) { moving = true }
            if s.used != turn, s.fronts.shown == 0, s.others.shown == 0 {
                give(s, world)
                standing[key] = nil
                continue
            }
            let at = SIMD2(s.frame.x - frame.anchor.x, frame.anchor.y - s.frame.y) / frame.anchor.metre,
                k = s.frame.metre / frame.anchor.metre
            let low = SIMD3(at.x + s.low.x * k, at.y + s.low.y * k, frame.up(s.low.z)), high = SIMD3(
                at.x + s.high.x * k,
                at.y + s.high.y * k,
                frame.up(s.high.z)
            )
            // (the land hears of it in the next frame: what it is still open for is drawn in full in this one)
            let was = s.open
            s.isNear = Self.isNear(low: low, high: high, frame, was: s.isNear)
            let open = (
                tunnels: s.fronts.shown == 1,
                galleries: s.others.shown == 1,
                underpasses: s.others.shown == 1 && s.isNear
            )
            if open != s.open { (s.open, moving) = (open, true) }
            guard s.fronts.shown > 0 || s.others.shown > 0, s.count > 0 else { continue }
            let some = Self.count(s.count, few: s.few, low: low, high: high, frame, wasNear: s.isNear),
                count = some > 0 && was.underpasses ? s.count : some, plain = min(
                    count,
                    s.plain
                )
            let shown = (fronts: was.tunnels ? 1 : s.fronts.shown, others: was.galleries ? 1 : s.others.shown)
            // (in one call once all of it is there)
            let parts = shown.fronts == shown.others ? [(0, count, shown.fronts)] : [
                (0, plain, shown.fronts),
                (plain, count, shown.others)
            ]
            for (first, end, shown) in parts where shown > 0 && end > first {
                draws.append(Draw(
                    it: s,
                    shown: Float(shown),
                    first: first,
                    count: end - first,
                    isCut: world.isCut(low, high)
                ))
                world.triangles += (end - first) / 3
                world.calls += 1
            }
        }
        return moving
    }

    /// How many of a square's indices are drawn, which lies in this box: none, those without underpasses, or all.
    static func count(
        _ all: Int,
        few: Int,
        low: SIMD3<Double>,
        high: SIMD3<Double>,
        _ frame: WorldFrame,
        wasNear: Bool = false
    ) -> Int {
        guard frame.sees(low: low, high: high) else { return 0 }
        return isNear(low: low, high: high, frame, was: wasNear) ? all : few
    }
    private static func isNear(low: SIMD3<Double>, high: SIMD3<Double>, _ frame: WorldFrame,
                               was: Bool) -> Bool
    {
        isWithin(
            simd_length(simd_max(.zero, simd_max(low - frame.eye, frame.eye - high))),
            near,
            was: was
        )
    }

    /// Whether all that a tile of the land is left open for is drawn. Else the tile has to be closed there: through its openings one would see the sky, or the land's back.
    func isOpen(_ tile: TileKey) -> Bool {
        guard let index else { return false }
        let some = openings[tile] ?? {
            if openings.count > 2000 { openings.removeAll(keepingCapacity: true) }
            let some = index.openings(in: tile)
            openings[tile] = some
            return some
        }()
        for o in some {
            guard let s = standing[o.square] else {
                if !wished.contains(o.square) { wished.append(o.square) }
                return false
            }
            if o.tunnels && !s.open.tunnels || o.galleries && !s.open.galleries || o.underpasses && !s.open
                .underpasses { return false }
        }
        return true
    }

    /// How ready the land is for some of a square: not at any of them that count, at some, or at all.
    enum Ready { case nowhere, partly, everywhere }
    /// What of a square the land is ready for: it has to be known finely enough at the fronts in the picture that are near the eye (`sure`), or at the nearest if none is; and so at the galleries and underpasses. nil: there is none in the picture.
    /// (Land that is not in the picture is not loaded any finer: whoever waits for that waits for ever.)
    /// - Parameters:
    ///   - eye: on Mercator's square
    ///   - sees: whether a place is in the picture, or so many metres beside it
    ///   - off: how far the land may be off at a place, metres; nil: there is none yet
    static func ready(
        _ c: TunnelIndex.Cell,
        _ eye: SIMD2<Double>,
        sees: (TunnelIndex.Cell.Spot, Double) -> Bool = { _, _ in true },
        _ off: (CLLocationCoordinate2D) -> Double?
    ) -> (fronts: Ready?, others: Ready?) {
        let metre = cosh(.pi * (1 - 2 * eye.y)) / LocalFrame.equatorM
        func ask(_ some: [TunnelIndex.Cell.Spot], _ sure: Double, _ rough: Double) -> Ready? {
            let far = sure * sure * metre * metre
            var isGood = false, isBad = false, next: (away: Double, at: TunnelIndex.Cell.Spot)?, beside: (
                away: Double,
                at: TunnelIndex.Cell.Spot
            )?
            func look(_ s: TunnelIndex.Cell.Spot) {
                if off(s.place) ?? .infinity < rough { isGood = true } else if sees(
                    s,
                    0
                ) { isBad = true }
            }
            for s in some {
                let away = simd_distance_squared(s.at, eye)
                // (what has its middle just beside the picture may reach into it, and comes, too; but nothing waits for it)
                if away <= far { if sees(s, TunnelIndex.beside) { look(s) }; continue }
                if away < next?.away ?? .infinity, sees(s, 0) { next = (away, s) }
                if away < beside?.away ?? .infinity, sees(s, TunnelIndex.beside) { beside = (away, s) }
            }
            if !isGood, !isBad { for s in [next, beside] { if let s { look(s.at) } } }
            return isBad ? (isGood ? .partly : .nowhere) : isGood ? .everywhere : nil
        }
        return (ask(c.plain, sure.fronts, rough.fronts), ask(c.others, sure.others, rough.others))
    }

    private static func middle(_ k: TileKey) -> CLLocationCoordinate2D {
        let r = GroundPages.rect(k)
        return CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - (r.north + r.south)))) * 180 / .pi,
            longitude: (r.west + r.east) * 180 - 180
        )
    }

    /// The squares there should be, the nearest first.
    private func choose(_ frame: WorldFrame, _ index: TunnelIndex, far: Double) {
        near.removeAll(keepingCapacity: true)
        defer { wished.removeAll(keepingCapacity: true) }
        let n = Double(1 << TunnelIndex.level), a = frame.anchor, side = 1 / n / a.metre
        let x = (a.x + frame.eye.x * a.metre) * n, y = (a.y - frame.eye.y * a.metre) * n, reach = far / side
        guard reach < 6 else { return }
        // (the land in the middle of the map is as high as the plane: good enough to say how far away a square is)
        let down = max(0, frame.eye.z - 300)
        for j in Int(floor(y - reach)) ...
            Int(floor(y + reach))
        { for i in Int(floor(x - reach)) ... Int(floor(x + reach)) {
            let k = TileKey(TunnelIndex.level, i, j)
            guard let c = index.cells[k] else { continue }
            // (what is in it may reach beyond its edges)
            let room = TunnelIndex.beside, dx = max(0, max(Double(i) - x, x - Double(i + 1)) * side - room), dy = max(
                0,
                max(Double(j) - y, y - Double(j + 1)) * side - room
            )
            let away = (dx * dx + dy * dy + down * down).squareRoot()
            guard Self.isWithin(away, far, was: standing[k] != nil) else { continue }
            let west = (Double(i) / n - a.x) / a.metre, north = (a.y - Double(j) / n) / a.metre
            // (what is behind the camera stays, but is not made for it)
            if standing[k] != nil || wished.contains(k) || frame.sees(
                low: SIMD3(west - room, north - side - room, frame.up(c.low)),
                high: SIMD3(west + side + room, north + room, frame.up(c.high))
            ) { near.append((k, away)) }
        } }
        near.sort { $0.away < $1.away }
    }

    private func make(_ key: TileKey, _ s: Standing, _ index: TunnelIndex, _ world: WorldContext) {
        let feed = world.feed
        s.isMaking = true
        making += 1
        Task {
            let mesh = await Self.mesh(index, key)
            s.isMaking = false
            making -= 1
            made += 1
            s.isEmpty = mesh.isEmpty
            // (it is written in the next frame)
            if !s.isGone, !mesh.isEmpty { s.waiting = mesh }
            feed.arrived()
        }
    }
    @concurrent private nonisolated static func mesh(_ index: TunnelIndex,
                                                     _ key: TileKey) async -> TunnelMesh
    {
        TunnelMesh(
            index,
            key
        )
    }

    private func write(_ m: TunnelMesh, _ s: Standing, _ world: WorldContext, _ now: Double) {
        let gpu = world.gpu
        let vertices = m.vertices.count * MemoryLayout<TunnelMesh.Vertex>.stride
        guard let slice = gpu.arena.take(vertices + m.indices.count * 4)
        else { full = now; world.soon(gpu.arena.pause); return }
        (full, s.waiting) = (-.infinity, nil)
        m.vertices.withUnsafeBytes { if let from = $0.baseAddress { slice.contents.copyMemory(
            from: from,
            byteCount: $0.count
        ) } }
        m.indices.withUnsafeBytes { if let from = $0.baseAddress { (slice.contents + vertices).copyMemory(
            from: from,
            byteCount: $0.count
        ) } }
        (s.slice, s.vertices, s.count, s.plain, s.few, s.base, s.step, s.low, s.high) = (
            slice,
            vertices,
            m.indices.count,
            m.plain,
            m.few,
            m.base,
            m.step,
            m.low,
            m.high
        )
    }

    private func give(_ s: Standing, _ world: WorldContext) {
        if let slice = s.slice { world.gpu.arena.give(slice, after: world.gpu.ring.frame) }
        (s.slice, s.waiting, s.isGone) = (nil, nil, true)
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
        for d in draws where (d.shown < 1 || d.isCut) == (pass == .fading) {
            guard let slice = d.it.slice else { continue }
            if !isSet { e.setRenderPipelineState(pass == .solid ? solid : fading); isSet = true }
            var place = frame.place(d.it.frame, height: d.it.base), shown = d.shown
            place.a = Float(d.it.step)
            e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
            e.setVertexBuffer(slice.buffer, offset: slice.offset, index: 3)
            if pass == .fading { e.setFragmentBytes(&shown, length: 4, index: 2) }
            e.drawIndexedPrimitives(
                type: .triangle,
                indexCount: d.count,
                indexType: .uint32,
                indexBuffer: slice.buffer,
                indexBufferOffset: slice.offset + d.it.vertices + d.first * 4
            )
        }
    }

    /// Squares: how many are there, how many are drawn, and their triangles and bytes.
    var numbers: (squares: Int, drawn: Int, triangles: Int, bytes: Int) {
        (
            standing.count,
            Set(draws.map { ObjectIdentifier($0.it) }).count,
            draws.reduce(0) { $0 + $1.count / 3 },
            standing.values.reduce(0) { $0 + ($1.slice?.bytes ?? 0) }
        )
    }
}
