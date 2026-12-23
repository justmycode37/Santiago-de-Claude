import Foundation

/// The kinds of place the search knows by word (English, German, French, Italian) and the OpenStreetMap tags that
/// Photon's reverse search lists them by (the CATEGORIES table in src/places.ts).
nonisolated struct PlaceCategory: Sendable {
    var label: String
    var words: [String]
    var tags: [String]
    /// A filter for the places of a loose tag: "office:government" is any office, only some are for newcomers.
    var namePattern: String?

    static let all: [PlaceCategory] = [
        .init(label: "Restaurants", words: ["restaurant", "restaurants", "ristorante", "gaststatte", "beiz", "dinner", "lunch"], tags: ["amenity:restaurant"]),
        .init(label: "Food", words: ["food", "eat", "essen", "manger", "mangiare", "hungry"], tags: ["amenity:restaurant", "amenity:fast_food", "amenity:cafe", "amenity:food_court"]),
        .init(label: "Fast food", words: ["fast food", "fastfood", "takeaway", "take away", "imbiss", "snack"], tags: ["amenity:fast_food"]),
        .init(label: "Cafés", words: ["cafe", "cafes", "coffee", "kaffee", "cafeteria", "tea room", "tearoom", "breakfast", "fruhstuck"], tags: ["amenity:cafe"]),
        .init(label: "Bars", words: ["bar", "bars", "pub", "pubs", "beer", "bier", "drinks", "biergarten"], tags: ["amenity:bar", "amenity:pub", "amenity:biergarten"]),
        .init(label: "Bakeries", words: ["bakery", "bakeries", "backerei", "beck", "boulangerie", "panetteria", "bread", "brot"], tags: ["shop:bakery"]),
        .init(label: "Ice cream", words: ["ice cream", "gelato", "glace", "glacé", "eis", "gelateria"], tags: ["amenity:ice_cream", "shop:ice_cream"]),
        .init(label: "Supermarkets", words: ["supermarket", "supermarkets", "supermarkt", "grocery", "groceries", "lebensmittel", "einkaufen", "epicerie", "supermarche", "supermercato"], tags: ["shop:supermarket", "shop:convenience"]),
        .init(label: "Kiosks", words: ["kiosk", "kiosks", "convenience", "tabak"], tags: ["shop:kiosk", "shop:convenience", "shop:newsagent"]),
        .init(label: "Shopping", words: ["shopping", "mall", "shopping centre", "shopping center", "einkaufszentrum", "department store", "warenhaus"], tags: ["shop:mall", "shop:department_store"]),
        .init(label: "Clothes", words: ["clothes", "clothing", "kleider", "fashion", "vetements"], tags: ["shop:clothes", "shop:shoes"]),
        .init(label: "Pharmacies", words: ["pharmacy", "pharmacies", "apotheke", "pharmacie", "farmacia", "drugstore", "drogerie", "chemist"], tags: ["amenity:pharmacy", "shop:chemist"]),
        .init(label: "Hospitals", words: ["hospital", "hospitals", "spital", "krankenhaus", "hopital", "ospedale", "emergency", "notfall", "urgences"], tags: ["amenity:hospital"]),
        .init(label: "Doctors", words: ["doctor", "doctors", "arzt", "medecin", "medico", "clinic", "klinik", "praxis", "gp"], tags: ["amenity:doctors", "amenity:clinic"]),
        .init(label: "Dentists", words: ["dentist", "dentists", "zahnarzt", "dentiste", "dentista"], tags: ["amenity:dentist"]),
        .init(label: "Toilets", words: ["toilet", "toilets", "wc", "restroom", "restrooms", "bathroom", "toilette", "toiletten", "gabinetto"], tags: ["amenity:toilets"]),
        .init(label: "Drinking water", words: ["drinking water", "water fountain", "fountain", "brunnen", "trinkwasser", "fontaine"], tags: ["amenity:drinking_water", "amenity:fountain"]),
        .init(label: "Cash machines", words: ["atm", "atms", "cash", "bancomat", "geldautomat", "cash machine", "postomat"], tags: ["amenity:atm"]),
        .init(label: "Banks", words: ["bank", "banks", "banque", "banca"], tags: ["amenity:bank"]),
        .init(label: "Post offices", words: ["post office", "post", "poste", "posta", "postfiliale"], tags: ["amenity:post_office"]),
        .init(label: "Town halls & migration offices",
              words: ["town hall", "townhall", "town halls", "immigration office", "migration office", "immigration", "migrationsamt", "migrationsdienst",
                      "einwohnerdienste", "einwohnerkontrolle", "gemeindeverwaltung", "residence permit", "permit", "mairie", "municipio", "integration office"],
              tags: ["amenity:townhall", "office:government"],
              namePattern: "migra|einwohner|bev[oö]lkerung|population|integration|gemeinde|stadtverwaltung|commune|ausl[aä]nder|zivilstand|etat civil|state secretariat|sem\\b"),
        .init(label: "Police", words: ["police", "polizei", "polizia"], tags: ["amenity:police"]),
        .init(label: "Hotels", words: ["hotel", "hotels", "hostel", "hostels", "accommodation", "unterkunft", "albergo", "b&b", "guest house"], tags: ["tourism:hotel", "tourism:hostel", "tourism:guest_house", "tourism:motel"]),
        .init(label: "Museums", words: ["museum", "museums", "musee", "museo", "gallery", "galerie"], tags: ["tourism:museum", "tourism:gallery"]),
        .init(label: "Sights", words: ["sights", "attraction", "attractions", "sightseeing", "sehenswurdigkeit", "viewpoint", "aussicht"], tags: ["tourism:attraction", "tourism:viewpoint"]),
        .init(label: "Parks", words: ["park", "parks", "parc", "parco", "garden", "garten"], tags: ["leisure:park", "leisure:garden"]),
        .init(label: "Playgrounds", words: ["playground", "playgrounds", "spielplatz", "place de jeux"], tags: ["leisure:playground"]),
        .init(label: "Libraries", words: ["library", "libraries", "bibliothek", "bibliotheque", "biblioteca"], tags: ["amenity:library"]),
        .init(label: "Gyms", words: ["gym", "gyms", "fitness", "fitnesscenter", "sport centre", "sports centre"], tags: ["leisure:fitness_centre", "leisure:sports_centre"]),
        .init(label: "Swimming", words: ["swimming", "swimming pool", "pool", "schwimmbad", "hallenbad", "freibad", "badi", "piscine", "piscina"], tags: ["leisure:swimming_pool", "leisure:water_park", "amenity:public_bath"]),
        .init(label: "Cinemas", words: ["cinema", "cinemas", "kino", "movies"], tags: ["amenity:cinema"]),
        .init(label: "Theatres", words: ["theatre", "theater", "theatres", "concert", "konzert"], tags: ["amenity:theatre", "amenity:arts_centre"]),
        .init(label: "Schools", words: ["school", "schools", "schule", "ecole", "scuola"], tags: ["amenity:school"]),
        .init(label: "Universities", words: ["university", "universities", "uni", "universitat", "universite", "college", "hochschule"], tags: ["amenity:university", "amenity:college"]),
        .init(label: "Churches", words: ["church", "churches", "kirche", "eglise", "chiesa", "mosque", "moschee", "synagogue", "temple", "place of worship"], tags: ["amenity:place_of_worship"]),
        .init(label: "Hairdressers", words: ["hairdresser", "hairdressers", "barber", "coiffeur", "friseur", "haircut"], tags: ["shop:hairdresser"]),
        .init(label: "Laundry", words: ["laundry", "laundrette", "waschsalon", "laverie"], tags: ["shop:laundry", "shop:dry_cleaning"]),
        .init(label: "Parking", words: ["parking", "car park", "parkhaus", "parkplatz"], tags: ["amenity:parking"]),
        .init(label: "Charging stations", words: ["charging", "ev charging", "charging station", "ladestation", "e-tankstelle"], tags: ["amenity:charging_station"]),
        .init(label: "Petrol stations", words: ["petrol", "gas station", "fuel", "tankstelle", "station service"], tags: ["amenity:fuel"]),
        .init(label: "Bike rental", words: ["bike rental", "bike sharing", "publibike", "velo", "veloverleih", "bicycle rental"], tags: ["amenity:bicycle_rental"]),
    ]

    private static let folded: [[(word: String, folded: String)]] = all.map { $0.words.map { ($0, Folding.fold($0)) } }
    private static let nearby = try! NSRegularExpression(
        pattern: "\\s*\\b(near me|nearby|near by|around me|close by|close to me|in der nahe|in meiner nahe|pres de moi|vicino)\\s*$")
    private static let articles = try! NSRegularExpression(pattern: "^(the |a |an |some )")
    private static let nearest = try! NSRegularExpression(pattern: "^(closest|nearest|next|nachste[rsn]?|naechste[rsn]?) ")
    /// The words that ask for what is near, in the text as typed ("closest pharmacy", "toilet near me").
    static let nearPhrase = try! NSRegularExpression(
        pattern: "^(closest|nearest|next|n[aä]chste[rsn]?)\\s+|\\s+(near me|nearby|in der n[aä]he)$", options: [.caseInsensitive])

    private static func strip(_ re: NSRegularExpression, _ s: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
    }

    /// The text without "closest …" / "… near me".
    static func withoutNearPhrase(_ text: String) -> String {
        let stripped = strip(nearPhrase, text).trimmingCharacters(in: .whitespaces)
        return stripped.isEmpty ? text : stripped
    }

    /// Whether the text ends in "near me" and the like (the engine and the location bias already say it).
    static func hasNearby(_ folded: String) -> Bool {
        nearby.firstMatch(in: folded, range: NSRange(location: 0, length: (folded as NSString).length)) != nil
    }

    static func stripNearby(_ folded: String) -> String { strip(nearby, folded) }

    /// The category a text asks for: "restaurant", "Apotheke", "closest toilet", and while typing a start of one
    /// ("restau"), long enough not to be the start of a name by chance.
    static func match(_ text: String) -> PlaceCategory? {
        var q = Folding.fold(text)
        q = strip(nearby, q)
        q = strip(articles, q)
        q = strip(nearest, q)
        q = q.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return nil }
        var i = folded.firstIndex { ws in ws.contains { $0.folded == q } }
        if i == nil && q.count >= 4 { i = folded.firstIndex { ws in ws.contains { $0.word.count > q.count && $0.folded.hasPrefix(q) } } }
        return i.map { all[$0] }
    }
}
