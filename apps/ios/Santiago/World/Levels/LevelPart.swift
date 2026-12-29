import CoreLocation
import Metal
import simd

/// The levels of one station, one of them at a time (docs/world-levels.md). The map says which station is near and which level is looked at (`stand`, `show`); this draws it, tells the others what they leave out
/// for it (`WorldContext.cut`), and takes one level softly over into the next.
final class LevelPart: WorldPart {
    /// A station on the graphics chip.
    private final class Standing {
        let scene: LevelScene, slice: WorldArena.Slice, indices: Int, mask: any MTLTexture, opening: WorldOpening
        /// The cuts through the ground, made when a level is first looked at, and which land they reach up to.
        var rims: [Int: Rim] = [:], isCutting = false
        private static var made = 0
        init(_ scene: LevelScene, _ slice: WorldArena.Slice, indices: Int, mask: any MTLTexture) {
            Self.made += 1
            (self.scene, self.slice, self.indices, self.mask) = (scene, slice, indices, mask)
            opening = WorldOpening(id: Self.made, frame: scene.frame, fields: scene.mesh.floors.map(\.field))
        }
    }
    private struct Rim { var made: LevelRim, buffer: any MTLBuffer, indices: Int, count: Int, version: Int }

    /// Seconds one level takes to go over into another, and how far all round steps back.
    static let takes = 0.45, dim = 0.5
    /// Bytes a station's levels may have. (Zürich HB, the largest, has 5 MB.)
    nonisolated static let limit = 12 << 20

    private var solid: (any MTLRenderPipelineState)?, fading: (any MTLRenderPipelineState)?,
                glass: (any MTLRenderPipelineState)?, soil: (any MTLRenderPipelineState)?,
                edge: (any MTLRenderPipelineState)?, front: (any MTLRenderPipelineState)?
    private weak var world: WorldContext?
    /// The station the map wants, which of its levels, and what is there.
    private var wanted: (scene: LevelScene?, floor: Int?) = (nil, nil)
    private var standing: Standing?, isComing = false, full = -Double.infinity
    /// From which level to which, and how far; nil: the station as it is seen from outside.
    private(set) var was: Int?, now: Int?, share = 1.0
    /// How far one has gone into the station, 0…1: all round it steps back by that.
    private var depth = 0.0
    private(set) var triangles = 0

    func build(_ gpu: WorldGPU) async throws {
        let l = try await gpu.library(GroundShader.source + LevelShader.source)
        async let solid = gpu.pipeline(l, "levelVertex", "levelFragment"), fading = gpu.pipeline(
            l,
            "levelVertex",
            "levelFading"
        )
        async let glass = gpu.pipeline(l, "levelVertex", "levelGlass", blend: .over), soil = gpu.pipeline(
            l,
            "soilVertex",
            "soilFragment"
        ), edge = gpu.pipeline(l, "rimVertex", "levelFading"), front = gpu.pipeline(
            l,
            "frontVertex",
            "levelFront",
            blend: .over
        )
        (self.solid, self.fading, self.glass, self.soil, self.edge, self.front) = try await (
            solid,
            fading,
            glass,
            soil,
            edge,
            front
        )
    }

    // MARK: What is wanted

    /// The station that is near, or one that will be. nil: none.
    func stand(_ scene: LevelScene?) {
        if scene?.key != wanted.scene?.key { wanted = (scene, nil) }
    }
    /// One of its levels (`LevelScene.levels`); nil: the station as it is seen from outside.
    func show(_ floor: Int?) {
        wanted.floor = floor
    }
    /// The one in the picture, or on its way into it, and what is drawn of it.
    var shown: (scene: LevelScene, floor: Int)? { now.flatMap { n in standing.map { ($0.scene, n) } } }

