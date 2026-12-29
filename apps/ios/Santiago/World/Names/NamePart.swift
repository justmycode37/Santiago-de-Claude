import CoreGraphics
import CoreLocation
import Foundation
import Metal
import QuartzCore
import simd
import Synchronization

/// Letters of swisstopo's typefaces from the service the flat map has them from: `level` is the typeface (`NameStyle.fonts`), `x` which 256.
nonisolated struct GlyphSource: TileSource {
    let name = "glyphs", version = 2, networkHost = "vectortiles.geo.admin.ch"
    let limit = 20_000_000, maxBytes = 1_000_000
    /// (letters a typeface does not have come as an empty file: any other answer says "not now", and a name waits for them)
    let empty: Set<Int> = []
    func url(_ k: TileKey) -> URL? {
        guard NameStyle.fonts.indices.contains(Int(k.level)),
              let font = NameStyle.fonts[Int(k.level)].addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { return nil }
        return URL(string: "https://vectortiles.geo.admin.ch/fonts/\(font)/\(k.x * 256)-\(k.x * 256 + 255).pbf")
    }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
        guard try !NameGlyphs(data).glyphs.isEmpty else { return nil }
        var w = TileBlob.Writer()
        w.add([UInt8](data))
        return try w.blob()
    }
}

/// The names of swisstopo's map in the world in 3D, where the flat map with its own is hidden (docs/map-3d.md, "Names").
///
/// A few times a second it is worked out away from the main thread which names there are, how high the land under them is and which have room (`NameMaker`). The answer is one
/// picture with all names in it and a list of where each stands; a frame then costs one draw, in which the graphics chip puts each name upright at its place.
final class NamePart: WorldPart {
    /// The vehicles' badges and signs seen this moment, points of the screen: names give way to them.
    private var labels: [CGRect] = []
    /// The map's own signs and their names: they go first.
    private var signs: [WorldSign] = []
    /// Points of the screen that no name gets: who the map is from stands there.
    private var reserved: [CGRect] = []

    private var program: (any MTLRenderPipelineState)?
    private var maker: NameMaker?
    private weak var world: WorldContext?
    private var tiles: Int?, letters: Int?
    private var blobs = NameStock(), glyphs = NameStock(), wantedGlyphs: Set<TileKey> = []
    private var warmingGlyphs = false
    private var wanted: Set<TileKey> = []
    /// Tiles the names are from: the wished ones, and coarser ones in place of those that are not there yet.
    private var used: Set<TileKey> = []
    private var version = 0, told = 0.0, isBusy = false, turn = NameTurn()
    /// Another one after all of it has gone: an answer to an older question is not wanted any more.
    private var generation = 0, isResting = false

    /// The names that are drawn.
    private var drawn: (batch: NameBatch, at: Double, hasSome: Bool)?
    private var coming: (batch: NameBatch, load: NameLoad?, since: Double)?
    /// How much is seen of them after a zoom, and the zoom the last answer has found them right for, though none has changed.
    private var fade = NameFade(), confirmed: Double?
    /// Pictures of names to be copied into the one they are all in.
    private var loads = NameLoads<NameLoad>()

    /// Seconds names wait at most for a frame in which no tile arrives.
    private static let waits = 0.1

    /// Land (`0.85×`) and houses (`1.0×`) come before names (`1.25×`) at equal distance so the 3D scene stands before labels arrive.
    nonisolated static func rank(_ away: Double) -> Float {
        max(150, TileQueue.rank(away: away) * 1.25)
    }

    #if DEBUG
        /// None is shown (`WorldScenes`).
        static var isOff = false
    #endif

    /// Whether they may take the place of the flat map's.
    var standing = NameStanding()
    private(set) var hasNames = false
    /// The world was seen in the last frame.
    private var wasSeen = false

    /// Every name there is room for is there and has come in. (For pictures and tests.)
    var isSettled: Bool { !isBusy && coming == nil && confirmed == nil && drawn != nil }
    /// The zoom they were last found right for.
    var rightFor: Double? { fade.zoom }
    /// How many there are, without those that go.
    var count: Int { places.count }
    /// Where they stand: metres east and north of the map's middle as they were asked for, and above the sea.
    var places: [SIMD3<Float>] { drawn?.batch.names.filter { $0.left == NameShader.Name.stays }.map { SIMD3(
        $0.x,
        $0.y,
        $0.z
    ) } ?? [] }

    /// The map has laid out its own signs, or vehicles have moved. - Returns: whether that is another picture
    func stand(beside signs: [WorldSign], labels: [CGRect], reserved: [CGRect] = []) -> Bool {
        guard signs != self.signs || labels != self.labels || reserved != self.reserved else { return false }
        (self.signs, self.labels, self.reserved) = (signs, labels, reserved)
        version += 1
        return true
    }

