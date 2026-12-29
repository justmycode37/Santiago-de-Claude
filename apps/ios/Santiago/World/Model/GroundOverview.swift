import Foundation

/// Coarse levels (z 6–8) of swisstopo's open vector map (`ch.swisstopo.base.vt`, built by `apps/ios/scripts/make-ground-overview.py`)
/// bundled in the app and served locally whenever absent from disk (never fetched from the network and never written into `TileShelf`,
/// so a newer tile on disk always wins). Regenerate with `apps/ios/scripts/make-ground-overview.py` for each new map edition.
nonisolated struct GroundOverview: Sendable {
    private let data: Data
    private let places: [TileKey: Range<Int>]

    /// nil: not a valid `"SNGO"` file.
    init?(_ data: Data) {
        func word(_ i: Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
        }
        guard data.count >= 8, data.starts(with: Array("SNGO".utf8)) else { return nil }
        let n = word(4)
        guard n > 0, n < 10_000 else { return nil }
        let headerEnd = 8 + n * 20
        guard data.count >= headerEnd else { return nil }
        var places: [TileKey: Range<Int>] = [:]
        places.reserveCapacity(n)
        for i in 0 ..< n {
            let at = 8 + i * 20
            let z = word(at), x = word(at + 4), y = word(at + 8), from = word(at + 12), size = word(at + 16)
            guard z <= 14 else { return nil }
            let limit = 1 << z
            guard x >= 0, x < limit, y >= 0, y < limit,
                  from >= headerEnd, size >= 0, size <= 8_000_000,
                  from <= data.count - size else { return nil }
            places[TileKey(z, x, y)] = from ..< (from + size)
        }
        (self.data, self.places) = (data, places)
    }

    var keys: Set<TileKey> { Set(places.keys) }
    func contains(_ k: TileKey) -> Bool {
        places[k] != nil
    }

    /// Decompressed MVT payload for `k`, empty `Data()` when the tile has no kept layers, or `nil` if absent.
    func tile(_ k: TileKey) -> Data? {
        guard let range = places[k] else { return nil }
        if range.isEmpty { return Data() }
        return try? (data.subdata(in: range) as NSData).decompressed(using: .zlib) as Data
    }

    /// The app's bundled coarse vector overview, mapped into memory; nil when absent.
    static let app: GroundOverview? = (Bundle.main.url(
        forResource: "ground-overview",
        withExtension: "bin",
        subdirectory: "Data/Map"
    )
        ?? Bundle.main.url(forResource: "ground-overview", withExtension: "bin")
        ?? ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
        .map { URL(filePath: $0 + "/Map/ground-overview.bin") })
        .flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }.flatMap(GroundOverview.init)

    /// Maps and indexes `ground-overview.bin` off the main actor before Frame 1.
    @concurrent static func warm() async {
        _ = app
    }
}
