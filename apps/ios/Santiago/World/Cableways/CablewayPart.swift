import CoreLocation
import Metal
import QuartzCore
import simd

/// The cableways: masts, ropes and the wheels these go round (`CablewayMesh`). All round the camera is one piece, made away from the main thread and made anew when the camera has gone on; which masts and which
/// pieces of rope are in the picture is chosen in each frame, so that all of it takes four draws, however many lines there are.
///
/// Nothing of it needs the land: a rope's height is above the sea, and every foot goes some metres into the ground.
final class CablewayPart: WorldPart {
    /// What is there of a neighbourhood.
    private final class Standing {
        let mesh: CablewayMesh, slice: WorldArena.Slice, corners: Int
        init(_ m: CablewayMesh, _ s: WorldArena.Slice, corners: Int) {
            (mesh, slice, self.corners) = (m, s, corners)
        }
    }
    private let ropes: CablewayRopes
    private var solid: [any MTLRenderPipelineState] = [], fading: [any MTLRenderPipelineState] = [],
                rope: (any MTLRenderPipelineState)?
    private var standing: Standing?, isMaking = false, triedAt = -Double.infinity, era = 0
    /// How much of it is there, 0…1; and how near the smallest parts are seen now, as a share of `Self.near`.
    private var shown = 0.0, detail = 1.0
    /// The beams and the pieces of rope in the picture: square ones, round ones, square ones that fade with the distance, ropes.
    private var chosen: [[UInt32]] = Array(repeating: [], count: 4), places: [Int?] = Array(repeating: nil, count: 4)
    /// `own` and `shut` of each line of what is there, and for which one and which lifts they were looked up; and how much there is of ropes with a line of their own, those of drag lifts last.
    private var flags: [UInt32] = [], flagged: (builds: Int, lifts: Int)?, ropesThere = SIMD2<Float>(1, 1)
    private var ring: (any MTLBuffer)?, place = WorldPlace(offset: .zero, scale: 1, rise: 1), marks: Float = 0
    private weak var world: WorldContext?
    /// For the tests: how many neighbourhoods were made.
    private(set) var builds = 0
    /// How many of them came to be there.
    private var written = 0

    /// Metres from the eye they are seen to, and those of lighter land; and the smallest parts of a mast (`CablewayMesh.near`: some from further, some from nearer).
    static let far = (all: 7000.0, light: 4000.0), near = (all: 900.0, light: 500.0)
    /// Metres from which on a cableway is also the line a map has for it, more and more; that goes on until the ground's picture has one (`GroundPages.painted`), some 14 km on most phones and never further than this.
    static let marked = 1500.0, most3D = 15_000.0
    /// Metres a cableway may lie above the land in the middle of the map.
    private static let highest = 3500.0
    /// How much is there of the line the ski map has for a lift (`SportMapLayer`), by the map's zoom: from afar it lies on the land and the ropes are not drawn, from near these are there and it is not (`isSlim`: those of drag lifts, seen from nearer only).
    /// Both at once are two lines side by side, so half a step of zoom is all it takes.
    /// - Parameter rise: how far the land has grown out of the map (`WorldFrame.rise`): right before it is flat, where no cableway is drawn, the line is there again
    nonisolated static func line(at zoom: Double, isSlim: Bool, rise: Double = 1) -> Double {
        let t = min(
            1,
            max(0, (zoom - (isSlim ? 15.5 : 13.5)) / 0.5)
        ); return max(1 - t * t * (3 - 2 * t), 1 - min(1, rise / 0.05))
    }
    /// How much there is of the ropes of a closed lift.
    nonisolated static let closed = 0.3
    /// Beside the number of a chunk of rope or a beam that is drawn: the ski map has a line for it, and the lift is closed.
    nonisolated static let own: UInt32 = 1 << 31, shut: UInt32 = 1 << 30
    nonisolated static let sides = 8
    /// The share of the way to where a mast ends on which nothing of it fades.
    nonisolated static let solidly = 0.7
    /// Metres the camera goes on before it is made anew.
    static let hop = 1200.0
    /// Triangles of it at most: with more the smallest parts are seen from nearer only.
    static let most = 36_000
    private static let fade = 0.3

