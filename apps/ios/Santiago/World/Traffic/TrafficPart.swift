import Metal
import simd

/// From how large in the picture on something has a finer shape: from larger on while there are too many of them, and as before once there is clearly room, a little in each frame.
/// So a full station gets simpler without anything changing its shape at once.
nonisolated struct ModelReach: Sendable {
    private(set) var by: Float = 1
    /// Over so much of its size the finer shape takes the place of the simpler one.
    static let blend: Float = 0.15

    /// How much of the finer shape there is, 0…1.
    func share(_ size: Float, _ from: Float) -> Float {
        min(1, max(0, (size / (from * by) - 1) / Self.blend))
    }

    /// - Parameter used: how much of what there may be would be drawn
    /// - Returns: whether it is still on its way
    mutating func next(_ used: Double) -> Bool {
        let was = by
        if used > 0.92 { by = min(8, by * 1.03) } else if used < 0.7, by > 1 { by = max(1, by / 1.01) }
        return by != was
    }
}

/// The vehicles, with the world's depth (docs/map-3d.md, "Vehicles"): houses, roofs, bridges and land hide them pixel by pixel, and what is
/// hidden is seen through that, the same vehicle but paler. The map says where they are (`MapWorld.drive`), this draws them.
///
/// Each has the look of the real vehicle (`TrafficModels`): its model from near, its pictures on a box from far away, both of them one draw for all that are alike. It is drawn once,
/// whether it is in the open or not: one draw before all of them opens some of the samples of what stands before them (`markVertex`).
final class TrafficPart: WorldPart {
    /// What the map has handed over last.
    private var traffic: Traffic?
    private var program: (any MTLRenderPipelineState)?, marks: (any MTLRenderPipelineState)?,
                bodies: (any MTLRenderPipelineState)?, shades: (any MTLRenderPipelineState)?
    /// Where a draw's coaches are listed in the ring, and how many they are.
    private struct Run { var at = 0, count = 0 }
    /// Plain shapes, round (near) and less round (further away); all that are in the picture.
    private struct Draw { var ring: any MTLBuffer, coaches: Int, plain: (near: Run, far: Run), seen: Run }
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

    init(
        roster: @escaping @Sendable () -> VehicleRoster? = { .shared },
        files: @escaping TrafficModels.Files = TrafficModels.bundled
    ) {
        self.roster = roster
        models = TrafficModels(files: files)
    }

    /// The map goes on drawing them itself, to see what that costs (`WorldScenes`).
    static var isOff = false

    /// Pixels a metre from which on a car has its own shape, and from which on all of it, as long as there are not too many (`ModelReach`); and from which on a plain one is round.
    static let shaped = 4.5, whole = 17.0, round = 6.0
    /// Triangles of all vehicles up to which they get models, of those that have all of their shape, and kinds of cars, at most: those further away do with less.
    static let most = (triangles: 100_000, whole: 50_000, groups: 120)
    /// Triangles of each part besides its shape: its shade, and the box of `markVertex`.
    private static let beside = 2 + 12
    /// Draws of its own besides those of the models, and of who comes after it (the names).
    private static let after = 8
    /// In a list of coaches: it is the shape that gives way (`Coach.mix`).
    private static let going: UInt16 = 0x8000
    /// For the numbers: cars with all of their shape, with the simpler one, and plain ones.
    private(set) var counts = (whole: 0, simple: 0, plain: 0)
    /// Whether one is just some of both.
    private(set) var isBetween = false

    /// How much of the vehicles this draws, 0…1: none as long as it has not drawn those the map has handed over, or could not. Then the map goes on drawing them, or they would be nowhere.
    var share: Double { canDraw && hasThem ? blend() : 0 }
    private var hasThem = false, shortAt = -Double.infinity
    /// Seconds without any trouble after which it takes them again.
    private static let calm = 0.5
    var canDraw: Bool { program != nil && !Self.isOff }

    func drive(_ t: Traffic) {
        if t.hasChanged || traffic !== t && !t.coaches.isEmpty { isNew = true }
        traffic = t
    }

    func build(_ gpu: WorldGPU) async throws {
        let roster = roster
        async let read = Task.detached { roster() }.value
        async let coach = Self.makeCoach(gpu)
        async let real = Self.makeModels(gpu)
        let (body, shade) = try await real
        (bodies, shades) = (body, shade)
        models.build(gpu, roster: await read)
        (program, marks) = try await coach
    }

    private static func makeCoach(_ gpu: WorldGPU) async throws
        -> (any MTLRenderPipelineState, any MTLRenderPipelineState)
    {
        let l = try await gpu.library(TrafficShader.source)
        async let coach = gpu.pipeline(l, "coachVertex", "coachFragment")
        async let mark = gpu.pipeline(l, "markVertex", "markFragment", blend: .unseen)
        return try await (coach, mark)
    }

