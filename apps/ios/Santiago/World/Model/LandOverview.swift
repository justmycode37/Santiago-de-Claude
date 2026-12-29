import Foundation

/// The coarse levels of all of Switzerland's land, in the app (`apps/ios/scripts/make-land-overview.py` makes the file): the first frame has mountains, with or
/// without a connection. The tiles are as swisstopo has them, packed.
nonisolated struct LandOverview: Sendable {
    private let data: Data
    private let places: [TileKey: Range<Int>]

    /// nil: not such a file.
    init?(_ data: Data) {
        func word(_ i: Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(
                fromByteOffset: i,
                as: UInt32.self
            ))) }
        }
        guard data.count >= 8, data.starts(with: Array("SNLO".utf8)) else { return nil }
        let n = word(4)
        guard n > 0, n < 10_000, data.count >= 8 + n * 20 else { return nil }
        var places: [TileKey: Range<Int>] = [:]
        for i in 0 ..< n {
            let at = 8 + i * 20, from = word(at + 12), size = word(at + 16)
            guard word(at) <= 18, word(at + 4) < 1 << 20, word(at + 8) < 1 << 20, from >= 8 + n * 20,
                  from + size <= data.count else { return nil }
            places[TileKey(word(at), word(at + 4), word(at + 8))] = from ..< from + size
        }
        (self.data, self.places) = (data, places)
    }

    var keys: Set<TileKey> { Set(places.keys) }
    func contains(_ k: TileKey) -> Bool {
        places[k] != nil
    }

    /// The tile as swisstopo's service would send it.
    func tile(_ k: TileKey) -> Data? {
        places[k].flatMap { try? (data.subdata(in: $0) as NSData).decompressed(using: .zlib) as Data }
    }

    /// The app's, mapped into memory; nil without an app round this.
    static let app: LandOverview? = (Bundle.main.url(
        forResource: "land-overview",
        withExtension: "bin",
        subdirectory: "Data/Map"
    ) ?? Bundle.main.url(forResource: "land-overview", withExtension: "bin"))
        .flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }.flatMap(LandOverview.init)

    /// Maps and indexes `land-overview.bin` off the main actor before Frame 1.
    @concurrent static func warm() async {
        _ = app
    }
}
