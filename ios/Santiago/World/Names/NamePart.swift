import CoreGraphics
import CoreLocation
import Foundation
import Metal
import QuartzCore
import simd

/// Letters of swisstopo's typefaces from the service the flat map has them from: `level` is the typeface (`NameStyle.fonts`), `x` which 256.
nonisolated struct GlyphSource: TileSource {
    let name = "glyphs", version = 2
    let limit = 20_000_000
    /// (letters a typeface does not have come as an empty file: any other answer says "not now", and a name waits for them)
    let empty: Set<Int> = []
    func url(_ k: TileKey) -> URL? {
        guard NameStyle.fonts.indices.contains(Int(k.level)), let font = NameStyle.fonts[Int(k.level)].addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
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

    private var program: (any MTLRenderPipelineState)?
    private var maker: NameMaker?
    private weak var gpu: WorldGPU?
    private weak var world: WorldContext?
    private var tiles: Int?, letters: Int?
    private var blobs: [TileKey: TileBlob] = [:], nothing: Set<TileKey> = []
    private var glyphs: [TileKey: TileBlob] = [:], noGlyphs: Set<TileKey> = [], wantedGlyphs: Set<TileKey> = []
    private var wanted: Set<TileKey> = []
    private var version = 0, asked = -1.0, told = 0.0, isBusy = false

    /// What the names were last asked for: with the same there is nothing to ask.
    private struct Seen: Equatable {
        var latitude: Double, longitude: Double, zoom: Double, pitch: Double, bearing: Double, shift: Double
        var style: String, version: Int, land: Int
    }
    private var seen: Seen?

    /// The names that are drawn.
    private struct Drawn { var batch: NameBatch, slice: WorldArena.Slice, at: Double }
    private var drawn: Drawn?
    private var coming: (batch: NameBatch, since: Double)?
    /// Names no longer drawn, and the last frame that did; those up to `done` no frame reads any more: their room in the picture is free.
    private var leaving: [(number: Int, frame: Int)] = [], done = 0

    /// Seconds between two answers. (MapLibre's own names have 0.3.)
    private static let often = 0.25
    /// Seconds names wait at most for a frame in which no tile arrives.
    private static let waits = 0.1

    /// The land goes first, without it there is no world to write on; a name is worth more than the ground further away.
    nonisolated static func rank(_ away: Double) -> Float { max(100, TileQueue.rank(away: away) * 0.7) }

    #if DEBUG
    /// None is shown (`WorldScenes`).
    static var isOff = false
    /// Seconds of the main thread's work for names in each frame, while it is measured.
    static var took: [Double]?
    private var spent = 0.0
    private static var busy: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
    #endif
    @inline(__always) private func measured<T>(_ work: () -> T) -> T {
        #if DEBUG
        let start = Self.busy
        defer { spent += Self.busy - start }
        #endif
        return work()
    }

    /// Every name there is room for is there and has come in. (For pictures and tests.)
    var isSettled: Bool { !isBusy && coming == nil && drawn != nil }
    /// How many there are, without those that go.
    var count: Int { drawn?.batch.names.count { $0.left == NameShader.Name.stays } ?? 0 }

    /// The map has laid out its own signs, or vehicles have moved. - Returns: whether that is another picture
    func stand(beside signs: [WorldSign], labels: [CGRect]) -> Bool {
        guard signs != self.signs || labels != self.labels else { return false }
        (self.signs, self.labels) = (signs, labels)
        version += 1
        return true
    }

    func build(_ gpu: WorldGPU) async throws {
        program = try await gpu.pipeline(try await gpu.library(NameShader.source), "nameVertex", "nameFragment", blend: .over, into: .map)
        (maker, self.gpu) = (NameMaker(gpu.device), gpu)
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        self.world = world
        #if DEBUG
        if Self.isOff { return false }
        Self.took?.append(spent)
        spent = 0
        #endif
        return measured {
            // (never in a frame that has tiles to take in)
            if let c = coming, world.feed.delivered == 0 || frame.time - c.since > Self.waits { coming = nil; show(c.batch, frame, world) }
            while let l = leaving.first, l.frame <= world.gpu.ring.finished { done = l.number; leaving.removeFirst() }
            ask(frame, world)
            return coming != nil || frame.time - (drawn?.at ?? -1) < NameShader.fade
        }
    }

    private func show(_ b: NameBatch, _ frame: WorldFrame, _ world: WorldContext) {
        let gpu = world.gpu
        if let d = drawn {
            gpu.arena.give(d.slice, after: gpu.ring.frame)
            leaving.append((d.batch.number, gpu.ring.frame))
        }
        drawn = nil
        guard let slice = gpu.arena.take(max(1, b.names.count) * MemoryLayout<NameShader.Name>.stride) else { leaving.append((b.number, gpu.ring.frame)); seen = nil; return }
        b.names.withUnsafeBytes { if let from = $0.baseAddress { slice.contents.copyMemory(from: from, byteCount: $0.count) } }
        drawn = Drawn(batch: b, slice: slice, at: frame.time)
    }

    private func ask(_ frame: WorldFrame, _ world: WorldContext) {
        guard !isBusy, coming == nil, let maker else { return }
        let look = world.look, style = look.satellite ? "ground-satellite" : look.isDark ? "ground-dark" : "ground-light"
        let now = Seen(latitude: frame.middle.latitude, longitude: frame.middle.longitude, zoom: frame.zoom, pitch: frame.pitch, bearing: frame.bearing, shift: frame.shift,
                       style: style, version: version, land: world.ground?.version ?? 0)
        guard now != seen else { return }
        let since = frame.time - asked
        // (other colours at once; and at the end of a move once more, though no frame is due then)
        guard since > Self.often || seen?.style != style else { world.soon(Self.often - since); return }
        (seen, asked, isBusy) = (now, frame.time, true)
        load(world.feed)
        let ask = NameMaker.Ask(frame: frame, style: style, tiles: blobs, letters: glyphs, noLetters: noGlyphs, signs: signs, labels: labels,
                                land: world.ground?.heights ?? { @Sendable _ in nil }, done: done, shownAt: drawn?.at ?? frame.time)
        Task(priority: .medium) { [weak self, weak world] in
            let a = await maker.make(ask)
            guard let self else { return }
            self.measured {
                self.isBusy = false
                if let world { self.want(a, world.feed) }
                if let b = a.batch { self.coming = (b, CACurrentMediaTime()) }
                if a.isShort { self.seen = nil }
                // (it moved meanwhile, or something came: in a frame of its own)
                world?.feed.arrived()
            }
        }
    }

    private func load(_ feed: TileFeed) {
        guard tiles == nil else { return }
        tiles = feed.add(VectorSource(name: "base")) { [weak self] key, blob in
            guard let self else { return }
            if let blob { blobs[key] = blob } else { nothing.insert(key) }
            version += 1
        }
        letters = feed.add(GlyphSource()) { [weak self] key, blob in
            guard let self else { return }
            if let blob { glyphs[key] = blob } else { noGlyphs.insert(key) }
            version += 1
        }
    }

    private func want(_ a: NameMaker.Answer, _ feed: TileFeed) {
        if a.keys != wanted || asked - told > 1, let tiles {
            (wanted, told) = (a.keys, asked)
            feed.want(tiles, a.tiles.lazy.filter { self.blobs[$0.key] == nil && !self.nothing.contains($0.key) }.map { TileQueue.Wish(key: $0.key, rank: Self.rank($0.near)) })
        }
        if blobs.count > 120 { blobs = blobs.filter { a.keys.contains($0.key) } }
        if let letters, !a.missing.isEmpty || !wantedGlyphs.isEmpty {
            wantedGlyphs = a.missing
            feed.want(letters, a.missing.map { TileQueue.Wish(key: $0, rank: Self.rank(0)) })
        }
    }

    func encode(_ pass: WorldPass, _ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}

    /// Over everything the world has drawn, as the flat map has its names; under the map's own signs.
    func over(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext, _ map: WorldOver) {
        #if DEBUG
        if Self.isOff { return }
        #endif
        guard let program, let d = drawn, !d.batch.names.isEmpty else { return }
        measured {
            var place = frame.place(d.batch.middle)
            var now = NameShader.Now(pixels: map.pixels, scale: map.scale, blend: map.blend, time: Float(frame.time - d.batch.since), began: Float(d.at - d.batch.since))
            e.setRenderPipelineState(program)
            e.setDepthStencilState(world.gpu.always)
            e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
            e.setVertexBuffer(d.slice.buffer, offset: d.slice.offset, index: 3)
            e.setVertexBytes(&now, length: MemoryLayout<NameShader.Now>.stride, index: 4)
            e.setFragmentTexture(d.batch.picture, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: d.batch.names.count)
            world.calls += 1
        }
    }

    func shrink() {
        // (what was still to come is asked for again, by a map at rest too)
        (seen, told) = (nil, -.infinity)
        // Names that are seen stay, and so do the tiles they are from: without those the next answer would be that there are none.
        let isSeen = world?.isSeen == true
        blobs = isSeen ? blobs.filter { wanted.contains($0.key) } : [:]
        Task { [maker] in await maker?.shrink(all: !isSeen) }
        guard !isSeen else { return }
        if let d = drawn, let gpu { gpu.arena.give(d.slice, after: gpu.ring.frame) }
        (drawn, coming) = (nil, nil)
    }
}

/// Names as they are drawn until the next ones: where each stands, and the picture they are all in.
nonisolated struct NameBatch: @unchecked Sendable {
    var number: Int
    /// The least important first: it is drawn under the others.
    var names: [NameShader.Name]
    var middle: LocalFrame
    /// What the names' times are counted from.
    var since: Double
    /// (Only written where no frame reads: `NameMaker.room`.)
    var picture: any MTLTexture
}

/// Reads the tiles, chooses the names, finds room for them and draws them into the picture.
private actor NameMaker {
    struct Ask: Sendable {
        var frame: WorldFrame, style: String
        var tiles: [TileKey: TileBlob], letters: [TileKey: TileBlob], noLetters: Set<TileKey>
        var signs: [WorldSign], labels: [CGRect], land: @Sendable (CLLocationCoordinate2D) -> Double?
        /// The last names no frame reads any more, and when the last ones came.
        var done: Int, shownAt: Double
    }
    struct Answer: Sendable {
        var tiles: [WorldNames.Wish], keys: Set<TileKey>, missing: Set<TileKey>
        /// nil: the same as before.
        var batch: NameBatch?
        /// Not all had room in the picture: to be asked again once frames are done with others.
        var isShort = false
    }

    private let device: any MTLDevice
    private var style: (name: String, style: NameStyle)?
    private var read: [TileKey: VectorTile] = [:]
    private var glyphs: [TileKey: NameGlyphs] = [:]
    private var pictures: [NamePicture.Key: NamePicture] = [:]

    /// A name that is seen, or goes.
    private struct Standing { var name: WorldName, key: NamePicture.Key, side: Int, height: Double, came: Double, left: Double? }
    private var standing: [String: Standing] = [:]
    private struct Shape: Equatable { var id: String, key: NamePicture.Key, side: Int, height: Double, isLeaving: Bool }
    private var last: [Shape] = [], number = 0, since: Double?

    private var all: (any MTLTexture)?, atlas = NameAtlas(width: wide, height: high)
    private var spots: [NamePicture.Key: (spot: NameAtlas.Spot, used: Int)] = [:]

    /// Names looked at, at most: with more the map would be full of them long before.
    private static let most = 220
    /// Pixels of the picture they are all in: 8 MB, room for about three times the names that are shown at once.
    private static let wide = 2048, high = 1024
    /// (with the names that come next)
    private static let soon = -1.0

    init(_ device: any MTLDevice) { self.device = device }

    /// - Parameter all: else the names that are seen stay as they are
    func shrink(all isAll: Bool) {
        read = [:]
        guard isAll else {
            let stay = Set(standing.values.map(\.key))
            pictures = pictures.filter { stay.contains($0.key) }
            return
        }
        (pictures, spots, standing, last) = ([:], [:], [:], [])
        (all, atlas) = (nil, NameAtlas(width: Self.wide, height: Self.high))
    }

    func make(_ a: Ask) -> Answer {
        let f = a.frame, wishes = WorldNames.tiles(f)
        var out = Answer(tiles: wishes, keys: Set(wishes.map(\.key)), missing: [])
        if style?.name != a.style { style = GroundDrawing.file(a.style).flatMap { try? NameStyle($0) }.map { (a.style, $0) }; read = [:] }
        guard let style = style?.style else { return out }
        read = read.filter { out.keys.contains($0.key) }
        for w in wishes where read[w.key] == nil { if let b = a.tiles[w.key] { read[w.key] = VectorSource.tile(b, names: style.names, points: true) } }
        let found = WorldNames.names(wishes.compactMap { w in read[w.key].map { (w.key, $0) } }, style, f, land: a.land)

        // How large each is, and where it goes.
        if pictures.count > 1000 { let stay = Set(standing.values.map(\.key)); pictures = pictures.filter { stay.contains($0.key) } }
        var names: [(name: WorldName, picture: NamePicture)] = []
        for n in found.sorted(by: { ($0.importance, $0.id) < ($1.importance, $1.id) }).prefix(Self.most) {
            let key = NamePicture.Key(text: n.text, look: n.look, stand: n.stand, kind: n.kind, isDark: a.style == "ground-dark")
            if pictures[key] == nil { pictures[key] = picture(key, a, &out.missing) }
            if let p = pictures[key] { names.append((n, p)) }
        }
        settle(f.time, shownAt: a.shownAt)
        let places = NameBoard.place(names.map { n in
            NameBoard.Name(at: n.name.at, sign: n.picture.sign, places: n.picture.places, stays: standing[n.name.id].flatMap { $0.left == nil ? $0.side : nil })
        }, beside: a.signs, labels: a.labels, f, land: a.land)

        // Who comes, stays and goes.
        var there = Set<String>()
        for (n, place) in zip(names, places) {
            guard let side = place else { continue }
            guard room(for: n.picture, done: a.done) else { out.isShort = true; continue }
            there.insert(n.name.id)
            let old = standing[n.name.id], isNew = old == nil || old?.left != nil
            standing[n.name.id] = Standing(name: n.name, key: n.picture.key, side: side, height: a.land(n.name.at) ?? f.shift, came: isNew ? Self.soon : old!.came, left: nil)
        }
        for (id, s) in standing where s.left == nil && !there.contains(id) { standing[id]!.left = Self.soon }
        out.batch = batch(f)
        // (without others to wait for there is no more room later either)
        out.isShort = out.isShort && spots.contains { $0.value.used > a.done && $0.value.used < number }
        return out
    }

    /// The last names are seen since then; those that have faded away are gone.
    private func settle(_ now: Double, shownAt: Double) {
        for (id, s) in standing {
            if s.came < 0 { standing[id]!.came = shownAt }
            if let left = s.left { if left < 0 { standing[id]!.left = shownAt } else if left + NameShader.fade < now { standing[id] = nil } }
        }
    }

    private func batch(_ f: WorldFrame) -> NameBatch? {
        let list = standing.values.filter { spots[$0.key] != nil && pictures[$0.key] != nil }.sorted { ($0.name.importance, $0.name.id) > ($1.name.importance, $1.name.id) }
        let shapes = list.map { Shape(id: $0.name.id, key: $0.key, side: $0.side, height: $0.height, isLeaving: $0.left != nil) }
        guard shapes != last, let all else { return nil }
        last = shapes
        number += 1
        let began = since ?? f.time, middle = LocalFrame(f.middle), whole = SIMD2(Float(Self.wide), Float(Self.high))
        since = began
        let names = list.map { s in
            let p = pictures[s.key]!, spot = spots[s.key]!.spot, m = middle.metres(s.name.at)
            spots[s.key]!.used = number
            func time(_ t: Double) -> Float { t < 0 ? -1 : Float(max(0, t - began)) }
            return NameShader.Name(corner: SIMD2(Float(p.corner.x), Float(p.corner.y + p.lower[min(s.side, p.lower.count - 1)])), size: SIMD2<Float>(p.size),
                                   from: SIMD2(Float(spot.x), Float(spot.y)) / whole, part: SIMD2(Float(spot.width), Float(spot.height)) / whole,
                                   x: Float(m.x), y: Float(m.y), z: Float(s.height), came: time(s.came), left: s.left.map(time) ?? NameShader.Name.stays)
        }
        return NameBatch(number: number, names: names, middle: middle, since: began, picture: all)
    }

    /// Puts a name into the picture, where no frame on its way reads; → whether it is in it.
    private func room(for p: NamePicture, done: Int) -> Bool {
        if spots[p.key] != nil { return true }
        if all == nil {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: Self.wide, height: Self.high, mipmapped: false)
            (d.usage, d.storageMode) = (.shaderRead, .shared)
            all = device.makeTexture(descriptor: d)
            all?.label = "Names"
        }
        guard let all else { return false }
        var spot = atlas.take(p.width, p.height)
        if spot == nil {
            // (those not seen for longest go, until it fits)
            let stay = Set(standing.values.map(\.key))
            for (key, s) in spots.filter({ $0.value.used <= done && !stay.contains($0.key) }).sorted(by: { $0.value.used < $1.value.used }) {
                atlas.give(s.spot)
                spots[key] = nil
                spot = atlas.take(p.width, p.height)
                if spot != nil { break }
            }
        }
        guard let spot else { return false }
        p.pixels().withUnsafeBytes { all.replace(region: MTLRegionMake2D(spot.x, spot.y, spot.width, spot.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: spot.width * 4) }
        spots[p.key] = (spot, number + 1)
        return true
    }

    /// nil: some of its letters are not there yet (`missing`), or it has none
    private func picture(_ key: NamePicture.Key, _ a: Ask, _ missing: inout Set<TileKey>) -> NamePicture? {
        guard let font = NameStyle.fonts.firstIndex(of: key.look.font) else { return nil }
        var isWhole = true
        for r in NameWriting.ranges(key.text) {
            let k = TileKey(font, r, 0)
            if glyphs[k] != nil || a.noLetters.contains(k) { continue }
            if let blob = a.letters[k] { glyphs[k] = blob.read(0, as: UInt8.self) { try? NameGlyphs(Data($0)) } } else { missing.insert(k); isWhole = false }
        }
        return isWhole ? NamePicture(key) { c in self.glyphs[TileKey(font, Int(c >> 8), 0)]?.glyphs[c] } : nil
    }
}