    func build(_ gpu: WorldGPU) async throws {
        program = try await gpu.pipeline(
            try await gpu.library(NameShader.source),
            "nameVertex",
            "nameFragment",
            blend: .over,
            into: .map
        )
        maker = NameMaker(gpu.device)
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        (self.world, isResting) = (world, false)
        #if DEBUG
            if Self.isOff { hasNames = true; return false }
            NameCost.frame()
        #endif
        return NameCost.time {
            // (whoever comes back to 3D may be somewhere else by then: what is there is looked at anew)
            if wasSeen, !world.isSeen { standing.begin(); turn.again(); told = -.infinity }
            wasSeen = world.isSeen
            // (first which frames are done, then whether some were lost: so none is missed)
            let ring = world.gpu.ring, finished = ring.finished, isOnItsWay = loads.look(
                finished: finished,
                failures: ring.failures
            )
            // (never in a frame that has tiles to take in)
            if let c = coming, world.feed.delivered == 0 || frame.time - c.since > Self.waits {
                (coming, drawn) = (
                    nil,
                    (c.batch, frame.time, c.batch.names.contains { $0.left == NameShader.Name.stays })
                )
                (fade, confirmed) = (fade.with(c.batch.zoom, at: frame.zoom, frame.time), nil)
                // (not sooner: they may go where the names until now have theirs)
                if let l = c.load { loads.add(l) }
            }
            if let z = confirmed { (fade, confirmed) = (fade.with(z, at: frame.zoom, frame.time), nil) }
            // Stop speculative glyph warm-up immediately if Low Data Mode turns on while requests are in flight.
            if warmingGlyphs, world.lean || world.feed.isConstrained, let letters {
                warmingGlyphs = false
                let wishes = wantedGlyphs.filter { !glyphs.knows($0) }
                    .map { TileQueue.Wish(key: $0, rank: Self.rank(0)) }
                world.feed.want(letters, wishes)
            }
            ask(frame, world)
            hasNames = stand(frame, world)
            return coming != nil || isOnItsWay || fade.isMoving(frame.time) || frame
                .time - (drawn?.at ?? -1) < (drawn?.batch.isMoving == true ? max(
                    NameShader.fade,
                    SignGround.takes
                ) : NameShader.fade)
        }
    }

    private func stand(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        let view = seen(frame, world), left = standing.wait(
            view,
            frame.time,
            isComing: coming != nil,
            changed: drawn?.at,
            hasSome: drawn?.hasSome == true,
            isOnItsWay: isOnItsWay(world.feed)
        )
        if let left, left > 0 { world.soon(left) }
        return left == 0
    }

    /// Tiles or letters it has asked for, and that may still come. (What failed is asked for again and again: nobody waits for that.)
    private func isOnItsWay(_ feed: TileFeed) -> Bool {
        func some(_ keys: Set<TileKey>, _ source: Int?, _ stock: NameStock) -> Bool {
            guard let source else { return false }
            return keys.contains { !stock.knows($0) && !feed.hasFailed(TileQueue.Job(source: source, key: $0)) }
        }
        return some(wanted, tiles, blobs) || some(wantedGlyphs, letters, glyphs)
    }

    private func seen(_ frame: WorldFrame, _ world: WorldContext) -> NameTurn.Seen {
        let look = world.look, style = look.satellite ? "ground-satellite" : look.isDark ? "ground-dark" : "ground-light"
        return NameTurn.Seen(
            latitude: frame.middle.latitude,
            longitude: frame.middle.longitude,
            zoom: frame.zoom,
            pitch: frame.pitch,
            bearing: frame.bearing,
            shift: frame.shift,
            style: style,
            version: version,
            land: world.ground?.version ?? 0,
            level: world.levelSight.map { $0.floor + 1 } ?? 0
        )
    }

