import Metal
import simd

/// The vehicles, with the world's depth (docs/map-3d.md, "Vehicles"): houses, roofs, bridges and land hide them pixel by pixel, and what is
/// hidden is seen through that, pale and without most of its colour. The map says where they are (`MapWorld.drive`), this draws them.
///
/// What is hidden is one draw of plain shapes in the lines' colours. What is in the open has the look of the real vehicle (`TrafficModels`): its model from near, its pictures on
/// a box from far away, both of them one draw for all that are alike.
final class TrafficPart: WorldPart {
    /// What the map has handed over last.
    private var traffic: Traffic?
    private var program: (any MTLRenderPipelineState)?, bodies: (any MTLRenderPipelineState)?, shades: (any MTLRenderPipelineState)?
    /// Where a draw's coaches are listed in the ring, and how many they are.
    private struct Run { var at = 0, count = 0 }
    /// Plain shapes: what is hidden and what is in the open, each round (near) and less round (further away); all that are in the picture.
    private struct Draw { var ring: any MTLBuffer, coaches: Int, hidden: (near: Run, far: Run), open: (near: Run, far: Run), seen: Run }
    private var draw: Draw?
    /// The map has handed over something that no frame has shown yet.
    private(set) var isNew = false
    /// One level of one car, and the coaches that are drawn as it: numbers of `draw`'s coaches in the ring.
    private struct Group { var car: Int, near: Bool, at: Int, count: Int }
    private var groups: [Group] = []
    private var said = -1.0
    /// How far the world is in the picture has changed: the map's own vehicles give way by as much.
    var gives: () -> Void = {}
    /// How far the world is there, 0…1.
    var blend: () -> Double = { 0 }

    let models: TrafficModels
    private let roster: @Sendable () -> VehicleRoster?
    private weak var world: WorldContext?

    init(roster: @escaping @Sendable () -> VehicleRoster? = { .shared }, files: @escaping TrafficModels.Files = TrafficModels.bundled) {
        self.roster = roster
        models = TrafficModels(files: files)
    }

    /// The map goes on drawing them itself, to see what that costs (`WorldScenes`).
    static var isOff = false

    /// Pixels a metre from which on a car has its own shape, and from which on all of it; and from which on a plain one is round.
    static let shaped = 4.5, whole = 17.0, round = 6.0
    /// Triangles of all vehicles up to which they get models, of those that have all of their shape, and kinds of cars, at most: those further away do with less.
    static let most = (triangles: 100_000, whole: 50_000, groups: 120)
    /// For the numbers: cars with all of their shape, with the simpler one, and plain ones.
    private(set) var counts = (whole: 0, simple: 0, plain: 0)

    /// How much of the vehicles this draws, 0…1.
    var share: Double { canDraw ? blend() : 0 }
    var canDraw: Bool { program != nil && !Self.isOff }

    func drive(_ t: Traffic) {
        if t.hasChanged || traffic !== t && !t.coaches.isEmpty { isNew = true }
        traffic = t
    }

    func build(_ gpu: WorldGPU) async throws {
        let roster = roster
        async let read = Task.detached { roster() }.value
        async let plain = gpu.library(TrafficShader.source), real = gpu.library(ModelShader.source)
        let l = try await plain, m = try await real
        async let coach = gpu.pipeline(l, "coachVertex", "coachFragment"), body = gpu.pipeline(m, "modelVertex", "modelFragment"), shade = gpu.pipeline(m, "shadeVertex", "shadeFragment", blend: .over)
        (bodies, shades) = (try await body, try await shade)
        models.build(gpu, roster: await read)
        program = try await coach
    }

    // What `prepare` works with, kept from frame to frame.
    private var lengths: [Int32] = [], picks: [Int32] = [], nears: [Float] = [], kindsSeen: [Bool] = [], touched: [Int] = [], spot: [Int32] = []

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        (draw, isNew, world.vehicles) = (nil, false, 0)
        groups.removeAll(keepingCapacity: true)
        self.world = world
        guard !Self.isOff, let t = traffic, !t.coaches.isEmpty, t.coaches.count < 30_000 else { return false }
        let n = t.coaches.count, ring = world.gpu.ring, now = frame.time, hasModels = bodies != nil
        // (and what joins two of them: a shape of its own)
        guard let room = ring.room(n + t.coaches.count { $0.link > 0 && $0.model != nil }, of: Traffic.Coach.self), let which = ring.room(5 * n + 2 * Self.most.groups + 16, of: UInt16.self) else { return false }
        if picks.count < n { (picks, spot, nears) = (Array(repeating: 0, count: n * 2), Array(repeating: 0, count: n * 2), Array(repeating: 0, count: n * 2)) }
        if lengths.count != models.levels.count * 2 { lengths = Array(repeating: 0, count: models.levels.count * 2); kindsSeen = Array(repeating: false, count: models.kinds.count) }
        for i in kindsSeen.indices { kindsSeen[i] = false }
        touched.removeAll(keepingCapacity: true)