    /// How far one of them is open, 0…1.
    func opened(_ station: String, _ floor: Int) -> Double {
        guard standing?.scene.key == station else { return 0 }
        return now == floor ? was == floor ? 1 : eased : was == floor ? 1 - eased : 0
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        self.world = world
        triangles = 0
        (world.cut, world.levelSight) = (nil, nil)
        change(world)
        world.opening = standing?.opening
        guard let s = standing else { return false }
        let step = min(frame.step, 0.05)
        if share < 1 { share = min(1, share + step / Self.takes) }
        let goal = now == nil ? 0.0 : 1
        depth = goal > depth ? min(goal, depth + step / Self.takes) : max(goal, depth - step / Self.takes)
        guard now != nil || was != nil && share < 1 else { return false }
        for f in [now, was] { if let f { rim(s, f, world) } }
        let f = s.scene.mesh.floors, field = f[0].field
        var cut = WorldCut(
            frame: s.scene.frame,
            low: field.corner,
            size: field.size,
            mask: s.mask,
            was: was.map { $0 + 1 } ?? 0,
            now: now.map { $0 + 1 } ?? 0,
            share: eased,
            tops: (was.map { s.scene.sea + f[$0].top }, now.map { s.scene.sea + f[$0].top }),
            dim: 0,
            field: now.map { f[$0].field },
            height: now.map { s.scene.sea + f[$0].z }
        )
        cut.dim = Self.dim * depth * depth * (3 - 2 * depth)
        world.cut = cut
        world.cutBox = cut.box(frame)
        world.levelSight = now.map { LevelSight(scene: s.scene, floor: $0, eye: frame.eyePlace) }
        for (n, _) in drawn { triangles += f[n].solid.count / 3 }
        world.triangles += triangles
        world.calls += drawn.count * 3 + 2
        return share < 1 || depth != goal
    }
    private var eased: Double { share * share * (3 - 2 * share) }

    /// Takes what is wanted in hand once what goes on is done.
    private func change(_ world: WorldContext) {
        guard share == 1 else { return }
        if standing?.scene.key != wanted.scene?.key {
            if now != nil { go(to: nil); return }
            if let s = standing, wanted.scene != nil || !world.isSeen { give(s, world); standing = nil }
            if standing == nil, let scene = wanted.scene { bring(scene, world) }
            return
        }
        guard let s = standing, wanted.floor != now else { return }
        if let f = wanted.floor {
            guard s.scene.levels.indices.contains(f) else { return }
            // (first the cut round it, or one would look under the land)
            if s.rims[f] == nil { rim(s, f, world); return }
        }
        go(to: wanted.floor)
    }
    private func go(to floor: Int?) {
        (was, now, share) = (now, floor, 0)
    }

    private func bring(_ scene: LevelScene, _ world: WorldContext) {
        let gpu = world.gpu, t = ProcessInfo.processInfo.systemUptime
        guard !isComing, t - full > gpu.arena.pause, scene.mesh.bytes < Self.limit else { return }
        let m = scene.mesh, indices = (m.vertices.count * MemoryLayout<LevelVertex>.stride + 255) / 256 * 256
        guard let mask = Self.mask(m, gpu.device),
              let slice = gpu.arena.take(indices + m.indices.count * 4) else { full = t; return }
        let to = Place(at: slice.contents)
        isComing = true
        Task {
            await Self.copy(m, indices, to)
            isComing = false
            standing = Standing(scene, slice, indices: indices, mask: mask)
            world.feed.arrived()
        }
    }
    nonisolated private struct Place: @unchecked Sendable { let at: UnsafeMutableRawPointer }
    @concurrent nonisolated private static func copy(_ m: LevelMesh, _ indices: Int, _ to: Place) async {
        m.vertices.withUnsafeBytes { if let b = $0.baseAddress { to.at.copyMemory(from: b, byteCount: $0.count) } }
        m.indices.withUnsafeBytes { if let b = $0.baseAddress { (to.at + indices).copyMemory(
            from: b,
            byteCount: $0.count
        ) } }
    }

    /// First an empty one, then the outline of each level, then where those under the street have no ground, then how far it is on each to the next thing that stands there.
    private static func mask(_ m: LevelMesh, _ device: any MTLDevice) -> (any MTLTexture)? {
        guard let f = m.floors.first?.field else { return nil }
        let d = MTLTextureDescriptor()
        let all = [[UInt8](repeating: 0, count: f.width * f.height)] + m.floors.map(\.field.bytes) + m.floors
            .compactMap { $0.room?.bytes } + m.floors.map(\.near.bytes)
        (d.textureType, d.pixelFormat, d.width, d.height, d.arrayLength, d.usage) = (
            .type2DArray,
            .r8Unorm,
            f.width,
            f.height,
            all.count,
            .shaderRead
        )
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.label = "World levels"
        for (n, b) in all.enumerated() { t.replace(
            region: MTLRegionMake2D(0, 0, f.width, f.height),
            mipmapLevel: 0,
            slice: n,
            withBytes: b,
            bytesPerRow: f.width,
            bytesPerImage: b.count
        ) }
        return t
    }