    /// The pictures of new names go into the one they are all in, between the frames: nothing is written to where one on its way reads.
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        guard loads.next != nil else { return }
        NameCost.time {
            // (one after the other: of two for the same place the later one counts)
            while let l = loads.next, let e = commands.makeBlitCommandEncoder() {
                for c in l.copies {
                    e.copy(
                        from: l.buffer,
                        sourceOffset: c.offset,
                        sourceBytesPerRow: c.spot.width * 4,
                        sourceBytesPerImage: c.spot.width * c.spot.height * 4,
                        sourceSize: MTLSize(width: c.spot.width, height: c.spot.height, depth: 1),
                        to: l.picture,
                        destinationSlice: 0,
                        destinationLevel: 0,
                        destinationOrigin: MTLOrigin(x: c.spot.x, y: c.spot.y, z: 0)
                    )
                }
                e.endEncoding()
                loads.sent(in: world.gpu.ring.frame)
            }
        }
    }

    private func ask(_ frame: WorldFrame, _ world: WorldContext) {
        guard !isBusy, coming == nil, let maker else { return }
        load(world.feed)
        // Wait for bundled z6/z9 (cold, ~5 ms) or cached fine terrain (warm, ~20 ms) before the very first label query
        // so `WorldNames.tiles(frame)` never projects with `frame.shift == 0` or coarse alpine `shift` and requests off-frustum `base` tiles.
        if world.ground != nil, drawn == nil,
           world.height(at: frame.middle) == nil || world.feed.isWarmLandLoading,
           world.ground?.isAtWork == true || world.feed.isBusy
        {
            return
        }
        let now = seen(frame, world)
        guard let wait = turn.wait(now, frame.time) else { return }
        // (at the end of a move once more, though no frame is due then)
        guard wait <= 0 || world.feed.isLocalLandJustSettled else { world.soon(wait); return }
        turn.ask(now, frame.time)
        isBusy = true
        // (what it holds is let go where it is answered, not on the main thread)
        blobs.ask()
        glyphs.ask()
        let heights = world.ground?.heights
        let question = NameQuestion(NameMaker.Ask(
            frame: frame,
            style: now.style,
            tiles: blobs.there,
            nothing: blobs.none,
            letters: glyphs.there,
            noLetters: glyphs.none,
            signs: signs,
            labels: labels,
            reserved: reserved,
            land: { heights?($0) },
            shownAt: drawn?.at ?? frame.time,
            generation: generation,
            isCalm: world.isCalm,
            sight: world.levelSight
        ))
        let work = Task.detached(priority: .medium) { await question.take(to: maker) }
        Task { [weak self, weak world] in
            let a = await work.value
            guard let self else { return }
            NameCost.time {
                self.isBusy = false
                self.blobs.answered()
                self.glyphs.answered()
                if let a, a.generation == self.generation {
                    // (behind another page nothing is loaded: it is asked anew when the map is seen again)
                    if let world, !self.isResting { self.want(a, world.feed) }
                    if let b = a.batch { self.coming = (b, a.load, CACurrentMediaTime()) }
                    else if !a.isShort { self.confirmed = now.zoom }
                    if a.isShort { self.turn.again() }
                    self.standing.answered(now, CACurrentMediaTime(), isAll: a.isAll)
                }
                // (it moved meanwhile, or something came: in a frame of its own)
                world?.feed.arrived()
            }
        }
    }

    /// What it has loaded of the map there.
    func tile(_ key: TileKey) -> TileBlob? {
        blobs.there[key]
    }

    /// Core ASCII/Latin-1 (`0-255`) glyph ranges for swisstopo's three regularly used map fonts (Condensed Medium, Condensed Regular, Italic),
    /// pre-warmed at low priority behind ground `base` tiles on first start and retained on disk (`GlyphSource.limit = 20 MB`, never bundled in repo).
    static let coreGlyphs: [TileKey] = [1, 2, 3].map { TileKey($0, 0, 0) }
    private static let coreGlyphRank: Float = TileQueue.urgentGroundRank + 1500

    private func load(_ feed: TileFeed) {
        guard tiles == nil else { return }
        tiles = feed.add(VectorSource(name: "base")) { [weak self] key, blob in NameCost.time { self?.blobs.came(
            key,
            blob
        ); self?.version += 1 } }
        let l = feed
            .add(GlyphSource()) { [weak self] key, blob in
                NameCost.time { self?.glyphs.came(key, blob); self?.version += 1 }
            }
        letters = l
        if !(feed.isConstrained || world?.lean == true) {
            let warm = Self.coreGlyphs.filter { !glyphs.knows($0) }
            if !warm.isEmpty {
                warmingGlyphs = true
                feed.want(l, warm.map { TileQueue.Wish(key: $0, rank: Self.coreGlyphRank) })
            }
        }
    }

    private func want(_ a: NameMaker.Answer, _ feed: TileFeed) {
        used = a.used
        if a.keys != wanted || turn.asked - told > 1, let tiles {
            (wanted, told) = (a.keys, turn.asked)
            feed.want(
                tiles,
                a.tiles.lazy.filter { !self.blobs.knows($0.key) }.map { TileQueue.Wish(
                    key: $0.key,
                    rank: Self.rank($0.near)
                ) }
            )
        }
        if blobs.there.count > 120 { blobs.keep(a.used) }
        // (some may have come during the answer)
        let missing = a.missing.filter { !glyphs.knows($0) }
        let warm = (feed.isConstrained || world?.lean == true) ? [] : Self.coreGlyphs
            .filter { !glyphs.knows($0) && !missing.contains($0) }
        if let letters, !missing.isEmpty || !wantedGlyphs.isEmpty || !warm.isEmpty || warmingGlyphs {
            wantedGlyphs = missing
            warmingGlyphs = !warm.isEmpty
            let wishes = missing.map { TileQueue.Wish(key: $0, rank: Self.rank(0)) }
                + warm.map { TileQueue.Wish(key: $0, rank: Self.coreGlyphRank) }
            feed.want(letters, wishes)
        }
    }

    func encode(_ pass: WorldPass, _ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame,
                _ world: WorldContext) {}

    /// Over everything the world has drawn, as the flat map has its names; under the map's own signs.
    func over(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext, _ map: WorldOver) {
        #if DEBUG
            if Self.isOff { return }
        #endif
        guard map.names > 0, let program, let d = drawn, !d.batch.names.isEmpty else { return }
        let share = fade.shown(at: frame.zoom, frame.time)
        guard share.stay > 0 || share.leave > 0 || share.gone > 0 else { return }
        NameCost.time {
            var place = frame.place(d.batch.middle)
            var now = NameShader.Now(
                pixels: map.pixels,
                scale: map.scale,
                blend: map.names,
                time: Float(frame.time - d.batch.since),
                began: Float(d.at - d.batch.since),
                stay: Float(share.stay),
                leave: Float(share.leave),
                gone: Float(share.gone)
            )
            e.setRenderPipelineState(program)
            e.setDepthStencilState(world.gpu.always)
            e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
            e.setVertexBuffer(d.batch.buffer, offset: 0, index: 3)
            e.setVertexBytes(&now, length: MemoryLayout<NameShader.Now>.stride, index: 4)
            e.setFragmentTexture(d.batch.picture, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: d.batch.names.count)
            world.calls += 1
        }
    }

    func shrink() {
        // (what was still to come is asked for again, by a map at rest too)
        turn.again()
        (told, isResting, warmingGlyphs) = (-.infinity, true, false)
        // Names that are seen stay, and so do the tiles they are from: without those the next answer would be that there are none.
        if world?.isSeen == true {
            blobs.keep(used)
            Task { [maker] in await maker?.shrink() }
            return
        }
        generation += 1
        Task { [maker, generation] in await maker?.clear(for: generation) }
        blobs.clear()
        glyphs.clear()
        (wanted, used, wantedGlyphs) = ([], [], [])
        // (what a frame on its way still reads is kept by that one)
        (drawn, coming, loads, fade, confirmed) = (nil, nil, NameLoads(), NameFade(), nil)
        standing.begin()
        hasNames = false
    }
}

