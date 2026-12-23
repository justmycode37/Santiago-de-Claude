import Foundation

/// The search in the places that come with the app's map (`map-places/`): toilets, drinking water, help … by kind, and
/// places by name; also offline, once their tiles are saved (src/app/search-places.ts `searchPlaces`).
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
        "closest", "nearest", "near", "nearby", "me", "next", "the", "a", "an", "find", "where", "is", "around", "here", "my",
        "nachste", "nachster", "nachstes", "nachsten", "in", "der", "die", "das", "nahe", "wo", "ist", "ein", "eine", "mir", "bei", "plus", "proche", "le", "la",
    ]

    /// Other words for a kind of place (src/map-layers.ts SEARCH_ALIASES).
    private static let aliases: [String: [String]] = {
        let table: [(String, String)] = [
            ("wc loo bathroom restroom washroom lavatory toilette toiletten klo toilettes", "toilet"), ("drogerie", "chemist"), ("notfall", "emergency"),
            ("apotheke pharmacie farmacia drugstore", "pharmacy"), ("spital krankenhaus hopital ospedale", "hospital"), ("arzt arztin doktor gp medecin", "doctor"),
            ("zahnarzt", "dentist"), ("defi defibrillator", "defibrillator"), ("wasser", "water"), ("brunnen trinkwasser fountain fontaine", "drinking water"),
            ("dusche", "shower"), ("bancomat geldautomat cashpoint", "atm"), ("geld", "money"), ("polizei", "police"), ("bibliothek bibliotheque", "library"),
            ("postamt", "post office"), ("briefkasten", "post box"), ("wlan wifi internet", "wi fi"), ("supermarkt", "supermarket"), ("lebensmittel", "grocery"),
            ("einkaufen", "shop"), ("kirche church mosque moschee synagogue synagoge temple tempel", "worship"), ("spielplatz", "playground"), ("kita krippe", "daycare"),
            ("velo fahrrad bicycle cycle", "bike"), ("parkplatz", "parking"), ("parkhaus", "car park"), ("ladestation charger", "charging"), ("aufzug elevator", "lift"),
            ("sitzbank", "bench"), ("essen", "food"), ("kaffee coffee", "cafe"), ("beiz", "restaurant"), ("foodsharing", "food sharing"), ("unterkunft", "stay"),
            ("billet billett fahrkarte", "ticket"), ("entsorgung altglas", "recycling"), ("hilfe", "help"), ("beratung sozial", "social"), ("schliessfach", "lockers"),
        ]
        var out: [String: [String]] = [:]
        for (words, means) in table {
            for w in words.split(separator: " ") { out[Folding.stem(Folding.fold(String(w)))] = Folding.words(means).map(Folding.stem) }
        }
        return out
    }()

    /// Kinds whose places are named by where they are ("Velo Bahnhof"): not a name to search by.
    private static let namedByPlace: Set<String> = [
        "Info stand / kiosk", "Mobile recycling point", "Recycling", "Bike pump", "Bike parking",
        "Disabled parking", "Taxi rank", "Car sharing", "EV parking", "Tactile paving", "Acoustic crossing signal",
    ]

    private static func plainWords(_ text: String) -> [String] { Folding.words(text).filter { !nearWords.contains($0) } }
    private static func kindTokens(_ plain: [String]) -> [String] { plain.flatMap { w in aliases[Folding.stem(w)] ?? [Folding.stem(w)] } }
    private static func fits(_ tokens: [String], _ label: [String]) -> Bool {
        tokens.allSatisfy { t in label.contains { $0 == t || (t.utf8.count >= 3 && $0.hasPrefix(t)) } }
    }

    /// The words of a kind of place and of its group.
    fileprivate struct KindWords { var label: [String], group: [String] }
    private static func words(of c: MapPlaceCategory) -> KindWords {
        KindWords(label: Folding.words(c.label).map(Folding.stem), group: c.mapGroup.map { Folding.words($0.label).map(Folding.stem) } ?? [])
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
        /// Compact array-indexed kind buckets (faster than dictionary lookup).
        private let kindBuckets: [[Int32]]
        /// Only non-empty folded names packed contiguously with trailing 0 bytes, plus byte starts & entry indices.
        private let bytes: [UInt8]
        private let starts: [Int]
        private let namedIdx: [Int32]

        init(_ places: [MapPlace]) {
            let n = places.count
            var entries: [Entry] = []
            entries.reserveCapacity(n)
            var toilets: [LatLon] = []
            var maxCat = -1
            for p in places where p.row.cat > maxCat { maxCat = p.row.cat }
            var buckets = [[Int32]](repeating: [], count: max(0, maxCat + 1))
            var bytes: [UInt8] = [], starts: [Int] = [], namedIdx: [Int32] = []
            bytes.reserveCapacity(n * 12)
            starts.reserveCapacity(n / 2 + 1)
            namedIdx.reserveCapacity(n / 2 + 1)

            if PerfFlags.useOld {
                for p in places { entries.append(Entry(place: p, name: p.row.name.map(Folding.fold) ?? "")) }
                toilets = places.filter { $0.category.group == "toilets" }.map { LatLon(lat: $0.row.lat, lon: $0.row.lon) }
                ofKind = Dictionary(grouping: places.indices) { places[$0].row.cat }
                for (i, e) in entries.enumerated() {
                    starts.append(bytes.count)
                    namedIdx.append(Int32(i))
                    bytes += e.name.utf8
                    bytes.append(0)
                }
                (self.entries, self.toilets, self.kindBuckets, self.bytes, self.starts, self.namedIdx) = (entries, toilets, [], bytes, starts, namedIdx)
                return
            }

            for i in 0..<n {
                let p = places[i]
                let folded = p.row.name.map(Folding.fold) ?? ""
                entries.append(Entry(place: p, name: folded))
                if p.category.group == "toilets" { toilets.append(LatLon(lat: p.row.lat, lon: p.row.lon)) }
                let cat = p.row.cat
                if cat >= 0 { buckets[cat].append(Int32(i)) }
                if !folded.isEmpty {
                    starts.append(bytes.count)
                    namedIdx.append(Int32(i))
                    bytes.append(contentsOf: folded.utf8)
                    bytes.append(0)
                }
            }
            self.entries = entries
            self.toilets = toilets
            self.ofKind = [:]
            self.kindBuckets = buckets
            self.bytes = bytes
            self.starts = starts
            self.namedIdx = namedIdx
        }

        func indices(ofKind cat: Int) -> [Int32] {
            if !kindBuckets.isEmpty {
                return cat >= 0 && cat < kindBuckets.count ? kindBuckets[cat] : []
            }
            return (ofKind[cat] ?? []).map(Int32.init)
        }

        /// The places with all the words in their name.
        func named(_ words: [String]) -> [Int] {
            guard !starts.isEmpty, let longest = words.max(by: { $0.utf8.count < $1.utf8.count }), !longest.isEmpty else { return [] }
            let rest = words.filter { $0 != longest }, needle = Array(longest.utf8)
            var found: [Int] = []
            bytes.withUnsafeBytes { all in
                var at = 0
                while at < all.count, let hit = memmem(all.baseAddress! + at, all.count - at, needle, needle.count) {
                    let pos = entry(at: UnsafeRawPointer(hit) - all.baseAddress!)
                    let i = Int(namedIdx[pos])
                    if rest.isEmpty || rest.allSatisfy(entries[i].name.contains) { found.append(i) }
                    at = pos + 1 < starts.count ? starts[pos + 1] : all.count
                }
            }
            return found
        }

        /// The entry whose name the byte is in.
        private func entry(at byte: Int) -> Int {
            var (low, high) = (0, starts.count - 1)
            while low < high {
                let mid = (low + high + 1) >> 1
                if starts[mid] <= byte { low = mid } else { high = mid - 1 }
            }
            return low
        }
    }

    /// The places loaded so far.
    struct Index: Sendable {
        var kinds: [MapPlaceCategory] = [] { didSet { precomputedKindWords = kinds.map(BundledPlaces.words) } }
        var tiles: [Tile] = []
        fileprivate var precomputedKindWords: [KindWords] = []
        static let empty = Index()

        init(kinds: [MapPlaceCategory] = [], tiles: [Tile] = []) {
            self.kinds = kinds
            self.tiles = tiles
            self.precomputedKindWords = kinds.map(BundledPlaces.words)
        }
    }

    /// The places for a text: up to 6 of a kind within 10 km and up to 5 by name; with an `area`, up to 40 of each in it.
    static func search(_ text: String, in index: Index, from: LatLon, area: SearchArea? = nil, now: OpeningHours.WallClock = .init(AppClock.now)) -> Matches {
        let plain = plainWords(text)
        if index.kinds.isEmpty || plain.isEmpty { return Matches() }
        let tokens = kindTokens(plain)
        let kindWords = PerfFlags.useOld ? index.kinds.map(words) : index.precomputedKindWords
        func whole(_ label: [String]) -> Bool { tokens.allSatisfy(label.contains) }
        var cats = kindWords.indices.filter { fits(tokens, kindWords[$0].label) || fits(tokens, kindWords[$0].group) }
        // the start of a kind that is a whole word of a place's name ("post" is one, "bar" of "Barbara" is not)
        if !cats.isEmpty, !cats.contains(where: { whole(kindWords[$0].label) || whole(kindWords[$0].group) }),
           index.tiles.contains(where: { t in t.named(plain).contains { Set(plain).isSubset(of: Folding.words(t.entries[$0].name)) } }) { cats = [] }
        // "restaurant" is the kind of that name; the least of kinds (rank 5) that only share the word stay out
        func typed(_ label: [String]) -> Bool { label.allSatisfy(tokens.contains) }
        if cats.contains(where: { index.kinds[$0].rank < 5 && kindWords[$0].label.count == Set(tokens).count && typed(kindWords[$0].label) }) {
            cats = cats.filter { index.kinds[$0].rank < 5 || typed(kindWords[$0].label) }
        }
        let wanted = Set(cats)
        let isToilets = !cats.isEmpty && cats.allSatisfy { index.kinds[$0].group == "toilets" }
        var out = Matches(toilets: isToilets, toiletSpots: (PerfFlags.useOld || isToilets) ? index.tiles.flatMap(\.toilets) : [])
        let customers = !cats.isEmpty && cats.allSatisfy { index.kinds[$0].label == "Customer toilet" }
        /// A toilet everybody may use, unless a café's was asked for.
        func forAll(_ p: MapPlace) -> Bool {
            guard p.category.group == "toilets", let k = p.row.details?.k, k != "permissive" else { return true }
            return customers && k == "customers"
        }
        func at(_ e: Tile.Entry) -> LatLon { LatLon(lat: e.place.row.lat, lon: e.place.row.lon) }

        if PerfFlags.useOld {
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
                    if wanted.contains(e.place.row.cat) || e.place.category.group == "transit" || namedByPlace.contains(e.place.category.label) { continue }
                    if let a = e.place.row.details?.a, Folding.fold(a).hasPrefix(e.name) { continue }
                    let p = at(e)
                    if area?.contains(p) ?? true { names.append((e, from.km(to: p), e.name.hasPrefix(plain[0]))) }
                }
            }
            out.kinds = kinds.stableSorted { $0.km < $1.km }.prefix(area == nil ? 6 : 40).map { result($0.e.place, km: $0.km, now: now) }
            out.names = names.stableSorted { $0.starts != $1.starts ? $0.starts : $0.km < $1.km }.prefix(area == nil ? 5 : 40).map { result($0.e.place, km: $0.km, now: now) }
            return out
        }

        // Fast path: bounding-box pre-filter + equirectangular top-K cutoff before Haversine & address folding!
        let cosLat = cos(from.lat * .pi / 180)
        let maxDLat = 10.0 / 111.0 + 0.002 // conservative bound for 10 km
        let maxDLon = maxDLat / max(0.2, cosLat)
        let kindLimit = area == nil ? 6 : 40
        let nameLimit = area == nil ? 5 : 40
        @inline(__always) func approxDeg2(_ lat: Double, _ lon: Double) -> Double {
            let dy = lat - from.lat, dx = (lon - from.lon) * cosLat
            return dx * dx + dy * dy
        }

        // Kinds: keep top `kindLimit` by cheap distance, computing exact Haversine only for in-box entries.
        var kinds: [(e: Tile.Entry, km: Double)] = []
        if !wanted.isEmpty {
            let sortedCats = cats.sorted()
            var worstKm = area == nil ? 10.0 : Double.infinity
            var worstDeg2 = Double.infinity
            for t in index.tiles {
                // Fast single-cat iteration avoids allocating & sorting a flatMapped index array.
                let indices: [Int32]
                if sortedCats.count == 1 {
                    indices = t.indices(ofKind: sortedCats[0])
                } else {
                    var merged: [Int32] = []
                    for c in sortedCats { merged.append(contentsOf: t.indices(ofKind: c)) }
                    merged.sort()
                    indices = merged
                }
                for idx32 in indices {
                    let e = t.entries[Int(idx32)]
                    let lat = e.place.row.lat, lon = e.place.row.lon
                    if let area {
                        guard lon >= area.west && lon <= area.east && lat >= area.south && lat <= area.north else { continue }
                    } else {
                        guard abs(lat - from.lat) <= maxDLat && abs(lon - from.lon) <= maxDLon else { continue }
                    }
                    let d2 = approxDeg2(lat, lon)
                    if kinds.count >= kindLimit && d2 > worstDeg2 { continue }
                    guard forAll(e.place) else { continue }
                    let km = from.km(to: LatLon(lat: lat, lon: lon))
                    if area == nil && km > 10 { continue }
                    if kinds.count < kindLimit {
                        kinds.append((e, km))
                        if kinds.count == kindLimit {
                            kinds.sort { $0.km < $1.km }
                            worstKm = kinds.last!.km
                            let wDeg = (worstKm + 0.2) / 111.0
                            worstDeg2 = wDeg * wDeg
                        }
                    } else if km < worstKm {
                        // Insert maintaining sorted order (stable for equal km: only strictly smaller replaces).
                        var pos = kinds.count - 1
                        while pos > 0 && km < kinds[pos - 1].km {
                            kinds[pos] = kinds[pos - 1]
                            pos -= 1
                        }
                        kinds[pos] = (e, km)
                        worstKm = kinds.last!.km
                        let wDeg = (worstKm + 0.2) / 111.0
                        worstDeg2 = wDeg * wDeg
                    }
                }
            }
            if kinds.count < kindLimit { kinds = kinds.stableSorted { $0.km < $1.km } }
        }

        // Names: track top `nameLimit` with starts-prefix priority and cheap distance rejection before `Folding.fold(a)`!
        let byName = plain.reduce(0) { $0 + $1.utf8.count } >= 3
        var names: [(e: Tile.Entry, km: Double, starts: Bool)] = []
        if byName {
            let p0 = plain[0]
            var startTop: [(e: Tile.Entry, km: Double)] = []
            var otherTop: [(e: Tile.Entry, km: Double)] = []
            var startWorstDeg2 = Double.infinity, otherWorstDeg2 = Double.infinity
            for t in index.tiles {
                for i in t.named(plain) {
                    let e = t.entries[i]
                    if wanted.contains(e.place.row.cat) || e.place.category.group == "transit" || namedByPlace.contains(e.place.category.label) { continue }
                    let lat = e.place.row.lat, lon = e.place.row.lon
                    if let area { guard lon >= area.west && lon <= area.east && lat >= area.south && lat <= area.north else { continue } }
                    let starts = e.name.hasPrefix(p0)
                    if !starts && startTop.count >= nameLimit { continue }
                    let d2 = approxDeg2(lat, lon)
                    if starts {
                        if startTop.count >= nameLimit && d2 > startWorstDeg2 { continue }
                    } else {
                        let need = nameLimit - startTop.count
                        if otherTop.count >= need && d2 > otherWorstDeg2 { continue }
                    }
                    if let a = e.place.row.details?.a, Folding.fold(a).hasPrefix(e.name) { continue }
                    let km = from.km(to: LatLon(lat: lat, lon: lon))
                    if starts {
                        if startTop.count < nameLimit {
                            startTop.append((e, km))
                            if startTop.count == nameLimit {
                                startTop = startTop.stableSorted { $0.km < $1.km }
                                let wDeg = (startTop.last!.km + 0.2) / 111.0
                                startWorstDeg2 = wDeg * wDeg
                            }
                        } else if km < startTop.last!.km {
                            var pos = startTop.count - 1
                            while pos > 0 && km < startTop[pos - 1].km { startTop[pos] = startTop[pos - 1]; pos -= 1 }
                            startTop[pos] = (e, km)
                            let wDeg = (startTop.last!.km + 0.2) / 111.0
                            startWorstDeg2 = wDeg * wDeg
                        }
                    } else {
                        if otherTop.count < nameLimit {
                            otherTop.append((e, km))
                            if otherTop.count == nameLimit {
                                otherTop = otherTop.stableSorted { $0.km < $1.km }
                                let wDeg = (otherTop.last!.km + 0.2) / 111.0
                                otherWorstDeg2 = wDeg * wDeg
                            }
                        } else if km < otherTop.last!.km {
                            var pos = otherTop.count - 1
                            while pos > 0 && km < otherTop[pos - 1].km { otherTop[pos] = otherTop[pos - 1]; pos -= 1 }
                            otherTop[pos] = (e, km)
                            let wDeg = (otherTop.last!.km + 0.2) / 111.0
                            otherWorstDeg2 = wDeg * wDeg
                        }
                    }
                }
            }
            if startTop.count < nameLimit { startTop = startTop.stableSorted { $0.km < $1.km } }
            if otherTop.count < nameLimit { otherTop = otherTop.stableSorted { $0.km < $1.km } }
            names = startTop.map { ($0.e, $0.km, true) } + otherTop.prefix(max(0, nameLimit - startTop.count)).map { ($0.e, $0.km, false) }
        }
        out.kinds = kinds.map { result($0.e.place, km: $0.km, now: now) }
        out.names = names.map { result($0.e.place, km: $0.km, now: now) }
        return out
    }

    static func result(_ p: MapPlace, km: Double, now: OpeningHours.WallClock = .init(AppClock.now)) -> SearchResult {
        let x = p.row.details ?? MapPlaceDetails(), label = p.category.label, open = OpeningHours.openState(x.h, now: now)
        let street: String
        if let a = x.a {
            street = a.firstIndex(of: ",").map { String(a[..<$0]) } ?? a
        } else {
            street = ""
        }
        let hasDigit = street.utf8.contains { $0 >= 48 && $0 <= 57 }
        var r = SearchResult(id: "map:\(p.id)", title: p.title, kind: .other, origin: .place, position: LatLon(lat: p.row.lat, lon: p.row.lon), distance: km * 1000)
        r.subtitle = [p.row.name == nil ? "" : label, Distance.engine(km * 1000), hasDigit ? street : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        r.category = label
        r.address = x.a ?? ""
        for (key, value) in [(PlaceInfo.openingHours, x.h), (PlaceInfo.phone, x.p), (PlaceInfo.website, x.u)] { r.info[key] = value }
        r.openNow = open?.open
        r.openText = open?.text ?? ""
        r.iconOverride = SearchIcon(symbol: PlaceGlyph.symbol(p.category.glyph))
        return r
    }
}
