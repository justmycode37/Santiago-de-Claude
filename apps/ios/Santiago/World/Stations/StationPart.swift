import CoreLocation
import Metal
import simd

/// All railway stations as solid things: `apps/ios/docs/world-stations.md`.
final class StationPart: WorldPart, WorldRails {
    /// One station on the graphics chip.
    private final class Standing {
        let row: Int, frame: LocalFrame, level: Double, slice: WorldArena.Slice, mesh: Head
        var fades: [StationFade], aways: [Double], away = Double.infinity, isUp = false, wanted = 0.0, began = 0.0
        /// Of what lies on the land: which land that was, and whether something is left out until its own comes (then also how many tiles were known not to exist).
        var land: [TileKey] = [], news = -1, isPart = false, absent = 0
        /// How much higher it counts as being than the land that hides it: more while the land there is only roughly known.
        var before = Float(StationPart.before)
        /// Where its own houses and roofs are.
        var place: Footprint?
        /// nil for stops: a tram's rails lie in the street.
        let rails: StationRails?
        init(row: Int, frame: LocalFrame, level: Double, slice: WorldArena.Slice, mesh: Head, rails: StationRails?) {
            (self.row, self.frame, self.level, self.slice, self.mesh, self.rails) = (
                row,
                frame,
                level,
                slice,
                mesh,
                rails
            )
            fades = mesh.pieces.map { _ in StationFade() }
            aways = mesh.pieces.map { _ in .infinity }
        }
    }
    /// What stays of a mesh once its numbers are in the buffer.
    nonisolated private struct Head: Sendable {
        let step: Float, pieces: [WorldStationMesh.Piece], aside: WorldStationMesh.Piece, triangles: [SIMD3<Int32>]
        let wells: Range<Int>, tails: Range<Int>, letters: Range<Int>, glass: Range<Int>, wires: Range<Int>,
            panes: Range<Int>
        let indices: Int, mouths: Int, bytes: Int
        init(_ m: WorldStationMesh) {
            (step, pieces, aside, wells, tails, letters, glass, wires, panes) = (
                m.step,
                m.pieces,
                m.aside,
                m.wells,
                m.tails,
                m.letters,
                m.glass,
                m.wires,
                m.panes
            )
            triangles = m.pieces.map { SIMD3(
                Int32($0.spans[0].count / 3),
                Int32($0.spans[1].count / 3),
                Int32($0.spans[2].count / 3)
            ) }
            func up(_ v: Int) -> Int {
                (v + 255) / 256 * 256
            }
            indices = up(m.vertices.count * MemoryLayout<StationVertex>.stride)
            mouths = up(indices + m.indices.count * 4)
            bytes = mouths + max(1, m.mouths.count) * MemoryLayout<StationMouth>.stride
        }
    }

    /// What is read before the first frame, away from the main thread.
    nonisolated private struct Read: Sendable {
        let file: StationFile
        /// Buildings a landmark may stand for.
        let apart: Set<UInt64>
        /// Landmarks' bridges that have their rails themselves.
        let carriers: [LandmarkIndex.Entry]
        /// The surveyed buildings each station draws itself.
        let keys: [Int: [UInt64]]
    }
    private let source: @Sendable () -> StationFile?, landmarks: @Sendable () -> Set<UInt64>
    private var read: Read?
    var file: StationFile? { read?.file }
    private let alphabet: StationAlphabet
    private var picture: (any MTLTexture)? { alphabet.picture }
    private var solid: (any MTLRenderPipelineState)?, fading: (any MTLRenderPipelineState)?,
                tail: (any MTLRenderPipelineState)?, well: (any MTLRenderPipelineState)?
    private var letter: (any MTLRenderPipelineState)?, glass: (any MTLRenderPipelineState)?,
                wire: (any MTLRenderPipelineState)?
    private var sheet: (any MTLRenderPipelineState)?, cover: (any MTLRenderPipelineState)?,
                shadow: (any MTLRenderPipelineState)?
    private var gpu: WorldGPU?
    private weak var world: WorldContext?

