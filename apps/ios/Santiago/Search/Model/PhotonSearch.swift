import CoreLocation
import Foundation

/// Photon (photon.komoot.io, OpenStreetMap): the places the search falls back on while the engine has no search by kind
/// (`PlaceSearch`), and how OpenStreetMap's kinds of place are called. The port of that part of apps/web/src/places.ts.
nonisolated enum PhotonSearch {
    // MARK: Response

    struct Answer: Decodable, Sendable {
        var features: [Feature]?
        struct Feature: Decodable, Sendable {
            var geometry: Geometry
            var properties: Properties?
        }
        struct Geometry: Decodable, Sendable { var coordinates: [Double] }
        struct Properties: Decodable, Sendable {
            var osm_type: String?
            var osm_id: Int64?
            var osm_key: String?
            var osm_value: String?
            var name: String?
            var countrycode: String?
            var street: String?
            var housenumber: String?
            var city: String?
            var town: String?
            var village: String?
            var locality: String?
            var district: String?
        }
    }

    // MARK: Words

    /// The timetable covers Switzerland and Liechtenstein.
    static let countries: Set<String> = ["CH", "LI"]
    /// Photon features that are not destinations (paths, signposts, platforms: the stop search covers those).
    static let skipKeys: Set<String> = [
        "highway",
        "information",
        "boundary",
        "place",
        "landuse",
        "natural",
        "waterway",
        "power",
        "barrier",
        "route"
    ]

    /// OpenStreetMap / Google place types → the icon kind.
    static let kindByType: [String: SearchKind] = [
        "restaurant": .food, "fast_food": .food, "food_court": .food, "meal_takeaway": .food, "meal_delivery": .food,
        "cafe": .cafe, "coffee_shop": .cafe, "ice_cream": .cafe, "bakery": .cafe, "ice_cream_shop": .cafe,
        "confectionery": .cafe, "pastry": .cafe, "tea_house": .cafe,
        "bar": .bar, "pub": .bar, "biergarten": .bar, "nightclub": .bar, "night_club": .bar, "wine_bar": .bar,
        "supermarket": .shop, "convenience": .shop, "kiosk": .shop, "mall": .shop, "department_store": .shop,
        "clothes": .shop, "shoes": .shop,
        "grocery_store": .shop, "shopping_mall": .shop, "clothing_store": .shop, "store": .shop, "newsagent": .shop,
        "chemist": .health,
        "pharmacy": .health, "hospital": .health, "doctors": .health, "doctor": .health, "clinic": .health,
        "dentist": .health, "drugstore": .health,
        "atm": .money, "bank": .money, "bureau_de_change": .money,
        "toilets": .toilet, "drinking_water": .drink, "fountain": .drink, "public_bath": .sport,
        "hotel": .bed, "hostel": .bed, "guest_house": .bed, "motel": .bed, "lodging": .bed, "apartment": .bed,
        "camp_site": .bed,
        "museum": .building, "gallery": .building, "art_gallery": .building, "theatre": .building, "cinema": .building,
        "movie_theater": .building,
        "arts_centre": .building, "library": .building, "place_of_worship": .building, "church": .building,
        "university": .building,
        "school": .building, "college": .building, "attraction": .building, "tourist_attraction": .building,
        "townhall": .building,
        "city_hall": .building, "post_office": .building, "police": .building, "viewpoint": .mountain,
        "park": .nature, "garden": .nature, "playground": .nature, "nature_reserve": .nature,
        "fitness_centre": .sport, "sports_centre": .sport, "swimming_pool": .sport, "water_park": .sport, "gym": .sport,
        "stadium": .sport, "pitch": .sport,
        "station": .station, "halt": .station, "train_station": .station, "transit_station": .station,
        "bus_station": .station, "subway_station": .station,
    ]

    static func kind(for types: [String?]) -> SearchKind {
        for t in types { if let t, let k = kindByType[t] { return k } }
        return .other
    }

    private static let labels: [String: String] = [
        "fast_food": "Fast food", "cafe": "Café", "toilets": "Toilets", "doctors": "Doctor", "atm": "Cash machine",
        "chemist": "Drugstore",
        "place_of_worship": "Place of worship", "fitness_centre": "Gym", "sports_centre": "Sports centre",
        "drinking_water": "Drinking water",
        "convenience": "Convenience store", "kiosk": "Kiosk", "department_store": "Department store",
        "mall": "Shopping centre",
        "clothes": "Clothes shop",
        "hairdresser": "Hairdresser", "townhall": "Town hall", "government": "Public office", "yes": "",
    ]

    /// "ice_cream" → "Ice cream".
    static func humanize(_ v: String) -> String {
        if let l = labels[v] { return l }
        let s = v.replacingOccurrences(of: "_", with: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    // MARK: Reading

    /// A Photon feature as a place, nil when it is not a destination, or nowhere on earth.
    static func place(_ f: Answer.Feature, origin: LatLon?) -> SearchResult? {
        guard let p = f.properties, let name = p.name, !name.isEmpty, countries.contains(p.countrycode ?? ""),
              !skipKeys.contains(p.osm_key ?? ""),
              f.geometry.coordinates.count >= 2 else { return nil }
        if p.osm_key == "railway" && p.osm_value != "station" && p.osm_value != "halt" { return nil }
        let pos = LatLon(lat: f.geometry.coordinates[1], lon: f.geometry.coordinates[0])
        guard CLLocationCoordinate2DIsValid(pos.coordinate) else { return nil }
        let street = [p.street, p.housenumber].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let town = [p.city, p.town, p.village, p.locality, p.district].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let address = [street, town].filter { !$0.isEmpty }.joined(separator: ", ")
        let category = p.osm_key == "building" ? "" : humanize(p.osm_value ?? "")
        let osmID = "osm:\(p.osm_type ?? "N")\(p.osm_id ?? 0)"
        var r = SearchResult(title: name, kind: kind(for: [p.osm_value]), origin: .place, position: pos,
                             distance: origin.map { $0.metres(to: pos) }, osmID: osmID)
        r.category = category
        r.address = address
        r.building = p.osm_key == "building"
        r.fromOSM = true
        return r
    }

    // MARK: Asking

    private static func round3(_ x: Double) -> String {
        String(format: "%.3f", x)
    }

    static func nearbyURL(_ cat: PlaceCategory, center: LatLon, radiusKm: Double, language: String) -> URL {
        var c = URLComponents(string: "https://photon.komoot.io/reverse")!
        var items: [URLQueryItem] = [
            .init(name: "lat", value: round3(center.lat)), .init(name: "lon", value: round3(center.lon)),
            .init(name: "radius", value: String(format: "%g", min(radiusKm, 25))), .init(name: "limit", value: "40"),
            .init(
                name: "lang",
                value: language
            ),
        ]
        items += cat.tags.map { URLQueryItem(name: "osm_tag", value: $0) }
        c.queryItems = items
        return c.url!
    }

    static func nameURL(_ text: String, center: LatLon, area: SearchArea? = nil, language: String) -> URL {
        var c = URLComponents(string: "https://photon.komoot.io/api/")!
        c.queryItems = [
            .init(name: "q", value: text), .init(name: "lat", value: round3(center.lat)), .init(
                name: "lon",
                value: round3(center.lon)
            ),
            .init(name: "zoom", value: "16"), .init(name: "location_bias_scale", value: "0.1"), .init(
                name: "limit",
                value: "40"
            ),
            .init(name: "lang", value: language),
        ] + (area.map { [URLQueryItem(
            name: "bbox",
            value: [$0.west, $0.south, $0.east, $0.north].map(round3).joined(separator: ",")
        )] } ?? [])
        return c.url!
    }

    static func reverseURL(_ at: LatLon, language: String) -> URL {
        var c = URLComponents(string: "https://photon.komoot.io/reverse")!
        c.queryItems = [
            .init(name: "lat", value: String(format: "%.5f", at.lat)),
            .init(name: "lon", value: String(format: "%.5f", at.lon)),
            .init(name: "lang", value: language)
        ]
        return c.url!
    }

    static var language: String { SearchHTTP.language(of: ["de", "fr", "en"]) }

    static func answer(_ url: URL, web: SearchWeb, memory: AnswerMemory) async throws -> Answer {
        try await memory.kept(url.absoluteString) { try JSONDecoder().decode(
            Answer.self,
            from: try await web.get(url, 8)
        ) }
    }

    /// Photon's order is by how well the name matches; nearer places move up (300 m ≈ one place in the list).
    static func rank(_ list: [SearchResult], from: LatLon) -> [SearchResult] {
        list.enumerated().map { (
            r: $0.element,
            score: Double($0.offset) * 0.3 + from.metres(to: $0.element.position) / 1000
        ) }
        .stableSorted { $0.score < $1.score }.map(\.r)
    }

    /// What stands at a point: the place it is on, else the nearest address, "Near …" when that is some way off.
    static func reverseTitle(_ answer: Answer, at: LatLon) -> String? {
        guard let f = answer.features?.first, let p = f.properties,
              f.geometry.coordinates.count >= 2 else { return nil }
        let far = at.metres(to: LatLon(lat: f.geometry.coordinates[1], lon: f.geometry.coordinates[0]))
        let street = [p.street, p.housenumber].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let town = [p.city, p.town, p.village, p.locality, p.district].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let named = (p.name != nil && !skipKeys.contains(p.osm_key ?? "") && far < 30) ? p.name! : ""
        let label = [named, street, p.name ?? "", town].first { !$0.isEmpty } ?? ""
        if label.isEmpty { return nil }
        return far > 80 ? "Near \(label)" : label
    }
}
