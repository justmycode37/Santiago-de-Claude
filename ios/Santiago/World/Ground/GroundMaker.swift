import CoreGraphics
import Foundation
import Metal
import simd

/// Makes the pages of the ground's picture in the background, two at a time: from swisstopo's aerial pictures, or drawn from its vector tiles in the flat map's own style.
final class GroundMaker {
    enum Kind: Equatable {
        case photo
        /// `decks`: bridges are drawn for themselves.
        case map(dark: Bool, decks: Bool)
        /// Where there is something, and the finest level of pages of it.
        var bounds: MercatorRect {
            self == .photo ? MercatorRect(west: LocalFrame.x(4.75), north: LocalFrame.y(48.74), east: LocalFrame.x(11.60), south: LocalFrame.y(45.22)) // (PHOTOS in scripts/build-map-style.mjs)
                : MercatorRect(west: LocalFrame.x(4.6), north: LocalFrame.y(48.5), east: LocalFrame.x(12.2), south: LocalFrame.y(45.0))
        }
        var last: Int { GroundPages.last }
        var look: Int { switch self { case .photo: 1; case let .map(dark, decks): 2 + (dark ? 1 : 0) + (decks ? 2 : 0) } }
        /// That of the pages above the level from which on bridges are left out.
        var coarse: Int { switch self { case .photo: 1; case let .map(dark, _): 2 + (dark ? 1 : 0) } }
    }

    private final class Tile { let blob: TileBlob; var used: Int; init(_ blob: TileBlob, _ used: Int) { (self.blob, self.used) = (blob, used) } }
    /// The tiles as they came, by source and place.
    private var tiles: [TileQueue.Job: Tile] = [:]
    private var nothing: Set<TileQueue.Job> = []
    private var sources: [Int] = []
    private var kind: Kind?
    /// Those a page of `Kind.map(decks: true)` leaves out.
    var decks: BridgeIndex?
    private var wanted: Set<TileQueue.Job> = [], told = 0.0
    private var asked = 0.0, version = 0, seen = -1
    /// The pages the last look was for.
    private var looked = 0
    /// What a frame does at most one of: begin a page, find out which tiles are missing, ask for them.
    private enum Step { case make, look, ask }
    private var step = Step.make, missing: [TileQueue.Job: Float] = [:]
    private var free: [any MTLBuffer] = [], leaving: [(buffer: any MTLBuffer, frame: Int)] = []
    private var ready: [(key: TileKey, buffer: any MTLBuffer)] = []
    private var making: [TileKey: Task<Void, Never>] = [:]
    /// Grows when all becomes something else: what is still on its way then is of no use.
    private var turn = 0
    private let drawing = GroundDrawing()
    /// Seconds of a processor each page took, for the numbers.
    private(set) var took: [Double] = []

    func build(_ gpu: WorldGPU) -> Bool {
        free = (0..<3).compactMap { _ in gpu.device.makeBuffer(length: GroundPages.full * GroundPages.full * 4, options: .storageModeShared) }
        return free.count == 3
    }

    /// - Parameter keeping: the tiles stay: light and dark are drawn from the same ones, and who looks at the photos for a moment comes back.
    func clear(keeping: Bool = false) {
        free += ready.map(\.buffer)
        ready = []
        making.values.forEach { $0.cancel() }
        making = [:]
        if !keeping { tiles = [:] }
        turn += 1
        seen = -1
        (wanted, missing, step) = ([], [:], .make)
        told = 0
    }

    /// The tiles a page is made of: four photos, or one of the map and one of its relief.
    private func needs(_ kind: Kind, _ page: TileKey) -> [TileQueue.Job] {
        if kind == .photo { return (0..<4).map { TileQueue.Job(source: sources[0], key: GroundPages.child(page, $0)) } }
        let k = page.level > 14 ? GroundPages.parent(page, up: Int(page.level) - 14) : page
        // (there is no relief worth drawing further out)
        return page.level < 10 ? [TileQueue.Job(source: sources[1], key: k)] : [TileQueue.Job(source: sources[1], key: k), TileQueue.Job(source: sources[2], key: k)]
    }