    private static func makeModels(_ gpu: WorldGPU) async throws
        -> (any MTLRenderPipelineState, any MTLRenderPipelineState)
    {
        let m = try await gpu.library(ModelShader.source)
        async let body = gpu.pipeline(m, "modelVertex", "modelFragment")
        async let shade = gpu.pipeline(m, "shadeVertex", "shadeFragment", blend: .over)
        return try await (body, shade)
    }

    // What `prepare` works with, kept from frame to frame. For each coach: which level of which car it is drawn as, and which other one that takes the place of (below 0: none);
    // how much of a plain shape it is; and how large a metre of it is there, in pixels (0: it is not in the picture).
    private var picks: [Int32] = [], others: [Int32] = [], plains: [Plain] = [], nears: [Float] = [], spot: [Int32] = []
    private enum Plain: UInt8 { case none, all, going }
    /// How much of its own shape and paint each has: the same for all cars of a vehicle, or a train would be half a model and half a plain shape.
    private var comes: [Float] = []
    /// Which vehicle each coach is of, and how large a metre is at the nearest one of each vehicle, in the picture or not: what it is drawn as is decided for all of it at once.
    private var owners: [Int32] = [], sizes: [Float] = [], fresh: [Int] = []
    private var lengths: [Int32] = [], kindsSeen: [Bool] = [], touched: [Int] = []
    /// From how many pixels a metre on cars get a shape of their own, and all of it: more while there are too many.
    private var reach = (shaped: ModelReach(), whole: ModelReach())

    /// For films made frame by frame: what is hidden stays so, and each vehicle has all of its shape however far away it is, or the one the camera sees would not fit the shade the sun's picture of it throws.
    var isFilm = false

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        (draw, isNew, world.vehicles, world.vehicleCalls) = (nil, false, 0, 0)
        groups.removeAll(keepingCapacity: true)
        self.world = world
        models.begin(frame.time, world)
        guard !Self.isOff, let t = traffic, !t.coaches.isEmpty else {
            // (with none in the picture it stays as it was; before the world comes again it has to be given them anew)
            if traffic == nil || blend() == 0 { hasThem = false }
            return false
        }
        // (too many, or no room for them in this frame)
        guard t.coaches.count < 0x4000 else { (hasThem, shortAt) = (false, frame.time); return false }
        let n = t.coaches.count, ring = world.gpu.ring, hasModels = bodies != nil
        // (and what joins two of them: a shape of its own)
        guard let room = ring.room(n + t.coaches.count { $0.link > 0 && $0.model != nil }, of: Traffic.Coach.self),
              let which = ring.room(
                  6 * n + 2 * Self.most.groups + 16,
                  of: UInt16.self
              ) else { (hasThem, shortAt) = (false, frame.time); return false }
        hasThem = frame.time - shortAt > Self.calm
        if picks.count < n {
            (picks, others, spot) = (
                Array(repeating: 0, count: n * 2),
                Array(repeating: 0, count: n * 2),
                Array(repeating: 0, count: n * 2)
            )
            (nears, plains) = (Array(repeating: 0, count: n * 2), Array(repeating: .none, count: n * 2))
            (comes, owners) = (Array(repeating: 0, count: n * 2), Array(repeating: 0, count: n * 2))
        }
        if sizes.count < t.vehicles.count { sizes = Array(repeating: 0, count: t.vehicles.count * 2) }
        if lengths.count != models.levels.count * 2 { lengths = Array(
            repeating: 0,
            count: models.levels.count * 2
        ); kindsSeen = Array(repeating: false, count: models.kinds.count) }
        for i in kindsSeen.indices { kindsSeen[i] = false }
        touched.removeAll(keepingCapacity: true)

        let eye = frame.anchor.place(SIMD2(frame.eye.x, frame.eye.y))
        t.order(from: t.zero.metres(eye)) {
            var c = t.coaches[$1]
            c.mix = 255
            room.values[$0] = c
            spot[$1] = Int32($0)
        }
        for (k, v) in t.vehicles.enumerated() {
            sizes[k] = 0
            // (one file that is missing: a plain shape in its line's colour, all of it)
            var isOwn = hasModels, share: Float = hasModels ? 1 : 0
            if isOwn { for j in v {
                guard let car = room.values[Int(spot[j])].model else { continue }
                guard models.has(car) else { (isOwn, share) = (false, 0); break }
                share = min(share, models.share(car))
            } }
            for j in v {
                let i = Int(spot[j])
                if !isOwn { room.values[i].flags &= 0xffff }
                (comes[i], room.values[i].paint, owners[i]) = (share, share, Int32(k))
            }
        }
        // (what a level that is wide open leaves out altogether is not drawn at all)
        let sight = world.cut.map { $0.share >= 1 } == true ? world.levelSight : nil

