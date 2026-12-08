import Foundation

/// What the empty search offers ("Restaurants", "Hotels", "Supermarkets" …): src/app/categories.ts.
nonisolated struct SearchCategory: Identifiable, Hashable, Sendable {
    var key: String
    var label: String
    var icon: SearchIcon
    /// What the place search is asked for (a word `PlaceCategory` knows).
    var query: String?
    /// "New to Switzerland": offered first while that is switched on in Settings.
    var newcomer = false
    /// The community events instead of places (language courses).
    var opensEvents = false
    var subtitle: String?
    /// Typed words that pick it besides its name.
    var words: [String] = []

    var id: String { key }
}

nonisolated enum SearchCategories {
    static let core: [SearchCategory] = [
        .init(key: "restaurants", label: "Restaurants", icon: SearchKind.food.icon, query: "restaurant"),
        .init(key: "cafes", label: "Cafés", icon: SearchKind.cafe.icon, query: "cafe"),
        .init(key: "supermarkets", label: "Supermarkets", icon: SearchKind.shop.icon, query: "supermarket"),
        .init(key: "hotels", label: "Hotels", icon: SearchKind.bed.icon, query: "hotel"),
        .init(key: "bars", label: "Bars", icon: SearchKind.bar.icon, query: "bar"),
        .init(key: "bakeries", label: "Bakeries", icon: SearchKind.cafe.icon, query: "bakery"),
        .init(key: "pharmacies", label: "Pharmacies", icon: SearchKind.health.icon, query: "pharmacy"),
        .init(key: "museums", label: "Museums", icon: SearchKind.building.icon, query: "museum"),
        .init(key: "parks", label: "Parks", icon: SearchKind.nature.icon, query: "park"),
        .init(key: "atms", label: "Cash machines", icon: SearchKind.money.icon, query: "atm"),
        .init(key: "gyms", label: "Gyms", icon: SearchKind.sport.icon, query: "gym"),
    ]

    /// For newcomers: the offices they deal with, and the language courses (the community events).
    static let newcomer: [SearchCategory] = [
        .init(key: "language", label: "Language courses", icon: .init(symbol: "character.book.closed.fill", tint: .navy), newcomer: true,
              opensEvents: true, subtitle: "Events near you", words: ["language course", "language courses", "german course", "sprachkurs", "cours de langue"]),
        .init(key: "offices", label: "Town halls & migration", icon: SearchKind.building.icon, query: "immigration office", newcomer: true),
    ]

    static var all: [SearchCategory] { newcomer + core }

    static func byKey(_ key: String) -> SearchCategory? { all.first { $0.key == key } }

    /// What people look for at this time of day (Swiss hour).
    static func order(hour h: Int) -> [String] {
        if h >= 5 && h < 10 { return ["cafes", "bakeries", "supermarkets", "restaurants", "pharmacies", "parks", "hotels", "museums"] }
        if h < 15 { return ["restaurants", "cafes", "supermarkets", "museums", "parks", "pharmacies", "hotels", "bars"] }
        if h < 21 { return ["restaurants", "supermarkets", "bars", "cafes", "hotels", "pharmacies", "gyms", "museums"] }
        return ["bars", "restaurants", "hotels", "atms", "pharmacies", "supermarkets", "cafes", "parks"]
    }

    /// "For you": the newcomer categories when that is switched on, then what people look for at this time of day.
    static func forYou(newcomer wantsNewcomer: Bool, at date: Date = Date()) -> (newcomer: [SearchCategory], nearby: [SearchCategory]) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = SwissTime.zone
        let hour = cal.component(.hour, from: date)
        return (wantsNewcomer ? newcomer : [], order(hour: hour).compactMap(byKey))
    }

    /// What was typed, as a category: ours by name or word, else any kind of place the place search knows ("dentist").
    static func forText(_ text: String) -> SearchCategory? {
        let q = Folding.fold(PlaceCategory.nearPhrase.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: ""))
        if q.count < 3 { return nil }
        for c in all where Folding.fold(c.label) == q || c.words.contains(where: { Folding.fold($0) == q || (q.count >= 5 && Folding.fold($0).hasPrefix(q)) }) { return c }
        guard let matched = PlaceCategory.match(text) else { return nil }
        if let ours = core.first(where: { $0.query.flatMap(PlaceCategory.match)?.label == matched.label }) { return ours }
        return SearchCategory(key: "q:" + Folding.fold(matched.label), label: matched.label, icon: SearchKind.other.icon,
                              query: PlaceCategory.withoutNearPhrase(text))
    }

    /// A category from the history: ours by key, else what its words name now, else as it was.
    static func fromHistory(_ c: HistoryCategory) -> SearchCategory? {
        if let ours = byKey(c.key) { return ours }
        guard let q = c.query else { return nil }
        return forText(q) ?? SearchCategory(key: c.key, label: c.label, icon: SearchKind.other.icon, query: q)
    }

    /// How good a place is, for ranking a category: how well known it is on OpenStreetMap and Wikidata, being near counts
    /// a little (the web's placeScore without Google's ratings).
    static func placeScore(_ r: SearchResult, km: Double, inView: Bool) -> Double {
        (r.score ?? infoScore(r)) - km * 0.6 - (inView ? 0 : 3)
    }

    /// What the engine's rows say of how well known they are, as `PlaceEnrichment.apply` counts it for the others.
    static func infoScore(_ r: SearchResult) -> Double {
        (r.info[PlaceInfo.wikidata] != nil ? 3 : 0) + (r.photo != nil ? 2 : 0) + (r.info[PlaceInfo.website] != nil ? 1.5 : 0)
            + (r.info[PlaceInfo.openingHours] != nil ? 1 : 0) + Double(r.info.count) / 10
    }

    /// 'Restaurant, italian' → 'Italian': the kind of food says more than the kind of place.
    static func cuisineOr(_ category: String) -> String {
        let parts = category.components(separatedBy: ", ")
        if parts.count > 1, let extra = parts.last, !extra.isEmpty { return extra.prefix(1).uppercased() + extra.dropFirst() }
        return parts.first ?? category
    }
}