        let eye = frame.anchor.place(SIMD2(frame.eye.x, frame.eye.y))
        t.order(from: t.zero.metres(eye)) {
            var c = t.coaches[$1]
            if let car = c.model, !hasModels || !models.has(car) { c.flags &= 0xffff }
            room.values[$0] = c
            spot[$1] = Int32($0)
        }

        // Which are in the picture, and how large a metre of each is there, in pixels; 0: it is not.
        let place = frame.place(t.zero), c = frame.clip, pixels = Float(frame.focal * frame.scale * world.quality.resolution)
        let x = SIMD3(c.columns.0.x, c.columns.1.x, c.columns.2.x), y = SIMD3(c.columns.0.y, c.columns.1.y, c.columns.2.y), w = SIMD3(c.columns.0.w, c.columns.1.w, c.columns.2.w)
        let edges = (simd_normalize(w + x), simd_normalize(w - x), simd_normalize(w + y), simd_normalize(w - y))
        let box = (near: TrafficShader.triangles(TrafficShader.round), far: TrafficShader.triangles(TrafficShader.rough))
        var triangles = 0, round = Float(Self.round)
        for i in 0..<n {
            let coach = room.values[i], a = coach.rear, b = coach.front
            let m = (a + b) / 2 * SIMD3(place.scale, place.scale, place.rise) + place.offset, r = simd_distance(a, b) / 2 + coach.width + coach.height
            let isSeen = simd_dot(edges.0, m) > -r && simd_dot(edges.1, m) > -r && simd_dot(edges.2, m) > -r && simd_dot(edges.3, m) > -r && simd_dot(w, m) > -r
            nears[i] = isSeen ? pixels / max(1, simd_dot(w, m) - r / 2) : 0
            picks[i] = isSeen ? -2 : -1
            // (as it is behind something, in the open, and its shade)
            if isSeen { triangles += 2 * (nears[i] > round ? box.near : box.far) + 2 }
        }
        if triangles > Budget.triangles.vehicles {
            round = .infinity
            triangles = nears.prefix(n).count { $0 > 0 } * 2 * (box.far + 1)
        }

        // As what: from the nearest on, as long as there is room.
        var whole = 0
        counts = (0, 0, 0)
        for i in stride(from: n - 1, through: 0, by: -1) where picks[i] == -2 {
            counts.plain += 1
            guard let car = room.values[i].model else { continue }
            kindsSeen[models.kindOf[car]] = true
            guard nears[i] > Float(Self.shaped), let l = models.levels[car] else { continue }
            let isWhole = nears[i] > Float(Self.whole) && whole + l.near.count / 3 < Self.most.whole, size = (isWhole ? l.near : l.middle).count / 3
            // (instead of its plain shape, but what joins it to the next is one)
            let more = size + box.far - (nears[i] > round ? box.near : box.far)
            guard triangles + more <= Self.most.triangles else { continue }
            let g = car * 2 + (isWhole ? 1 : 0)
            if lengths[g] == 0 {
                guard touched.count < Self.most.groups else { continue }
                touched.append(g)
            }
            triangles += more
            if isWhole { whole += size; counts.whole += 1 } else { counts.simple += 1 }
            counts.plain -= 1
            lengths[g] += 1
            picks[i] = Int32(g)
        }
        for (k, isSeen) in kindsSeen.enumerated() where isSeen { models.want(k, now, world) }