        // Which are in the picture, and how large.
        let place = frame.place(t.zero), c = frame.clip,
            pixels = Float(frame.focal * frame.scale * world.quality.resolution)
        let x = SIMD3(c.columns.0.x, c.columns.1.x, c.columns.2.x), y = SIMD3(
            c.columns.0.y,
            c.columns.1.y,
            c.columns.2.y
        ), w = SIMD3(c.columns.0.w, c.columns.1.w, c.columns.2.w)
        let edges = (simd_normalize(w + x), simd_normalize(w - x), simd_normalize(w + y), simd_normalize(w - y))
        let box = (
            near: TrafficShader.triangles(TrafficShader.round),
            far: TrafficShader.triangles(TrafficShader.rough)
        )
        var triangles = 0, round = Float(Self.round)
        for i in 0 ..< n {
            let coach = room.values[i], a = coach.rear, b = coach.front
            let m = (a + b) / 2 * SIMD3(place.scale, place.scale, place.rise) + place.offset,
                r = simd_distance(a, b) / 2 + coach.width + coach.height
            let isIn = simd_dot(edges.0, m) > -r && simd_dot(edges.1, m) > -r && simd_dot(edges.2, m) > -r &&
                simd_dot(
                    edges.3,
                    m
                ) > -r && simd_dot(w, m) > -r
            let isSeen = isIn && sight?.covers(coach, round: t.zero) != true
            let size = pixels / max(1, simd_dot(w, m) - r / 2), k = Int(owners[i])
            // (also of a coach beside the picture: else all of a train would change as its first one leaves it)
            sizes[k] = max(sizes[k], size)
            nears[i] = isSeen ? size : 0
            (picks[i], others[i], plains[i]) = (-1, -1, isSeen ? .all : .none)
            // (its shade, and what lets it through where it is hidden)
            if isSeen { triangles += (nears[i] > round ? box.near : box.far) + Self.beside }
        }
        if triangles > Budget.triangles.vehicles {
            round = .infinity
            triangles = nears.prefix(n).count { $0 > 0 } * (box.far + Self.beside)
        }

