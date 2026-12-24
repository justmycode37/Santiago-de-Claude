import CoreGraphics
import CoreLocation
import Foundation
import Metal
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

/// A name's picture, drawn once and kept.
nonisolated struct NamePicture: Equatable, Sendable {
    struct Key: Hashable, Sendable { var text: String, look: NameLook }
    var key: Key
    var image: CGImage
    /// Points, with the halo; and the halo's part of it on each side.
    var size: CGSize, edge: Double

    static func == (a: Self, b: Self) -> Bool { a.key == b.key }
}

/// Which names of the flat map stand in the world, and their pictures: found and drawn away from the main thread. What shows them (`WorldNamesLayer`) is the map's own:
/// so they and the stops' names make room for each other.
final class NamePart: WorldPart {
    struct Shown: Sendable, Equatable { var name: WorldName, picture: NamePicture }
    /// The names there are now; those whose letters are not there yet are missing.
    var show: ([Shown]) -> Void = { _ in }

    private let maker = NameMaker()
    private var tiles: Int?, letters: Int?
    private var blobs: [TileKey: TileBlob] = [:], nothing: Set<TileKey> = []
    private var glyphs: [TileKey: TileBlob] = [:], noGlyphs: Set<TileKey> = [], wantedGlyphs: Set<TileKey> = []
    private var wanted: Set<TileKey> = []
    private var version = 0, seen = -1, asked = 0.0, told = 0.0
    private var seenFrom: View?, isBusy = false
    /// What the names were last looked for: with the same there is nothing new.
    private struct View: Equatable {
        var latitude: Double, longitude: Double, zoom: Double, pitch: Double, bearing: Double, shift: Double
        var isDark: Bool, satellite: Bool, land: Int
    }
    private weak var world: WorldContext?

    /// Seconds between two looks at which names there are while the map moves.
    private static let often = 0.3

    /// The land goes first, without it there is no world to write on; a name is worth more than the ground further away.
    nonisolated static func rank(_ away: Double) -> Float { max(100, TileQueue.rank(away: away) * 0.7) }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        self.world = world
        guard !isBusy else { return false }
        let now = View(latitude: frame.middle.latitude, longitude: frame.middle.longitude, zoom: frame.zoom, pitch: frame.pitch, bearing: frame.bearing, shift: frame.shift,
                       isDark: world.look.isDark, satellite: world.look.satellite, land: world.ground?.version ?? 0)
        guard now != seenFrom || seen != version else { return false }
        // (a map that stands still has no other frame for it)
        guard frame.time - asked > Self.often else { world.soon(Self.often - (frame.time - asked)); return false }
        (asked, seenFrom, seen) = (frame.time, now, version)
        let feed = world.feed
        if tiles == nil {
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
        let wishes = WorldNames.tiles(frame), keys = Set(wishes.map(\.key))
        if keys != wanted || frame.time - told > 1, let tiles {
            (wanted, told) = (keys, frame.time)
            feed.want(tiles, wishes.lazy.filter { self.blobs[$0.key] == nil && !self.nothing.contains($0.key) }.map { TileQueue.Wish(key: $0.key, rank: Self.rank($0.near)) })
        }
        if blobs.count > 120 { blobs = blobs.filter { keys.contains($0.key) } }
        let there = wishes.compactMap { w in blobs[w.key].map { (w.key, $0) } }
        // (none of the tiles is there yet: that does not say that there are no names. The first one that comes looks again)
        guard !there.isEmpty || keys.isSubset(of: nothing) else { return false }
        isBusy = true
        let style = world.look.satellite ? "ground-satellite" : world.look.isDark ? "ground-dark" : "ground-light"
        Task { [maker, glyphs, noGlyphs, land = world.ground?.heights] in
            let (names, missing) = await maker.names(there, style, frame, glyphs, noGlyphs, land: land ?? { @Sendable _ in nil })
            isBusy = false
            if let letters, !missing.isEmpty || !wantedGlyphs.isEmpty {
                wantedGlyphs = missing
                feed.want(letters, missing.map { TileQueue.Wish(key: $0, rank: Self.rank(0)) })
            }
            show(names)
            // (it moved meanwhile, or something came: in a frame of its own)
            feed.arrived()
        }
        return false
    }