/// How much is seen of names that were worked out at another zoom. Zoomed out faster than new ones come, those of a town would lie in a heap where the town now is: they go, and
/// what is right for the new zoom comes softly.
nonisolated struct NameFade {
    /// So many zooms further out nothing of them is seen any more; half a zoom before that they begin to go.
    static let outlive = 1.5
    static func share(at zoom: Double, from asked: Double) -> Double {
        min(1, max(0, (outlive - (asked - zoom)) * 2))
    }

    /// The zoom those that are drawn are right for, how much was seen when that became so, and when.
    private(set) var zoom: Double?
    private var was = 1.0, since = -Double.infinity
    /// How much was seen then of those that were going already.
    private var gone = 1.0

    /// From now on what is drawn is right for `asked`; the map is at `now`.
    func with(_ asked: Double, at now: Double, _ time: Double) -> NameFade {
        var f = NameFade()
        let s = shown(at: now, time)
        (f.zoom, f.was, f.gone, f.since) = (asked, s.stay, s.leave, time)
        return f
    }
    /// - Returns: of those that stay, of those that go, and of those that were going before: these never more than was seen of them then, or they would flash up
    func shown(at now: Double, _ time: Double) -> (stay: Double, leave: Double, gone: Double) {
        guard let zoom else { return (1, 1, 1) }
        let share = Self.share(at: now, from: zoom)
        return (share * (was + (1 - was) * min(1, max(0, (time - since) / NameShader.fade))), share * was, share * gone)
    }
    /// It still comes in: other frames have to follow.
    func isMoving(_ time: Double) -> Bool {
        was < 1 && time - since < NameShader.fade
    }
}

/// When names are asked for: a few times a second while something changes, other colours at once.
nonisolated struct NameTurn {
    /// What they are asked for: with the same there is nothing to ask.
    struct Seen: Equatable {
        var latitude: Double, longitude: Double, zoom: Double, pitch: Double, bearing: Double, shift: Double
        var style: String, version: Int, land: Int
        /// Which level of a station is looked at, from 1 on.
        var level = 0

        /// The names of the one are, but for a few at the edge, those of the other: the same colours, less than half a screen between them.
        func isLike(_ o: Seen) -> Bool {
            let points = LiveGeo.distM(
                CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                CLLocationCoordinate2D(latitude: o.latitude, longitude: o.longitude)
            )
                / MapZoom.metresPerPoint(zoom: max(zoom, o.zoom), latitude: latitude)
            return style == o.style && abs(zoom - o.zoom) < 1 && points < 400
        }
    }
    /// Seconds between two answers. (MapLibre's own names have 0.3.)
    static let often = 0.25
    private var seen: Seen?, style: String?
    private(set) var asked = -1.0

    /// Seconds until they are asked for, 0: now, nil: not at all.
    func wait(_ now: Seen, _ time: Double) -> Double? {
        now == seen ? nil : now.style != style ? 0 : max(
            0,
            Self.often - (time - asked)
        )
    }
    mutating func ask(_ now: Seen, _ time: Double) {
        (seen, style, asked) = (now, now.style, time)
    }
    /// Once more, though nothing has changed: when it is their turn, not before.
    mutating func again() {
        seen = nil
    }
}

