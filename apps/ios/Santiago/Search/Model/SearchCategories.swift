import Foundation

/// What the empty search offers ("Restaurants", "Hotels", "Supermarkets" …): apps/web/src/app/categories.ts.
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
    /// The hikes, while the hiking add-on is on.
    var opensHikes = false
    /// The ski areas, to plan a ski day in one, while the ski add-on is on.
    var opensSkiDay = false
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
        .init(key: "language", label: "Language courses", icon: .init(symbol: "character.book.closed"), newcomer: true,
              opensEvents: true, subtitle: "Show them on the map", words: [
                  "language course", "language courses", "language cafe", "german course", "german courses",
                  "learn german",
                  "learn french",
                  "deutschkurs", "deutschkurse", "sprachkurs", "sprachkurse", "cours de francais", "corso di italiano",
                  "integration course"
              ]),
        .init(
            key: "offices",
            label: "Town halls & migration",
            icon: SearchKind.building.icon,
            query: "immigration office",
            newcomer: true
        ),
    ]

    /// The hiking add-on's (apps/web/src/extensions/hiking/index.ts).
    static let hikes = SearchCategory(
        key: "hikes",
        label: "Hikes",
        icon: .init(symbol: "figure.hiking"),
        opensHikes: true,
        subtitle: "Hiking routes and your GPX tracks",
        words: [
            "hike",
            "hikes",
            "hiking",
            "wandern",
            "wanderung",
            "wanderweg",
            "randonnée",
            "escursione",
            "trail",
            "gpx"
        ]
    )

    /// The ski add-on's (apps/web/src/extensions/ski/day-sheet.ts).
    static let skiDay = SearchCategory(
        key: "skiday",
        label: "Ski day",
        icon: .init(symbol: "figure.skiing.downhill"),
        opensSkiDay: true,
        subtitle: "Where to go up, when to leave, the last way home",
        words: [
            "ski",
            "skiing",
            "ski area",
            "ski areas",
            "ski resort",
            "snowboard",
            "skitag",
            "skigebiet",
            "skigebiete",
            "skifahren",
            "piste",
            "pistes",
            "journée de ski",
            "domaine skiable",
            "giornata sugli sci",
            "comprensorio sciistico",
            "sci",
            "sciare"
        ]
    )

    /// `events`: the add-on "Community events" is on; the language courses are its category.
    static func all(events: Bool = true) -> [SearchCategory] {
        newcomer.filter { events || !$0.opensEvents } + core
    }

    static func byKey(_ key: String,
                      events: Bool = true) -> SearchCategory?
    {
        (all(events: events) + [hikes, skiDay]).first { $0.key == key }
    }

    /// What people look for at this time of day (Swiss hour).
    static func order(hour h: Int) -> [String] {
        if h >= 5 && h < 10 { return [
            "cafes",
            "bakeries",
            "supermarkets",
            "restaurants",
            "pharmacies",
            "parks",
            "hotels",
            "museums"
        ] }
        if h >= 10 && h < 15 { return [
            "restaurants",
            "cafes",
            "supermarkets",
            "museums",
            "parks",
            "pharmacies",
            "hotels",
            "bars"
        ] }
        if h >= 15 && h < 21 { return [
            "restaurants",
            "supermarkets",
            "bars",
            "cafes",
            "hotels",
            "pharmacies",
            "gyms",
            "museums"
        ] }
        return ["bars", "restaurants", "hotels", "atms", "pharmacies", "supermarkets", "cafes", "parks"]
    }

    /// "For you": the newcomer categories when that is switched on, then what people look for at this time of day.
    static func forYou(
        newcomer wantsNewcomer: Bool,
        events: Bool = true,
        hiking: Bool = false,
        skiing: Bool = false,
        at date: Date = AppClock.now
    ) -> (newcomer: [SearchCategory], nearby: [SearchCategory]) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = SwissTime.zone
        let hour = cal.component(.hour, from: date)
        return (
            wantsNewcomer ? newcomer.filter { events || !$0.opensEvents } : [],
            order(hour: hour).compactMap { byKey($0) } + (hiking ? [hikes] : []) + (skiing ? [skiDay] : [])
        )
    }

    /// What was typed, as a category: ours by name or word, else any kind of place the place search knows ("dentist").
    static func forText(_ text: String, events: Bool = true, hiking: Bool = false,
                        skiing: Bool = false) -> SearchCategory?
    {
        let q = PlaceCategory.strippingNearPhrase(Folding.fold(text))
        if q.utf16.count < 3 { return nil }
        for c in all(events: events) + (hiking ? [hikes] : []) + (skiing ? [skiDay] : [])
            where Folding.fold(c.label) == q || c.words
            .contains(where: { Folding.fold($0) == q || (q.utf16.count >= 5 && Folding.fold($0).hasPrefix(q)) })
        {
            return c
        }
        guard let matched = PlaceCategory.match(text) else { return nil }
        if let ours = all()
            .first(where: { $0.query.flatMap { PlaceCategory.match($0) }?.label == matched.label }) { return ours }
        return SearchCategory(
            key: "q:" + Folding.fold(matched.label),
            label: matched.label,
            icon: SearchKind.other.icon,
            query: PlaceCategory.withoutNearPhrase(text)
        )
    }

    /// A category from the history: ours by key, else what its words name now, else as it was.
    static func fromHistory(_ c: HistoryCategory, events: Bool = true) -> SearchCategory? {
        if let ours = byKey(c.key, events: events) { return ours }
        guard let q = c.query else { return nil }
        return forText(q, events: events) ?? SearchCategory(
            key: c.key,
            label: c.label,
            icon: SearchKind.other.icon,
            query: q
        )
    }

    private static let newcomersOffice = Rx("migra|einwohner|integration|population", ignoringCase: true)

    /// The best places of a category: how well known they are (the engine's prominence, else what OpenStreetMap and Wikidata
    /// have of them), being near counts a little, out of view against them (apps/web/src/app/categories.ts `loadCategory`).
    static func best(_ found: [SearchResult], of c: SearchCategory, from: LatLon, view: SearchArea,
                     _ n: Int = 15) -> [SearchResult]
    {
        found.map { r -> (SearchResult, Double) in
            var shown = r
            shown.category = cuisineOr(r.category ?? "")
            return (shown, (r.score ?? 0) - from.km(to: r.position) * 0.6 - (view.contains(r.position) ? 0 : 3)
                + (c.key == "offices" && newcomersOffice.test(r.title) ? 4 : 0))
        }.stableSorted { $0.1 > $1.1 }.prefix(n).map(\.0)
    }

    /// 'Restaurant, italian' → 'Italian': the kind of food says more than the kind of place.
    static func cuisineOr(_ category: String) -> String {
        let parts = category.components(separatedBy: ", ")
        if parts.count > 1, case let extra = parts[1],
           !extra.isEmpty { return extra.prefix(1).uppercased() + extra.dropFirst() }
        return parts.first ?? category
    }
}
