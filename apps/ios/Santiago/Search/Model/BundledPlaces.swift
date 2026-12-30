import Foundation

/// The search in the places that come with the app's map (`map-places/`): toilets, drinking water, help … by kind, and
/// places by name; also offline, once their tiles are saved (apps/web/src/app/search-places.ts `searchPlaces`).
nonisolated enum BundledPlaces {
    struct Matches: Sendable {
        /// The nearest places of the kind asked for.
        var kinds: [SearchResult] = []
        /// Places with the words in their name.
        var names: [SearchResult] = []
        /// A toilet was asked for, and nothing else.
        var toilets = false
        /// Where the bundled toilets are: one found online within 50 m of one is the same.
        var toiletSpots: [LatLon] = []
    }

    private struct Query: Encodable {
        struct Kind: Encodable {
            var value: MapPlaceCategory

            func encode(to encoder: Encoder) throws {
                var row = encoder.unkeyedContainer()
                try row.encode(value.label)
                try row.encode(value.mapGroup?.label ?? "")
                try row.encode(value.rank)
            }
        }
        var text: String, kinds: [Kind]
    }

    private struct Match: Decodable {
        var plain: [String], cats: [Int], whole: Bool
    }

    private static func match(_ text: String, kinds: [MapPlaceCategory]) -> Match? {
        let query = Query(text: text, kinds: kinds.map { Query.Kind(value: $0) })
        return Rules.ask(.searchIntent, ["map": query])
    }

    static func asksKind(_ text: String, kinds: [MapPlaceCategory]) -> Bool {
        match(text, kinds: kinds)?.cats.isEmpty == false
    }

    /// A tile's places, made ready for searching once when it comes in: a big town has tens of thousands, and every letter
    /// typed asks for them again.
    struct Tile: Sendable {
        struct Entry: Sendable { var place: MapPlace, name: String }
        let entries: [Entry]
        let toilets: [LatLon]
        /// The places of each kind.
        let ofKind: [Int: [Int]]
        /// The folded names one after the other, a zero after each, and where each starts.
        private let bytes: [UInt8]
        private let starts: [Int]

        init(_ places: [MapPlace]) {
            let names = Folding.many(places.map { $0.row.name ?? "" })
            entries = zip(places, names).map { Entry(place: $0, name: $1) }
            toilets = places.filter { $0.category.group == "toilets" }.map { LatLon(lat: $0.row.lat, lon: $0.row.lon) }
            ofKind = Dictionary(grouping: places.indices) { places[$0].row.cat }
            var bytes: [UInt8] = [], starts: [Int] = []
            for e in entries {
                starts.append(bytes.count)
                bytes += e.name.utf8
                bytes.append(0)
            }
            (self.bytes, self.starts) = (bytes, starts)
        }

        /// The places with all the words in their name.
        func named(_ words: [String]) -> [Int] {
            guard let longest = words.max(by: { $0.utf8.count < $1.utf8.count }), !longest.isEmpty else { return [] }
            let rest = words.filter { $0 != longest }, needle = Array(longest.utf8)
            var found: [Int] = []
            bytes.withUnsafeBytes { all in
                var at = 0
                while at < all.count, let hit = memmem(all.baseAddress! + at, all.count - at, needle, needle.count) {
                    let i = entry(at: UnsafeRawPointer(hit) - all.baseAddress!)
                    if rest.allSatisfy(entries[i].name.contains) { found.append(i) }
                    at = i + 1 < starts.count ? starts[i + 1] : all.count
                }
            }
            return found
        }

        /// The entry whose name the byte is in.
        private func entry(at byte: Int) -> Int {
            var (low, high) = (0, starts.count - 1)
            while low < high {
                let mid = (low + high + 1) / 2
                if starts[mid] <= byte { low = mid } else { high = mid - 1 }
            }
            return low
        }
    }

    /// The places loaded so far.
    struct Index: Sendable {
        var kinds: [MapPlaceCategory] = []
        var tiles: [Tile] = []
        static let empty = Index()
    }

    /// The places for a text: up to 6 of a kind within 10 km and up to 5 by name; with an `area`, up to 40 of each in it.
    static func search(
        _ text: String,
        in index: Index,
        from: LatLon,
        area: SearchArea? = nil,
        now: OpeningHours.WallClock = .init(AppClock.now)
    ) -> Matches {
        guard !index.kinds.isEmpty, let query = match(text, kinds: index.kinds),
              !query.plain.isEmpty else { return Matches() }
        struct Row: Encodable {
            var ll: [Double], cat: Int, name: String, access: String?, address: String?
        }
        struct Pool: Encodable {
            var from: [Double], view: [Double]?, plain: [String], whole: Bool
            var cats: [Int], kinds: [[String]], rows: [Row]
        }
        struct Order: Decodable {
            var kinds: [[Double]], names: [[Double]], toilets: Bool
        }
        // Only the index lookup is platform specific. Retain tile order for equal distances.
        var entries: [Tile.Entry] = []
        for tile in index.tiles {
            var candidates = Set(tile.named(query.plain))
            for category in query.cats { candidates.formUnion(tile.ofKind[category] ?? []) }
            entries += candidates.sorted().map { tile.entries[$0] }
        }
        let rows = entries.map { e in
            let r = e.place.row
            return Row(ll: [r.lon, r.lat], cat: r.cat, name: e.name, access: r.details?.k, address: r.details?.a)
        }
        let pool = Pool(from: [from.lon, from.lat], view: area.map { [$0.west, $0.south, $0.east, $0.north] },
                        plain: query.plain, whole: query.whole, cats: query.cats,
                        kinds: index.kinds.map { [$0.group, $0.label] }, rows: rows)
        guard let order: Order = SearchFlow.ask("tiles", pool) else { return Matches() }
        func row(_ hit: [Double]) -> SearchResult {
            result(entries[Int(hit[0])].place, km: hit[1], now: now)
        }
        return Matches(kinds: order.kinds.map(row), names: order.names.map(row), toilets: order.toilets,
                       toiletSpots: order.toilets ? index.tiles.flatMap(\.toilets) : [])
    }

    private static let digit = Rx("[0-9]")

    static func result(_ p: MapPlace, km: Double, now: OpeningHours.WallClock = .init(AppClock.now)) -> SearchResult {
        let x = p.row.details ?? MapPlaceDetails(), label = p.category.label, open = OpeningHours.openState(
            x.h,
            now: now
        )
        let street = x.a?.components(separatedBy: ",")[0] ?? ""
        var r = SearchResult(
            id: "map:\(p.id)",
            title: p.title,
            ownName: p.ownName,
            kind: .other,
            origin: .place,
            position: LatLon(lat: p.row.lat, lon: p.row.lon),
            distance: km * 1000
        )
        r.subtitle = [p.row.name == nil ? "" : label, Distance.engine(km * 1000), digit.test(street) ? street : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        r.destinationPlace = true
        r.category = label
        r.address = x.a ?? ""
        for (key, value) in [(PlaceInfo.openingHours, x.h), (PlaceInfo.phone, x.p), (PlaceInfo.website, x.u)] {
            r.info[key] = value
        }
        r.openNow = open?.open
        r.openText = open?.text ?? ""
        r.iconOverride = SearchIcon(symbol: PlaceGlyph.symbol(p.category.glyph))
        return r
    }
}