/// When the world's names may take the place of the flat map's: once all of this view are there, or all that is to be had for now. (Without a network some never come.)
nonisolated struct NameStanding {
    /// Seconds after the first answer at which they do whatever is still missing, once there are some: the flat map's stand in the wrong places on the land, and a few that come later
    /// are better than that. None at all are not.
    var most = 2.0
    /// What the last answer is for.
    private var view: NameTurn.Seen?
    /// When the first one for this place and these colours came, and the first frame that has it.
    private var first = 0.0, drawn: Double?
    /// When something they need was last on its way.
    private var last = 0.0, isAll = false

    /// Another place, or another map: all from the beginning.
    mutating func begin() {
        (view, drawn, isAll) = (nil, nil, false)
    }

    /// - Parameter isAll: it is known of every tile and every letter of that view what there is
    mutating func answered(_ seen: NameTurn.Seen, _ time: Double, isAll: Bool) {
        // (not for each step of a map that moves: with something missing on the way it would never be time)
        if view.map({ !$0.isLike(seen) }) ?? true { (first, last, drawn) = (time, time, nil) }
        (view, self.isAll) = (seen, isAll)
    }

    /// Asked in each frame.
    /// - Parameters:
    ///   - isComing: an answer waits for a frame that has room for it
    ///   - changed: when the names that are drawn came into the picture
    ///   - hasSome: there are any
    ///   - isOnItsWay: tiles or letters they need are
    /// - Returns: seconds until it is to be looked at again, 0: they stand, nil: not before the next answer
    mutating func wait(
        _ now: NameTurn.Seen,
        _ time: Double,
        isComing: Bool,
        changed: Double?,
        hasSome: Bool,
        isOnItsWay: Bool
    ) -> Double? {
        guard let view, view.isLike(now) else { return nil }
        if isOnItsWay { last = time }
        // (none, and what is missing has failed: it is asked for again, and until it is there the flat map's stay)
        guard hasSome || isAll || isOnItsWay || isComing else { return nil }
        if drawn == nil, !isComing { drawn = time }
        // (in the frame after their first: so the fade of all of them is never ahead of each one's own)
        let next = 1 / 60.0
        guard let drawn, drawn < time else { return next }
        let isIn = !isComing && (changed ?? 0) < time, left = isAll ? 0 : WorldEntry.quiet - (time - last)
        return max(isIn ? 0 : next, min(left, hasSome ? most - (time - first) : .infinity))
    }
}

/// Tiles, or letters, that have come, and those there are none of. A question holds them until its answer is there: one that came in between would have all of them copied, so it waits.
nonisolated struct NameStock {
    private(set) var there: [TileKey: TileBlob] = [:], none: Set<TileKey> = []
    private var late: [(key: TileKey, blob: TileBlob?)] = [], isAsked = false

    mutating func ask() {
        isAsked = true
    }
    mutating func answered() {
        isAsked = false
        for (key, blob) in late { came(key, blob) }
        late = []
    }
    mutating func came(_ key: TileKey, _ blob: TileBlob?) {
        if isAsked { late.append((key, blob)) } else if let blob { there[key] = blob } else { none.insert(key) }
    }
    func knows(_ key: TileKey) -> Bool {
        there[key] != nil || none.contains(key)
    }
    mutating func keep(_ keys: Set<TileKey>) {
        there = there.filter { keys.contains($0.key) }
    }
    mutating func clear() {
        (there, none, late) = ([:], [], [])
    }
}

/// What is to be copied by a frame, each once and in its order. If a frame is lost, all that was not surely there yet is copied again.
nonisolated struct NameLoads<Load> {
    private var fresh: [Load] = [], onTheirWay: [(load: Load, frame: Int)] = [], failures = 0
    var next: Load? { fresh.first }
    mutating func add(_ l: Load) {
        fresh.append(l)
    }
    /// - Parameters:
    ///   - finished: the last frame the graphics chip is done with, looked at before
    ///   - failures: how many frames were lost until now
    /// - Returns: whether some were on their way: then another frame has to follow, on a map at rest too, to see that they have come
    mutating func look(finished: Int, failures: Int) -> Bool {
        let some = !onTheirWay.isEmpty
        if failures != self.failures { (self.failures, fresh, onTheirWay) = (
            failures,
            onTheirWay.map(\.load) + fresh,
            []
        ) }
        onTheirWay.removeAll { $0.frame <= finished }
        return some
    }
    /// The next one goes with this frame.
    mutating func sent(in frame: Int) {
        onTheirWay.append((fresh.removeFirst(), frame))
    }
}

/// What is asked, until it is answered: all it holds is let go before the answer is told, away from the main thread.
nonisolated private final class NameQuestion: Sendable {
    private let ask: Mutex<NameMaker.Ask?>
    init(_ a: NameMaker.Ask) {
        ask = Mutex(a)
    }
    func take(to maker: NameMaker) async -> NameMaker.Answer? {
        guard let a = ask.withLock({ a in defer { a = nil }; return a }) else { return nil }
        return await maker.make(a)
    }
}

/// Names as they are drawn until the next ones: where each stands, and the picture they are all in.
nonisolated struct NameBatch: @unchecked Sendable {
    /// The least important first: it is drawn under the others.
    var names: [NameShader.Name]
    var middle: LocalFrame
    /// The map's as they were asked for.
    var zoom: Double
    /// What the names' times are counted from.
    var since: Double
    /// (Written by the graphics chip alone, between two frames: `NameLoad`.)
    var picture: any MTLTexture
    /// Some go to another height.
    var isMoving = false
    /// The names for the graphics chip, 64 bytes each. Theirs alone, not of the world's big buffers: those can be full, and names would be gone until there is room.
    var buffer: any MTLBuffer
}

/// Pictures of names on their way into the one they are all in: they have to be there before the names that came with them are drawn.
nonisolated struct NameLoad: @unchecked Sendable {
    struct Copy: Sendable, Equatable { var offset: Int, spot: NameAtlas.Spot }
    var picture: any MTLTexture, buffer: any MTLBuffer, copies: [Copy]
}

