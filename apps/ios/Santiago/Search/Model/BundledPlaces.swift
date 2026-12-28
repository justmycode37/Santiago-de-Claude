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

    /// Words that only ask for what is near.
    private static let nearWords: Set<String> = [
        "closest", "nearest", "near", "nearby", "me", "next", "the", "a", "an", "find", "where", "is", "around", "here",
        "my",
        "nachste", "nachster", "nachstes", "nachsten", "in", "der", "die", "das", "nahe", "wo", "ist", "ein", "eine",
        "mir",
        "bei", "plus", "proche", "le", "la",
    ]

    /// Other words for a kind of place (apps/web/src/map-layers.ts SEARCH_ALIASES).
    private static let aliases: [String: [String]] = {
        let table: [(String, String)] = [
            ("wc loo bathroom restroom washroom lavatory toilette toiletten klo toilettes", "toilet"), (
                "drogerie",
                "chemist"
            ), ("notfall", "emergency"),
            ("apotheke pharmacie farmacia drugstore", "pharmacy"), ("spital krankenhaus hopital ospedale", "hospital"),
            (
                "arzt arztin doktor gp medecin",
                "doctor"
            ),
            ("zahnarzt", "dentist"), ("defi defibrillator", "defibrillator"), ("wasser", "water"), (
                "brunnen trinkwasser fountain fontaine",
                "drinking water"
            ),
            ("dusche", "shower"), ("bancomat geldautomat cashpoint", "atm"), ("geld", "money"), ("polizei", "police"), (
                "bibliothek bibliotheque",
                "library"
            ),
            ("postamt", "post office"), ("briefkasten", "post box"), ("wlan wifi internet", "wi fi"), (
                "supermarkt",
                "supermarket"
            ), ("lebensmittel", "grocery"),
            ("einkaufen", "shop"), ("kirche church mosque moschee synagogue synagoge temple tempel", "worship"), (
                "spielplatz",
                "playground"
            ), ("kita krippe", "daycare"),
            ("velo fahrrad bicycle cycle", "bike"), ("parkplatz", "parking"), ("parkhaus", "car park"), (
                "ladestation charger",
                "charging"
            ), ("aufzug elevator", "lift"),
            ("sitzbank", "bench"), ("essen", "food"), ("kaffee coffee", "cafe"), ("beiz", "restaurant"), (
                "foodsharing",
                "food sharing"
            ), ("unterkunft", "stay"),
            ("billet billett fahrkarte", "ticket"), ("entsorgung altglas", "recycling"), ("hilfe", "help"), (
                "beratung sozial",
                "social"
            ), ("schliessfach", "lockers"),
        ]
        var out: [String: [String]] = [:]
        for (words, means) in table {
            for w in words
                .split(separator: " ")
            {
                out[Folding.stem(Folding.fold(String(w)))] = Folding.words(means).map(Folding.stem)
            }
        }
        return out
    }()

    /// Kinds whose places are named by where they are ("Velo Bahnhof"): not a name to search by.
    private static let namedByPlace: Set<String> = [
        "Info stand / kiosk", "Mobile recycling point", "Recycling", "Bike pump", "Bike parking",
        "Disabled parking", "Taxi rank", "Car sharing", "EV parking", "Tactile paving", "Acoustic crossing signal",
    ]

    private static func plainWords(_ text: String) -> [String] {
        Folding.words(text).filter { !nearWords.contains($0) }
    }
    private static func kindTokens(_ plain: [String]) -> [String] {
        plain.flatMap { w in
            aliases[Folding.stem(w)] ?? [Folding.stem(w)]
        }
    }
    private static func fits(_ tokens: [String], _ label: [String]) -> Bool {
        tokens.allSatisfy { t in label.contains { $0 == t || (t.utf8.count >= 3 && $0.hasPrefix(t)) } }
    }

    /// The words of a kind of place and of its group.
    private struct KindWords { var label: [String], group: [String] }
    private static func words(of c: MapPlaceCategory) -> KindWords {
        KindWords(
            label: Folding.words(c.label).map(Folding.stem),
            group: c.mapGroup.map { Folding.words($0.label).map(Folding.stem) } ?? []
        )
    }

    /// Whether the text asks for a kind of place the map has.
    static func asksKind(_ text: String, kinds: [MapPlaceCategory]) -> Bool {
        let plain = plainWords(text)
        if plain.isEmpty { return false }
        let tokens = kindTokens(plain)
        return kinds.contains { c in let w = words(of: c); return fits(tokens, w.label) || fits(tokens, w.group) }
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
            entries = places.map { Entry(place: $0, name: $0.row.name.map(Folding.fold) ?? "") }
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
        let plain = plainWords(text)
        if index.kinds.isEmpty || plain.isEmpty { return Matches() }
        let tokens = kindTokens(plain), kindWords = index.kinds.map(words)
        func whole(_ label: [String]) -> Bool {
            tokens.allSatisfy(label.contains)
        }
        var cats = kindWords.indices.filter { fits(tokens, kindWords[$0].label) || fits(tokens, kindWords[$0].group) }
        // the start of a kind that is a whole word of a place's name ("post" is one, "bar" of "Barbara" is not)
        if !cats.isEmpty, !cats.contains(where: { whole(kindWords[$0].label) || whole(kindWords[$0].group) }),
           index.tiles
               .contains(where: { t in
                   t.named(plain).contains { Set(plain).isSubset(of: Folding.words(t.entries[$0].name)) }
               }) { cats = [] }
        // "restaurant" is the kind of that name; the least of kinds (rank 5) that only share the word stay out
        func typed(_ label: [String]) -> Bool {
            label.allSatisfy(tokens.contains)
        }
        if cats
            .contains(where: {
                index.kinds[$0].rank < 5 && kindWords[$0].label.count == Set(tokens).count && typed(kindWords[$0].label)
            })
        {
            cats = cats.filter { index.kinds[$0].rank < 5 || typed(kindWords[$0].label) }
        }
        let wanted = Set(cats)
        var out = Matches(
            toilets: !cats.isEmpty && cats.allSatisfy { index.kinds[$0].group == "toilets" },
            toiletSpots: index.tiles.flatMap(\.toilets)
        )
        let customers = !cats.isEmpty && cats.allSatisfy { index.kinds[$0].label == "Customer toilet" }
        /// A toilet everybody may use, unless a café's was asked for.
        func forAll(_ p: MapPlace) -> Bool {
            guard p.category.group == "toilets", let k = p.row.details?.k, k != "permissive" else { return true }
            return customers && k == "customers"
        }
        func at(_ e: Tile.Entry) -> LatLon {
            LatLon(lat: e.place.row.lat, lon: e.place.row.lon)
        }
        var kinds: [(e: Tile.Entry, km: Double)] = [], names: [(e: Tile.Entry, km: Double, starts: Bool)] = []
        let byName = plain.joined().utf8.count >= 3
        for t in index.tiles {
            for i in wanted.flatMap({ t.ofKind[$0] ?? [] }).sorted() where forAll(t.entries[i].place) {
                let e = t.entries[i], p = at(e)
                if let area { if area.contains(p) { kinds.append((e, from.km(to: p))) } }
                else { let km = from.km(to: p); if km <= 10 { kinds.append((e, km)) } }
            }
            for i in byName ? t.named(plain) : [] {
                let e = t.entries[i]
                if wanted.contains(e.place.row.cat) || e.place.category.group == "transit" || namedByPlace
                    .contains(e.place.category.label) { continue }
                if let a = e.place.row.details?.a, Folding.fold(a).hasPrefix(e.name) { continue }
                let p = at(e)
                if area?.contains(p) ?? true { names.append((e, from.km(to: p), e.name.hasPrefix(plain[0]))) }
            }
        }
        out.kinds = kinds.stableSorted { $0.km < $1.km }.prefix(area == nil ? 6 : 40).map { result(
            $0.e.place,
            km: $0.km,
            now: now
        ) }
        out.names = names.stableSorted { $0.starts != $1.starts ? $0.starts : $0.km < $1.km }
            .prefix(area == nil ? 5 : 40).map { result(
                $0.e.place,
                km: $0.km,
                now: now
            ) }
        return out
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
