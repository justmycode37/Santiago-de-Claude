import Compression
import CoreGraphics
import Foundation
import Metal
import simd

/// Makes the pages of the ground's picture in the background: from swisstopo's aerial pictures, from a disk cache of
/// already-rendered pages (LZ4-compressed), or drawn in parallel from swisstopo's vector tiles in the flat map's own style.
final class GroundMaker {
    enum Kind: Equatable {
        case photo
        /// `decks`: bridges are drawn for themselves.
        case map(dark: Bool, decks: Bool)
        /// Where there is something, and the finest level of pages of it.
        var bounds: MercatorRect {
            self == .photo ? MercatorRect(west: LocalFrame.x(5.96), north: LocalFrame.y(47.81), east: LocalFrame.x(10.49), south: LocalFrame.y(45.82))
                : MercatorRect(west: LocalFrame.x(4.6), north: LocalFrame.y(48.5), east: LocalFrame.x(12.2), south: LocalFrame.y(45.0))
        }
        var last: Int { GroundPages.last }
        var look: Int { switch self { case .photo: 1; case let .map(dark, decks): 2 + (dark ? 1 : 0) + (decks ? 2 : 0) } }
    }

    private final class Tile { let blob: TileBlob; var used: Int; init(_ blob: TileBlob, _ used: Int) { (self.blob, self.used) = (blob, used) } }
    /// The tiles as they came, by source and place.
    private var tiles: [TileQueue.Job: Tile] = [:]
    private var nothing: Set<TileQueue.Job> = []
    private var sources: [Int] = []
    private var kind: Kind?
    private var wanted: Set<TileQueue.Job> = [], told = 0.0
    private var asked = 0.0, version = 0, seen = -1
    /// The pages the last look was for.
    private var looked = 0
    /// What a frame does at most one of in legacy mode: begin a page, find out which tiles are missing, ask for them.
    private enum Step { case make, look, ask }
    private var step = Step.make, missing: [TileQueue.Job: Float] = [:]
    private var free: [any MTLBuffer] = [], leaving: [(buffer: any MTLBuffer, frame: Int)] = []
    private var ready: [(key: TileKey, buffer: any MTLBuffer, rank: Float)] = []
    private var making: [TileKey: Task<Void, Never>] = [:]
    /// Grows when all becomes something else: what is still on its way then is of no use.
    private var turn = 0
    /// Parallel drawing workers: each holds its own parsed `VectorTile` cache so four pages rasterize simultaneously.
    private let drawings = (0..<4).map { _ in GroundDrawing() }
    private var workerLoad = [0, 0, 0, 0]
    /// Disk caches of LZ4-compressed rendered map pages keyed by `Kind.look` (20 MB per look; stays within base map's 120 MB total).
    private var pageShelves: [Int: TileShelf] = [:]
    private var cacheFolder: URL?
    private var cacheMissed: Set<TileKey> = []
    /// Seconds of a processor each page took, for the numbers.
    private(set) var took: [Double] = []
    var isBusy: Bool { !making.isEmpty || !ready.isEmpty || step != .make }

    private static let pageCacheVersion = 1
    private nonisolated static let rawPageBytes = GroundPages.full * GroundPages.full * 4

    func build(_ gpu: WorldGPU) -> Bool {
        let count = WorldLoadMode.legacy ? 3 : 6
        free = (0..<count).compactMap { _ in gpu.device.makeBuffer(length: Self.rawPageBytes, options: .storageModeShared) }
        return free.count == count
    }

    /// - Parameter keeping: the tiles stay: light and dark are drawn from the same ones, and who looks at the photos for a moment comes back.
    func clear(keeping: Bool = false) {
        free += ready.map(\.buffer)
        ready = []
        making.values.forEach { $0.cancel() }
        making = [:]
        workerLoad = [0, 0, 0, 0]
        cacheMissed = []
        if !keeping { tiles = [:] }
        turn += 1
        seen = -1
        (wanted, missing, step) = ([], [:], .make)
        told = 0
    }