    init(_ ropes: CablewayRopes = .shared) {
        self.ropes = ropes
    }

    func build(_ gpu: WorldGPU) async throws {
        async let loaded: Void = ropes.load()
        let l = try await gpu.library(CablewayShader.source)
        async let box = gpu.pipeline(l, "cablewayBox", "cablewayFragment"), tube = gpu.pipeline(
            l,
            "cablewayTube",
            "cablewayFragment"
        )
        async let boxFading = gpu.pipeline(l, "cablewayBox", "cablewayFading"), tubeFading = gpu.pipeline(
            l,
            "cablewayTube",
            "cablewayFading"
        )
        async let rope = gpu.pipeline(l, "ropeVertex", "ropeFragment", blend: .over)
        (solid, fading, self.rope) = try await ([box, tube], [boxFading, tubeFading], rope)
        await loaded
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        for i in chosen.indices { chosen[i].removeAll(keepingCapacity: true); places[i] = nil }
        self.world = world
        guard let index = ropes.index, !solid.isEmpty else { return false }
        let far = world.quality.isLight ? Self.far.light : Self.far.all, k = frame.anchor.metre, eye = SIMD2(
            frame.anchor.x + frame.eye.x * k,
            frame.anchor.y - frame.eye.y * k
        )
        // (the land in the middle of the map is as high as the plane: mountains round a valley come that much closer to the eye)
        let marks = min(Self.most3D, GroundPages.painted(frame, sharp: (world.ground as? LandPart)?.picture.sharp ?? 2))
        guard frame.rise > 0, frame.eye.z < marks + Self.highest else { return false }
        let gone = standing.map { simd_distance(SIMD2($0.mesh.frame.x, $0.mesh.frame.y), eye) / k } ?? .infinity
        if gone > Self.hop, !isMaking, frame.time - triedAt > 0.5 { make(
            index,
            frame.anchor.place(SIMD2(frame.eye.x, frame.eye.y)),
            frame.time,
            world
        ) }
        // (what is still there of another neighbourhood is out of sight; so is what lies on the flat map)
        let goal = gone < marks + Self.hop ? 1.0 : 0, step = min(frame.step, 0.05) / Self.fade
        let isMoving = shown != goal
        shown = goal > shown ? min(goal, shown + step) : max(goal, shown - step)
        guard shown > 0, let s = standing else { return isMoving || isMaking }
        if flagged?.lifts != ropes.version || flagged?.builds != written {
            flags = s.mesh.lines.map { l in ropes.lifts[l.number].map { Self.own | ($0 ? Self.shut : 0) } ?? 0 }
            flagged = (written, ropes.version)
        }
        ropesThere = SIMD2(
            Float(1 - Self.line(at: frame.zoom, isSlim: false, rise: frame.rise)),
            Float(1 - Self.line(at: frame.zoom, isSlim: true, rise: frame.rise))
        )
        choose(
            s.mesh,
            frame,
            far: far,
            marks: marks,
            near: (world.quality.isLight ? Self.near.light : Self.near.all) * detail
        )
        var triangles = 0
        for i in chosen.indices where !chosen[i].isEmpty {
            guard let r = world.gpu.ring.room(chosen[i].count, of: UInt32.self) else { continue }
            chosen[i].withUnsafeBufferPointer { r.values.update(from: $0.baseAddress!, count: $0.count) }
            places[i] = r.offset
            triangles += chosen[i].count * Self.triangles[i]
            world.calls += 1
        }
        ring = world.gpu.ring.buffer
        world.triangles += triangles
        // As fine as there is room for, a little more or less in each frame.
        let wanted = triangles > Self.most ? max(0.25, detail * 0.94) : triangles < Self.most * 3 / 4 ? min(
            1,
            detail * 1.02
        ) : detail
        let isSettling = wanted != detail
        detail = wanted
        return isMoving || isSettling
    }
    private static let triangles = [12, sides * 3, 12, CablewayMesh.chunk * 2]