    private var standing: [Int: Standing] = [:], coming: Set<Int> = [], broken: Set<Int> = []
    private static let parallel = 3
    /// How large each is that has been made once, and when there last was no room for one.
    private var sizes: [Int: Int] = [:], full = -Double.infinity
    /// Those the land did not reach yet, or is not well enough known for, and which land that was (`LandStore.news`): they are tried again on another.
    private var early: [Int: Int] = [:]
    private(set) var bytes = 0
    /// Stops of trams, buses and boats, kept without heights: laid on the land, again when finer land has come, and seen from less far.
    private let onLand: Bool
    private var reach: Double { onLand ? 800 : StationDetail.reach.none }
    /// For films that cut a station open: takes out of its plan what stands in the way, before it is made.
    var cut: (@Sendable (inout WorldStationPlan, LocalFrame) -> Void)?
    /// What the clocks of those made from now on show: in films made frame by frame the time of their journey.
    var clock = (hour: 10, minute: 8)
    /// In a film the safety lines go round softly where a platform has a corner.
    var isFilm = false
    /// The same for the wires over the tracks: none when a film looks down through them.
    var hasWires = true
    /// Optional memory cap override and background-build hook for deterministic tests.
    var memoryLimit: Int?
    var beforeMake: (@Sendable (Int) async -> Void)?
    private var limit: Int { memoryLimit ?? (onLand ? 8 << 20 : 28 << 20) }
    /// How much higher than it is a station counts for what hides what (`forward` in the shader), at least: the land's mesh has the platforms
    /// in it, one slope with the tracks beside them, so it lies up to a platform's height over the ballast. What drives on the tracks takes the same.
    static let before = 1.25
    /// Stops wait for land that is at most this far off, metres.
    nonisolated private static let rough = 12.0

    init(
        file: @escaping @Sendable () -> StationFile? = { .bundled() },
        apart: @escaping @Sendable () -> Set<UInt64> = { StationPart.landmarks() },
        onLand: Bool = false,
        alphabet: StationAlphabet = StationAlphabet()
    ) {
        (source, landmarks, self.onLand, self.alphabet) = (file, apart, onLand, alphabet)
    }
    @concurrent nonisolated private static func open(
        _ file: @Sendable () -> StationFile?,
        _ apart: @Sendable () -> Set<UInt64>
    ) async -> Read? {
        file().map { f in Read(
            file: f,
            apart: apart(),
            carriers: (LandmarkPart.app?.landmarks ?? []).filter { $0.rails != nil },
            keys: Dictionary(grouping: f.own) { $0.row }.mapValues { $0.map(\.key) }
        ) }
    }

    /// The stops of trams, buses and boats.
    static func stops(_ alphabet: StationAlphabet = StationAlphabet()) -> StationPart {
        StationPart(
            file: { .bundled("stops") },
            apart: { [] },
            onLand: true,
            alphabet: alphabet
        )
    }

    /// What the landmarks in the app stand for.
    nonisolated static func landmarks() -> Set<UInt64> {
        guard let list = LandmarkPart.app else { return [] }
        return Set(list.landmarks.flatMap(\.replaces).map { BuildingMesh.key($0) }).subtracting([0])
    }

    /// Those of the landmarks' bridges with rails that are as near as a station reaches, in its metres.
    nonisolated static func carriers(_ all: [LandmarkIndex.Entry], _ r: StationFile.Row) -> [WorldStationMesh.Carrier] {
        all.compactMap { e in
            guard let rails = e.rails, let id = e.replaces.first else { return nil }
            let m = r.frame.metres(e.origin)
            return simd_length(m) < r.reach + Double(rails) ? .init(
                key: BuildingMesh.key(id),
                middle: SIMD2<Float>(m),
                reach: rails
            ) : nil
        }
    }

    func build(_ gpu: WorldGPU) async throws {
        async let library = gpu.library(GroundShader.source + StationShader.source),
                  drawn: Void = alphabet.make(gpu.device)
        async let opened = Self.open(source, landmarks)
        let l = try await library
        async let solid = gpu.pipeline(l, "stationVertex", "stationFragment"), fading = gpu.pipeline(
            l,
            "stationVertex",
            "stationFading"
        )
        async let tail = gpu.pipeline(l, "stationVertex", "stationTail", blend: .over), well = gpu.pipeline(
            l,
            "wellVertex",
            "wellFragment"
        )
        async let letter = gpu.pipeline(l, "letterVertex", "letterFragment", blend: .over), glass = gpu.pipeline(
            l,
            "stationVertex",
            "glassFragment",
            blend: .over
        )
        async let wire = gpu.pipeline(l, "wireVertex", "wireFragment", blend: .over), sheet = gpu.pipeline(
            l,
            "stationVertex",
            "sheetFragment"
        )
        async let cover = gpu.pipeline(l, "stationVertex", "sheetCover", blend: .unseen), shadow = gpu.pipeline(
            l,
            "sheetShadowVertex",
            "sheetShadowFragment",
            blend: .over
        )
        (self.solid, self.fading, self.tail, self.well) = try await (solid, fading, tail, well)
        (self.letter, self.glass, self.wire, self.sheet, self.cover, self.shadow) = try await (
            letter,
            glass,
            wire,
            sheet,
            cover,
            shadow
        )
        read = await opened
        guard read != nil else { return }
        await drawn
        self.gpu = gpu
        draws.reserveCapacity(256); near.reserveCapacity(64); measured.reserveCapacity(256)
    }

