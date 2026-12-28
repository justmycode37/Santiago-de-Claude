import CoreLocation
import Metal
import simd

/// The buildings people know, modelled by hand (`apps/ios/docs/landmarks.md`): each stands in the place of the plain ones it names.
final class LandmarkPart: WorldPart {
    typealias Files = @Sendable (_ name: String) -> Data?

    /// A level on the graphics chip.
    private struct Mesh { var slice: WorldArena.Slice, indices: Int, count: Int, narrow: Bool }
    private struct Model { var file: LandmarkFile, meshes: [Mesh?], place: Footprint? }
    private final class Standing {
        let entry: LandmarkIndex.Entry, frame: LocalFrame, stretch: SIMD2<Double>
        var model: Model?, fade = BuildingFade()
        /// The station whose levels were looked for under it, and which are.
        var opened: (id: Int, floors: UInt32) = (0, 0)
        var isLoading = false, isBroken = false, away = 0.0
        /// When there last was no room for it.
        var full = -Double.infinity
        init(_ e: LandmarkIndex.Entry) {
            (entry, frame, stretch) = (
                e,
                LocalFrame(e.origin),
                LandmarkFile.stretch(latitude: e.lat)
            )
        }
    }
    /// `Model` in the shader.
    struct Placing { var middle: SIMD4<Float>, scale: SIMD4<Float> }
    /// `Material` in the shader.
    private struct Tone { var colour: SIMD4<Float>, gloss: Float, course: Float, a: Float = 0, b: Float = 0 }
    private struct Draw { var it: Standing, mesh: Mesh, shown: Float, isCut: Bool }

    private let files: Files
    private var list: [Standing] = [], materials: [LandmarkIndex.Material] = []
    private var solid: (any MTLRenderPipelineState)?, fading: (any MTLRenderPipelineState)?, tones: (any MTLBuffer)?
    private var toned: WorldLook?, draws: [Draw] = []
    private weak var world: WorldContext?

    /// Points a landmark has to be high on the screen, and a level may be off.
    private static let smallest = 12.0, off = 0.6

    /// - Parameter files: nil: the app's
    init(files: Files? = nil) {
        (self.files, isApp) = (files ?? Self.bundled, files == nil)
    }
    private let isApp: Bool
    /// The list of those in the app: the land, the stations and the landmarks themselves read it once between them, away from the main thread.
    nonisolated static let app = bundled("landmarks.json").flatMap { try? LandmarkIndex($0) }
    /// Where the decks of its bridges end on the land: `BridgePart` has their roads go on from there.
    nonisolated static let ends = app?.ends ?? [:]