    private func choose(_ m: CablewayMesh, _ frame: WorldFrame, far: Double, marks: Double, near: Double) {
        place = frame.place(m.frame, height: m.base)
        (place.a, place.b, self.marks) = (Float(near), Float(far), Float(marks))
        let k = Double(place.scale), at = SIMD3<Double>(place.offset), rise = Double(place.rise), eye = frame.eye
        for (n, l) in m.lines.enumerated() {
            // (a line that is out of the picture is one question, however long it is)
            let low = SIMD3(Double(l.low.x) * k, Double(l.low.y) * k, Double(l.low.z) * rise) + at, high = SIMD3(
                Double(l.high.x) * k,
                Double(l.high.y) * k,
                Double(l.high.z) * rise
            ) + at
            let away = simd_length(simd_max(simd_max(low, -high), .zero)),
                most = l.isSlim ? far * CablewayMesh.slim : far
            // (no map marks a drag lift but the ski map)
            let flag = flags[n], hasMark = !l.mark.isEmpty && (!l.isSlim || flag != 0),
                there = flag == 0 ? 1 : l.isSlim ? ropesThere.y : ropesThere.x
            guard there > 0, away < (hasMark ? marks : most),
                  frame.sees(low: eye + low, high: eye + high) else { continue }
            if away < most {
                // (they come and go with their ropes)
                for t in m.masts[l.masts] { choose(
                    t,
                    k,
                    at,
                    rise,
                    frame,
                    far: most,
                    near: near,
                    there < 1 ? Self.own : 0
                ) }
                for i in l.ropes { choose(m, i, k, at, rise, frame, from: 0, to: most, flag) }
            }
            if hasMark { for i in l.mark { choose(
                m,
                i,
                k,
                at,
                rise,
                frame,
                from: Self.marked * (l.isSlim ? CablewayMesh.slim : 1),
                to: marks,
                flag
            ) } }
        }
    }
    @inline(__always) private func choose(
        _ t: CablewayMesh.Mast,
        _ k: Double,
        _ at: SIMD3<Double>,
        _ rise: Double,
        _ frame: WorldFrame,
        far: Double,
        near: Double,
        _ flag: UInt32
    ) {
        let p = SIMD3(Double(t.x) * k + at.x, Double(t.y) * k + at.y, 0), low = Double(t.low) * rise + at.z,
            high = Double(t.high) * rise + at.z, wide = Double(t.wide) * k, eye = frame.eye
        let up = max(0, low, -high), away = (p.x * p.x + p.y * p.y + up * up).squareRoot(), end = min(
            far,
            Double(t.reach)
        )
        guard away < end, frame.sees(
            low: eye + SIMD3(p.x - wide, p.y - wide, low),
            high: eye + SIMD3(p.x + wide, p.y + wide, high)
        ) else { return }
        if flag != 0 {
            for i in t.plain { chosen[2].append(UInt32(i) | flag) }
        } else if away < min(near * t.near, end * Self.solidly) {
            chosen[0].append(contentsOf: UInt32(t.boxes.lowerBound) ..< UInt32(t.boxes.upperBound))
            chosen[1].append(contentsOf: UInt32(t.rounds.lowerBound) ..< UInt32(t.rounds.upperBound))
        } else {
            chosen[shown == 1 && away < end * Self.solidly ? 0 : 2]
                .append(contentsOf: UInt32(t.plain.lowerBound) ..< UInt32(t.plain.upperBound))
        }
    }
    @inline(__always) private func choose(
        _ m: CablewayMesh,
        _ i: Int,
        _ k: Double,
        _ at: SIMD3<Double>,
        _ rise: Double,
        _ frame: WorldFrame,
        from: Double,
        to: Double,
        _ flag: UInt32
    ) {
        let c = m.chunks[i], p = SIMD3(Double(c.x) * k + at.x, Double(c.y) * k + at.y, Double(c.z) * rise + at.z),
            r = Double(c.reach) * k, away = simd_length(p)
        guard away + r > from, away - r < to,
              frame.sees(low: frame.eye + p - r, high: frame.eye + p + r) else { return }
        chosen[3].append(UInt32(i) | flag)
    }

