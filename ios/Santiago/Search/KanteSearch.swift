import Foundation

/// Stops and stations, streets and house numbers, places: the engine's own search (`Search`), which knows every stop of
/// the timetable, ranks them by how much is served there, reads "HB", "Bhf", "Genf", ae/oe/ue and one typo, and puts
/// nearer ones first among equals. The port of searchKante() in src/app/search-places.ts.
nonisolated enum KanteSearch {
    static let modeWord: [Kante_V1_Mode: String] = [
        .rail: "Train", .tram: "Tram", .bus: "Bus", .metro: "Metro", .boat: "Boat", .funicular: "Funicular",
        .cableway: "Cable car", .rack: "Rack railway", .lift: "Lift",
    ]

    /// The engine's icon for a place → a glyph and colour, and the kind of result it is.
    static let engineIcons: [String: (symbol: String, tint: SearchIcon.Tint, kind: SearchKind)] = [
        "restaurant": ("fork.knife", .tang, .food), "fast_food": ("fork.knife", .tang, .food), "cafe": ("cup.and.saucer.fill", .tang, .cafe),
        "bar": ("wineglass.fill", .rose, .bar), "ice_cream": ("snowflake", .tang, .cafe), "bakery": ("birthday.cake.fill", .tang, .cafe),
        "grocery": ("cart.fill", .rose, .shop), "mall": ("bag.fill", .rose, .shop), "shop": ("bag.fill", .rose, .shop),
        "hairdresser": ("scissors", .rose, .shop), "pharmacy": ("cross.fill", .tang, .health), "hospital": ("cross.case.fill", .tang, .health),
        "doctor": ("cross.fill", .tang, .health), "dentist": ("mouth.fill", .tang, .health), "hotel": ("bed.double.fill", .rose, .bed),
        "hut": ("house.lodge.fill", .rose, .bed), "camping": ("tent.fill", .rose, .bed), "museum": ("building.columns.fill", .rose, .building),
        "theatre": ("theatermasks.fill", .rose, .building), "zoo": ("tree.fill", .sun, .other), "castle": ("building.columns.fill", .rose, .building),
        "sight": ("star.fill", .rose, .building), "viewpoint": ("eye.fill", .sun, .other), "worship": ("building.columns.fill", .navy, .building),
        "school": ("graduationcap.fill", .navy, .building), "library": ("book.fill", .navy, .building), "civic": ("building.columns.fill", .navy, .building),
        "police": ("shield.fill", .navy, .building), "post": ("envelope.fill", .navy, .building), "bank": ("banknote.fill", .sun, .money),
        "parking": ("parkingsign", .navy, .other), "car": ("car.fill", .rose, .other), "bike": ("bicycle", .rose, .other),
        "taxi": ("car.fill", .rose, .other), "airport": ("airplane", .navy, .building), "info": ("info", .navy, .other),
        "sport": ("figure.run", .sun, .sport), "swim": ("figure.pool.swim", .sun, .sport), "park": ("tree.fill", .sun, .other),
        "office": ("briefcase.fill", .navy, .building),
    ]
    static let naturalIcons: [String: SearchKind] = ["city": .city, "village": .city, "mountain": .mountain, "water": .water, "nature": .nature]

    static func engineIcon(_ icon: String) -> (icon: SearchIcon?, kind: SearchKind?) {
        if let k = naturalIcons[icon] { return (k.icon, k) }
        guard let e = engineIcons[icon] else { return (nil, nil) }
        return (SearchIcon(symbol: e.symbol, tint: e.tint), e.kind)
    }

    private static let poiKinds: [(String, SearchKind)] = [
        ("pharm|hospital|doctor|clinic|dentist", .health), ("restaurant|fast food|food", .food), ("caf[eé]|bakery|ice cream", .cafe),
        ("bar|pub", .bar), ("shop|supermarket|store|market|kiosk", .shop), ("hotel|hostel|guest", .bed), ("atm|cash|bank", .money),
        ("toilet", .toilet), ("peak|summit|mountain|viewpoint", .mountain), ("park|forest|lake|nature", .nature),
    ]

    /// The engine's PoiInfo as the keys of `PlaceInfo`, without what is empty.
    static func info(_ i: Kante_V1_PoiInfo) -> [String: String] {
        let pairs: [(String, String)] = [
            (PlaceInfo.cuisine, i.cuisine), (PlaceInfo.diet, i.diet), (PlaceInfo.openingHours, i.openingHours), (PlaceInfo.website, i.website),
            (PlaceInfo.phone, i.phone), (PlaceInfo.image, i.image), (PlaceInfo.wikidata, i.wikidata), (PlaceInfo.brandWikidata, i.brandWikidata),
            (PlaceInfo.stars, i.stars),
        ]
        return Dictionary(uniqueKeysWithValues: pairs.filter { !$0.1.isEmpty })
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
            // a place: "Restaurant · Spitalgasse 4, Bern" → "Restaurant · Italian · 120 m · Spitalgasse 4, Bern", with
            // the icon of its kind and the photo OpenStreetMap links
            let parts = (p.hasDetail ? p.detail : "").components(separatedBy: " · ")
            let what = parts.first ?? ""
            let whereText = parts.dropFirst().joined(separator: " · ")
            let known = p.hasIcon ? engineIcon(p.icon) : (icon: nil, kind: nil)
            r.kind = known.kind ?? poiKinds.first(where: { what.range(of: $0.0, options: [.regularExpression, .caseInsensitive]) != nil })?.1 ?? .other
            r.iconOverride = known.icon
            r.info = info(p.info)
            r.photo = p.info.image.isEmpty ? nil : p.info.image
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

    // Words that say a stop is meant ("bus stop Zytglogge", "Haltestelle Rössliplatz"): the engine wants every word to be
    // in the name, so they are left out, and its stops go first.
    private static let stopWords = try! NSRegularExpression(
        pattern: "\\b(bus ?stop|tram ?stop|train ?station|railway station|stop|station|bushaltestelle|tramhaltestelle|haltestelle|arr[eê]t|fermata)\\b",
        options: [.caseInsensitive])
    // A platform asked for at the end ("Bern Gleis 7", "Zytglogge Kante B"): the stop is searched without it.
    private static let platformWords = try! NSRegularExpression(
        pattern: "^(.+?)[\\s,]+(?:(?:train|tram|bus)\\s+)?(?:gleis|gl\\.?|track|platform|plattform|quai|voie|v\\.|binario|bin\\.|kante|perron|bay|steig)\\s*(\\d{1,2}[a-z]?|[a-z])$",
        options: [.caseInsensitive])

    /// What the engine is asked for, and whether a stop was asked for by word ("bus stop X").
    static func query(for text: String) -> (query: String, stopAsked: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let ns = trimmed as NSString
        var base = trimmed
        if let m = platformWords.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) { base = ns.substring(with: m.range(at: 1)) }
        let collapsedText = trimmed.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let plain = stopWords.stringByReplacingMatches(in: base, range: NSRange(location: 0, length: (base as NSString).length), withTemplate: " ")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let stopAsked = !plain.isEmpty && plain != collapsedText
        return (plain.isEmpty ? trimmed : plain, stopAsked)
    }

    /// The rows for a text, nil while the engine is off or does not answer. A slow engine does not hold up the list.
    static func search(_ text: String, near: LatLon, client: KanteClient) async -> [SearchResult]? {
        let (q, stopAsked) = query(for: text)
        var req = Kante_V1_SearchRequest()
        req.q = q
        req.near = Kante_V1_Coord(LatLon(lat: (near.lat * 1e4).rounded() / 1e4, lon: (near.lon * 1e4).rounded() / 1e4).coordinate)
        req.limit = 10
        let request = req
        let answer: Kante_V1_SearchResponse? = await withTaskGroup(of: Kante_V1_SearchResponse?.self) { group in
            group.addTask { try? await client.search(request) }
            group.addTask { try? await Task.sleep(for: .milliseconds(1500)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let answer else { return nil }
        let stationFirst = stopAsked ? answer.results.filter { $0.kind == .station } + answer.results.filter { $0.kind != .station } : answer.results
        return stationFirst.map(result)
    }
}