    /// The cut round a level, on the land there is.
    private func rim(_ s: Standing, _ floor: Int, _ world: WorldContext) {
        guard let ground = world.ground, !s.isCutting, s.rims[floor]?.version != ground.version else { return }
        let old = s.rims[floor], heights = ground.heights, version = ground.version, scene = s.scene,
            device = world.gpu.device
        s.isCutting = true
        Task {
            let new = await Self.rim(scene, floor, heights, old?.made)
            s.isCutting = false
            guard let new else {
                s.rims[floor]?.version = version
                // (what is wanted may wait for just this)
                world.feed.arrived()
                return
            }
            guard let b = device.makeBuffer(
                length: max(16, new.vertices.count * 16 + new.indices.count * 4),
                options: .storageModeShared
            ) else { return }
            new.vertices.withUnsafeBytes { if let a = $0.baseAddress { b.contents().copyMemory(
                from: a,
                byteCount: $0.count
            ) } }
            new.indices
                .withUnsafeBytes { if let a = $0.baseAddress { (b.contents() + new.vertices.count * 16).copyMemory(
                    from: a,
                    byteCount: $0.count
                ) } }
            s.rims[floor] = Rim(
                made: new,
                buffer: b,
                indices: new.vertices.count * 16,
                count: new.indices.count,
                version: version
            )
            world.feed.arrived()
        }
    }
    /// - Returns: nil: the one there was is as good
    @concurrent nonisolated private static func rim(
        _ s: LevelScene,
        _ floor: Int,
        _ land: WorldHeights,
        _ old: LevelRim?
    ) async -> LevelRim? {
        let f = s.mesh.floors[floor]
        if let old, !old.isOff(frame: s.frame, land: { land($0) }) { return nil }
        return LevelRim(f, frame: s.frame, sea: s.sea, land: { land($0) })
    }

    private func give(_ s: Standing, _ world: WorldContext) {
        world.gpu.arena.give(s.slice, after: world.gpu.ring.frame)
    }

    /// (one that is looked at stays)
    func shrink() {
        guard let world, let s = standing, now == nil && share == 1 || !world.isSeen else { return }
        give(s, world)
        (standing, was, now, share, depth, world.cut, world.opening) = (nil, nil, nil, 1, 0, nil, nil)
    }
    func makeRoom(_ bytes: Int) {
        if now == nil, wanted.scene == nil { shrink() }
    }

    // MARK: Drawn

