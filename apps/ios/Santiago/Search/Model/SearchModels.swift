import CoreLocation
import Foundation

/// How a result is drawn: a plain SF Symbol.
nonisolated struct SearchIcon: Hashable, Sendable {
    var symbol: String
}

/// Which icon a result gets (the web's KIND table in apps/web/src/app/search.ts); a kind without one is `.other`.
nonisolated enum SearchKind: String, Codable, Sendable, CaseIterable {
    case address, city, postcode, mountain, water, building, station, nature
    case food, cafe, bar, shop, health, money, toilet, drink, bed, sport, other

    var icon: SearchIcon {
        switch self {
        case .address: return .init(symbol: "mappin")
        case .city: return .init(symbol: "building.2")
        case .postcode: return .init(symbol: "envelope")
        case .mountain: return .init(symbol: "mountain.2")
        case .water: return .init(symbol: "water.waves")
        case .building: return .init(symbol: "building.columns")
        case .station: return .init(symbol: "tram")
        case .nature: return .init(symbol: "leaf")
        case .food: return .init(symbol: "fork.knife")
        case .cafe: return .init(symbol: "cup.and.saucer")
        case .bar: return .init(symbol: "wineglass")
        case .shop: return .init(symbol: "bag")
        case .health: return .init(symbol: "cross")
        case .money: return .init(symbol: "banknote")
        case .toilet: return .init(symbol: "figure.stand.dress.line.vertical.figure")
        case .drink: return .init(symbol: "drop")
        case .bed: return .init(symbol: "bed.double")
        case .sport: return .init(symbol: "dumbbell")
        case .other: return .init(symbol: "mappin")
        }
    }
}

/// Where a result comes from: swisstopo's four sources, the engine's search, a place found online, or a dropped pin.
nonisolated enum SearchOrigin: String, Codable, Sendable {
    case address, gazetteer, zipcode, gg25, kante, place, pin
}

/// One row of the results list, whichever source it is from. Choosing one makes it an end of the trip (stops, addresses,
/// towns) or opens its card (places).
nonisolated struct SearchResult: Identifiable, Hashable, Sendable {
    var id: String
    /// Its own name, else one of the app's words, in the language the app is in now.
    var title: String {
        get { ownName?.shown ?? given }
        set { (given, ownName) = (newValue, nil) }
    }
    private var given: String
    private(set) var ownName: OwnName?
    /// The grey line under the title: "Municipality · Bern", "Pharmacy · 120 m · Neuengasse 15".
    var subtitle: String
    var kind: SearchKind
    var origin: SearchOrigin
    var position: LatLon
    /// Metres from where the search measures from; nil when the source gave none.
    var distance: Double?
    /// The engine's id ("st:…" a station, "poi:…", "addr:…"): a station is planned to as the station.
    var kanteID: String?
    /// Only a station returned by a fresh directory search. History and saved places start private.
    var isPublicStation = false
    /// A place found online: OpenStreetMap's "osm:N123".
    var osmID: String?
    /// A photo (or, with `photoIsLogo`, the brand's logo) shown beside the row.
    var photo: String?
    var photoIsLogo = false
    /// What is known about a place (the engine's PoiInfo and OpenStreetMap's tags), keys as `PlaceInfo`.
    var info: [String: String] = [:]
    /// A place's kind in words ("Café") and its address, for the card.
    var category: String?
    var address: String?
    var openNow: Bool?
    var openText: String?
    /// OpenStreetMap places: it is a building, not the shop or office in it.
    var building = false
    /// A place found online: © OpenStreetMap contributors is said under the list.
    var fromOSM = false
    /// The details (hours, website, photo) of a place are in: from the engine, or looked up at OpenStreetMap.
    var enriched = false
    /// OpenStreetMap places after enrichment: how well known it is, the stand-in for a rating.
    var score: Double?
    /// How well known the engine finds it (0 … 100).
    var prominence: Int?
    /// It has no name of its own ("Pharmacy", "Pharmacy (Amavita)"): named ones a little further go before it.
    var unnamed = false
    /// An icon of its own (the engine's per-category icons); otherwise the kind's.
    var iconOverride: SearchIcon?

    var icon: SearchIcon { iconOverride ?? kind.icon }
    var coordinate: CLLocationCoordinate2D { position.coordinate }

    /// (`ownName`: goes before `title`)
    init(
        id: String? = nil,
        title: String = "",
        ownName: OwnName? = nil,
        subtitle: String = "",
        kind: SearchKind,
        origin: SearchOrigin,
        position: LatLon,
        distance: Double? = nil,
        kanteID: String? = nil,
        osmID: String? = nil
    ) {
        given = ownName?.english ?? title
        self.ownName = ownName
        self.subtitle = subtitle
        self.kind = kind
        self.origin = origin
        self.position = position
        self.distance = distance
        self.kanteID = kanteID
        self.osmID = osmID
        self.id = id ?? kanteID ?? osmID ?? "\(origin.rawValue):\(Folding.fold(given)):\(String(format: "%.5f,%.5f", position.lat, position.lon))"
    }

    /// A place (a restaurant, a pharmacy …) rather than a stop, an address or a town: it opens its card, and its
    /// pins go on the map. The engine's places are those with a "poi:" id that are not towns, mountains, lakes or postcodes.
    var isPlace: Bool {
        origin == .place
            || (origin == .kante && (kanteID?.hasPrefix("poi:") ?? false) && ![
                .city,
                .mountain,
                .water,
                .nature,
                .postcode
            ].contains(kind))
    }
}

/// The keys of `SearchResult.info` and `AppPlace.info`, as the engine's PoiInfo names them (camel case).
nonisolated enum PlaceInfo {
    static let cuisine = "cuisine", diet = "diet", openingHours = "openingHours", website = "website", phone = "phone"
    static let image = "image", wikidata = "wikidata", stars = "stars"
    static let logo = "logo"
    static let wheelchair = "wheelchair", address = "address", categoryWords = "category"
    /// What only the places on the map have (Addons/Places): short facts, one a line ("Eurokey"); the fee, floor, a word about it, who runs it, whose data it is.
    static let facts = "facts", fee = "fee", floor = "floor", about = "about", runBy = "runBy", source = "source"
    /// "1": the place is kept by its name and point only (the history, the saved places).
    static let kept = "kept"
    /// The result's kind and origin, kept so a saved or recent place gets its icon back.
    static let kind = "searchKind", origin = "searchOrigin", osmID = "osmID", photoIsLogo = "photoIsLogo"
}