/// Reads the tiles, chooses the names, finds room for them and draws them.
actor NameMaker {
    struct Ask: Sendable {
        var frame: WorldFrame, style: String
        /// Tiles that are there, and those it is known of that there are none.
        var tiles: [TileKey: TileBlob], nothing: Set<TileKey>
        var letters: [TileKey: TileBlob], noLetters: Set<TileKey>
        var signs: [WorldSign], labels: [CGRect], reserved: [CGRect] = [],
            land: @Sendable (CLLocationCoordinate2D) -> Double?
        /// When the last ones came.
        var shownAt: Double
        /// Whoever asks has thrown away what was before this one.
        var generation = 0
        /// Reduce Motion: a name is at its new height at once.
        var isCalm = false
        /// A level of a station is looked at: over it no street has its name.
        var sight: LevelSight?
    }
    struct Answer: Sendable {
        var tiles: [WorldNames.Wish], keys: Set<TileKey>
        /// Those, and the coarser ones that stand in for them.
        var used: Set<TileKey>
        /// Letters that are not there.
        var missing: Set<TileKey> = []
        /// nil: the same as before.
        var batch: NameBatch?, load: NameLoad?
        var generation: Int
        /// Not all had room in the picture, or there was no memory: to be asked again once others have faded away.
        var isShort = false
        /// It is known of every tile and every letter what there is.
        var isAll = false
    }

    private let device: any MTLDevice
    private var style: (name: String, style: NameStyle)?
    private var read: [TileKey: VectorTile] = [:]
    private var glyphs: [TileKey: NameGlyphs] = [:]
    private var pictures: [NamePicture.Key: NamePicture] = [:]

    /// A name that is seen, or goes.
    private struct Standing { var name: WorldName, key: NamePicture.Key, style: String, side: Int, height: Double,
                                  came: Double, left: Double?
        /// Metres it was above that when finer land came, and when that was.
        var off = 0.0, moved = 0.0
        /// How high it is seen.
        func seen(at now: Double) -> Double {
            off == 0 ? height : height + off * SignGround.left(after: now - moved)
        }
    }
    private var standing: [String: Standing] = [:]
    private struct Shape: Equatable { var id: String, key: NamePicture.Key, side: Int, height: Double, isLeaving: Bool }
    private var last: [Shape] = [], number = 0, generation = 0

    private var all: (any MTLTexture)?, atlas: NameAtlas
    private var spots: [NamePicture.Key: (spot: NameAtlas.Spot, used: Int)] = [:]
    /// Pictures that have their place and are not on their way there yet.
    private var fresh: [NamePicture.Key: [UInt8]] = [:]

    /// Names looked at, at most: with more the map would be full of them long before.
    private static let most = 220
    private let wide: Int, high: Int
    /// (with the names that come next)
    private static let soon = -1.0

    /// - Parameters: pixels of the picture they are all in: 8 MB, room for about three times the names that are shown at once
    init(_ device: any MTLDevice, wide: Int = 2048, high: Int = 1024) {
        (self.device, self.wide, self.high) = (device, wide, high)
        atlas = NameAtlas(width: wide, height: high)
    }

    /// The names that are seen stay as they are.
    func shrink() {
        read = [:]
        let stay = Set(standing.values.map(\.key))
        pictures = pictures.filter { stay.contains($0.key) }
    }

    /// All of it goes. (Questions and this may come in another order than they were sent in: what is newer counts.)
    func clear(for new: Int) {
        guard new > generation else { return }
        generation = new
        (read, glyphs, pictures, spots, fresh, standing, last) = ([:], [:], [:], [:], [:], [:], [])
        (all, atlas) = (nil, NameAtlas(width: wide, height: high))
    }

    /// nil: it was asked before all was thrown away
    func make(_ a: Ask) -> Answer? {
        clear(for: a.generation)
        guard a.generation == generation else { return nil }
        let f = a.frame, wishes = WorldNames.tiles(f)
        let keys = Set(wishes.map(\.key)),
            gaps = wishes.map(\.key).filter { a.tiles[$0] == nil && !a.nothing.contains($0) }
        let coarser = Dictionary(grouping: gaps, by: { WorldNames.parent($0) { a.tiles[$0] != nil } })
        var out = Answer(
            tiles: wishes,
            keys: keys,
            used: keys.union(coarser.keys.compactMap(\.self)),
            generation: generation
        )
        if style?.name != a.style { style = GroundDrawing.file(a.style).flatMap { try? NameStyle($0) }.map { (
            a.style,
            $0
        ) }; read = [:] }
        guard let style = style?.style else { return out }
        read = read.filter { out.used.contains($0.key) }
        for k in out.used where read[k] == nil { if let b = a.tiles[k] { read[k] = VectorSource.tile(
            b,
            names: style.names,
            points: true
        ) } }
        var found = WorldNames.names(
            wishes.compactMap { w in read[w.key].map { (w.key, $0) } },
            coarser: coarser.compactMap { k, gaps in k.flatMap { k in read[k].map { (k, $0, gaps) } } }
                .sorted { ($0.0.level, $0.0.x, $0.0.y) > ($1.0.level, $1.0.x, $1.0.y) },
            style,
            f,
            land: a.land
        )
        // (those that are seen where it is not known yet what there is; in other colours as soon as those are read)
        var stay = Set<String>()
        for n in WorldNames.staying(
            standing.values.filter { $0.left == nil }.map(\.name),
            gaps: gaps,
            beside: found,
            f,
            land: a.land
        ) {
            out.used.insert(n.tile)
            if standing[n.id]?.style != a.style, let b = a.tiles[n.tile] {
                if read[n.tile] == nil { read[n.tile] = VectorSource.tile(b, names: style.names, points: true) }
                if let new = read[n.tile].flatMap({ WorldNames.again(n, $0, style) }) { found.append(new) }
            } else {
                stay.insert(n.id)
                found.append(n)
            }
        }

        if let l = a.sight { found.removeAll { n in l.hides(n.at, land: a.land(n.at) ?? f.shift) } }

        // How large each is, and where it goes.
        if pictures
            .count >
            1000 { let stay = Set(standing.values.map(\.key)); pictures = pictures.filter { stay.contains($0.key) } }
        var names: [(name: WorldName, picture: NamePicture, style: String)] = []
        for n in found.sorted(by: { ($0.importance, $0.id) < ($1.importance, $1.id) }).prefix(Self.most) {
            if stay.contains(n.id), let s = standing[n.id],
               let p = pictures[s.key] { names.append((n, p, s.style)); continue }
            let key = NamePicture.Key(
                text: n.text,
                look: n.look,
                stand: n.stand,
                kind: n.kind,
                isDark: a.style == "ground-dark"
            )
            if pictures[key] == nil {
                let missing = missing(key, a)
                out.missing.formUnion(missing)
                // (as it was, until the letters for its new look are there)
                if !missing.isEmpty { if let s = standing[n.id], s.left == nil, let p = pictures[s.key] { names.append((
                    s.name,
                    p,
                    s.style
                )) }; continue }
                pictures[key] = picture(key)
            }
            if let p = pictures[key] { names.append((n, p, a.style)) }
        }
        out.isAll = gaps.isEmpty && out.missing.isEmpty
        settle(f.time, shownAt: a.shownAt)
        let places = NameBoard.place(names.map { n in
            NameBoard.Name(
                at: n.name.at,
                sign: n.picture.sign,
                places: n.picture.places,
                stays: standing[n.name.id].flatMap { $0.left == nil ? $0.side : nil }
            )
        }, beside: a.signs, labels: a.labels, reserved: a.reserved, f, land: a.land)

        // Who comes, stays and goes. (First who goes: for their room others may wait.)
        let placed = Set(zip(names, places).compactMap { $1 == nil ? nil : $0.name.id })
        for (id, s) in standing where s.left == nil && !placed.contains(id) { standing[id]!.left = Self.soon }
        var there = Set<String>()
        for (n, place) in zip(names, places) {
            guard let side = place else { continue }
            let old = standing[n.name.id], isNew = old == nil || old?.left != nil
            guard room(for: n.picture) else {
                out.isShort = true
                // (as it was, until others have made room; without others it makes room itself)
                if !isNew, isSomeGoing { there.insert(n.name.id) }
                continue
            }
            there.insert(n.name.id)
            var s = Standing(
                name: n.name,
                key: n.picture.key,
                style: n.style,
                side: side,
                height: a.land(n.name.at) ?? f.shift,
                came: isNew ? Self.soon : old!.came,
                left: nil
            )
            if !isNew, !a.isCalm, let old {
                // (finer land still comes while it is on its way: it goes on from where it is)
                if s.height == old.height { (s.off, s.moved) = (old.off, old.moved) }
                else if case let off = old.seen(at: f.time) - s.height, abs(off) > SignGround.least { (
                    s.off,
                    s.moved
                ) = (off, Self.soon) }
            }
            standing[n.name.id] = s
        }
        for (id, s) in standing where s.left == nil && !there.contains(id) { standing[id]!.left = Self.soon }
        // (without others that go there is no more room later either; without the picture there may be memory for it later)
        out.isShort = out.isShort && (isSomeGoing || all == nil)
        let shapes = last
        out.batch = batch(f)
        if out.batch != nil, !fresh.isEmpty { out.load = load() }
        // (no memory for the list or the pictures: those that are drawn stay until there is)
        if last != shapes, out.batch == nil || !fresh.isEmpty { (last, out.batch, out.isShort) = (shapes, nil, true) }
        return out
    }

    /// Whether some of the names in the picture are not to be seen any more: their room will be free.
    private var isSomeGoing: Bool {
        let stay = Set(standing.values.lazy.filter { $0.left == nil }.map(\.key))
        return spots.contains { !stay.contains($0.key) }
    }

    /// The last names are seen since then; those that have faded away are gone.
    private func settle(_ now: Double, shownAt: Double) {
        for (id, s) in standing {
            if s.came < 0 { standing[id]!.came = shownAt }
            if s.off != 0 {
                if s.moved < 0 { standing[id]!.moved = shownAt }
                if standing[id]!.moved + SignGround.takes < now { standing[id]!.off = 0 }
            }
            guard let left = s.left.map({ $0 < 0 ? shownAt : $0 }) else { continue }
            if left + NameShader.fade < now { standing[id] = nil } else { standing[id]!.left = left }
        }
    }

    private func batch(_ f: WorldFrame) -> NameBatch? {
        let list = standing.values.filter { spots[$0.key] != nil && pictures[$0.key] != nil }.sorted { (
            $0.name.importance,
            $0.name.id
        ) > ($1.name.importance, $1.name.id) }
        let shapes = list.map { Shape(
            id: $0.name.id,
            key: $0.key,
            side: $0.side,
            height: $0.height,
            isLeaving: $0.left != nil
        ) }
        guard shapes != last, let all else { return nil }
        last = shapes
        number += 1
        // (counted from a little before them, so that they are small numbers however long the app has run: who came before that has long been there)
        let began = f.time - 10, middle = LocalFrame(f.middle), whole = SIMD2(Float(wide), Float(high))
        let names = list.map { s in
            let p = pictures[s.key]!, spot = spots[s.key]!.spot, m = middle.metres(s.name.at), aside = p.lower[min(
                s.side,
                p.lower.count - 1
            )]
            spots[s.key]!.used = number
            func time(_ t: Double) -> Float {
                t < 0 ? -1 : Float(max(0, t - began))
            }
            return NameShader.Name(
                corner: SIMD2(Float(p.corner.x), Float(p.corner.y + aside)),
                size: SIMD2<Float>(p.size),
                from: SIMD2(Float(spot.x), Float(spot.y)) / whole,
                part: SIMD2(Float(spot.width), Float(spot.height)) / whole,
                x: Float(m.x),
                y: Float(m.y),
                z: Float(s.height),
                came: time(s.came),
                left: s.left.map(time) ?? NameShader.Name.stays,
                off: Float(s.off),
                moved: s.off == 0 ? 0 : time(s.moved),
                aside: Float(aside)
            )
        }
        // (never of no bytes; of nothing but numbers, so it is copied as it is)
        let bytes = max(1, names.count) * MemoryLayout<NameShader.Name>.stride
        guard let buffer = device.makeBuffer(length: bytes, options: .storageModeShared) else { return nil }
        buffer.label = "Names"
        names.withUnsafeBytes { if let from = $0.baseAddress { buffer.contents().copyMemory(
            from: from,
            byteCount: $0.count
        ) } }
        return NameBatch(
            names: names,
            middle: middle,
            zoom: f.zoom,
            since: began,
            picture: all,
            isMoving: names.contains { $0.off != 0 },
            buffer: buffer
        )
    }

    /// The pictures that are not in the one of all yet, for the graphics chip. nil: there is no memory
    private func load() -> NameLoad? {
        guard let all, let buffer = device.makeBuffer(
            length: fresh.values.reduce(0) { $0 + $1.count },
            options: .storageModeShared
        ) else { return nil }
        buffer.label = "New names"
        var at = 0, copies: [NameLoad.Copy] = []
        for (key, bytes) in fresh {
            guard let spot = spots[key]?.spot else { continue }
            bytes.withUnsafeBytes { (buffer.contents() + at).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            copies.append(.init(offset: at, spot: spot))
            at += bytes.count
        }
        fresh = [:]
        return NameLoad(picture: all, buffer: buffer, copies: copies)
    }

    /// Finds a name its place in the picture. Where one was that is not seen any more it may go at once: it is copied there after the last frame with that one. → whether it has one
    private func room(for p: NamePicture) -> Bool {
        if spots[p.key] != nil { return true }
        if all == nil {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm,
                width: wide,
                height: high,
                mipmapped: false
            )
            (d.usage, d.storageMode) = (.shaderRead, .private)
            all = device.makeTexture(descriptor: d)
            all?.label = "Names"
        }
        guard all != nil else { return false }
        var spot = atlas.take(p.width, p.height)
        if spot == nil {
            // (those not seen for longest go, until it fits)
            let stay = Set(standing.values.map(\.key))
            for (key, s) in spots.filter({ !stay.contains($0.key) }).sorted(by: { $0.value.used < $1.value.used }) {
                atlas.give(s.spot)
                (spots[key], fresh[key]) = (nil, nil)
                spot = atlas.take(p.width, p.height)
                if spot != nil { break }
            }
        }
        guard let spot else { return false }
        (spots[p.key], fresh[p.key]) = ((spot, number + 1), p.pixels())
        return true
    }

    /// The letters of a name that are not there yet; the others are read.
    private func missing(_ key: NamePicture.Key, _ a: Ask) -> [TileKey] {
        guard let font = NameStyle.fonts.firstIndex(of: key.look.font) else { return [] }
        return NameWriting.ranges(key.text).map { TileKey(font, $0, 0) }.filter { k in
            if glyphs[k] != nil || a.noLetters.contains(k) { return false }
            guard let blob = a.letters[k] else { return true }
            glyphs[k] = blob.read(0, as: UInt8.self) { try? NameGlyphs(Data($0)) }
            return false
        }
    }

    /// nil: it has no letters
    private func picture(_ key: NamePicture.Key) -> NamePicture? {
        guard let font = NameStyle.fonts.firstIndex(of: key.look.font) else { return nil }
        return NamePicture(key) { c in self.glyphs[TileKey(font, Int(c >> 8), 0)]?.glyphs[c] }
    }
}