    // MARK: Which

    private struct Draw { var station: Standing, span: Range<Int>, shown: Float, isCut = false }
    private var draws: [Draw] = [], near: [(station: Standing, detail: Float, tails: Float)] = [], measured: [(
        away: Double,
        triangles: SIMD3<Int32>
    )] = []
    private var picks: [(row: Int, unseen: Int, away: Double)] = []
    private var chosen: (eye: SIMD3<Double>, look: SIMD3<Double>, sea: Double, at: Double)?, isStale = true,
                arrived = false, tight = 1.0, landSeen = -1

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        if !onLand, world.rails == nil { world.rails = self }
        // (what lies on the land waits for it, and moves with it)
        if onLand, let v = (world.ground as? LandPart)?.store.news, v != landSeen { (landSeen, isStale) = (v, true) }
        self.world = world
        let now = frame.time
        // (no room a while ago: now there may be some)
        if full > -.infinity, now - full > world.gpu.arena.pause { (full, isStale) = (-.infinity, true) }
        let has = chosen
            .map {
                simd_distance($0.eye, frame.eye) > 2 || simd_dot($0.look, frame.look) < 0.99995 ||
                    abs($0.sea - frame.up(0)) > 2
            } ?? true
        var waits = has || isStale
        if waits, chosen == nil || arrived || now - chosen!.at >= 0.1 { choose(frame, world); waits = false }