        // The numbers of each kind's coaches, one kind after the other. (Each list begins at a multiple of four bytes.)
        var at = 0
        for g in touched {
            groups.append(Group(car: g / 2, near: g % 2 == 1, at: which.offset + at * 2, count: 0))
            let n = Int(lengths[g])
            lengths[g] = Int32(groups.count - 1)
            at += (n + 1) / 2 * 2
        }
        for i in 0..<n where picks[i] >= 0 {
            let g = Int(lengths[Int(picks[i])])
            which.values[(groups[g].at - which.offset) / 2 + groups[g].count] = UInt16(i)
            groups[g].count += 1
        }
        for g in touched { lengths[g] = 0 }
        func run(_ fill: (_ put: (Int) -> Void) -> Void) -> Run {
            let first = at
            fill { which.values[at] = UInt16($0); at += 1 }
            defer { at = (at + 1) / 2 * 2 }
            return Run(at: which.offset + first * 2, count: at - first)
        }
        let limit = round
        let near = run { put in for i in 0..<n where nears[i] > limit { put(i) } }, far = run { put in for i in 0..<n where nears[i] > 0 && nears[i] <= limit { put(i) } }
        let openNear = run { put in for i in 0..<n where picks[i] == -2 && nears[i] > limit { put(i) } }
        let openFar = run { put in
            for i in 0..<n where picks[i] == -2 && nears[i] <= limit { put(i) }
            // What joins a car that has its own shape to the next: into both of them, so that nothing opens in a bend. (Plain shapes go on into the next by themselves.)
            guard !touched.isEmpty else { return }
            var all = n
            for v in t.vehicles {
                for i in v.dropLast() where t.coaches[i].link > 0 && picks[Int(spot[i])] >= 0 {
                    let a = t.coaches[i], b = t.coaches[i + 1]
                    guard let p = models.join(a), let q = models.join(b) else { continue }
                    let low = max(p.y, q.y), high = min(p.z, q.z), wide = min(p.x, q.x), way = b.rear - a.front, l = simd_length(way)
                    guard wide > 0, high > low, l < 4 else { continue }
                    let on = (l > 0.05 ? way / l : simd_normalize(a.front - a.rear)) * 0.3, up = SIMD3<Float>(0, 0, low)
                    room.values[all] = Traffic.Coach(rear: a.front - on + up, width: wide, front: b.rear + on + up, height: high - low, colour: a.colour, flags: a.flags & 0xffff_0000 | Traffic.Coach.joint, before: min(a.before, b.before))
                    put(all)
                    all += 1
                }
            }
        }
        draw = Draw(ring: ring.buffer, coaches: room.offset, hidden: (near, far), open: (openNear, openFar), seen: run { put in for i in 0..<n where nears[i] > 0 { put(i) } })
        world.vehicles = triangles
        world.triangles += triangles
        world.calls += 5 + groups.count
        return models.isMoving
    }

    /// (after the fade of this frame is known)
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        let now = share
        if now != said { said = now; gives() }
        models.before(commands, frame, world)
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        // (after all that is solid, what is still coming too: whatever is before a vehicle has its depth by then)
        guard pass == .moving, let program, let d = draw, let t = traffic, d.seen.count > 0 else { return }
        var place = frame.place(t.zero)
        e.setCullMode(.back)
        e.setFrontFacing(.counterClockwise)
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(d.ring, offset: d.coaches, index: 3)
        e.setVertexBuffer(d.ring, offset: d.seen.at, index: 6)
        // (without any models the shaders ask for their list all the same)
        let table = models.table ?? d.ring
        e.setVertexBuffer(table, offset: 0, index: 5)
        e.setFragmentBuffer(table, offset: 0, index: 5)
        e.setFragmentTexture(models.texture ?? models.blank, index: 4)
        func boxes(_ runs: (near: Run, far: Run), _ hidden: Float) {
            var hidden = hidden
            e.setRenderPipelineState(program)
            e.setVertexBytes(&hidden, length: 4, index: 7)
            e.setFragmentBytes(&hidden, length: 4, index: 2)
            for (r, round) in [(runs.far, TrafficShader.rough), (runs.near, TrafficShader.round)] where r.count > 0 {
                var round = UInt32(round)
                e.setVertexBytes(&round, length: 4, index: 8)
                e.setVertexBufferOffset(r.at, index: 6)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3 * TrafficShader.triangles(Int(round)), instanceCount: r.count)
            }
        }
        // First what is hidden, or one train would shine through another.
        e.setDepthStencilState(world.gpu.behind)
        boxes(d.hidden, world.look.strong ? TrafficShader.strong : TrafficShader.hidden)
        if let shades, frame.rise > 0 {
            e.setDepthStencilState(world.gpu.tested)
            e.setRenderPipelineState(shades)
            e.setCullMode(.none)
            e.setVertexBufferOffset(d.seen.at, index: 6)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: d.seen.count)
            e.setCullMode(.back)
        }
        e.setDepthStencilState(world.gpu.nearest)
        boxes(d.open, 0)
        if let bodies, !groups.isEmpty {
            e.setRenderPipelineState(bodies)
            for g in groups {
                guard let l = models.levels[g.car], let s = models.kinds[models.kindOf[g.car]].slice else { continue }
                let level = g.near ? l.near : l.middle
                e.setVertexBuffer(s.buffer, offset: s.offset + level.corners, index: 4)
                e.setVertexBufferOffset(g.at, index: 6)
                e.drawIndexedPrimitives(type: .triangle, indexCount: level.count, indexType: .uint16, indexBuffer: s.buffer, indexBufferOffset: s.offset + level.numbers, instanceCount: g.count)
            }
        }
        e.setCullMode(.none)
    }

    func shrink() {
        guard let world else { return }
        // (asked for between two frames: the next one chooses anew)
        draw = nil
        groups.removeAll(keepingCapacity: true)
        models.shrink(world)
    }
    func makeRoom(_ bytes: Int) { if let world { models.makeRoom(world) } }
}