    /// Pages are being made, or wait to be copied.
    var isAtWork: Bool { !making.isEmpty || !ready.isEmpty }

    /// That page cannot be had for now: one of its tiles was asked for in vain.
    func lacks(_ kind: Kind, _ page: TileKey, _ feed: TileFeed) -> Bool {
        !sources.isEmpty && needs(kind, page).contains { feed.hasFailed($0) && tiles[$0] == nil && !nothing.contains($0) }
    }

    func prepare(_ kind: Kind, _ wishes: [GroundPages.Wish], _ frame: WorldFrame, _ world: WorldContext, isBusy: Bool) -> Bool {
        let feed = world.feed, count = world.gpu.ring.frame
        if sources.isEmpty {
            func add(_ s: any TileSource, _ i: Int) {
                sources.append(feed.add(s) { [weak self] key, blob in
                    guard let self else { return }
                    let job = TileQueue.Job(source: sources[i], key: key)
                    if let blob { tiles[job] = Tile(blob, world.gpu.ring.frame) } else { nothing.insert(job) }
                    version += 1
                })
            }
            add(PhotoSource(), 0)
            add(VectorSource(name: "base"), 1)
            add(VectorSource(name: "relief"), 2)
        }
        if self.kind != kind {
            self.kind = kind
            for s in sources { feed.want(s, []) }
        }
        // (the graphics chip is done with these)
        for i in leaving.indices.reversed() where leaving[i].frame <= world.gpu.ring.finished { free.append(leaving.remove(at: i).buffer); seen = -1 }

        // (what nobody wants any more is given up)
        for (k, t) in making where !wishes.contains(where: { $0.key == k }) { t.cancel() }
        // One thing in a frame, and none in one in which the land asks for its tiles: together they were the longest frames there are.
        // And only when something is new: other pages, a tile that came, room to make one. Tiles that cannot be had do not keep the map awake; the feed asks again.
        var hash = Hasher()
        for w in wishes.prefix(48) { hash.combine(w.key) }
        let now = hash.finalize(), isNew = seen != version || looked != now
        let due = step != .make || seen != version || isNew && frame.time - asked > 0.1
        if due, !isBusy { switch step {
        case .make:
            var began = false
            if !free.isEmpty, making.count < 2, let w = wishes.prefix(24).first(where: { w in making[w.key] == nil && !ready.contains { $0.key == w.key } && needs(kind, w.key).allSatisfy { tiles[$0] != nil || nothing.contains($0) } }) {
                make(kind, w.key, free.removeLast(), feed)
                began = true
            }
            // (perhaps there is another one to begin)
            if !began || free.isEmpty || making.count >= 2 { step = .look } else { seen = -1 }
        case .look:
            (asked, seen, looked, step) = (frame.time, version, now, .ask)
            missing.removeAll(keepingCapacity: true)
            for w in wishes.prefix(48) { for j in needs(kind, w.key) {
                if let t = tiles[j] { t.used = count } else if !nothing.contains(j) { missing[j] = min(missing[j] ?? .infinity, w.rank) }
            } }
        case .ask:
            step = .make
            // (what is wanted often stays the same for a while)
            let keys = Set(missing.keys)
            if keys != wanted || frame.time - told > 1 && !keys.isEmpty { (wanted, told) = (keys, frame.time); for s in kind == .photo ? sources.prefix(1) : sources.suffix(2) {
                feed.want(s, missing.compactMap { $0.key.source == s ? TileQueue.Wish(key: $0.key.key, rank: $0.value) : nil })
            } }
            if tiles.count > 400 { for (k, _) in tiles.sorted(by: { $0.value.used < $1.value.used }).prefix(tiles.count - 300) { tiles[k] = nil } }
        } }
        if step != .make || isNew && isBusy { return true }
        if isNew, !due { world.soon(0.11) }
        // (a buffer that comes back when its frame is done may be what the next page waits for)
        return !leaving.isEmpty && !wishes.isEmpty
    }

