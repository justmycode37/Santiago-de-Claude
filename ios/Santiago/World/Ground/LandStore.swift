import Foundation
import Metal

/// The tiles of the land on the graphics chip: one texture of heights and one of slopes, a slice for each tile. All slices are of one size and
/// made once, so the land takes the same memory everywhere.
final class LandStore {
    /// How many tiles there are at most: some 32 MB.
    static let layers = 192

    let heights: any MTLTexture, slopes: any MTLTexture
    var slots: [TileKey: LandSlot] = [:]
    private(set) var land = LandHeights()
    private var free: [Int]
    private var busy: Set<TileKey> = []
    /// Frames the graphics chip may still be drawing.
    static let inFlight = 4

    init?(_ device: any MTLDevice) {
        func texture(_ format: MTLPixelFormat, _ side: Int) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor()
            (d.textureType, d.pixelFormat, d.width, d.height, d.arrayLength) = (.type2DArray, format, side, side, Self.layers)
            (d.usage, d.storageMode) = (.shaderRead, .shared)
            return device.makeTexture(descriptor: d)
        }
        guard let h = texture(.r16Unorm, LandGrid.side), let s = texture(.rg8Snorm, LandGrid.fine) else { return nil }
        (heights, slopes) = (h, s)
        heights.label = "land heights"
        slopes.label = "land slopes"
        free = Array((0..<Self.layers).reversed())
    }

    /// Puts a tile into a slice of its own, off the main thread: nothing draws from it before that is done.
    /// - Parameter done: it can be drawn, or there was no room (what is on the screen needs all of it)
    func put(_ key: TileKey, _ blob: TileBlob, count: Int, now: @escaping () -> Double, done: @escaping () -> Void) {
        guard slots[key] == nil, !busy.contains(key), let layer = free.popLast() ?? room(count) else { return }
        busy.insert(key)
        let heights = Sendables(heights), slopes = Sendables(slopes)
        Task {
            let quarters = await Self.copy(blob, layer, heights, slopes)
            busy.remove(key)
            guard let (low, range, quarters) = quarters else { free.append(layer); return }
            // (one after the other: a tile waits until the one above it has come in, so there are never two steps at once)
            var born = now(), above = LandGrid.parent(key)
            while above.level >= LandTree.first { if let s = slots[above] { born = max(born, s.born + LandTree.fade); break }; above = LandGrid.parent(above) }
            slots[key] = LandSlot(layer: layer, low: low, range: range, quarters: quarters, born: born, used: count)
            land.add(key, blob)
            done()
        }
    }

    private struct Sendables: @unchecked Sendable { let texture: any MTLTexture; init(_ t: any MTLTexture) { texture = t } }

    @concurrent private nonisolated static func copy(_ blob: TileBlob, _ layer: Int, _ heights: Sendables, _ slopes: Sendables) async -> (Float, Float, [LandTile.Quarter])? {
        let head = blob.array(0, as: Float.self), side = LandGrid.side, fine = LandGrid.fine
        guard head.count == 2, blob.size(2) == side * side * 2, blob.size(3) == fine * fine * 2 else { return nil }
        blob.read(2, as: UInt16.self) { heights.texture.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, slice: layer, withBytes: $0.baseAddress!, bytesPerRow: side * 2, bytesPerImage: 0) }
        blob.read(3, as: SIMD2<Int8>.self) { slopes.texture.replace(region: MTLRegionMake2D(0, 0, fine, fine), mipmapLevel: 0, slice: layer, withBytes: $0.baseAddress!, bytesPerRow: fine * 2, bytesPerImage: 0) }
        return (head[0], head[1], blob.array(1))
    }

    /// The slice of the tile that was not used for longest; never one of the first level, and none the graphics chip may still read.
    private func room(_ count: Int) -> Int? {
        var oldest: (key: TileKey, used: Int)?
        for (k, s) in slots where k.level > LandTree.first && s.used < (oldest?.used ?? count - Self.inFlight) { oldest = (k, s.used) }
        guard let key = oldest?.key, let slot = slots.removeValue(forKey: key) else { return nil }
        land.remove(key)
        return slot.layer
    }

    /// After a warning about memory, or when the world is put away: the textures stay with their slices (they are one piece), the maps of the files go.
    var bytes: Int { heights.allocatedSize + slopes.allocatedSize }
}

/// swisstopo's terrain, "swissALTI3D" in 3D tiles.
nonisolated struct LandSource: TileSource {
    let name = "land", version = LandTile.version
    let limit = 250_000_000
    func url(_ k: TileKey) -> URL? {
        LandGrid.exists(k) ? URL(string: "https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/20250101/\(k.level)/\(k.x)/\(k.y).terrain?v=1.43646.0") : nil
    }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? { try LandTile(QuantizedMesh(data), key).blob() }
}
