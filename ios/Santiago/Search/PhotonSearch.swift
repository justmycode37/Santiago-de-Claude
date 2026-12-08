import Foundation

/// Places found online through Photon (photon.komoot.io, OpenStreetMap): a category word ("restaurant", "Apotheke",
/// "toilet") lists the nearest places of that kind; anything else is searched by name ("Migros", "Zentrum Paul Klee"),
/// nearest first. The port of the OpenStreetMap half of src/places.ts.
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

    /// A place found online, before the list writes its subtitle.
    struct Found: Sendable {
        var result: SearchResult
    }

    /// The answer to a place search: the kind asked for ("Restaurants" for "restaurant near me", nil for a name), whether
    /// "open now" was part of it, and the places.
    struct PlaceAnswer: Sendable {
        var category: String?
        var openNow: Bool
        var results: [SearchResult]
    }

    // MARK: Words

    /// The timetable covers Switzerland and Liechtenstein.
    static let countries: Set<String> = ["CH", "LI"]
    /// Photon features that are not destinations (paths, signposts, platforms: the stop search covers those).
    static let skipKeys: Set<String> = ["highway", "information", "boundary", "place", "landuse", "natural", "waterway", "power", "barrier", "route"]

    /// OpenStreetMap / Google place types → the icon kind.
    static let kindByType: [String: SearchKind] = [
        "restaurant": .food, "fast_food": .food, "food_court": .food, "meal_takeaway": .food, "meal_delivery": .food,
        "cafe": .cafe, "coffee_shop": .cafe, "ice_cream": .cafe, "bakery": .cafe, "ice_cream_shop": .cafe, "confectionery": .cafe, "pastry": .cafe, "tea_house": .cafe,
        "bar": .bar, "pub": .bar, "biergarten": .bar, "nightclub": .bar, "night_club": .bar, "wine_bar": .bar,
        "supermarket": .shop, "convenience": .shop, "kiosk": .shop, "mall": .shop, "department_store": .shop, "clothes": .shop, "shoes": .shop,
        "grocery_store": .shop, "shopping_mall": .shop, "clothing_store": .shop, "store": .shop, "newsagent": .shop, "chemist": .health,
        "pharmacy": .health, "hospital": .health, "doctors": .health, "doctor": .health, "clinic": .health, "dentist": .health, "drugstore": .health,
        "atm": .money, "bank": .money, "bureau_de_change": .money,
        "toilets": .toilet, "drinking_water": .drink, "fountain": .drink, "public_bath": .sport,
        "hotel": .bed, "hostel": .bed, "guest_house": .bed, "motel": .bed, "lodging": .bed, "apartment": .bed, "camp_site": .bed,
        "museum": .building, "gallery": .building, "art_gallery": .building, "theatre": .building, "cinema": .building, "movie_theater": .building,
        "arts_centre": .building, "library": .building, "place_of_worship": .building, "church": .building, "university": .building,
        "school": .building, "college": .building, "attraction": .building, "tourist_attraction": .building, "townhall": .building,
        "city_hall": .building, "post_office": .building, "police": .building, "viewpoint": .mountain,
        "park": .nature, "garden": .nature, "playground": .nature, "nature_reserve": .nature,
        "fitness_centre": .sport, "sports_centre": .sport, "swimming_pool": .sport, "water_park": .sport, "gym": .sport, "stadium": .sport, "pitch": .sport,
        "station": .station, "halt": .station, "train_station": .station, "transit_station": .station, "bus_station": .station, "subway_station": .station,
    ]

    static func kind(for types: [String?]) -> SearchKind {
        for t in types { if let t, let k = kindByType[t] { return k } }
        return .other
    }

    private static let labels: [String: String] = [
        "fast_food": "Fast food", "cafe": "Café", "toilets": "Toilets", "doctors": "Doctor", "atm": "Cash machine", "chemist": "Drugstore",
        "place_of_worship": "Place of worship", "fitness_centre": "Gym", "sports_centre": "Sports centre", "drinking_water": "Drinking water",
        "convenience": "Convenience store", "kiosk": "Kiosk", "department_store": "Department store", "mall": "Shopping centre", "clothes": "Clothes shop",
        "hairdresser": "Hairdresser", "townhall": "Town hall", "government": "Public office", "yes": "",
    ]

    /// "ice_cream" → "Ice cream".
    static func humanize(_ v: String) -> String {
        if let l = labels[v] { return l }
        let s = v.replacingOccurrences(of: "_", with: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    // MARK: Reading

    /// A Photon feature as a place, nil when it is not a destination.
    static func place(_ f: Answer.Feature, origin: LatLon?) -> SearchResult? {
        guard let p = f.properties, let name = p.name, !name.isEmpty, countries.contains(p.countrycode ?? ""), !skipKeys.contains(p.osm_key ?? ""),
              f.geometry.coordinates.count >= 2 else { return nil }
        if p.osm_key == "railway" && p.osm_value != "station" && p.osm_value != "halt" { return nil }
        let pos = LatLon(lat: f.geometry.coordinates[1], lon: f.geometry.coordinates[0])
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
        return r
    }

    /// The grey line of a place: category, distance, rating, open or closed, address.
    static func subtitle(_ r: SearchResult) -> String {
        var parts: [String] = []
        if let c = r.category, !c.isEmpty { parts.append(c) }
        if let d = r.distance { parts.append(Distance.place(d)) }
        if let t = r.openText, !t.isEmpty { parts.append(String(t.components(separatedBy: " · ")[0])) }
        else if r.openNow == true { parts.append("Open") }
        else if r.openNow == false { parts.append("Closed") }
        if let a = r.address, !a.isEmpty { parts.append(a) }
        return parts.joined(separator: " · ")
    }

    /// The same place often comes twice (the shop and its building, a node and an area): one per name and spot.
    static func dedupe(_ list: [SearchResult]) -> [SearchResult] {
        var out: [SearchResult] = [], titles: [String] = []
        for r in list {
            let title = Folding.fold(r.title)
            if let i = out.indices.first(where: { titles[$0] == title && out[$0].position.metres(to: r.position) < 80 }) {
                if out[i].building && !r.building { out[i] = r }
            } else {
                out.append(r)
                titles.append(title)
            }
        }
        return out
    }

    // MARK: Asking

    private static func round3(_ x: Double) -> String { String(format: "%.3f", x) }

    static func nearbyURL(_ cat: PlaceCategory, center: LatLon, radiusKm: Double, language: String) -> URL {
        var c = URLComponents(string: "https://photon.komoot.io/reverse")!
        var items: [URLQueryItem] = [
            .init(name: "lat", value: round3(center.lat)), .init(name: "lon", value: round3(center.lon)),
            .init(name: "radius", value: String(Int(min(radiusKm, 25).rounded(.up)))), .init(name: "limit", value: "40"), .init(name: "lang", value: language),
        ]
        items += cat.tags.map { URLQueryItem(name: "osm_tag", value: $0) }
        c.queryItems = items
        return c.url!
    }

    static func nameURL(_ text: String, center: LatLon, language: String) -> URL {
        var c = URLComponents(string: "https://photon.komoot.io/api/")!
        c.queryItems = [
            .init(name: "q", value: text), .init(name: "lat", value: round3(center.lat)), .init(name: "lon", value: round3(center.lon)),
            .init(name: "zoom", value: "16"), .init(name: "location_bias_scale", value: "0.1"), .init(name: "limit", value: "40"),
            .init(name: "lang", value: language),
        ]
        return c.url!
    }

    private static func fetch(_ url: URL) async throws -> Answer {
        if let cached = await SearchCache.shared.value(for: url.absoluteString) as? Answer { return cached }
        let (data, response) = try await SearchHTTP.session.data(from: url)
        try SearchHTTP.check(response)
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        await SearchCache.shared.store(answer, for: url.absoluteString)
        return answer
    }

    /// The nearest places of one kind, widening the circle when there are few.
    @concurrent static func nearby(_ cat: PlaceCategory, center: LatLon, origin: LatLon?, radiusKm: Double) async throws -> [SearchResult] {
        let language = SearchHTTP.language(of: ["de", "fr", "en"])
        var found: [SearchResult] = []
        for r in [radiusKm, max(radiusKm * 4, 5)] {
            let answer = try await fetch(nearbyURL(cat, center: center, radiusKm: r, language: language))
            found = dedupe((answer.features ?? []).compactMap { place($0, origin: origin) })
                .filter { res in
                    guard let pattern = cat.namePattern else { return true }
                    return res.category == "Town hall" || res.title.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
                }
            if found.count >= 6 || r >= 25 { break }
        }
        let from = origin ?? center
        return found.sorted { from.metres(to: $0.position) < from.metres(to: $1.position) }
    }

    /// Places by name, the ones near the map first.
    @concurrent static func byName(_ text: String, center: LatLon, origin: LatLon?) async throws -> [SearchResult] {
        let answer = try await fetch(nameURL(text, center: center, language: SearchHTTP.language(of: ["de", "fr", "en"])))
        return rank(dedupe((answer.features ?? []).compactMap { place($0, origin: origin) }), from: origin ?? center)
    }

    /// Photon's order is by how well the name matches; nearer places move up (300 m ≈ one place in the list).
    static func rank(_ list: [SearchResult], from: LatLon) -> [SearchResult] {
        list.enumerated().map { (r: $0.element, score: Double($0.offset) * 0.3 + from.metres(to: $0.element.position) / 1000) }
            .sorted { $0.score < $1.score }.map(\.r)
    }

    // MARK: "open now" in the words people type

    private static let openNowRe = try! NSRegularExpression(
        pattern: "(^|\\s)(open now|opened now|open right now|jetzt offen|jetzt geoffnet|offen jetzt|geoffnet jetzt|ouvert maintenant|ouvert en ce moment|aperto ora|aperto adesso)(\\s|$)|\\s(geoffnet|offen|ouvert|aperto)$")

    /// The text without "open now", and whether it was there ("pharmacy open now" → ("pharmacy", true)).
    static func splitOpenNow(_ text: String) -> (text: String, openNow: Bool) {
        let f = Folding.fold(text)
        let ns = f as NSString
        guard let m = openNowRe.firstMatch(in: f, range: NSRange(location: 0, length: ns.length)) else { return (text, false) }
        let rest = (ns.substring(to: m.range.location) + " " + ns.substring(from: m.range.location + m.range.length))
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return rest.isEmpty ? (text, false) : (rest, true) // "Offen" alone may be a name
    }

    /// Open ones first, then those whose hours are unknown; the closed ones are left out.
    static func openFirst(_ list: [SearchResult]) -> [SearchResult] {
        list.filter { $0.openNow == true } + list.filter { $0.openNow == nil }
    }

    // MARK: The whole search

    /// Places for what was typed: the nearest of a kind for a category word, else places with that name.
    @concurrent static func search(_ text: String, center: LatLon, origin: LatLon?, radiusKm: Double) async throws -> PlaceAnswer {
        let (q, openNow) = splitOpenNow(text.trimmingCharacters(in: .whitespaces))
        if q.count < 2 { return PlaceAnswer(category: nil, openNow: openNow, results: []) }
        let cat = PlaceCategory.match(q)
        var list = try await (cat != nil ? nearby(cat!, center: center, origin: origin, radiusKm: radiusKm) : byName(q, center: center, origin: origin))
        for i in list.indices { list[i].subtitle = subtitle(list[i]) }
        return PlaceAnswer(category: cat?.label, openNow: openNow, results: list)
    }

    /// What stands at a point, for a pin dropped on the map: the place it is on, else the nearest address
    /// ("Kramgasse 12"), "Near …" when that is some way off.
    @concurrent static func reverse(_ at: LatLon) async throws -> String? {
        var c = URLComponents(string: "https://photon.komoot.io/reverse")!
        c.queryItems = [.init(name: "lat", value: String(format: "%.5f", at.lat)), .init(name: "lon", value: String(format: "%.5f", at.lon)),
                        .init(name: "lang", value: SearchHTTP.language(of: ["de", "fr", "en"]))]
        let answer = try await fetch(c.url!)
        return reverseTitle(answer, at: at)
    }

    static func reverseTitle(_ answer: Answer, at: LatLon) -> String? {
        guard let f = answer.features?.first, let p = f.properties, f.geometry.coordinates.count >= 2 else { return nil }
        let far = at.metres(to: LatLon(lat: f.geometry.coordinates[1], lon: f.geometry.coordinates[0]))
        let street = [p.street, p.housenumber].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let town = [p.city, p.town, p.village, p.locality, p.district].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let named = (p.name != nil && !skipKeys.contains(p.osm_key ?? "") && far < 30) ? p.name! : ""
        let label = [named, street, p.name ?? "", town].first { !$0.isEmpty } ?? ""
        if label.isEmpty { return nil }
        return far > 80 ? "Near \(label)" : label
    }
}

/// A small memory of answers (the web keeps 200): the same query from nearly the same spot is not asked twice.
actor SearchCache {
    static let shared = SearchCache()
    private var store: [String: any Sendable] = [:]
    private var order: [String] = []

    func value(for key: String) -> (any Sendable)? { store[key] }

    func store(_ value: any Sendable, for key: String) {
        if store[key] == nil { order.append(key) }
        store[key] = value
        if order.count > 200 { store[order.removeFirst()] = nil }
    }
}
