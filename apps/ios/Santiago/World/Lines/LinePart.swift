import CoreLocation
import Metal
import QuartzCore
import simd

/// The journey's line and the other lines of the map, on the land (docs/map-3d.md, "Lines"): in full colour where one sees them, faintly
/// where a house or a hill is in front, and straight through the mountain in a tunnel. The web's `apps/web/src/app/xray.ts`.
///
/// Its corners are chosen away from the main thread, their heights looked up a few in each frame; after that a frame costs two draws.
final class LinePart: WorldPart {
    /// A line and how it looks: `MapShape`s, resolved by the map.
    struct Line { var way: WorldLine, look: (Double) -> Look }
    /// At a zoom of the map.
    struct Look { var colour: SIMD4<Float>, width: Double, dash: [Double]?, isRound: Bool
        /// Where the traveller is on it, and how strong it is behind them.
        var passed: LinePassed?, pale = 1.0
        /// The map's ground, which a pale line lets through instead of what lies under it.
        var paper: SIMD3<Float>?
        /// The edge of another line; and the piece of the way it is, with how many times as strong its neighbours are.
        var isEdge = false, piece: LinePiece?
    }
    /// The ground of the map; pictures from the air have none.
    static func paper(dark: Bool,
                      satellite: Bool) -> SIMD3<Float>?
    {
        satellite ? nil : WorldLook.rgb(dark ? 0x141516 : 0xF5F5F5)
    }
    /// Points on the screen over which it turns from pale to its full colour, behind the traveller.
    static let soft = 60.0

    /// The lines, the lowest first.
    var lines: [Line] = [] {
        didSet {
            guard lines.map(\.way) != oldValue.map(\.way) else { return }
            // (what is drawn until the new corners are there goes on looking as it did)
            if drawn?.version == version { drawn!.lines = oldValue }
            version += 1
        }
    }

    private var program: (any MTLRenderPipelineState)?
    private var version = 0

    /// What is drawn.
    private struct Drawn { var slice: WorldArena.Slice, count: Int, middle: LocalFrame, version: Int, lengths: [Double],
                               lines: [Line]
    }
    private var drawn: Drawn?
    /// What the drawn or the coming corners were chosen for.
    private var made: (version: Int, land: Int, ways: Int, eye: SIMD3<Double>, frame: LocalFrame, at: Double)?
    private var isChoosing = false
    /// The ways that rides go, with their tracks and their heights near the eye: each looked for once.
    nonisolated struct Ride: Sendable {
        var way: [CLLocationCoordinate2D], mode: Kante_V1_Mode, it: LineRide?, heights: LineRide.Heights?
        var window: (places: Range<Int>, square: MercatorRect)?
        func isOf(_ l: WorldLine) -> Bool {
            l.ride == mode && l.ways.count == 1 && LinePart.isSame(way, l.way)
        }
    }
    private var rides: [Ride] = [], files: WorldRides.Files?
    private var coming: (
        lines: WorldLines,
        on: [WorldWay],
        found: [(height: Double, before: Float)?],
        middle: LocalFrame,
        version: Int,
        list: [Line]
    )?
    private var draws: (looks: Int, ring: any MTLBuffer)?

    /// Seconds between two choices, and of the main thread for heights in a frame: more as long as there is no line at all, or that of another list.
    private static let often = 0.25, budget = 0.0001, first = 0.0015
    /// When there was no room for the coming corners.
    private var full = -Double.infinity
    /// Seconds until they are tried again: soon, but not on a map at rest that has no room to give.
    private func waits(_ now: Double,
                       _ arena: WorldArena) -> Double
    {
        full + (
            arena.pause > WorldArena.soonest ? arena.pause : Self.often
        ) - now
    }

    /// The drawn corners are those of the lines there are now.
    var isSettled: Bool { !isChoosing && coming == nil && (lines.isEmpty ? drawn == nil : made?.version == version) }

    var isFirst: Bool { !lines.isEmpty }

    func build(_ gpu: WorldGPU) async throws {
        let l = try await gpu.library(LineShader.source)
        program = try await gpu.pipeline(l, "lineVertex", "lineFragment", blend: .over)
    }