    private func pageShelf(for kind: Kind) -> TileShelf? {
        guard !WorldLoadMode.legacy, kind != .photo, let folder = cacheFolder else { return nil }
        let look = kind.look
        if let existing = pageShelves[look] { return existing }
        let shelf = TileShelf(folder: folder, name: "ground-page-\(look)", version: Self.pageCacheVersion, limit: 20_000_000)
        pageShelves[look] = shelf
        return shelf
    }

    /// The tiles a page is made of: four photos, or one of the map and one of its relief.
    private func needs(_ kind: Kind, _ page: TileKey) -> [TileQueue.Job] {
        if kind == .photo { return (0..<4).map { TileQueue.Job(source: sources[0], key: GroundPages.child(page, $0)) } }
        let k = page.level > 14 ? GroundPages.parent(page, up: Int(page.level) - 14) : page
        // (there is no relief worth drawing further out)
        return page.level < 10 ? [TileQueue.Job(source: sources[1], key: k)] : [TileQueue.Job(source: sources[1], key: k), TileQueue.Job(source: sources[2], key: k)]
    }

    func prepare(_ kind: Kind, _ wishes: [GroundPages.Wish], _ frame: WorldFrame, _ world: WorldContext, isBusy: Bool) -> Bool {
        let feed = world.feed, count = world.gpu.ring.frame
        if sources.isEmpty {
            cacheFolder = feed.folderURL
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
        var hash = Hasher()
        for w in wishes.prefix(48) { hash.combine(w.key) }
        let now = hash.finalize(), isNew = seen != version || looked != now

        if WorldLoadMode.legacy {
            // One thing in a frame, and none in one in which the land asks for its tiles: together they were the longest frames there are.
            // And only when something is new: other pages, a tile that came, room to make one. Tiles that cannot be had do not keep the map awake; the feed asks again.
            let due = step != .make || seen != version || isNew && frame.time - asked > 0.1
            if due, !isBusy { switch step {
            case .make:
                var began = false
                if !free.isEmpty, making.count < 2, let w = wishes.prefix(24).first(where: { w in making[w.key] == nil && !ready.contains { $0.key == w.key } && needs(kind, w.key).allSatisfy { tiles[$0] != nil || nothing.contains($0) } }) {
                    make(kind, w.key, w.rank, free.removeLast(), feed, worker: 0, pageShelf: nil)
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

        // Fast path: start up to 4 concurrent pages (cached pages first, without waiting for vector tiles) and request missing vector tiles in the same frame.
        let shelf = pageShelf(for: kind)
        let maxWorkers = 4
        if !free.isEmpty, making.count < maxWorkers {
            for w in wishes.prefix(32) {
                if free.isEmpty || making.count >= maxWorkers { break }
                if making[w.key] != nil || ready.contains(where: { $0.key == w.key }) { continue }
                if let shelf, !cacheMissed.contains(w.key), shelf.isOnDisk(w.key) != false {
                    makeFromCache(kind, w.key, w.rank, free.removeLast(), shelf, feed)
                    continue
                }
                if needs(kind, w.key).allSatisfy({ tiles[$0] != nil || nothing.contains($0) }) {
                    let worker = pickWorker(for: w.key)
                    make(kind, w.key, w.rank, free.removeLast(), feed, worker: worker, pageShelf: shelf)
                }
            }
        }

        let due = seen != version || (isNew && (frame.time - asked > 0.08 || wanted.isEmpty))
        if due {
            (asked, seen, looked) = (frame.time, version, now)
            missing.removeAll(keepingCapacity: true)
            for w in wishes.prefix(48) {
                if let shelf, !cacheMissed.contains(w.key), shelf.isOnDisk(w.key) != false { continue }
                for j in needs(kind, w.key) {
                    if let t = tiles[j] { t.used = count } else if !nothing.contains(j) { missing[j] = min(missing[j] ?? .infinity, w.rank) }
                }
            }
            let keys = Set(missing.keys)
            if keys != wanted || frame.time - told > 1 && !keys.isEmpty {
                (wanted, told) = (keys, frame.time)
                for s in kind == .photo ? sources.prefix(1) : sources.suffix(2) {
                    feed.want(s, missing.compactMap { $0.key.source == s ? TileQueue.Wish(key: $0.key.key, rank: $0.value) : nil })
                }
            }
            if tiles.count > 400 { for (k, _) in tiles.sorted(by: { $0.value.used < $1.value.used }).prefix(tiles.count - 300) { tiles[k] = nil } }
        }
        if isNew, !due { world.soon(0.09) }
        return !leaving.isEmpty && !wishes.isEmpty
    }

    private func pickWorker(for key: TileKey) -> Int {
        let k = key.level > 14 ? GroundPages.parent(key, up: Int(key.level) - 14) : key
        let preferred = Int(UInt(bitPattern: Int(k.x) &* 73856093 ^ Int(k.y) &* 19349663) % UInt(drawings.count))
        if workerLoad[preferred] == 0 { return preferred }
        return workerLoad.indices.min { workerLoad[$0] < workerLoad[$1] } ?? preferred
    }

    /// The next page that is ready and still wanted.
    func next(_ wishes: [GroundPages.Wish]) -> (key: TileKey, buffer: any MTLBuffer)? {
        while let first = ready.first {
            if wishes.contains(where: { $0.key == first.key }) { return (first.key, first.buffer) }
            free.append(ready.removeFirst().buffer)
            seen = -1
        }
        return nil
    }

    /// Up to `limit` ready pages still wanted, ordered by priority in fast mode.
    func nextBatch(_ wishes: [GroundPages.Wish], upTo limit: Int) -> [(key: TileKey, buffer: any MTLBuffer)] {
        if !ready.isEmpty {
            var kept: [(key: TileKey, buffer: any MTLBuffer, rank: Float)] = []
            for item in ready {
                if wishes.contains(where: { $0.key == item.key }) {
                    kept.append(item)
                } else {
                    free.append(item.buffer)
                    seen = -1
                }
            }
            if !WorldLoadMode.legacy, kept.count > 1 { kept.sort { $0.rank < $1.rank } }
            ready = kept
        }
        return ready.prefix(limit).map { ($0.key, $0.buffer) }
    }
    /// That one is copied in this frame.
    func sent(_ frame: Int) { leaving.append((ready.removeFirst().buffer, frame)) }

    nonisolated struct Memory: @unchecked Sendable { let to: UnsafeMutableRawPointer }

    private func makeFromCache(_ kind: Kind, _ key: TileKey, _ rank: Float, _ buffer: any MTLBuffer, _ shelf: TileShelf, _ feed: TileFeed) {
        let to = Memory(to: buffer.contents()), turn = turn
        making[key] = Task {
            let (ok, seconds) = await Self.unpackPage(shelf, key, to)
            let isWhole = !Task.isCancelled
            if turn == self.turn { making[key] = nil }
            seen = -1
            if turn == self.turn, isWhole, ok {
                if took.count < 1000 { took.append(seconds) }
                ready.append((key, buffer, rank))
                feed.arrived()
                return
            }
            free.append(buffer)
            if turn == self.turn, isWhole, !ok {
                cacheMissed.insert(key)
                version += 1
                feed.arrived()
            }
        }
    }

    private func make(_ kind: Kind, _ key: TileKey, _ rank: Float, _ buffer: any MTLBuffer, _ feed: TileFeed, worker: Int, pageShelf: TileShelf?) {
        let to = Memory(to: buffer.contents()), turn = turn, drawing = drawings[worker]
        workerLoad[worker] += 1
        var photos: [(blob: TileBlob, x: Int, y: Int)] = [], needed: [TileBlob?] = []
        if kind == .photo {
            for y in -1...2 { for x in -1...2 {
                // (the corners' few pixels are the edges' too)
                if x == -1 || x == 2, y == -1 || y == 2 { continue }
                if let t = tiles[TileQueue.Job(source: sources[0], key: TileKey(Int(key.level) + 1, Int(key.x) * 2 + x, Int(key.y) * 2 + y))] { photos.append((t.blob, x, y)) }
            } }
        } else { needed = needs(kind, key).map { tiles[$0]?.blob } }
        let cacheShelf = (pageShelf != nil && needed.allSatisfy { $0 != nil }) ? pageShelf : nil
        making[key] = Task {
            let seconds = await Self.renderPage(kind, key, drawing: drawing, photos: photos, needed: needed, to: to, pageShelf: cacheShelf)
            let isWhole = !Task.isCancelled
            if isWhole, took.count < 1000 { took.append(seconds) }
            if turn == self.turn {
                making[key] = nil
                workerLoad[worker] = max(0, workerLoad[worker] - 1)
            }
            seen = -1 // (there is room for the next one)
            if turn == self.turn, isWhole { ready.append((key, buffer, rank)) } else { free.append(buffer) }
            feed.arrived()
        }
    }

    @concurrent private nonisolated static func renderPage(
        _ kind: Kind, _ key: TileKey, drawing: GroundDrawing,
        photos: [(blob: TileBlob, x: Int, y: Int)], needed: [TileBlob?],
        to: Memory, pageShelf: TileShelf?
    ) async -> Double {
        let seconds: Double
        switch kind {
        case .photo: seconds = await GroundDrawing.photos(photos, to)
        case let .map(dark, decks): seconds = await drawing.map(key, dark: dark, decks: decks, base: needed.first ?? nil, relief: needed.count > 1 ? needed[1] : nil, to)
        }
        if !Task.isCancelled, let pageShelf {
            let copy = Data(bytes: to.to, count: Self.rawPageBytes)
            Task.detached(priority: .utility) { Self.packPage(copy, into: pageShelf, key: key) }
        }
        return seconds
    }

    @concurrent private nonisolated static func unpackPage(_ shelf: TileShelf, _ key: TileKey, _ memory: Memory) async -> (Bool, Double) {
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        guard case let .tile(blob) = shelf.read(key) else { return (false, 0) }
        let ok = blob.read(0, as: UInt8.self) { src -> Bool in
            guard let base = src.baseAddress, !src.isEmpty else { return false }
            let n = compression_decode_buffer(memory.to.assumingMemoryBound(to: UInt8.self), Self.rawPageBytes, base, src.count, nil, COMPRESSION_LZ4)
            return n == Self.rawPageBytes
        }
        return (ok, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9)
    }

    private nonisolated static func packPage(_ raw: Data, into shelf: TileShelf, key: TileKey) {
        let capacity = raw.count + 65536
        var dst = [UInt8](repeating: 0, count: capacity)
        let n = raw.withUnsafeBytes { src in
            dst.withUnsafeMutableBufferPointer { out in
                guard let s = src.baseAddress, let d = out.baseAddress else { return 0 }
                return compression_encode_buffer(d, capacity, s.assumingMemoryBound(to: UInt8.self), src.count, nil, COMPRESSION_LZ4)
            }
        }
        guard n > 0 else { return }
        var w = TileBlob.Writer()
        w.add(Array(dst.prefix(n)))
        if let blob = try? w.blob() { shelf.writeAsync(key, blob) }
    }
}

/// swisstopo's aerial pictures, 256 pixels wide, kept as they come: packed they are a tenth of the size.
nonisolated struct PhotoSource: TileSource {
    let name = "photo", version = 1
    let limit = 200_000_000
    var countsTowardUpload: Bool { false }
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
    /// 80 MB vector tiles + up to 40 MB rendered light/dark ground page caches in `GroundMaker` = 120 MB base map disk budget.
    let limit = 80_000_000
    var countsTowardUpload: Bool { false }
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
