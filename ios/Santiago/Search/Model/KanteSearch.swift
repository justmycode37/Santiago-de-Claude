import Foundation

/// Stops and stations, streets and house numbers, places: the engine's own search (`Search`), which knows every stop of
/// the timetable, ranks them by how much is served there, reads "HB", "Bhf", "Genf", ae/oe/ue and one typo, and puts
/// nearer ones first among equals. The port of searchKante() in src/app/search-places.ts.
nonisolated enum KanteSearch {
    static let modeWord: [Kante_V1_Mode: String] = [
        .rail: "Train", .tram: "Tram", .bus: "Bus", .metro: "Metro", .boat: "Boat", .funicular: "Funicular",
        .cableway: "Cable car", .rack: "Rack railway", .lift: "Lift",
    ]

    /// The engine's icon for a place → a glyph, and the kind of result it is.
    static let engineIcons: [String: (symbol: String, kind: SearchKind)] = [
        "restaurant": ("fork.knife", .food), "fast_food": ("fork.knife", .food), "cafe": ("cup.and.saucer", .cafe),
        "bar": ("wineglass", .bar), "ice_cream": ("snowflake", .cafe), "bakery": ("birthday.cake", .cafe),
        "grocery": ("cart", .shop), "mall": ("bag", .shop), "shop": ("bag", .shop),
        "hairdresser": ("scissors", .shop), "pharmacy": ("cross", .health), "hospital": ("cross.case", .health),
        "doctor": ("cross", .health), "dentist": ("mouth", .health), "hotel": ("bed.double", .bed),
        "hut": ("house.lodge", .bed), "camping": ("tent", .bed), "museum": ("building.columns", .building),
        "theatre": ("theatermasks", .building), "zoo": ("tree", .other), "castle": ("building.columns", .building),
        "sight": ("star", .building), "viewpoint": ("eye", .other), "worship": ("building.columns", .building),
        "school": ("graduationcap", .building), "library": ("book", .building), "civic": ("building.columns", .building),
        "police": ("shield", .building), "post": ("envelope", .building), "bank": ("banknote", .money),
        "parking": ("parkingsign", .other), "car": ("car", .other), "bike": ("bicycle", .other),
        "taxi": ("car", .other), "airport": ("airplane", .building), "info": ("info", .other),
        "sport": ("figure.run", .sport), "swim": ("figure.pool.swim", .sport), "park": ("tree", .other),
        "office": ("briefcase", .building),
    ]
    static let naturalIcons: [String: SearchKind] = ["city": .city, "village": .city, "mountain": .mountain, "water": .water, "nature": .nature]

    static func engineIcon(_ icon: String) -> (icon: SearchIcon?, kind: SearchKind?) {
        if let k = naturalIcons[icon] { return (k.icon, k) }
        guard let e = engineIcons[icon] else { return (nil, nil) }
        return (SearchIcon(symbol: e.symbol), e.kind)
    }

    private static let poiKinds: [(String, SearchKind)] = [
        ("pharm|hospital|doctor|clinic|dentist", .health), ("restaurant|fast food|food", .food), ("caf[eé]|bakery|ice cream", .cafe),
        ("bar|pub", .bar), ("shop|supermarket|store|market|kiosk", .shop), ("hotel|hostel|guest", .bed), ("atm|cash|bank", .money),
        ("toilet", .toilet), ("peak|summit|mountain|viewpoint", .mountain), ("park|forest|lake|nature", .nature),
    ]

    private static func poiKind(for what: String) -> SearchKind {
        guard !what.isEmpty else { return .other }
        if PerfFlags.useOld {
            return poiKinds.first(where: { what.range(of: $0.0, options: [.regularExpression, .caseInsensitive]) != nil })?.1 ?? .other
        }
        let s = what.lowercased()
        if s.contains("pharm") || s.contains("hospital") || s.contains("doctor") || s.contains("clinic") || s.contains("dentist") { return .health }
        if s.contains("restaurant") || s.contains("fast food") || s.contains("food") { return .food }
        if s.contains("cafe") || s.contains("café") || s.contains("bakery") || s.contains("ice cream") { return .cafe }
        if s.contains("bar") || s.contains("pub") { return .bar }
        if s.contains("shop") || s.contains("supermarket") || s.contains("store") || s.contains("market") || s.contains("kiosk") { return .shop }
        if s.contains("hotel") || s.contains("hostel") || s.contains("guest") { return .bed }
        if s.contains("atm") || s.contains("cash") || s.contains("bank") { return .money }
        if s.contains("toilet") { return .toilet }
        if s.contains("peak") || s.contains("summit") || s.contains("mountain") || s.contains("viewpoint") { return .mountain }
        if s.contains("park") || s.contains("forest") || s.contains("lake") || s.contains("nature") { return .nature }
        return .other
    }

    /// The engine's PoiInfo as the keys of `PlaceInfo`, without what is empty.
    static func info(_ i: Kante_V1_PoiInfo) -> [String: String] {
        var out: [String: String] = [:]
        if !i.cuisine.isEmpty { out[PlaceInfo.cuisine] = i.cuisine }
        if !i.diet.isEmpty { out[PlaceInfo.diet] = i.diet }
        if !i.openingHours.isEmpty { out[PlaceInfo.openingHours] = i.openingHours }
        if !i.website.isEmpty { out[PlaceInfo.website] = i.website }
        if !i.phone.isEmpty { out[PlaceInfo.phone] = i.phone }
        if !i.image.isEmpty { out[PlaceInfo.image] = i.image }
        if !i.wikidata.isEmpty { out[PlaceInfo.wikidata] = i.wikidata }
        if !i.brandWikidata.isEmpty { out[PlaceInfo.brandWikidata] = i.brandWikidata }
        if !i.stars.isEmpty { out[PlaceInfo.stars] = i.stars }
        if !i.wheelchair.isEmpty { out[PlaceInfo.wheelchair] = i.wheelchair }
        if !i.logo.isEmpty { out[PlaceInfo.logo] = i.logo }
        return out
    }

    /// One of the engine's places as a row.
    static func result(_ p: Kante_V1_Place) -> SearchResult {
        let pos = LatLon(p.pos.coordinate)
        let dist: Double? = p.hasDistM ? Double(p.distM) : nil
        let distText = dist.map(Distance.engine) ?? ""
        var r = SearchResult(title: p.name, kind: .other, origin: .kante, position: pos, distance: dist, kanteID: p.id)
        switch p.kind {
        case .station:
            let modes = p.modes.compactMap { modeWord[$0] }
            var seen = Set<String>()
            let words = modes.filter { seen.insert($0).inserted }
            r.kind = .station
            r.subtitle = [words.isEmpty ? "Stop" : words.joined(separator: ", "), distText].filter { !$0.isEmpty }.joined(separator: " · ")
        case .address:
            r.kind = .address
            r.subtitle = p.hasDetail ? p.detail : ""
        default:
            // a postcode's name is its number: what it is goes before where it is
            if p.category == "Postcode" || p.detail == "Postcode" || p.detail.hasPrefix("Postcode · ") {
                r.kind = .postcode
                r.subtitle = (["Postcode \(p.name)"] + p.detail.components(separatedBy: " · ").dropFirst()).joined(separator: " · ")
                break
            }
            // a place: "Restaurant · Spitalgasse 4, Bern" → "Restaurant · Italian · 120 m · Spitalgasse 4, Bern", with
            // the icon of its kind and the photo OpenStreetMap links
            let parts = (p.hasDetail ? p.detail : "").components(separatedBy: " · ")
            let what = parts.first ?? ""
            let whereText = parts.dropFirst().joined(separator: " · ")
            let known = p.hasIcon ? engineIcon(p.icon) : (icon: nil, kind: nil)
            r.kind = known.kind ?? poiKind(for: what)
            r.iconOverride = known.icon
            r.info = info(p.info)
            r.photo = [p.info.image, p.info.logo].first { !$0.isEmpty }
            r.photoIsLogo = p.info.image.isEmpty && !p.info.logo.isEmpty
            r.prominence = p.hasProminence ? Int(p.prominence) : nil
            r.enriched = true
            // what it serves: its first cuisine, else "Vegan" / "Vegetarian" for a place that serves nothing else; not when
            // that is what it is anyway (an ice cream parlour serving ice cream)
            let cuisine = p.info.cuisine.components(separatedBy: ", ").first ?? ""
            let dish = !cuisine.isEmpty ? cuisine : (["Vegan", "Vegetarian"].contains(p.info.diet) ? p.info.diet : "")
            let serves = Folding.fold(dish) == Folding.fold(what) ? "" : dish
            let open = OpeningHours.openState(p.info.openingHours)
            r.category = [what, serves].filter { !$0.isEmpty }.joined(separator: ", ")
            r.address = whereText
            r.openNow = open?.open
            r.openText = open?.text ?? ""
            r.subtitle = [what, serves, distText, whereText].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return r
    }

    // MARK: What the engine is asked for

    /// Words that say a stop is meant ("bus stop Zytglogge", "Haltestelle Rössliplatz"): the engine wants every word to be in
    /// the name, so they are left out, and its stops go first.
    private static let stopWords = Rx(#"\b(bus ?stop|tram ?stop|train ?station|railway station|stop|station|bushaltestelle|tramhaltestelle|haltestelle|arr[eê]t|fermata)\b"#, ignoringCase: true)
    /// A platform asked for at the end ("Bern Gleis 7", "Zytglogge Kante B"): the stop is searched without it.
    private static let platformWords = Rx(#"^(.+?)[\s,]+(?:(?:train|tram|bus)\s+)?(?:gleis|gl\.?|track|platform|plattform|quai|voie|v\.|binario|bin\.|kante|perron|bay|steig)\s*([0-9]{1,2}[a-z]?|[a-z])\z"#, ignoringCase: true)
    /// "Bern 7", "Zytglogge B": perhaps a platform, perhaps part of the name; both are asked for.
    private static let bareRef = Rx(#"^(.{3,}?)[\s,]+([0-9]{1,2}|[a-z])\z"#, ignoringCase: true)

    struct Query: Equatable, Sendable {
        /// What the engine is asked for: the text, and the stop before a bare platform.
        var asks: [String]
        /// "bus stop X": its stops go first.
        var stopAsked: Bool
        /// The platform asked for ("7", "B"), as typed.
        var platform: String?
    }

    static func query(for text: String) -> Query {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func collapse(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let named = platformWords.exec(trimmed), bare = named == nil ? bareRef.exec(trimmed) : nil
        let plain = collapse(stopWords.replace(named?[1] ?? text, " "))
        let stopAsked = !plain.isEmpty && plain != collapse(text)
        return Query(asks: [stopAsked ? plain : text] + (bare?[1].map { [$0] } ?? []), stopAsked: stopAsked, platform: (named ?? bare)?[2])
    }

    private static let settlement: Set<String> = ["City", "Town", "Village", "Hamlet", "Suburb", "Quarter", "Neighbourhood", "Locality", "Isolated dwelling"]

    /// A town that OpenStreetMap has twice (its point and its area) once.
    static func onceEach(_ places: [Kante_V1_Place]) -> [Kante_V1_Place] {
        var seen = Set<String>()
        return places.filter { p in
            guard settlement.contains(p.detail.components(separatedBy: " · ")[0]) else { return true }
            return seen.insert("\(Folding.fold(p.name))|\(p.detail)").inserted
        }
    }

    // MARK: Asking

    /// A platform of a stop, as the map's platforms know it.
    struct Platform: Sendable {
        /// The stop's name and the platform's sign ("Bern", "7").
        var stop: String
        var ref: String
        /// "train", "tram", "bus", "boat", "cable".
        var mode: String
        var position: LatLon
    }

    /// Finds the platform `ref` (as typed) of a station of the engine (its id); nil when it is not known.
    typealias PlatformFinder = @Sendable (_ stationID: String, _ ref: String) -> Platform?

    /// Finds platforms in the stops that come with the app.
    static func finder(_ pack: PlatformPack) -> PlatformFinder {
        { id, ref in
            let key = PlatformPack.platformKey(ref)
            guard let stop = pack.stop(id: id), let e = stop.edges.first(where: { $0.key == key }) else { return nil }
            return Platform(stop: stop.name, ref: e.ref, mode: "\(stop.mode)", position: LatLon(e.coordinate))
        }
    }

    private static let platformMode = ["train": "Train", "tram": "Tram", "bus": "Bus", "boat": "Boat", "cable": "Cable car"]

    static func result(_ p: Platform, from: LatLon) -> SearchResult {
        let m = from.metres(to: p.position)
        return SearchResult(title: String(localized: "\(p.stop), platform \(p.ref)"), subtitle: "\(platformMode[p.mode] ?? "Stop") · \(Distance.engine(m))", kind: .station,
                            origin: .kante, position: p.position, distance: m)
    }

    private static func key(_ q: String, _ near: LatLon) -> String { "kante|\(q)|\(near.lon),\(near.lat)" }

    /// The keys the answers to a text are kept under.
    static func keys(_ text: String, near: LatLon) -> [String] { query(for: text).asks.map { key($0, near.fixed(4)) } }

    /// The rows for a text, nil while the engine is off or does not answer within a second and a half: a slow one does not
    /// hold up the list.
    @concurrent static func search(_ text: String, near: LatLon, engine: any SearchEngine, memory: AnswerMemory, platforms: PlatformFinder? = nil,
                                   quiet: Bool = false) async -> [SearchResult]? {
        guard engine.isAvailable else { return nil }
        let q = query(for: text), at = near.fixed(4)
        @Sendable func ask(_ text: String) async throws -> [Kante_V1_Place] {
            try await memory.kept(key(text, at)) {
                var req = Kante_V1_SearchRequest()
                req.q = text
                req.near = Kante_V1_Coord(at.coordinate)
                req.limit = 10
                return try await engine.search(req, quiet: quiet).results
            }
        }
        let answers = await Within.seconds(1.5) { () -> [[Kante_V1_Place]]? in
            async let first = ask(q.asks[0])
            async let second = q.asks.count > 1 ? ask(q.asks[1]) : []
            return try? await [first, second]
        }
        guard let answers else { return nil }
        let places = onceEach(q.stopAsked ? answers[0].filter { $0.kind == .station } + answers[0].filter { $0.kind != .station } : answers[0])
        var rows = places.map(result)
        if let ref = q.platform, let platforms {
            let stops = (q.asks.count > 1 ? answers[1] : places).filter { $0.kind == .station }.prefix(2)
            if let p = stops.lazy.compactMap({ platforms($0.id, ref) }).first { rows.insert(result(p, from: near), at: 0) }
        }
        return rows
    }
}