    /// The next page that is ready and still wanted.
    func next(_ wishes: [GroundPages.Wish]) -> (key: TileKey, buffer: any MTLBuffer)? {
        while let first = ready.first {
            if wishes.contains(where: { $0.key == first.key }) { return first }
            free.append(ready.removeFirst().buffer)
            seen = -1
        }
        return nil
    }
    /// That one is copied in this frame.
    func sent(_ frame: Int) { leaving.append((ready.removeFirst().buffer, frame)) }

    nonisolated struct Memory: @unchecked Sendable { let to: UnsafeMutableRawPointer }

    private func make(_ kind: Kind, _ key: TileKey, _ buffer: any MTLBuffer, _ feed: TileFeed) {
        let to = Memory(to: buffer.contents()), turn = turn, drawing = drawing, bridges = decks
        var photos: [(blob: TileBlob, x: Int, y: Int)] = [], needed: [TileBlob?] = []
        if kind == .photo {
            for y in -1...2 { for x in -1...2 {
                // (the corners' few pixels are the edges' too)
                if x == -1 || x == 2, y == -1 || y == 2 { continue }
                if let t = tiles[TileQueue.Job(source: sources[0], key: TileKey(Int(key.level) + 1, Int(key.x) * 2 + x, Int(key.y) * 2 + y))] { photos.append((t.blob, x, y)) }
            } }
        } else { needed = needs(kind, key).map { tiles[$0]?.blob } }
        making[key] = Task {
            let seconds: Double
            switch kind {
            case .photo: seconds = await GroundDrawing.photos(photos, to)
            case let .map(dark, decks): seconds = await drawing.map(key, dark: dark, decks: decks ? bridges : nil, base: needed.first ?? nil, relief: needed.count > 1 ? needed[1] : nil, to)
            }
            let isWhole = !Task.isCancelled
            if isWhole, took.count < 1000 { took.append(seconds) }
            if turn == self.turn { making[key] = nil }
            seen = -1 // (there is room for the next one)
            if turn == self.turn, isWhole { ready.append((key, buffer)) } else { free.append(buffer) }
            feed.arrived()
        }
    }
}

/// swisstopo's aerial pictures, 256 pixels wide, kept as they come: packed they are a tenth of the size.
nonisolated struct PhotoSource: TileSource {
    let name = "photo", version = 1
    let limit = 200_000_000
    /// (400: outside Switzerland)
    let empty: Set<Int> = [204, 400, 403, 404]
    func proof(_ key: TileKey) -> URL? { url(TileKey(7, 66, 45)) }
    func url(_ k: TileKey) -> URL? { URL(string: "https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/\(k.level)/\(k.x)/\(k.y).jpeg") }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
        guard data.starts(with: [0xff, 0xd8]) else { throw TileBlob.Failure.damaged }
        var w = TileBlob.Writer()
        w.add([UInt8](data))
        return try w.blob()
    }
}

/// swisstopo's vector tiles, the same as the flat map's: "base" or "relief". What neither the ground nor its names need is left out (their own shading), the rest kept packed.
nonisolated struct VectorSource: TileSource {
    let name: String, version = 3
    let limit = 120_000_000
    private static let names: Set<String> = ["landcover", "landuse", "water", "waterway", "transportation", "building", "building_ln", "contour_line", "aeroway", "construct", "boundary", "park", "hachure", "scree",
                                              "place", "mountain_peak", "water_name", "poi", "transportation_name", "area_name", "aerodrome_label", "spot_elevation"]
    func proof(_ key: TileKey) -> URL? { URL(string: "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.\(name).vt/v1.0.0/tiles.json") }
    func url(_ k: TileKey) -> URL? { URL(string: "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.\(name).vt/v1.0.0/\(k.level)/\(k.x)/\(k.y).pbf") }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
        guard !data.isEmpty else { return nil }
        let data = try VectorTile.only(Self.names, of: data)
        var w = TileBlob.Writer()
        w.add([UInt8](try (data as NSData).compressed(using: .lzfse) as Data))
        return try w.blob()
    }
    static func tile(_ blob: TileBlob, names: Set<String>, points: Bool = false) -> VectorTile? {
        let packed = blob.read(0, as: UInt8.self) { Data($0) }
        return (try? (packed as NSData).decompressed(using: .lzfse) as Data).flatMap { try? VectorTile($0, names: names, points: points) }
    }
}