    /// Makes what is round the camera, away from the main thread.
    private func make(_ index: CablewayIndex, _ eye: CLLocationCoordinate2D, _ now: Double, _ world: WorldContext) {
        (isMaking, triedAt) = (true, now)
        builds += 1
        let gpu = world.gpu, feed = world.feed, middle = LocalFrame(eye)
        // (as far as the camera may go before it is made anew, and as long as that may take)
        let near = Self.far.all + 2 * Self.hop, far = Self.most3D + 2 * Self.hop
        Task { [weak self, era] in
            let m = await Self.made(index, eye, near, far)
            guard let self else { return }
            // (given up meanwhile: another one may be in the making)
            guard era == self.era else { return }
            isMaking = false
            if let new = Self.write(m, gpu) {
                if let old = standing {
                    gpu.arena.give(old.slice, after: gpu.ring.frame)
                    // (what comes instead of something else is not there at once)
                    if simd_distance(SIMD2(old.mesh.frame.x, old.mesh.frame.y), SIMD2(middle.x, middle.y)) / middle
                        .metre > Self.most3D { shown = 0 }
                }
                standing = new
                written += 1
            }
            feed.arrived()
        }
    }
    @concurrent private nonisolated static func made(
        _ index: CablewayIndex,
        _ eye: CLLocationCoordinate2D,
        _ near: Double,
        _ far: Double
    ) async -> CablewayMesh {
        mesh(index, eye, near: near, far: far)
    }
    /// All of what is near, and the marks of what is far.
    nonisolated static func mesh(
        _ index: CablewayIndex,
        _ eye: CLLocationCoordinate2D,
        near: Double = 9_400,
        far: Double = 17_400
    ) -> CablewayMesh {
        let all = index.near(eye, far), own = Set(index.near(eye, near)), thin = Set(index.near(
            eye,
            near * CablewayMesh.slim + 1_600
        ))
        func isSlim(_ i: Int) -> Bool {
            CablewayMesh.isSlim(index.file.lines[i].kind)
        }
        return CablewayMesh(
            index,
            all.filter { own.contains($0) && (!isSlim($0) || thin.contains($0)) },
            far: all
                .filter { isSlim($0) ? !thin.contains($0) && index.file.lines[$0].kind == .drag : !own.contains($0) },
            halls: index.halls.filter { simd_length(LocalFrame(eye).metres($0.middle)) < near },
            round: LocalFrame(eye)
        )
    }
    /// - Returns: nil when there is no room: then what was there stays, and it is tried again
    private static func write(_ m: CablewayMesh, _ gpu: WorldGPU) -> Standing? {
        let beams = m.beams.count * MemoryLayout<CablewayMesh.Beam>.stride,
            corners = m.corners.count * MemoryLayout<CablewayMesh.Corner>.stride
        guard let slice = gpu.arena.take(max(16, beams + corners)) else { return nil }
        m.beams.withUnsafeBytes { if let from = $0.baseAddress { slice.contents.copyMemory(
            from: from,
            byteCount: $0.count
        ) } }
        m.corners.withUnsafeBytes { if let from = $0.baseAddress { (slice.contents + beams).copyMemory(
            from: from,
            byteCount: $0.count
        ) } }
        return Standing(m, slice, corners: beams)
    }