    /// The levels in this frame, those that lie under another first, and how each of them is there: `shown` as everywhere, `back`: how far it steps back.
    private var drawn: [(floor: Int, how: (shown: Float, back: Float))] {
        guard let f = standing?.scene.mesh.floors else { return [] }
        var out: [(floor: Int, how: (shown: Float, back: Float))] = []
        func add(_ n: Int, _ shown: Float) {
            for u in f[n].under { out.append((u, (shown, f[n].id > 0 ? 0.25 : 0.45))) }
            out.append((n, (shown, 0)))
        }
        if share < 1, let was { add(was, 1 - Float(eased)) }
        if let now { add(now, share < 1 ? -Float(eased) : 1) }
        return out
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard let s = standing, world.cut != nil, let solid, let fading, let glass, let soil, let edge,
              let front else { return }
        let floors = s.scene.mesh.floors
        func bind(_ n: Int, _ how: (shown: Float, back: Float), upTo top: Double? = nil) {
            var p = frame.place(s.scene.frame, height: s.scene.sea), shown = how.shown,
                near = how.back == 0 ? Self.near(
                    floors,
                    n
                ) : 0
            (p.a, p.b, p.c) = (Float(top ?? floors[n].z), Float(LevelMesh.step), how.back)
            e.setFragmentBytes(&near, length: 4, index: 3)
            e.setVertexBytes(&p, length: MemoryLayout<WorldPlace>.stride, index: 2)
            e.setFragmentBytes(&shown, length: 4, index: 2)
        }
        switch pass {
        case .solid where share == 1, .fading where share < 1:
            e.setRenderPipelineState(share == 1 ? solid : fading)
            for (n, how) in drawn {
                bind(n, how)
                e.setVertexBuffer(s.slice.buffer, offset: s.slice.offset, index: 3)
                e.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: floors[n].solid.count,
                    indexType: .uint32,
                    indexBuffer: s.slice.buffer,
                    indexBufferOffset: s.slice.offset + s.indices + floors[n].solid.lowerBound * 4
                )
            }
            if share < 1 { e.setRenderPipelineState(edge); cuts(e, s) { bind($0, $1, upTo: floors[$0].top) }; ground(
                e,
                frame,
                s,
                soil
            ) }
        case .fading:
            e.setRenderPipelineState(edge)
            cuts(e, s) { bind($0, $1, upTo: floors[$0].top) }
            ground(e, frame, s, soil)
        case .decal:
            // (before the vehicles and the journey's line: these stay clear)
            e.setRenderPipelineState(front)
            cuts(e, s) { bind($0, $1, upTo: floors[$0].top) }
        case .glass:
            e.setRenderPipelineState(glass)
            e.setVertexBuffer(s.slice.buffer, offset: s.slice.offset, index: 3)
            for (n, how) in drawn where how.back == 0 && !floors[n].glass.isEmpty {
                bind(n, how)
                e.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: floors[n].glass.count,
                    indexType: .uint32,
                    indexBuffer: s.slice.buffer,
                    indexBufferOffset: s.slice.offset + s.indices + floors[n].glass.lowerBound * 4
                )
            }
        default: break
        }
    }

    private func cuts(
        _ e: any MTLRenderCommandEncoder,
        _ s: Standing,
        _ bind: (Int, (shown: Float, back: Float)) -> Void
    ) {
        for (n, how) in drawn where how.back == 0 {
            guard let r = s.rims[n], r.count > 0 else { continue }
            bind(n, how)
            e.setVertexBuffer(r.buffer, offset: 0, index: 3)
            e.drawIndexedPrimitives(
                type: .triangle,
                indexCount: r.count,
                indexType: .uint32,
                indexBuffer: r.buffer,
                indexBufferOffset: r.indices
            )
        }
    }

    /// Which picture of the mask says where a level has no ground beside its floor; 0: it has none anywhere.
    private static func room(_ floors: [LevelMesh.Floor],
                             _ n: Int) -> Int32
    {
        floors[n]
            .room == nil ? 0 : Int32(1 + floors.count + floors[..<n].filter { $0.room != nil }.count)
    }

    private static func near(_ floors: [LevelMesh.Floor],
                             _ n: Int) -> Int32
    {
        Int32(1 + floors.count + floors.filter { $0.room != nil }.count + n)
    }

    /// The ground: of the level that is looked at what goes on beside its floor, cut open at its `top`, as far as its outline goes; and under the lowest floor one may look down to, so that there is one everywhere.
    private func ground(
        _ e: any MTLRenderCommandEncoder,
        _ frame: WorldFrame,
        _ s: Standing,
        _ pipeline: any MTLRenderPipelineState
    ) {
        let floors = s.scene.mesh.floors
        e.setRenderPipelineState(pipeline)
        for (n, how) in drawn where how.back == 0 {
            let f = floors[n], c = f.field.corner, all = frame.place(s.scene.frame, height: s.scene.sea)
            var shown = how.shown
            e.setFragmentBytes(&shown, length: 4, index: 2)
            func plane(_ z: Double, _ slices: SIMD4<Int32>, back: Float) {
                var p = all, slices = slices
                p.offset += SIMD3(Float(c.x) * all.scale, Float(c.y) * all.scale, Float(z) * all.rise)
                (p.a, p.b, p.c) = (Float(f.field.size.x) * all.scale, Float(f.field.size.y) * all.scale, back)
                e.setVertexBytes(&p, length: MemoryLayout<WorldPlace>.stride, index: 2)
                e.setFragmentBytes(&slices, length: 16, index: 3)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            // (over the street it is the street's: it lies under all of them)
            let at = f.id <= 0 ? n : floors.firstIndex { $0.id == 0 }, back = how.back + (at == n ? 0 : 0.25),
                g = at.map { floors[$0] } ?? f
            let deep = ([g.soil - 1.5] + (at == n ? f.under.map { floors[$0].soil - 0.05 } : [])).min()!
            plane(deep, SIMD4(Int32(1 + n), 0, Int32(LevelTone.soil.rawValue), 0), back: 0.45)
            if let at { plane(
                g.top,
                SIMD4(Int32(1 + n), Self.room(floors, at), Int32(LevelTone.earth.rawValue), f.id < 0 ? 1 : 0),
                back: back
            ) }
        }
    }

    var numbers: (bytes: Int, triangles: Int, floors: Int) { (
        standing
            .map { $0.slice.bytes + $0.mask.allocatedSize + $0.rims.values.reduce(0) { $0 + $1.buffer.length } } ?? 0,
        triangles,
        standing?.scene.levels.count ?? 0
    ) }
}