    func encode(_ pass: WorldPass, _ encoder: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}

    func shrink() {
        // (names that are seen stay, and so do the tiles they are from: without those the next look would find none)
        blobs = world?.isSeen == true ? blobs.filter { wanted.contains($0.key) } : [:]
        // (what was still to come is asked for again, by a map at rest too)
        (seenFrom, told) = (nil, -.infinity)
        Task { [maker] in await maker.shrink() }
    }
}

/// Reads the tiles, chooses the names and draws them.
private actor NameMaker {
    private var style: (name: String, style: NameStyle)?
    private var read: [TileKey: VectorTile] = [:]
    private var glyphs: [TileKey: NameGlyphs] = [:]
    private var pictures: [NamePicture.Key: (picture: NamePicture, used: Int)] = [:]
    private var count = 0

    /// Names shown at most: with more the map would be full of them long before.
    private static let most = 220
    /// Pixels a point: as sharp as the sharpest phone.
    private static let scale = 3.0

    func shrink() { (read, pictures) = ([:], [:]) }

    func names(_ tiles: [(TileKey, TileBlob)], _ styleName: String, _ frame: WorldFrame, _ letters: [TileKey: TileBlob], _ none: Set<TileKey>,
               land: @Sendable (CLLocationCoordinate2D) -> Double?) -> ([NamePart.Shown], missing: Set<TileKey>) {
        count += 1
        if style?.name != styleName { style = GroundDrawing.file(styleName).flatMap { try? NameStyle($0) }.map { (styleName, $0) }; read = [:] }
        guard let style = style?.style else { return ([], []) }
        let keys = Set(tiles.map(\.0))
        read = read.filter { keys.contains($0.key) }
        for (key, blob) in tiles where read[key] == nil { read[key] = VectorSource.tile(blob, names: style.names, points: true) }
        let all = WorldNames.names(tiles.compactMap { t in read[t.0].map { (t.0, $0) } }, style, frame, land: land)
        var out: [NamePart.Shown] = [], missing: Set<TileKey> = []
        for n in all.sorted(by: { $0.importance < $1.importance }).prefix(Self.most) {
            let key = NamePicture.Key(text: n.text, look: n.look)
            if pictures[key] == nil, let p = draw(key, letters, none, &missing) { pictures[key] = (p, count) }
            guard let p = pictures[key]?.picture else { continue }
            pictures[key]!.used = count
            out.append(NamePart.Shown(name: n, picture: p))
        }
        if pictures.count > 700 { pictures = pictures.filter { count - $0.value.used < 20 } }
        return (out, missing)
    }

    /// nil: some of its letters are not there yet (`missing`), or it has none
    private func draw(_ key: NamePicture.Key, _ letters: [TileKey: TileBlob], _ none: Set<TileKey>, _ missing: inout Set<TileKey>) -> NamePicture? {
        guard let font = NameStyle.fonts.firstIndex(of: key.look.font) else { return nil }
        var isWhole = true
        for r in NameWriting.ranges(key.text) {
            let k = TileKey(font, r, 0)
            if glyphs[k] != nil || none.contains(k) { continue }
            if let blob = letters[k] { glyphs[k] = blob.read(0, as: UInt8.self) { try? NameGlyphs(Data($0)) } } else { missing.insert(k); isWhole = false }
        }
        guard isWhole else { return nil }
        let w = NameWriting(key.text, key.look) { c in self.glyphs[TileKey(font, Int(c >> 8), 0)]?.glyphs[c] }
        let p = w.pixels(scale: Self.scale)
        guard p.width > 0, p.height > 0, let data = CGDataProvider(data: Data(p.bytes) as CFData),
              let image = CGImage(width: p.width, height: p.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: p.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return NamePicture(key: key, image: image, size: CGSize(width: w.width, height: w.height), edge: w.edge)
    }
}