        // As what: from the nearest on, as long as there is room. Between two shapes it is some of both, so that nothing jumps.
        let most = isFilm ? .max : Self.most.triangles, from = isFilm ? (shaped: Float(0.01), whole: Float(0.01)) : (
            shaped: Float(Self.shaped),
            whole: Float(Self.whole)
        )
        let calls = isFilm ? Self.most.groups : max(
            8,
            min(Self.most.groups, world.quality.calls - world.calls - Self.after)
        ), left = max(1, most - triangles)
        var whole = 0, shaped = 0, wishes = 0
        (counts, isBetween) = ((0, 0, 0), false)
        /// One more coach that is drawn as that.
        func take(_ g: Int) -> Int32 {
            if lengths[g] <= 0 {
                if lengths[g] == 0 { wishes += 1 }
                lengths[g] = 0
                touched.append(g)
            }
            lengths[g] += 1
            return Int32(g)
        }
        /// There was no room for it: counted once.
        func miss(_ g: Int) {
            if lengths[g] == 0 { (lengths[g], wishes) = (-1, wishes + 1) }
        }
        /// What a coach that is `there` so far is besides its model: the plain shape it takes the place of, or none; and what joins it to the next, a shape, too.
        func rest(_ i: Int, _ isPlain: Bool) -> Int {
            box.far - (isPlain ? 0 : nears[i] > round ? box.near : box.far)
        }
        for i in stride(from: n - 1, through: 0, by: -1) where sizes[Int(owners[i])] >= 0 && nears[i] > 0 {
            let k = Int(owners[i]), v = t.vehicles[k], size = sizes[k]
            sizes[k] = -1
            for j in v where nears[Int(spot[j])] > 0 { counts.plain += 1 }
            // (all of it a model, or all of it plain: by its nearest coach, and only if there is room for each)
            let there = reach.shaped.share(size, from.shaped) * comes[i], part = UInt32(min(there, 1) * 255 + 0.5),
                isPlain = part < 255
            guard part > 0 else { continue }
            func level(_ j: Int) -> (i: Int, car: Int, near: Int, middle: Int)? {
                let i = Int(spot[j])
                guard plains[i] == .all, let car = room.values[i].model, let l = models.levels[car] else { return nil }
                return (i, car, l.near.count / 3, l.middle.count / 3)
            }
            var least = 0
            fresh.removeAll(keepingCapacity: true)
            for j in v { if let c = level(j) {
                least += c.middle + rest(c.i, isPlain)
                if lengths[c.car * 2] <= 0, !fresh.contains(c.car * 2) { fresh.append(c.car * 2) }
            } }
            guard triangles + least <= most, touched.count + fresh.count <= calls else {
                shaped += least
                fresh.forEach(miss)
                continue
            }
            var kept = fresh.count
            // (its nearest coach first)
            let isForward = spot[v.lowerBound] > spot[v.upperBound - 1]
            for n in 0 ..< v.count {
                guard let c = level(isForward ? v.lowerBound + n : v.upperBound - 1 - n) else { continue }
                let i = c.i, all = reach.whole.share(nears[i], from.whole), beside = rest(i, isPlain), low = c.car * 2,
                    mix = isPlain ? part : UInt32(all * 255 + 0.5)
                // (what comes, and what it takes the place of: the plain shape, or the simpler one)
                var isWhole = isPlain ? all >= 0.5 : mix > 0, hasBoth = !isPlain && mix > 0 && mix < 255,
                    more = (isWhole ? c.near : c.middle) + (hasBoth ? c.middle : 0) + beside
                shaped += more
                if isWhole { whole += c.near }
                least -= c.middle + beside
                // (no room for all of its shape: the simpler one, for which there is)
                if isWhole, triangles + more + least > most || lengths[low + 1] <= 0 && touched.count + kept >= calls {
                    miss(low + 1)
                    (isWhole, hasBoth, more) = (false, false, c.middle + beside)
                }
                triangles += more
                if !isWhole || hasBoth, lengths[low] <= 0 { kept -= 1 }
                (picks[i], plains[i]) = (take(isWhole ? low + 1 : low), isPlain ? .going : .none)
                if hasBoth { others[i] = take(low) }
                if isPlain || hasBoth { (room.values[i].mix, isBetween) = (mix, true) }
                if isWhole { counts.whole += 1 } else { counts.simple += 1 }
                counts.plain -= 1
            }
        }
        // The bar over a cabin is part of its plain shape: a model has one of its own.
        for v in t.vehicles where v.count > 1 && t.coaches[v.upperBound - 1].isBar {
            let own = Int(spot[v.upperBound - 2]), bar = Int(spot[v.upperBound - 1])
            guard plains[bar] == .all, nears[own] > 0, plains[own] != .all else { continue }
            (plains[bar], room.values[bar].mix) = (plains[own], room.values[own].mix)
            counts.plain -= 1
        }
        // (all of a vehicle of which any is in the picture; also whose file could not be read: it has lost its model above, and still waits for it)
        for v in t.vehicles where v.contains(where: { nears[Int(spot[$0])] > 0 }) {
            for j in v { if let car = t.coaches[j].model, models.kindOf.indices.contains(car) {
                kindsSeen[models.kindOf[car]] = true
            } }
        }
        models.want(kindsSeen, world)
        // (as many draws as there are: the houses leave them room from the next frame on)
        world.vehicleCalls = wishes + 4
        let moves = reach.shaped.next(max(Double(shaped) / Double(left), Double(wishes) / Double(calls))),
            goes = reach.whole.next(Double(whole) / Double(Self.most.whole))