    /// From the app: `Resources/Landmarks`.
    nonisolated static let bundled: Files = { name in
        let p = name.split(separator: ".").map(String.init)
        guard p.count == 2 else { return nil }
        // (the film of the tour is made outside the app: `TourFilmTests`)
        if let folder = ProcessInfo.processInfo
            .environment["SANTIAGO_LANDMARKS"]
        {
            return try? Data(contentsOf: URL(filePath: folder).appending(path: name))
        }
        return (Bundle.main.url(forResource: p[0], withExtension: p[1]) ?? Bundle.main.url(
            forResource: p[0],
            withExtension: p[1],
            subdirectory: "Landmarks"
        )).flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }
    }

    func build(_ gpu: WorldGPU) async throws {
        async let index = Self.index(isApp ? nil : files)
        let l = try await gpu.library(LandmarkShader.source)
        async let solid = gpu.pipeline(l, "landmarkVertex", "landmarkFragment"), fading = gpu.pipeline(
            l,
            "landmarkVertex",
            "landmarkFading"
        )
        (self.solid, self.fading) = try await (solid, fading)
        guard let index = try await index else { return }
        materials = Array(index.materials.prefix(128))
        list = index.landmarks.map(Standing.init)
    }

    @concurrent private nonisolated static func index(_ files: Files?) async throws -> LandmarkIndex? {
        guard let files else { return app }
        return try files("landmarks.json").map { try LandmarkIndex($0) }
    }

    /// The materials' tones for light, dark or pictures from above. A buffer of its own each time: the last frame may still read the old one.
    private func tone(_ look: WorldLook, _ gpu: WorldGPU) {
        guard toned != look else { return }
        toned = look
        var all = [Tone](repeating: Tone(colour: SIMD4(0.8, 0.8, 0.8, 1), gloss: 0, course: 0), count: 128)
        for (i, m) in materials.enumerated() {
            let c = LandmarkIndex.Material
                .rgb(look.satellite ? m.satellite : look.isDark ? m.dark : m.light) ?? SIMD3(repeating: 0.8)
            // Drawn, a landmark is built of what its neighbours are built of: stone and roofs take the houses' two tones, a joint or a frame a little lighter or darker.
            let grey = ((LandmarkIndex.Material.rgb(m.light) ?? SIMD3(repeating: 0.8)) * SIMD3(0.3, 0.59, 0.11)).sum()
            let plain = !look.satellite && grey > 0.86
            all[i] = Tone(
                colour: SIMD4(
                    plain ? SIMD3(repeating: min(1.03, 1 + (grey - 0.935) * 0.6)) : look
                        .satellite ? c : SIMD3(repeating: (c * SIMD3(
                            0.3,
                            0.59,
                            0.11
                        )).sum()),
                    1
                ),
                gloss: m.gloss,
                course: m.course,
                a: plain ? 1 : 0,
                b: look.satellite ? 0 : Float((LandmarkIndex.ways.firstIndex(of: m.name) ?? -1) + 1)
            )
        }
        tones = gpu.device.makeBuffer(
            bytes: all,
            length: all.count * MemoryLayout<Tone>.stride,
            options: .storageModeShared
        )
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        self.world = world
        draws.removeAll(keepingCapacity: true)
        guard !list.isEmpty else { return false }
        tone(world.look, world.gpu)
        let now = frame.time
        var moving = false
        for s in list {
            let at = SIMD2(s.frame.x - frame.anchor.x, frame.anchor.y - s.frame.y) / frame.anchor.metre,
                box = s.entry.box(s.model?.file)
            let low = SIMD3(at.x + box.low.x, at.y + box.low.y, frame.up(box.low.z)), high = SIMD3(
                at.x + box.high.x,
                at.y + box.high.y,
                frame.up(box.high.z)
            )
            s.away = max(1, simd_distance(simd_clamp(frame.eye, low, high), frame.eye))
            let tall = Double(s.entry.top - s.entry.foot) * frame.focal / s.away, stands = s.fade.level != nil
            guard !s.isBroken, tall >= Self.smallest * (stands ? 0.85 : 1) else {
                // (too small to be missed: it goes, and the plain one is back in the same frame)
                if stands { leave(s, world) }
                continue
            }
            guard let model = s.model else { load(s, nil, world); continue }
            let best = level(s, model.file, frame)
            if model.meshes[best] == nil { load(s, best, world) }
            // The wanted level, or for now the nearest to it that is there.
            guard let l = model.meshes.indices.filter({ model.meshes[$0] != nil })
                .min(by: { abs($0 - best) < abs($1 - best) }) else { continue }
            if !stands {
                // At once, not in a fade: it takes the plain one's place in this very frame.
                s.fade = BuildingFade(at: Self.name(l))
                world.replace(s.entry.replaces, by: s.entry.covers(model.place))
            } else { s.fade.go(to: Self.name(l), at: now) }
            let changes = s.fade.isMoving(now)
            if !changes, best == model.meshes.count - 1, l == best { keep(s, world) { $0 == best } }
            moving = moving || changes
            guard frame.sees(low: low, high: high) else { continue }
            // (the station's hall goes whole when a level under it is looked at)
            if let o = world.opening, s.opened.id != o.id, let place = model.place { open(s, place, o) }
            let isCut = world.isCut(low, high),
                left = isCut && s.opened.id == world.opening?.id ? world.cut?.shown(s.opened.floors) : 1
            guard let left else { continue }
            let t = Float(s.fade.share(now))
            func draw(_ l: BuildingLevel?, _ shown: Float) {
                guard let l, l.rawValue < model.meshes.count, let m = model.meshes[l.rawValue] else { return }
                draws.append(Draw(it: s, mesh: m, shown: left == 1 ? shown : left, isCut: isCut))
                world.triangles += m.count / 3
                world.calls += 1
            }
            draw(s.fade.level, changes ? t : 1)
            if changes { draw(s.fade.before, t - 1) }
        }
        return moving
    }

    private func open(_ s: Standing, _ place: Footprint, _ o: WorldOpening) {
        s.opened = (o.id, 0)
        Task { [weak self] in
            let floors = await Self.floors(place, o)
            guard s.opened.id == o.id else { return }
            s.opened.floors = floors
            self?.world?.feed.arrived()
        }
    }
    @concurrent private nonisolated static func floors(_ place: Footprint,
                                                       _ o: WorldOpening) async -> UInt32
    {
        place.floors(by: o)
    }

    private static func name(_ l: Int) -> BuildingLevel {
        BuildingLevel(rawValue: min(l, 2)) ?? .far
    }

    /// The coarsest level that is not seen to be off.
    private func level(_ s: Standing, _ f: LandmarkFile, _ frame: WorldFrame) -> Int {
        let last = min(f.levels.count, 3) - 1, now = s.fade.level?.rawValue
        for l in stride(from: last, to: 0, by: -1) {
            // (the one it has stays a little longer)
            let most = Self.off * (now.map { $0 >= l ? 1.1 : 0.9 } ?? 1)
            if Double(f.levels[l].error) * frame.focal / s.away <= most { return l }
        }
        return 0
    }

    private func leave(_ s: Standing, _ world: WorldContext) {
        s.fade = BuildingFade()
        world.replace(s.entry.replaces, false)
        guard let m = s.model else { return }
        for mesh in m.meshes { if let mesh { world.gpu.arena.give(mesh.slice, after: world.gpu.ring.frame) } }
        s.model = nil
    }

    /// Unpacks a level away from the main thread; the coarsest one first, which is there at once. - Parameter l: nil: the file, too
    private func load(_ s: Standing, _ l: Int?, _ world: WorldContext) {
        guard !s.isLoading, ProcessInfo.processInfo.systemUptime - s.full > world.gpu.arena.pause else { return }
        s.isLoading = true
        let files: Files = files, known = s.model?.file, name = s.entry.id + ".slm"
        Task { [weak self, weak world] in
            let out = await Self.open(name, files, known, l)
            s.isLoading = false
            guard let self, let world else { return }
            guard let (file, level, vertices, indices, place) = out
            else { s.isBroken = true; if s.fade.level != nil { leave(
                s,
                world
            ) }; return }
            if s.model == nil { s.model = Model(
                file: file,
                meshes: Array(repeating: nil, count: min(file.levels.count, 3)),
                place: place
            ) }
            guard s.model?.meshes[level] == nil else { return }
            let size = vertices.count * MemoryLayout<LandmarkVertex>.stride, narrow = file.isNarrow(level)
            guard let slice = world.gpu.arena.take(size + indices.count * (narrow ? 2 : 4))
            else { s.full = ProcessInfo.processInfo.systemUptime; world.feed.arrived(); return }
            vertices.withUnsafeBytes { slice.contents.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            if narrow {
                let to = (slice.contents + size).bindMemory(to: UInt16.self, capacity: indices.count)
                for i in indices.indices { to[i] = UInt16(truncatingIfNeeded: indices[i]) }
            } else { indices.withUnsafeBytes { (slice.contents + size).copyMemory(
                from: $0.baseAddress!,
                byteCount: $0.count
            ) } }
            s.model?.meshes[level] = Mesh(slice: slice, indices: size, count: indices.count, narrow: narrow)
            world.feed.arrived()
        }
    }

    @concurrent private nonisolated static func open(_ name: String, _ files: Files, _ known: LandmarkFile?,
                                                     _ l: Int?) async -> (
        LandmarkFile,
        Int,
        [LandmarkVertex],
        [UInt32],
        Footprint?
    )? {
        guard let file = known ?? files(name).flatMap({ try? LandmarkFile($0) }) else { return nil }
        let level = l ?? min(file.levels.count, 3) - 1
        guard let (v, i) = try? file.level(level), !v.isEmpty, !i.isEmpty else { return nil }
        return (file, level, v, i, known == nil ? file.footprint(v, i) : nil)
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid || pass == .fading, let solid, let fading, let tones else { return }
        var isSet = false
        for d in draws where (d.shown != 1 || d.isCut) == (pass == .fading) {
            guard let f = d.it.model?.file else { continue }
            if !isSet {
                e.setRenderPipelineState(pass == .solid ? solid : fading)
                e.setVertexBuffer(tones, offset: 0, index: 5)
                isSet = true
            }
            var place = frame.place(d.it.frame, height: Double(f.foot)), shown = d.shown
            var model = Placing(
                middle: SIMD4(f.middle.x, f.middle.y, f.middle.z - f.foot, 0),
                scale: SIMD4(Float(d.it.stretch.x), Float(d.it.stretch.y), f.step, d.it.entry.bridge == true ? 1 : 0)
            )
            e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
            e.setVertexBytes(&model, length: MemoryLayout<Placing>.stride, index: 3)
            e.setVertexBuffer(d.mesh.slice.buffer, offset: d.mesh.slice.offset, index: 4)
            if pass == .fading { e.setFragmentBytes(&shown, length: 4, index: 2) }
            e.drawIndexedPrimitives(
                type: .triangle,
                indexCount: d.mesh.count,
                indexType: d.mesh.narrow ? .uint16 : .uint32,
                indexBuffer: d.mesh.slice.buffer,
                indexBufferOffset: d.mesh.slice.offset + d.mesh.indices
            )
        }
    }

    /// Levels that are not drawn now go; all of them when nobody sees the world.
    func shrink() {
        guard let world else { return }
        guard world.isSeen else {
            for s in list where s.model != nil { leave(s, world) }
            draws = []
            return
        }
        for s in list { keep(s, world) { $0 == s.fade.level?.rawValue || $0 == s.fade.before?.rawValue } }
    }

    /// The other levels go.
    private func keep(_ s: Standing, _ world: WorldContext, _ which: (Int) -> Bool) {
        guard let all = s.model?.meshes else { return }
        for (i, mesh) in all.enumerated() where !which(i) {
            if let mesh { world.gpu.arena.give(mesh.slice, after: world.gpu.ring.frame); s.model?.meshes[i] = nil }
        }
    }
}