        draws.removeAll(keepingCapacity: true); near.removeAll(keepingCapacity: true)
        var moving = false, triangles = 0
        for s in standing.values {
            guard s.away < .infinity else { continue }
            var isSeen = false
            for i in s.fades.indices {
                let key = s.mesh.pieces[i].key
                if key != 0, world.landmarked.contains(key) { continue }
                let f = s.fades[i], changes = f.isMoving(now), t = Float(f.share(now))
                guard f.level != nil || changes,
                      sees(frame, s, s.mesh.pieces[i]) else { moving = moving || changes; continue }
                isSeen = true
                moving = moving || changes
                let b = box(frame, s, s.mesh.pieces[i].low, s.mesh.pieces[i].high), isCut = world.isCut(b.low, b.high)
                func add(_ l: StationLevel, _ shown: Float) {
                    let span = s.mesh.pieces[i].spans[l.rawValue]
                    guard !span.isEmpty else { return }
                    triangles += span.count / 3
                    // (pieces beside each other at the same level are one draw)
                    if let last = draws.last, last.station === s, last.shown == shown, last.isCut == isCut,
                       last.span.upperBound == span
                           .lowerBound { draws[draws.count - 1].span = last.span.lowerBound ..< span.upperBound }
                    else { draws.append(Draw(
                        station: s,
                        span: span,
                        shown: shown,
                        isCut: isCut
                    )) }
                }
                if let l = f.level { add(l, changes ? t : 1) }
                if changes, let l = f.before { add(l, t - 1) }
            }
            // (what stands on the square is seen also where no platform is)
            guard isSeen || sees(frame, s, s.mesh.aside) else { continue }
            if let r = file?.rows[s.row] { s.before = before(s, r, frame, world) }
            let k = min(1.5, frame.focal / StationDetail.focal), comes = Float(min(
                1,
                (now - s.began) / StationFade.takes
            ))
            let detail = comes * Float(min(1, max(0, (300 * k - s.away) / (60 * k)))),
                tails = isSeen ? comes * Float(min(
                    1,
                    max(0, (1150 * k - s.away) / (200 * k))
                )) : 0
            if tails > 0 || !s.mesh.panes
                .isEmpty
            {
                near
                    .append((s, detail, tails)); triangles +=
                    ((tails > 0 ? s.mesh.tails.count : 0) + (world.vehicles > 0 ? 2 : 1) * s.mesh.panes
                        .count +
                        (
                            detail > 0 ? s.mesh.wells.count + s.mesh.letters.count + s.mesh.glass.count + s.mesh.wires
                                .count : 0
                        )) /
                    3
            }
        }
        world.triangles += triangles
        self.triangles = triangles
        world.calls += numbers.calls
        if moving { isStale = true }
        return moving || waits
    }

    private(set) var triangles = 0

    /// How much higher than it is a station counts: more where the land is still rough. That goes by what is seen of it: by its place nearest to the picture's middle, and by its own middle, which stands for the rest of it, where that is in the picture.
    /// (Beside the picture the land stays rough for good, `LandAround`: by a middle out there a station would show through the houses in front of it for as long as one looks.)
    private func before(_ s: Standing, _ r: StationFile.Row, _ frame: WorldFrame, _ world: WorldContext) -> Float {
        func off(_ p: CLLocationCoordinate2D) -> Double {
            world.ground?.off(at: p) ?? 4
        }
        let isSeen = frame.point(frame.metres(r.place, height: s.level))
            .map { $0.x >= 0 && $0.y >= 0 && $0.x <= frame.size.width && $0.y <= frame.size.height } ?? false
        let most = max(off(Self.nearest(r, to: frame.middle)), isSeen ? off(r.place) : 0)
        return Float(min(5, max(Self.before, 1.3 * most)))
    }

    private func box(_ f: WorldFrame, _ s: Standing, _ low: SIMD3<Float>,
                     _ high: SIMD3<Float>) -> (low: SIMD3<Double>, high: SIMD3<Double>)
    {
        let c = SIMD2(s.frame.x - f.anchor.x, f.anchor.y - s.frame.y) / f.anchor.metre
        return (
            SIMD3(c.x + Double(low.x), c.y + Double(low.y), f.up(s.level + Double(low.z))),
            SIMD3(c.x + Double(high.x), c.y + Double(high.y), f.up(s.level + Double(high.z)))
        )
    }

    private func sees(_ f: WorldFrame, _ s: Standing, _ p: WorldStationMesh.Piece) -> Bool {
        let b = box(f, s, p.low, p.high)
        return p.low.x <= p.high.x && f.sees(low: b.low, high: b.high)
    }

    private func choose(_ frame: WorldFrame, _ world: WorldContext) {
        guard let read, let gpu else { return }
        let now = frame.time
        chosen = (frame.eye, frame.look, frame.up(0), now)
        (isStale, arrived) = (false, false)
        let k = min(1.5, frame.focal / StationDetail.focal) * world.quality.radius * (world.lean ? 0.6 : 1),
            most = reach * k
        // The eye on Mercator's square, for a first look over all of them.
        let ex = frame.anchor.x + frame.eye.x * frame.anchor.metre,
            ey = frame.anchor.y - frame.eye.y * frame.anchor.metre
        measured.removeAll(keepingCapacity: true)
        for s in standing.values {
            s.away = .infinity
            for i in s.mesh.pieces.indices {
                let b = box(frame, s, s.mesh.pieces[i].low, s.mesh.pieces[i].high), a = simd_distance(
                    simd_clamp(frame.eye, b.low, b.high),
                    frame.eye
                )
                s.aways[i] = a
                s.away = min(s.away, a)
                if a < most, sees(frame, s, s.mesh.pieces[i]) { measured.append((a, s.mesh.triangles[i])) }
            }
        }
        tight = StationDetail.tight(measured, focal: frame.focal, now: tight)
        for s in standing.values {
            // A station is there or not as a whole, and at once: in the same frame the plain buildings it has itself go or come back.
            let stands = s.away <= most * (s.isUp ? 1.04 : 1)
            for i in s.fades.indices {
                let l = stands ? StationDetail.level(
                    away: min(s.aways[i], most * 0.9),
                    focal: frame.focal,
                    tight: tight,
                    now: s.fades[i].level
                ) ?? .far : nil
                if stands != s.isUp { s.fades[i] = StationFade(at: l) } else { s.fades[i].go(to: l, at: now) }
            }
            if stands != s.isUp { s.isUp = stands; laid(s); world.replace(
                station: s.row,
                read.keys[s.row] ?? [],
                stands,
                by: s.place
            ) }
            if s.away < most * 1.1 { s.wanted = now }
        }
        guard coming.count < Self.parallel, full == -.infinity else { return }
        var room = limit - bytes - coming.reduce(0) { $0 + (sizes[$1] ?? 0) } + standing.values
            .reduce(0) { $0 + (isIdle(
                $1,
                now
            ) ? $1.slice.bytes : 0) }
        let land = onLand ? (world.ground as? LandPart)?.store : nil
        func insertPick(_ row: Int, unseen: Int, away: Double, limit slots: Int) {
            if picks.count == slots, let last = picks.last, (last.unseen, last.away) <= (unseen, away) { return }
            let at = picks.firstIndex { (unseen, away) < ($0.unseen, $0.away) } ?? picks.count
            picks.insert((row, unseen, away), at: at)
            if picks.count > slots { picks.removeLast() }
        }
        if onLand {
            guard let land else { return }
            let slots = Self.parallel - coming.count
            picks.removeAll(keepingCapacity: true)
            // (also what is not in view: laid on rough land it may be so far off that it never would be)
            for s in standing.values where s.news != land.news && !coming.contains(s.row) {
                let r = read.file.rows[s.row],
                    away = simd_length(SIMD2(r.frame.x - ex, r.frame.y - ey)) / frame.anchor.metre - r.reach
                guard away < most else { continue }
                if early[s.row] == land.news || (!s.isPart || s.absent == land.empty.count) && land
                    .sheets(in: Self.square(r)).map(\.key) == s.land { s.news = land.news; continue }
                let level = world.height(at: Self.nearest(r, to: frame.middle)) ?? r.level
                let c = SIMD2(r.frame.x - frame.anchor.x, frame.anchor.y - r.frame.y) / frame.anchor.metre
                let isSeen = frame.sees(
                    low: SIMD3(c.x - r.reach, c.y - r.reach, frame.up(level + r.low - 60)),
                    high: SIMD3(c.x + r.reach, c.y + r.reach, frame.up(level + r.high + 60))
                )
                insertPick(s.row, unseen: isSeen ? 0 : 1, away: away, limit: slots)
            }
            for pick in picks {
                room -= sizes[pick.row] ?? 0
                coming.insert(pick.row)
                fetch(pick.row, read, gpu, world, land)
            }
            guard coming.count < Self.parallel else { return }
        }
        let slots = Self.parallel - coming.count
        picks.removeAll(keepingCapacity: true)
        for (i, r) in read.file.rows.enumerated() {
            let d = SIMD2(r.frame.x - ex, r.frame.y - ey) / frame.anchor.metre, flat = simd_length(d) - r.reach
            guard flat < most, standing[i] == nil, !coming.contains(i), !broken.contains(i),
                  sizes[i] ?? 0 <= room else { continue }
            // (the first land there is may be hundreds of metres off, or not reach it yet: a square waits until some of it, wherever the picture has it, is better known)
            if let land {
                guard early[i] != land.news else { continue }
                guard isKnown(r, land) else { early[i] = land.news; continue }
            }
            let level = onLand ? world.height(at: Self.nearest(r, to: frame.middle)) ?? r.level : r.level,
                up = frame.up(level) - frame.eye.z, away = (max(
                    0,
                    flat
                ) * max(0, flat) + up * up).squareRoot()
            guard away < most else { continue }
            // (what lies behind waits until all that is seen is launched, never skipped)
            let c = SIMD2(r.frame.x - frame.anchor.x, frame.anchor.y - r.frame.y) / frame.anchor.metre
            let isSeen = frame.sees(
                low: SIMD3(c.x - r.reach, c.y - r.reach, frame.up(level + r.low - (onLand ? 60 : 0))),
                high: SIMD3(c.x + r.reach, c.y + r.reach, frame.up(level + r.high + (onLand ? 60 : 0)))
            )
            insertPick(i, unseen: isSeen ? 0 : 1, away: away, limit: slots)
        }
        for pick in picks where sizes[pick.row] ?? 0 <= room {
            room -= sizes[pick.row] ?? 0
            coming.insert(pick.row)
            fetch(pick.row, read, gpu, world, land)
        }
    }

    /// Whether some of a square's land is known well enough for what lies there.
    private func isKnown(_ r: StationFile.Row, _ land: LandStore) -> Bool {
        if (land.off(at: r.place) ?? .infinity) <= Self.rough { return true }
        // (this goes through all the tiles there are: once for each news of the land, `early`)
        looks += 1
        return land.sheets(in: Self.square(r)).first
            .map { LandGrid.nominal(Int($0.key.level)) * LandTree.share <= Self.rough } ?? false
    }
    /// How often all of the land was gone through for that (for tests).
    private(set) var looks = 0

    private static func square(_ r: StationFile.Row) -> MercatorRect {
        let d = r.reach * r.frame.metre
        return MercatorRect(west: r.frame.x - d, north: r.frame.y - d, east: r.frame.x + d, south: r.frame.y + d)
    }

    /// Its place that is nearest to another: of one that is only partly in the picture the middle may lie outside, where nobody asks for fine land.
    private static func nearest(_ r: StationFile.Row, to p: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let m = r.frame.metres(p)
        return r.frame.place(simd_clamp(m, SIMD2(repeating: -r.reach), SIMD2(repeating: r.reach)))
    }

    /// The land some stops are laid on.
    nonisolated private struct Land: Sendable {
        let sheets: [LandSheet], empty: Set<TileKey>, news: Int
        func isAbsent(_ k: TileKey) -> Bool {
            let land = DatedSet.land.now
            return empty.contains(k) || WorldIndex.app?.hasLand(k, day: land.day, version: land.version) == false
        }
    }

    /// `store`: whose land it is laid on, nil where it has its own heights.
    private func fetch(_ row: Int, _ read: Read, _ gpu: WorldGPU, _ world: WorldContext, _ store: LandStore?) {
        let land = store.map { Land(
            sheets: $0.sheets(in: Self.square(read.file.rows[row])),
            empty: $0.empty,
            news: $0.news
        ) }
        Task {
            await bring(row, read, gpu, land)
            coming.remove(row)
            (isStale, arrived) = (true, true)
            // (also when it did not come: another one may, on a map that stands still)
            world.feed.arrived()
        }
    }

    private func bring(_ row: Int, _ read: Read, _ gpu: WorldGPU, _ land: Land?) async {
        let file = read.file
        if let hook = beforeMake { await hook(row) }
        guard let made = await Self.make(
            row,
            file,
            alphabet.letters,
            read.apart,
            read.carriers,
            land,
            clock,
            isFilm,
            cut
        ) else { broken.insert(row); return }
        guard let mesh = made.mesh else { early[row] = land?.news ?? 0; return }
        let head = Head(mesh), now = ProcessInfo.processInfo.systemUptime
        sizes[row] = head.bytes
        while bytes + head
            .bytes > limit { guard drop(gpu, now: now) else { (full, gpu.arena.isRefused) = (now, true); return } }
        var slice = gpu.arena.take(head.bytes)
        while slice == nil, drop(gpu, now: now) { slice = gpu.arena.take(head.bytes) }
        guard let slice else { full = now; return }
        bytes += slice.bytes
        await Self.copy(mesh, head, Place(to: slice.contents))
        let s = Standing(
            row: row,
            frame: file.rows[row].frame,
            level: made.level,
            slice: slice,
            mesh: head,
            rails: made.rails
        )
        (s.wanted, s.began, s.place) = (now, now, made.place)
        if let land { (s.land, s.news, s.isPart, s.absent) = (
            land.sheets.map(\.key),
            land.news,
            made.isPart,
            land.empty.count
        ) }
        if let old = standing[row] { // on finer land now
            (s.away, s.isUp, s.wanted, s.began) = (old.away, old.isUp, old.wanted, old.began)
            // (with more of it than before it is cut anew: what was there does not fade in again, all of it is there at once, `choose`)
            if old.fades.count == s.fades.count { (s.fades, s.aways) = (old.fades, old.aways) } else { s.isUp = false }
            bytes -= old.slice.bytes
            gpu.arena.give(old.slice, after: gpu.ring.frame)
        }
        standing[row] = s
        if s.isUp { laid(s) }
    }

    // MARK: Its rails

    /// Those that are up and have rails.
    private var tracks: [Standing] = []
    private(set) var railsVersion = 0
    private func laid(_ s: Standing) {
        guard s.rails != nil else { return }
        tracks = standing.values.filter { $0.isUp && $0.rails != nil }
        railsVersion += 1
    }

    func rail(at p: CLLocationCoordinate2D) -> (height: Double, before: Float)? {
        Self.one(of: tracks.compactMap { s in s.rails?.height(at: p).map { ($0, s.before) } })
    }

    /// Two stations beside each other both draw the track between them, each as much nearer as the land is off at its own place: what stands on it does by the larger, or its lower part is hidden behind the other's.
    nonisolated static func one(of found: [(height: Double, before: Float)]) -> (height: Double, before: Float)? {
        found.first.map { f in (
            f.height,
            found.reduce(f.before) { abs($1.height - f.height) < 2 ? max($0, $1.before) : $0 }
        ) }
    }

    /// Of all that are up.
    var drawn: [StationRails] { tracks.compactMap(\.rails) }

    nonisolated private struct Place: @unchecked Sendable { let to: UnsafeMutableRawPointer }

    @concurrent nonisolated private static func make(
        _ row: Int,
        _ file: StationFile,
        _ letters: [Character: StationLetter],
        _ apart: Set<UInt64>,
        _ carriers: [LandmarkIndex.Entry],
        _ land: Land?,
        _ clock: (hour: Int, minute: Int),
        _ isFilm: Bool,
        _ cut: (@Sendable (inout WorldStationPlan, LocalFrame) -> Void)?
    ) async -> (mesh: WorldStationMesh?, level: Double, isPart: Bool, place: Footprint?, rails: StationRails?)? {
        guard var plan = try? file.plan(row) else { return nil }
        let r = file.rows[row]
        var level = r.level, isPart = false
        cut?(&plan, r.frame)
        if let land {
            guard let laid = plan.laid(on: land.sheets, round: r.frame, rough: rough, isAbsent: land.isAbsent)
            else { return (
                nil,
                level,
                true,
                nil,
                nil
            ) }
            (plan, level, isPart) = laid
        }
        // (what it has of its own of the surveyed buildings)
        let own = plan.bodies
            .filter { $0.key != 0 && !apart.contains($0.key) && [.roof, .hall, .house].contains($0.kind) }
        let place = Footprint(
            r.frame,
            own.lazy.flatMap { b in stride(from: 0, to: b.corners.count - 2, by: 3).map { k in
                func at(_ i: Int) -> SIMD2<Double> {
                    let p = b.points[Int(b.corners[i])]; return SIMD2(
                        Double(p.x),
                        Double(p.y)
                    )
                }
                return (at(k), at(k + 1), at(k + 2))
            } }
        )
        return (
            WorldStationMesh(plan, reach: Float(r.reach), letters: letters, apart: apart, carriers: Self.carriers(
                carriers,
                r
            ), clock: clock, isFilm: isFilm),
            level,
            isPart,
            place,
            land == nil ? StationRails(plan.tracks, frame: r.frame, level: level) : nil
        )
    }

    @concurrent nonisolated private static func copy(_ m: WorldStationMesh, _ h: Head, _ p: Place) async {
        m.vertices.withUnsafeBytes { if let b = $0.baseAddress { p.to.copyMemory(from: b, byteCount: $0.count) } }
        m.indices.withUnsafeBytes { if let b = $0.baseAddress { (p.to + h.indices).copyMemory(
            from: b,
            byteCount: $0.count
        ) } }
        m.mouths
            .withUnsafeBytes { if let b = $0.baseAddress { (p.to + h.mouths).copyMemory(from: b, byteCount: $0.count) }
            }
    }

    private func isIdle(_ s: Standing, _ now: Double) -> Bool {
        now - s.wanted > 1 && !s.isUp
    }
    private func drop(_ gpu: WorldGPU, now: Double) -> Bool {
        guard let s = standing.values.filter({ isIdle($0, now) }).min(by: { $0.wanted < $1.wanted })
        else { return false }
        standing[s.row] = nil
        bytes -= s.slice.bytes
        gpu.arena.give(s.slice, after: gpu.ring.frame)
        return true
    }

    func shrink() {
        guard let gpu, let world else { return }
        if world.isSeen { while drop(gpu, now: ProcessInfo.processInfo.systemUptime) {}; return }
        for s in standing.values {
            if s.isUp { world.replace(station: s.row, read?.keys[s.row] ?? [], false) }
            gpu.arena.give(s.slice, after: gpu.ring.frame)
        }
        (standing, tracks, draws, near, bytes, isStale) = ([:], [], [], [], 0, true)
        railsVersion += 1
    }

    /// What is up now, and the height each is counted from.
    var up: [(row: Int, level: Double)] { standing.values.filter(\.isUp).map { ($0.row, $0.level) } }

    /// `calls`: how often the graphics chip is told to draw, over all passes.
    /// `pieces`, `roofs`: how many draws of the platforms and what stands on them there are, and at how many stations the roofs that are sheets are drawn.
    var numbers: (
        standing: Int,
        coming: Int,
        bytes: Int,
        triangles: Int,
        calls: Int,
        tight: Double,
        pieces: Int,
        roofs: Int
    ) {
        let details = near.reduce(0) { n, s in
            let m = s.station.mesh
            return n + (s.tails > 0 && !m.tails.isEmpty ? 1 : 0) + (m.panes.isEmpty ? 0 : 3) + (s.detail > 0 ? [
                m.wells,
                m.letters,
                m.glass,
                m.wires
            ].count { !$0.isEmpty } : 0)
        }
        return (
            standing.count,
            coming.count,
            bytes,
            triangles,
            draws.count + details,
            tight,
            draws.count,
            near.count { !$0.station.mesh.panes.isEmpty }
        )
    }

    // MARK: Drawn

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        switch pass {
        case .solid:
            faces(e, frame, solid, fading: false)
            details(e, frame, sheet, \.panes) { _ in 1 }
        case .fading:
            faces(e, frame, fading, fading: true)
            details(e, frame, well, \.wells) { $0.detail }
        case .decal:
            details(e, frame, shadow, \.panes, copies: 4) { _ in 1 }
            details(e, frame, tail, \.tails) { $0.tails }
            if let picture {
                e.setFragmentTexture(picture, index: 4); details(e, frame, letter, \.letters) { $0.detail }
            }
        case .moving:
            // (what is under the roofs is told by them; nothing is)
            guard world.vehicles > 0 else { return }
            e.setDepthStencilState(world.gpu.nearest)
            details(e, frame, cover, \.panes) { _ in 1 }
        case .glass:
            details(e, frame, glass, \.glass) { $0.detail }
            if hasWires { details(e, frame, wire, \.wires) { $0.detail } }
        }
    }

    private func bind(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ s: Standing, _ shown: Float) {
        var place = frame.place(s.frame, height: s.level), shown = shown
        (place.a, place.b, place.c) = (shown, s.mesh.step, s.before)
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(s.slice.buffer, offset: s.slice.offset, index: 3)
        e.setFragmentBytes(&shown, length: 4, index: 2)
    }

    private func faces(
        _ e: any MTLRenderCommandEncoder,
        _ frame: WorldFrame,
        _ pipeline: (any MTLRenderPipelineState)?,
        fading: Bool
    ) {
        guard let pipeline else { return }
        var isSet = false
        for d in draws where (d.shown != 1 || d.isCut) == fading {
            if !isSet { e.setRenderPipelineState(pipeline); isSet = true }
            bind(e, frame, d.station, d.shown)
            e.drawIndexedPrimitives(
                type: .triangle,
                indexCount: d.span.count,
                indexType: .uint32,
                indexBuffer: d.station.slice.buffer,
                indexBufferOffset: d.station.slice.offset + d.station.mesh.indices + d.span.lowerBound * 4
            )
        }
    }

    private func details(
        _ e: any MTLRenderCommandEncoder,
        _ frame: WorldFrame,
        _ pipeline: (any MTLRenderPipelineState)?,
        _ span: KeyPath<Head, Range<Int>>,
        copies: Int = 1,
        _ shown: ((station: Standing, detail: Float, tails: Float)) -> Float
    ) {
        guard let pipeline else { return }
        var isSet = false
        for n in near {
            let r = n.station.mesh[keyPath: span], s = n.station
            guard !r.isEmpty, shown(n) > 0 else { continue }
            if !isSet { e.setRenderPipelineState(pipeline); isSet = true }
            bind(e, frame, s, shown(n))
            if span == \.wells {
                var place = frame.place(s.frame, height: s.level), a = shown(n)
                place.c = s.before
                e.setVertexBuffer(s.slice.buffer, offset: s.slice.offset + s.mesh.mouths, index: 4)
                e.setFragmentBuffer(s.slice.buffer, offset: s.slice.offset + s.mesh.mouths, index: 4)
                e.setFragmentBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
                e.setFragmentBytes(&a, length: 4, index: 3)
            }
            e.drawIndexedPrimitives(
                type: .triangle,
                indexCount: r.count,
                indexType: .uint32,
                indexBuffer: s.slice.buffer,
                indexBufferOffset: s.slice.offset + s.mesh.indices + r.lowerBound * 4,
                instanceCount: copies
            )
        }
    }
}