        // The numbers of each kind's coaches, one kind after the other. (Each list begins at a multiple of four bytes.)
        var at = 0
        for g in touched {
            groups.append(Group(car: g / 2, near: g % 2 == 1, at: which.offset + at * 2, count: 0))
            let n = Int(lengths[g])
            lengths[g] = Int32(groups.count - 1)
            at += (n + 1) / 2 * 2
        }
        func list(_ i: Int, in pick: Int32, _ isGoing: Bool) {
            guard pick >= 0 else { return }
            let g = Int(lengths[Int(pick)])
            which.values[(groups[g].at - which.offset) / 2 + groups[g].count] = UInt16(i) | (isGoing ? Self.going : 0)
            groups[g].count += 1
        }
        for i in 0 ..< n { list(i, in: picks[i], false); list(i, in: others[i], true) }
        for i in lengths.indices { lengths[i] = 0 }
        func run(_ fill: (_ put: (Int, Bool) -> Void) -> Void) -> Run {
            let first = at
            fill { which.values[at] = UInt16($0) | ($1 ? Self.going : 0); at += 1 }
            defer { at = (at + 1) / 2 * 2 }
            return Run(at: which.offset + first * 2, count: at - first)
        }
        let limit = round
        let plainNear = run { put in for i in 0 ..< n where plains[i] != .none && nears[i] > limit { put(
            i,
            plains[i] == .going
        ) } }
        let plainFar = run { put in
            for i in 0 ..< n where plains[i] != .none && nears[i] <= limit { put(i, plains[i] == .going) }
            // What joins a car that has its own shape to the next: into both of them, so that nothing opens in a bend. (Plain shapes go on into the next by themselves.)
            guard !touched.isEmpty else { return }
            var all = n
            for v in t.vehicles {
                for i in v.dropLast() where t.coaches[i].link > 0 && picks[Int(spot[i])] >= 0 {
                    let a = t.coaches[i], b = t.coaches[i + 1], own = Int(spot[i])
                    guard let p = models.join(a), let q = models.join(b) else { continue }
                    let low = max(p.y, q.y), high = min(p.z, q.z), wide = min(p.x, q.x), way = b.rear - a.front,
                        l = simd_length(way)
                    guard wide > 0, high > low, l < 4 else { continue }
                    let on = (l > 0.05 ? way / l : simd_normalize(a.front - a.rear)) * 0.3, up = SIMD3<Float>(0, 0, low)
                    var joint = Traffic.Coach(
                        rear: a.front - on + up,
                        width: wide,
                        front: b.rear + on + up,
                        height: high - low,
                        colour: a.colour,
                        flags: a.flags & 0xffff_0000 | Traffic.Coach.joint,
                        before: min(a.before, b.before)
                    )
                    (joint.cut, joint.clear) = (a.cut, (a.clear.front, b.clear.rear))
                    joint.mix = plains[own] == .going ? room.values[own].mix : 255
                    room.values[all] = joint
                    put(all, false)
                    all += 1
                }
            }
        }
        draw = Draw(
            ring: ring.buffer,
            coaches: room.offset,
            plain: (plainNear, plainFar),
            seen: run { put in for i in 0 ..< n where nears[i] > 0 { put(i, false) } }
        )
        world.vehicles = triangles
        world.triangles += triangles
        world.calls += 4 + groups.count
        return models.isMoving || moves || goes || !hasThem
    }

    /// (after the fade of this frame is known)
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        let now = share
        if now != said { said = now; gives() }
        models.before(commands, world)
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        // (after all that is solid, what is still coming too: whatever is before a vehicle has its depth by then)
        guard pass == .moving, let program, let marks, let d = draw, let t = traffic, d.seen.count > 0 else { return }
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
        for (i, piece) in models.pieces.enumerated() { e.setFragmentTexture(piece ?? models.blank, index: 4 + i) }
        // (each on what is there without any of them: under what is drawn next lies the depth of a vehicle that is hidden)
        if let shades, frame.rise > 0 {
            e.setDepthStencilState(world.gpu.tested)
            e.setRenderPipelineState(shades)
            e.setCullMode(.none)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: d.seen.count)
        }
        // Before any vehicle has its own depth, or one train would shine through another.
        if !isFilm {
            var hidden = world.look.strong ? TrafficShader.strong : TrafficShader.hidden
            e.setDepthStencilState(world.gpu.opened)
            e.setRenderPipelineState(marks)
            e.setCullMode(.front)
            e.setVertexBytes(&hidden, length: 4, index: 7)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 14, instanceCount: d.seen.count)
        }
        e.setCullMode(.back)
        e.setDepthStencilState(world.gpu.nearest)
        e.setRenderPipelineState(program)
        for (r, round) in [(d.plain.far, TrafficShader.rough), (d.plain.near, TrafficShader.round)] where r.count > 0 {
            var round = UInt32(round)
            e.setVertexBytes(&round, length: 4, index: 8)
            e.setVertexBufferOffset(r.at, index: 6)
            e.drawPrimitives(
                type: .triangle,
                vertexStart: 0,
                vertexCount: 3 * TrafficShader.triangles(Int(round)),
                instanceCount: r.count
            )
        }
        if let bodies, !groups.isEmpty {
            e.setRenderPipelineState(bodies)
            for g in groups {
                guard let l = models.levels[g.car], let s = models.kinds[models.kindOf[g.car]].slice else { continue }
                let level = g.near ? l.near : l.middle
                e.setVertexBuffer(s.buffer, offset: level.corners, index: 4)
                e.setVertexBufferOffset(g.at, index: 6)
                e.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: level.count,
                    indexType: .uint16,
                    indexBuffer: s.buffer,
                    indexBufferOffset: level.numbers,
                    instanceCount: g.count
                )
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
    func makeRoom(_ bytes: Int) {
        if let world { models.makeRoom(world) }
    }
}