    private weak var world: WorldContext?

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        self.world = world
        draws = nil
        guard !lines.isEmpty else {
            if let d = drawn { world.gpu.arena.give(d.slice, after: world.gpu.ring.frame) }
            (drawn, coming, made, rides, files) = (nil, nil, nil, [], nil)
            return false
        }
        // (in this order: what has changed while these corners were on their way is chosen for in the same frame)
        // (what waits for room gives way to other lines)
        if let c = coming, c.version != version, full > -.infinity { (coming, full) = (nil, -.infinity) }
        look(up: world, frame.time)
        choose(frame, world)
        // (the corners point at the lines they were made of: another list, as when a level opens, has other looks, also when it is as long)
        if let d = drawn, case let list = d.version == version ? lines : d.lines, d.lengths.count == list.count,
           let room = world.gpu.ring.room(
               d.lengths.count,
               of: LineLook.self
           )
        {
            let metre = 1 / MapCamera.pointsPerMetre(frame.middle.latitude, frame.zoom),
                pixels = Float(frame.scale * world.quality.resolution)
            for (i, l) in list.enumerated() { room.values[i] = LineLook(
                l.look(frame.zoom),
                scale: pixels,
                metre: metre,
                length: d.lengths[i]
            ) }
            draws = (room.offset, world.gpu.ring.buffer)
            world.triangles += 4 * (d.count - 1)
            world.calls += 2
        }
        let left = waits(frame.time, world.gpu.arena)
        if coming != nil, left > 0 { world.soon(left); return isChoosing }
        return isChoosing || coming != nil
    }

    private func choose(_ frame: WorldFrame, _ world: WorldContext) {
        // (bridges and tunnels may come after the land, and a station's rails whenever it is near enough)
        let land = world.ground?.version ?? 0,
            over = 4096 * world.ridesVersion
            .z + 4 * (world.rails?.railsVersion ?? -1) + (world.decks == nil ? 0 : 1) + (world.tunnels == nil ? 0 : 2),
            away = simd_length(frame.eye - frame.metres(
                frame.middle,
                height: frame.shift
            ))
        guard !isChoosing, coming == nil else { return }
        if let m = made, m.version == version, m.land == land, m.ways == over {
            // (the eye in the measure of then: the anchor may be another)
            let p = m.frame.metres(frame.anchor.place(SIMD2(frame.eye.x, frame.eye.y)))
            guard simd_length(SIMD3(p.x, p.y, frame.eye.z) - m.eye) > away * 0.1 else { return }
        }
        // (a map that stands still has no other frame for it)
        if let m = made, m.version == version,
           frame.time - m.at <= Self.often { world.soon(Self.often - (frame.time - m.at)); return }
        let eye = frame.anchor.place(SIMD2(frame.eye.x, frame.eye.y)), middle = LocalFrame(eye), list = lines,
            ways = list.map(\.way), version = version
        made = (version, land, over, SIMD3(0, 0, frame.eye.z), middle, frame.time)
        isChoosing = true
        Task { [weak self, up = frame.eye.z, weak world] in
            var rides: [Ride] = [], land: (@Sendable () -> RideGround)?, near: [(
                what: RideUnder,
                make: @Sendable () -> RideGround
            )?] = []
            if ways.contains(where: { $0.ride != nil }) {
                var files = self?.files
                if files == nil { files = await WorldRides.Files(
                    tracks: RailTracks.load(),
                    tunnels: RailTunnels.load(),
                    deep: nil
                ) }
                rides = await Self.rides(ways, self?.rides ?? [], files!, eye, up)
                if let world, let first = rides.first(where: { $0.it != nil })?.it {
                    near = rides.map { r in r.window.flatMap { world.under($0.square) } }
                    land = world.under(rides.reduce(first.square) { a, r in r.it.map { a.with($0.square) } ?? a })?.make
                }
                self?.files = files
            }
            let (l, made) = await Self.corners(ways, eye, up, rides, near, land)
            guard let self else { return }
            self.rides = made
            isChoosing = false
            coming = (l, ways.map(\.on), [], middle, version, list)
            coming?.found.reserveCapacity(l.corners.count)
            world?.feed.arrived()
        }
    }

    /// The rides among the lines, each once: those of before, and those that are new.
    @concurrent private nonisolated static func rides(
        _ lines: [WorldLine],
        _ known: [Ride],
        _ files: WorldRides.Files,
        _ eye: CLLocationCoordinate2D,
        _ up: Double
    ) async -> [Ride] {
        var out: [Ride] = []
        for l in lines {
            guard let mode = l.ride, l.ways.count == 1, !out.contains(where: { $0.isOf(l) }) else { continue }
            var r = known.first { $0.isOf(l) } ?? Ride(
                way: l.way,
                mode: mode,
                it: LineRide(l.way, mode, files),
                heights: nil
            )
            r.window = r.it?.window(eye, up: up)
            out.append(r)
        }
        return out
    }
    nonisolated static func isSame(_ p: [CLLocationCoordinate2D], _ q: [CLLocationCoordinate2D]) -> Bool {
        // (as a rule it is the very same array)
        p.count == q
            .count &&
            (p.withUnsafeBufferPointer { a in q.withUnsafeBufferPointer { $0.baseAddress == a.baseAddress } } || zip(
                p,
                q
            ).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude })
    }

    /// How high the line of a ride is there, metres above the sea; nil: no such one is drawn, or it lies on the land.
    /// - Parameters:
    ///   - metres: how far along its way
    ///   - land: what the land says there
    func height(along way: [CLLocationCoordinate2D], _ mode: Kante_V1_Mode, metres: Double, land: Double?) -> Double? {
        Self.height(rides, along: way, mode, metres: metres, land: land)
    }
    nonisolated static func height(
        _ rides: [Ride],
        along way: [CLLocationCoordinate2D],
        _ mode: Kante_V1_Mode,
        metres: Double,
        land: Double?
    ) -> Double? {
        rides.first { $0.mode == mode && isSame($0.way, way) }.flatMap { r in r.heights.flatMap { r.it?.at(
            metres,
            $0,
            land: land
        )?.sea } }
    }

    /// - Parameters:
    ///   - near: what is drawn where each of the rides is near the eye
    ///   - land: what is drawn wherever one of them goes
    @concurrent private nonisolated static func corners(_ l: [WorldLine], _ eye: CLLocationCoordinate2D, _ up: Double,
                                                        _ rides: [Ride], _ near: [(
                                                            what: RideUnder,
                                                            make: @Sendable () -> RideGround
                                                        )?],
                                                        _ land: (@Sendable () -> RideGround)?) async
        -> (WorldLines, [Ride])
    {
        var out = WorldLines(l, eye: eye, up: up), rides = rides
        guard let land = land?().land else { return (out, rides) }
        for (n, r) in rides.enumerated() {
            guard let it = r.it else { continue }
            let window = r.window?.places ?? 0 ..< 0, under = near[n]
            // (on the same as before it is as high as before)
            if r.heights == nil || r.heights?.window != window || r.heights?.under != under?
                .what
            { rides[n].heights = it.heights(
                under?.make(),
                under?.what,
                in: window
            ) }
            guard let h = rides[n].heights else { continue }
            for (i, line) in l.enumerated() where r.isOf(line) { out.ride(
                i,
                it,
                h,
                cum: line.plain.isEmpty ? nil : it.metres(of: line.ways[0]),
                land: land
            ) }
        }
        return (out, rides)
    }

    /// The heights of the coming corners; with the last of them they are drawn.
    private func look(up world: WorldContext, _ now: Double) {
        guard var c = coming, waits(now, world.gpu.arena) <= 0 else { return }
        coming = nil
        let all = c.lines.corners,
            until = CACurrentMediaTime() + (drawn?.version == c.version ? Self.budget : Self.first)
        while c.found.count < all.count {
            for i in c.found.count ..< min(all.count, c.found.count + 16) {
                let k = all[i], p = WorldLines.place(k.at)
                if let h = k.height { c.found.append((h, k.before ?? 0.2)); continue }
                // (where not even the land of a ride is known nothing is)
                if k.before != nil { c.found.append(nil); continue }
                // (a bridge over a tunnel is not the tunnel's)
                c.found
                    .append(k.tunnel == nil ? world.way(at: p, toward: c.lines.toward(i), on: c.on[k.line]) : world
                        .height(at: p).map { (
                            $0,
                            world.before(at: p)
                        ) })
            }
            if c.found.count < all.count, CACurrentMediaTime() > until { coming = c; return }
        }
        let gpu = world.gpu, before = drawn
        if all.isEmpty { drawn = nil } else {
            // (the line there is stays until there is room for the next)
            guard let slice = gpu.arena.take(all.count * MemoryLayout<LineShader.Corner>.stride)
            else { (coming, full) = (
                c,
                now
            ); return }
            full = -.infinity
            let to = slice.contents.bindMemory(to: LineShader.Corner.self, capacity: all.count),
                z = c.lines.heights(c.found.map { $0?.height }) { world.way(
                    at: $0,
                    toward: $1,
                    on: c.on[$2]
                )?.height }, m = c.middle
            var isGap = true
            for (i, k) in all.enumerated() {
                // (where the land is not known the line has a gap)
                let starts = k.starts || isGap || z[i] == nil
                isGap = z[i] == nil
                to[i] = LineShader.Corner(
                    x: Float((k.at.x - m.x) / m.metre),
                    y: Float((m.y - k.at.y) / m.metre),
                    z: Float(z[i] ?? 0),
                    along: Float(k.along),
                    before: c.found[i]?.before ?? 1,
                    deep: k.deep,
                    look: UInt32(k.line) | (starts ? LineShader.Corner.starts : 0)
                )
            }
            drawn = Drawn(
                slice: slice,
                count: all.count,
                middle: m,
                version: c.version,
                lengths: c.lines.lengths,
                lines: c.list
            )
        }
        if let before { gpu.arena.give(before.slice, after: gpu.ring.frame) }
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        // (what is hidden is drawn with the solid things, after houses and trees and before the vehicles: on a train there is no line)
        guard pass == .solid || pass == .decal, let program, let d = drawn, let looks = draws,
              d.count > 1 else { return }
        // (the walls of an open level come with what lies on the solid things, and would paint over it: there it is drawn after them)
        let isLate = world.cut != nil
        if pass == .solid ? !isLate :
            isLate
        {
            draw(e, frame, world, program, d, looks, isHidden: true); e
                .setDepthStencilState(isLate ? world.gpu.tested : world.gpu.nearest)
        }
        if pass == .decal { draw(e, frame, world, program, d, looks, isHidden: false) }
    }

    private func draw(
        _ e: any MTLRenderCommandEncoder,
        _ frame: WorldFrame,
        _ world: WorldContext,
        _ program: any MTLRenderPipelineState,
        _ d: Drawn,
        _ looks: (looks: Int, ring: any MTLBuffer),
        isHidden: Bool
    ) {
        var place = frame.place(d.middle), count = UInt32(d.count),
            shares = !isHidden ? .zero : world.look.strong ? LineShader.strong : SIMD2(
                LineShader.hidden,
                LineShader.under
            )
        place.a = Float(simd_length(frame.eye - frame.metres(frame.middle, height: frame.shift)))
        e.setRenderPipelineState(program)
        if isHidden { e.setDepthStencilState(world.gpu.behind) }
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(d.slice.buffer, offset: d.slice.offset, index: 3)
        e.setVertexBuffer(looks.ring, offset: looks.looks, index: 4)
        e.setVertexBytes(&count, length: 4, index: 5)
        e.setFragmentBuffer(looks.ring, offset: looks.looks, index: 2)
        e.setFragmentBytes(&shares, length: MemoryLayout<SIMD2<Float>>.stride, index: 3)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: d.count - 1)
    }

    /// What is seen stays: it is small, but it would hold a whole block of the memory for a map that lies flat.
    func shrink() {
        guard let world, !world.isSeen else { return }
        if let d = drawn { world.gpu.arena.give(d.slice, after: world.gpu.ring.frame) }
        (drawn, coming, made, draws, rides, files) = (nil, nil, nil, nil, [], nil)
    }
}

extension LineLook {
    /// - Parameters:
    ///   - scale: pixels of a point
    ///   - metre: metres of a point on the ground, in the middle of the map
    ///   - length: metres of the line
    init(_ k: LinePart.Look, scale: Float, metre: Double, length: Double) {
        let w = k.width * metre
        self.init(colour: k.colour, width: Float(k.width) * scale, round: k.isRound ? 1 : 0)
        if let d = k.dash, d.count > 1 { (dash, period) = (Float(d[0] * w), Float((d[0] + d[1]) * w)) }
        // (dots have gaps, and stay as they are)
        if let p = k.paper, k.dash == nil { paper = SIMD4(p, 1) }
        if let p = k.passed { (passed, soft, pale) = (
            Float(p.share * length + p.over),
            Float(max(1, LinePart.soft * metre)),
            Float(k.pale)
        ) }
        isEdge = k.isEdge ? 1 : 0
        if let p = k.piece { ends = SIMD4(
            Float(p.span.lowerBound * length),
            Float(p.span.upperBound * length),
            Float(p.before),
            Float(p.after)
        ) }
    }
}
