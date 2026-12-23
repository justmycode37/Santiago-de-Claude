import CoreGraphics
import Foundation
import Metal
import simd

/// Makes the pages of the ground's picture in the background, two at a time: from swisstopo's aerial pictures, or drawn from its vector tiles in the flat map's own style.
final class GroundMaker {
    enum Kind: Equatable {
        case photo, map(dark: Bool)
        /// Where there is something, and the finest level of pages of it.
        var bounds: MercatorRect {
            self == .photo ? MercatorRect(west: LocalFrame.x(5.96), north: LocalFrame.y(47.81), east: LocalFrame.x(10.49), south: LocalFrame.y(45.82))
                : MercatorRect(west: LocalFrame.x(4.6), north: LocalFrame.y(48.5), east: LocalFrame.x(12.2), south: LocalFrame.y(45.0))
        }
        var last: Int { GroundPages.last }
    }

    private struct Tile { var blob: TileBlob, used: Int }
    /// The tiles as they came, by source and place.
    private var tiles: [TileQueue.Job: Tile] = [:]
    private var nothing: Set<TileQueue.Job> = []
    private var sources: [Int] = []
    private var kind: Kind?
    private var asked = 0.0, version = 0, seen = -1
    private var free: [any MTLBuffer] = [], leaving: [(buffer: any MTLBuffer, frame: Int)] = []
    private var ready: [(key: TileKey, buffer: any MTLBuffer)] = []
    private var making: Set<TileKey> = []
    /// Grows when all becomes something else: what is still on its way then is of no use.
    private var turn = 0
    private let drawing = GroundDrawing()
    /// Seconds each page took, for the numbers.
    private(set) var took: [Double] = []

    func build(_ gpu: WorldGPU) -> Bool {
        free = (0..<3).compactMap { _ in gpu.device.makeBuffer(length: GroundPages.full * GroundPages.full * 4, options: .storageModeShared) }
        return free.count == 3
    }

    func clear() {
        free += ready.map(\.buffer)
        ready = []
        making = []
        tiles = [:]
        turn += 1
        seen = -1
    }

    /// The tiles a page is made of: four photos, or one of the map and one of its relief.
    private func needs(_ kind: Kind, _ page: TileKey) -> [TileQueue.Job] {
        if kind == .photo { return (0..<4).map { TileQueue.Job(source: sources[0], key: GroundPages.child(page, $0)) } }
        let k = page.level > 14 ? GroundPages.parent(page, up: Int(page.level) - 14) : page
        // (there is no relief worth drawing further out)
        return page.level < 11 ? [TileQueue.Job(source: sources[1], key: k)] : [TileQueue.Job(source: sources[1], key: k), TileQueue.Job(source: sources[2], key: k)]
    }

    func prepare(_ kind: Kind, _ wishes: [GroundPages.Wish], _ frame: WorldFrame, _ world: WorldContext) -> Bool {
        let feed = world.feed, count = world.gpu.ring.frame
        if sources.isEmpty {
            func add(_ s: any TileSource, _ i: Int) {
                sources.append(feed.add(s) { [weak self] key, blob in
                    guard let self else { return }
                    let job = TileQueue.Job(source: sources[i], key: key)
                    if let blob { tiles[job] = Tile(blob: blob, used: world.gpu.ring.frame) } else { nothing.insert(job) }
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
        for i in leaving.indices.reversed() where leaving[i].frame <= world.gpu.ring.finished { free.append(leaving.remove(at: i).buffer) }

        for w in wishes where !free.isEmpty && making.count < 2 && !making.contains(w.key) && !ready.contains(where: { $0.key == w.key }) {
            if needs(kind, w.key).allSatisfy({ tiles[$0] != nil || nothing.contains($0) }) { make(kind, w.key, free.removeLast(), feed) }
        }
        let due = frame.time - asked > 0.1 || seen != version
        if due {
            (asked, seen) = (frame.time, version)
            var list: [TileQueue.Job: Float] = [:]
            for w in wishes.prefix(48) { for j in needs(kind, w.key) {
                if tiles[j] != nil { tiles[j]!.used = count } else if !nothing.contains(j) { list[j] = min(list[j] ?? .infinity, w.rank) }
            } }
            for s in kind == .photo ? sources.prefix(1) : sources.suffix(2) {
                feed.want(s, list.compactMap { $0.key.source == s ? TileQueue.Wish(key: $0.key.key, rank: $0.value) : nil })
            }
            if tiles.count > 400 { for (k, _) in tiles.sorted(by: { $0.value.used < $1.value.used }).prefix(tiles.count - 300) { tiles[k] = nil } }
        }
        return !due && !wishes.isEmpty || !ready.isEmpty
    }

    /// Gives the next page that is ready and still wanted to `take`, which says whether it had room for it.
    func hand(_ wishes: [GroundPages.Wish], _ ring: WorldRing, _ take: (TileKey, any MTLBuffer) -> Bool) {
        while let (key, buffer) = ready.first {
            guard wishes.contains(where: { $0.key == key }) else { ready.removeFirst(); free.append(buffer); continue }
            if take(key, buffer) { ready.removeFirst(); leaving.append((buffer, ring.frame)) }
            return
        }
    }

    nonisolated struct Memory: @unchecked Sendable { let to: UnsafeMutableRawPointer }

    private func make(_ kind: Kind, _ key: TileKey, _ buffer: any MTLBuffer, _ feed: TileFeed) {
        making.insert(key)
        let to = Memory(to: buffer.contents()), turn = turn, drawing = drawing
        var photos: [(blob: TileBlob, x: Int, y: Int)] = [], needed: [TileBlob?] = []
        if kind == .photo {
            for y in -1...2 { for x in -1...2 {
                // (the corners' few pixels are the edges' too)
                if x == -1 || x == 2, y == -1 || y == 2 { continue }
                if let t = tiles[TileQueue.Job(source: sources[0], key: TileKey(Int(key.level) + 1, Int(key.x) * 2 + x, Int(key.y) * 2 + y))] { photos.append((t.blob, x, y)) }
            } }
        } else { needed = needs(kind, key).map { tiles[$0]?.blob } }
        Task {
            let began = ProcessInfo.processInfo.systemUptime
            switch kind {
            case .photo: await GroundDrawing.photos(photos, to)
            case let .map(dark): await drawing.map(key, dark: dark, base: needed.first ?? nil, relief: needed.count > 1 ? needed[1] : nil, to)
            }
            if took.count < 1000 { took.append(ProcessInfo.processInfo.systemUptime - began) }
            if turn == self.turn { making.remove(key); ready.append((key, buffer)) } else { free.append(buffer) }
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

/// swisstopo's vector tiles, the same as the flat map's: "base" or "relief". Read once to see that they are whole, and kept packed.
nonisolated struct VectorSource: TileSource {
    let name: String, version = 1
    let limit = 120_000_000
    func url(_ k: TileKey) -> URL? { URL(string: "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.\(name).vt/v1.0.0/\(k.level)/\(k.x)/\(k.y).pbf") }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
        guard !data.isEmpty else { return nil }
        _ = try VectorTile(data)
        var w = TileBlob.Writer()
        w.add([UInt8](try (data as NSData).compressed(using: .lzfse) as Data))
        return try w.blob()
    }
    static func tile(_ blob: TileBlob, names: Set<String>) -> VectorTile? {
        let packed = blob.read(0, as: UInt8.self) { Data($0) }
        return (try? (packed as NSData).decompressed(using: .lzfse) as Data).flatMap { try? VectorTile($0, names: names) }
    }
}