    func shrink() {
        guard let world, !world.isSeen || chosen.allSatisfy(\.isEmpty) else { return }
        if let s = standing { world.gpu.arena.give(s.slice, after: world.gpu.ring.frame) }
        (standing, shown, era, isMaking) = (nil, 0, era + 1, false)
        for i in chosen.indices { (chosen[i], places[i]) = ([], nil) }
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard let s = standing, let ring else { return }
        func draw(_ list: Int, _ pipeline: any MTLRenderPipelineState, from: Int, _ vertices: Int) {
            guard let at = places[list] else { return }
            var place = place, shown = Float(shown)
            // (ropes have no smallest parts, but marks)
            if list == 3 { place.a = marks }
            e.setRenderPipelineState(pipeline)
            e.setVertexBytes(&ropesThere, length: MemoryLayout<SIMD2<Float>>.stride, index: 5)
            e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
            e.setVertexBuffer(s.slice.buffer, offset: s.slice.offset + from, index: 3)
            e.setVertexBuffer(ring, offset: at, index: 4)
            e.setFragmentBytes(&shown, length: 4, index: 2)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices, instanceCount: chosen[list].count)
        }
        switch pass {
        case .solid where shown == 1, .fading where shown < 1:
            let p = pass == .solid ? solid : fading
            draw(0, p[0], from: 0, Self.triangles[0] * 3)
            draw(1, p[1], from: 0, Self.triangles[1] * 3)
            if pass == .fading { draw(2, p[0], from: 0, Self.triangles[2] * 3) }
        case .fading: draw(2, fading[0], from: 0, Self.triangles[2] * 3)
        case .glass: if let rope { draw(3, rope, from: s.corners, Self.triangles[3] * 3) }
        default: break
        }
    }

    /// What there is, and what of it is in the picture.
    var numbers: (masts: Int, beams: Int, triangles: Int, draws: Int, bytes: Int) {
        (
            standing?.mesh.masts.count ?? 0,
            chosen[0].count + chosen[1].count + chosen[2].count,
            zip(chosen, Self.triangles).reduce(0) { $0 + $1.0.count * $1.1 },
            places.count { $0 != nil },
            standing?.slice.bytes ?? 0
        )
    }
}

/// The app's cableways, read once: for what is drawn of them, and for what hangs on them.
final class CablewayRopes {
    /// (another one only where no app is round this: the tour's film)
    static var shared = CablewayRopes()
    private(set) var index: CablewayIndex?
    /// The cableways the ski map draws a line for, by their numbers, and whether they are closed; and another number whenever these are others.
    var lifts: [Int: Bool] = [:] { didSet { if lifts != oldValue { version += 1 } } }
    private(set) var version = 0
    /// These, of the ski map's lifts as they are known by their ropes. Of two on one rope an open one is enough. Where a journey goes the ropes stay from afar too: its own line hangs on them.
    nonisolated static func lifts(_ all: [(line: Int, isClosed: Bool)], along journeys: Set<Int>) -> [Int: Bool] {
        var out: [Int: Bool] = [:]
        for l in all where !journeys.contains(l.line) { out[l.line] = l.isClosed && out[l.line] != false }
        return out
    }
    /// How high a cabin that is only a mark stands there: hung on its rope, or, as far as the ski map's line on the land is there instead of that, on the land; and how much of it is on the rope, 0…1. nil: no rope is known there.
    func stand(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, zoom: Double, rise: Double,
               land: () -> Double?) -> (sea: Double, hangs: Double)?
    {
        guard let index, let hung = index.floor(at: c, toward: toward) else { return nil }
        let there = lifts[hung.line] == nil ? 1 : 1 - CablewayPart.line(
            at: zoom,
            isSlim: CablewayMesh.isSlim(index.file.lines[hung.line].kind),
            rise: rise
        )
        guard there < 1, let ground = land() else { return (hung.sea, 1) }
        return (ground + (hung.sea - ground) * there, there)
    }
    private var reading: Task<CablewayIndex?, Never>?
    private let file: @Sendable () -> CablewayFile?, halls: @Sendable () -> [CablewayHall],
                feet: @Sendable () -> CablewayFeet

    init(
        file: @escaping @Sendable () -> CablewayFile? = { CablewayFile.app() },
        halls: @escaping @Sendable () -> [CablewayHall] = { CablewayHall.app() },
        feet: @escaping @Sendable () -> CablewayFeet = { CablewayFeet.app() }
    ) {
        (self.file, self.halls, self.feet) = (file, halls, feet)
    }

    func load() async {
        let task = reading ?? Task { await Self.open(file, halls, feet) }
        reading = task
        index = await task.value
    }
    @concurrent private nonisolated static func open(
        _ file: @Sendable () -> CablewayFile?,
        _ halls: @Sendable () -> [CablewayHall],
        _ feet: @Sendable () -> CablewayFeet
    ) async -> CablewayIndex? {
        file().map { CablewayIndex($0, halls: halls(), feet: feet()) }
    }
}
