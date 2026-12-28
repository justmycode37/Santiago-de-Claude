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
    struct Look { var colour: SIMD4<Float>, width: Double, dash: [Double]?, isRound: Bool }

    /// The lines, the lowest first.
    var lines: [Line] = [] { didSet { if lines.map(\.way) != oldValue.map(\.way) { version += 1 } } }

    private var program: (any MTLRenderPipelineState)?
    private var version = 0

    /// What is drawn.
    private struct Drawn { var slice: WorldArena.Slice, count: Int, middle: LocalFrame, version: Int, lines: Int }
    private var drawn: Drawn?
    /// What the drawn or the coming corners were chosen for.
    private var made: (version: Int, land: Int, ways: Int, eye: SIMD3<Double>, frame: LocalFrame, at: Double)?
    private var isChoosing = false
    private var coming: (
        lines: WorldLines,
        on: [WorldWay],
        found: [(height: Double, before: Float)?],
        middle: LocalFrame,
        version: Int
    )?
    private var draws: (looks: Int, ring: any MTLBuffer)?

    /// Seconds between two choices, and of the main thread for heights in a frame: more as long as there is no line at all.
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
            (drawn, coming, made) = (nil, nil, nil)
            return false
        }
        // (in this order: what has changed while these corners were on their way is chosen for in the same frame)
        // (what waits for room gives way to other lines)
        if let c = coming, c.version != version, full > -.infinity { (coming, full) = (nil, -.infinity) }
        look(up: world, frame.time)
        choose(frame, world)
        // (another list of lines has other looks: the corners drawn still point at the old ones for a frame or two)
        if let d = drawn, d.lines == lines.count, let room = world.gpu.ring.room(d.lines, of: LineLook.self) {
            let metre = 1 / MapCamera.pointsPerMetre(frame.middle.latitude, frame.zoom),
                pixels = Float(frame.scale * world.quality.resolution)
            for (i, l) in lines.enumerated() {
                let k = l.look(frame.zoom), w = k.width * metre
                var out = LineLook(colour: k.colour, width: Float(k.width) * pixels, round: k.isRound ? 1 : 0)
                if let d = k.dash, d.count > 1 { (out.dash, out.period) = (Float(d[0] * w), Float((d[0] + d[1]) * w)) }
                room.values[i] = out
            }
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
            over = 4 * (world.rails?.railsVersion ?? -1) + (world.decks == nil ? 0 : 1) + (
                world.tunnels == nil ? 0 : 2
            ),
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
        let eye = frame.anchor.place(SIMD2(frame.eye.x, frame.eye.y)), middle = LocalFrame(eye), ways = lines.map(
            \.way
        ),
           version = version
        made = (version, land, over, SIMD3(0, 0, frame.eye.z), middle, frame.time)
        isChoosing = true
        Task { [weak self, up = frame.eye.z, weak world] in
            let l = await Self.corners(ways, eye, up)
            guard let self else { return }
            isChoosing = false
            coming = (l, ways.map(\.on), [], middle, version)
            coming?.found.reserveCapacity(l.corners.count)
            world?.feed.arrived()
        }
    }

    @concurrent private nonisolated static func corners(_ l: [WorldLine], _ eye: CLLocationCoordinate2D,
                                                        _ up: Double) async -> WorldLines
    {
        WorldLines(
            l,
            eye: eye,
            up: up
        )
    }

    /// The heights of the coming corners; with the last of them they are drawn.
    private func look(up world: WorldContext, _ now: Double) {
        guard var c = coming, waits(now, world.gpu.arena) <= 0 else { return }
        coming = nil
        let all = c.lines.corners, until = CACurrentMediaTime() + (drawn == nil ? Self.first : Self.budget)
        while c.found.count < all.count {
            for i in c.found.count ..< min(all.count, c.found.count + 16) {
                let k = all[i], p = WorldLines.place(k.at)
                if let h = k.height { c.found.append((h, 0.2)); continue }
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
                    look: UInt32(k.line) | (starts ? LineShader.Corner.starts : 0) |
                        (k.tunnel == nil ? 0 : LineShader.Corner.under)
                )
            }
            drawn = Drawn(slice: slice, count: all.count, middle: m, version: c.version, lines: c.on.count)
        }
        if let before { gpu.arena.give(before.slice, after: gpu.ring.frame) }
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        // (what is hidden is drawn with the solid things, after houses and trees and before the vehicles: on a train there is no line)
        guard pass == .solid || pass == .decal, let program, let d = drawn, let looks = draws,
              d.count > 1 else { return }
        var place = frame.place(d.middle), count = UInt32(d.count),
            shares = pass != .solid ? .zero : world.look.strong ? LineShader.strong : SIMD2(
                LineShader.hidden,
                LineShader.under
            )
        place.a = Float(simd_length(frame.eye - frame.metres(frame.middle, height: frame.shift)))
        e.setRenderPipelineState(program)
        if pass == .solid { e.setDepthStencilState(world.gpu.behind) }
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(d.slice.buffer, offset: d.slice.offset, index: 3)
        e.setVertexBuffer(looks.ring, offset: looks.looks, index: 4)
        e.setVertexBytes(&count, length: 4, index: 5)
        e.setFragmentBuffer(looks.ring, offset: looks.looks, index: 2)
        e.setFragmentBytes(&shares, length: MemoryLayout<SIMD2<Float>>.stride, index: 3)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: d.count - 1)
        if pass == .solid { e.setDepthStencilState(world.gpu.nearest) }
    }

    /// What is seen stays: it is small, but it would hold a whole block of the memory for a map that lies flat.
    func shrink() {
        guard let world, !world.isSeen else { return }
        if let d = drawn { world.gpu.arena.give(d.slice, after: world.gpu.ring.frame) }
        (drawn, coming, made, draws) = (nil, nil, nil, nil)
    }
}
