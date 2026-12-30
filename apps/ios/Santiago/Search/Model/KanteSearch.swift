import Foundation

/// Stops and stations, streets and house numbers, places: the engine's own search (`Search`), which knows every stop of
/// the timetable, ranks them by how much is served there, reads "HB", "Bhf", "Genf", ae/oe/ue and one typo, and puts
/// nearer ones first among equals. The port of searchKante() in apps/web/src/app/search-places.ts.
nonisolated enum KanteSearch {
    static let modeWord: [Kante_V1_Mode: String] = [
        .rail: "Train", .tram: "Tram", .bus: "Bus", .metro: "Metro", .boat: "Boat", .funicular: "Funicular",
        .cableway: "Cable car", .rack: "Rack railway", .lift: "Lift",
    ]

    /// Symbols are platform specific. SearchFlow supplies the kind.
    static let engineIcons: [String: SearchIcon] = [
        "restaurant": .init(symbol: "fork.knife"),
        "fast_food": .init(symbol: "fork.knife"),
        "cafe": .init(symbol: "cup.and.saucer"),
        "bar": .init(symbol: "wineglass"),
        "ice_cream": .init(symbol: "snowflake"),
        "bakery": .init(symbol: "birthday.cake"),
        "grocery": .init(symbol: "cart"),
        "mall": .init(symbol: "bag"),
        "shop": .init(symbol: "bag"),
        "hairdresser": .init(symbol: "scissors"),
        "pharmacy": .init(symbol: "cross"),
        "hospital": .init(symbol: "cross.case"),
        "doctor": .init(symbol: "cross"),
        "dentist": .init(symbol: "mouth"),
        "hotel": .init(symbol: "bed.double"),
        "hut": .init(symbol: "house.lodge"),
        "camping": .init(symbol: "tent"),
        "museum": .init(symbol: "building.columns"),
        "theatre": .init(symbol: "theatermasks"),
        "zoo": .init(symbol: "tree"),
        "castle": .init(symbol: "building.columns"),
        "sight": .init(symbol: "binoculars"),
        "viewpoint": .init(symbol: "eye"),
        "worship": .init(symbol: "building.columns"),
        "school": .init(symbol: "graduationcap"),
        "library": .init(symbol: "book"),
        "civic": .init(symbol: "building.columns"),
        "police": .init(symbol: "shield"),
        "post": .init(symbol: "envelope"),
        "bank": .init(symbol: "banknote"),
        "parking": .init(symbol: "parkingsign"),
        "car": .init(symbol: "car"),
        "bike": .init(symbol: "bicycle"),
        "taxi": .init(symbol: "car"),
        "airport": .init(symbol: "airplane"),
        "info": .init(symbol: "info"),
        "sport": .init(symbol: "figure.run"),
        "swim": .init(symbol: "figure.pool.swim"),
        "park": .init(symbol: "tree"),
        "office": .init(symbol: "briefcase"),
    ]

    static func engineIcon(_ icon: String, kind: SearchKind) -> SearchIcon? {
        if !icon.isEmpty, [.city, .mountain, .water, .nature].contains(kind) { return kind.icon }
        return engineIcons[icon]
    }

    /// The engine's PoiInfo as the keys of `PlaceInfo`, without what is empty.
    static func info(_ i: Kante_V1_PoiInfo) -> [String: String] {
        let pairs: [(String, String)] = [
            (PlaceInfo.cuisine, i.cuisine), (PlaceInfo.diet, i.diet), (PlaceInfo.openingHours, i.openingHours), (
                PlaceInfo.website,
                i.website
            ),
            (PlaceInfo.phone, i.phone), (PlaceInfo.image, i.image), (PlaceInfo.wikidata, i.wikidata),
            (PlaceInfo.stars, i.stars), (PlaceInfo.wheelchair, i.wheelchair), (PlaceInfo.logo, i.logo),
        ]
        return Dictionary(uniqueKeysWithValues: pairs.filter { !$0.1.isEmpty })
    }

    /// One of the engine's places as a row.
    static func result(_ p: Kante_V1_Place, from: LatLon? = nil, feature: SearchFlow.Description? = nil) -> SearchResult {
        let pos = LatLon(p.pos.coordinate)
        let dist: Double? = p.hasDistM ? Double(p.distM) : from?.metres(to: pos)
        let distText = dist.map(Distance.engine) ?? ""
        var r = SearchResult(
            title: p.name,
            ownName: p.kind == .poi ? OwnName(engine: p.name, category: p.category) : nil,
            kind: .other,
            origin: .kante,
            position: pos,
            distance: dist,
            kanteID: p.id
        )
        r.destinationPlace = false
        switch p.kind {
        case .station:
            let modes = p.modes.compactMap { modeWord[$0] }
            var seen = Set<String>()
            let words = modes.filter { seen.insert($0).inserted }
            r.kind = .station
            r.isPublicStation = p.id.hasPrefix("st:")
            r.subtitle = [words.isEmpty ? "Stop" : words.joined(separator: ", "), distText].filter { !$0.isEmpty }
                .joined(separator: " · ")
        case .address:
            r.kind = .address
            r.subtitle = p.hasDetail ? p.detail : ""
        default:
            guard let f = feature ?? SearchFlow.describe([p]).first else { return r }
            r.kind = f.kind
            r.destinationPlace = f.place
            if f.kind == .postcode {
                r.subtitle = ["Postcode \(p.name)", f.address].filter { !$0.isEmpty }.joined(separator: " · ")
                break
            }
            r.iconOverride = engineIcon(p.icon, kind: f.kind)
            r.info = info(p.info)
            r.photo = [p.info.image, p.info.logo].first { !$0.isEmpty }
            r.photoIsLogo = p.info.image.isEmpty && !p.info.logo.isEmpty
            r.prominence = p.hasProminence ? Int(p.prominence) : nil
            let open = OpeningHours.openState(p.info.openingHours)
            r.category = [f.what, f.serves].filter { !$0.isEmpty }.joined(separator: ", ")
            r.address = f.address
            r.openNow = open?.open
            r.openText = open?.text ?? ""
            r.subtitle = [f.what, f.serves, distText, f.address].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return r
    }

    // MARK: What the engine is asked for

    struct Query: Decodable, Equatable, Sendable {
        /// What the engine is asked for: the text, and the stop before a bare platform.
        var asks: [String]
        /// "bus stop X": its stops go first.
        var stopAsked: Bool
        /// The platform asked for ("7", "B"), as typed.
        var platform: String?
    }

    static func query(for text: String) -> Query {
        Rules.ask(.searchIntent, ["parse": text]) ?? Query(asks: [text], stopAsked: false)
    }

    static func onceEach(_ places: [Kante_V1_Place], stops: Bool = false) -> [Kante_V1_Place] {
        SearchRank.engine(places, stops: stops)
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

    private static let platformMode = [
        "train": "Train",
        "tram": "Tram",
        "bus": "Bus",
        "boat": "Boat",
        "cable": "Cable car"
    ]

    /// `modes`: what stops at its station, as the engine has it; the map's platforms only know a stop's main mode.
    static func result(_ p: Platform, modes: [Kante_V1_Mode], from: LatLon) -> SearchResult {
        let m = from.metres(to: p.position)
        let kind = QuayText
            .Kind(stopOf: Set((modes.isEmpty ? [nil] : modes.map(LineMode.known)) + [LineMode(rawValue: p.mode)]))
        return SearchResult(
            ownName: .platform(stop: p.stop, ref: p.ref, of: kind),
            subtitle: "\(platformMode[p.mode] ?? "Stop") · \(Distance.engine(m))",
            kind: .station,
            origin: .kante,
            position: p.position,
            distance: m
        )
    }

    private static func key(_ q: String) -> String {
        "kante|\(q)"
    }

    static func keys(_ text: String) -> [String] {
        query(for: text).asks.map(key)
    }

    /// The rows for a text, nil while the engine is off or does not answer within a second and a half: a slow one does not
    /// hold up the list.
    @concurrent static func search(
        _ text: String,
        near: LatLon,
        engine: any SearchEngine,
        memory: AnswerMemory,
        platforms: PlatformFinder? = nil,
        quiet: Bool = false
    ) async -> [SearchResult]? {
        guard engine.isAvailable else { return nil }
        guard let plan = SearchFlow.begin(.init(text: text)) else { return nil }
        let q = plan.intent
        @Sendable func ask(_ text: String) async throws -> [Kante_V1_Place] {
            try await memory.kept(key(text)) {
                var req = Kante_V1_SearchRequest()
                req.q = text
                req.limit = plan.limit
                return try await engine.search(req, quiet: quiet).results
            }
        }
        @Sendable func bounded(_ text: String) async -> [Kante_V1_Place]? {
            await Within.seconds(plan.stationMs / 1000) { try? await ask(text) }
        }
        async let first = bounded(q.asks[0])
        async let second: [Kante_V1_Place]? = q.asks.count > 1 ? bounded(q.asks[1]) : nil
        guard let primary = await first else { return nil }
        let places = onceEach(primary, stops: q.stopAsked)
        var rows = zip(places, SearchFlow.describe(places)).map { result($0.0, from: near, feature: $0.1) }
        if let ref = q.platform, let platforms {
            let secondary = await second
            let candidates = q.asks.count > 1 ? secondary ?? [] : places
            let indices: [Int] = SearchFlow.ask("stations", candidates.map { $0.kind == .station }) ?? []
            let stops = indices.map { candidates[$0] }
            if let (p, modes) = stops.lazy.compactMap({ stop in platforms(stop.id, ref).map { ($0, stop.modes) } })
                .first
            { rows.insert(
                result(p, modes: modes, from: near),
                at: 0
            ) }
        }
        return rows
    }
}
