import Foundation

/// A list of places with pins on the map: a category's best ones, or the places a typed search found
/// (apps/web/src/app/place-sheet.ts `showResults`, apps/web/src/app/search-pins.ts, apps/web/src/app/categories.ts).
nonisolated struct PlaceList: Equatable, Sendable {
    /// "Pharmacies", or “the typed text”.
    var title: String
    /// What was searched for (a category's word, or the typed text): searched again in another part of the map.
    var text: String
    var category: SearchCategory?
    /// Every place that was found; `places` are those on show.
    private(set) var found: [SearchResult]
    private(set) var places: [SearchResult]
    /// "Open now" was asked for: open ones first, closed ones left out.
    var openNow: Bool { didSet { if openNow != oldValue { places = Self.shown(found, openNow: openNow) } } }
    /// Being looked for: the places of before, if any, stay meanwhile.
    var loading: Bool
    /// Why there are none.
    var message: String?

    init(
        title: String,
        text: String,
        category: SearchCategory? = nil,
        places found: [SearchResult] = [],
        openNow: Bool = false,
        loading: Bool = false
    ) {
        (self.title, self.text, self.category, self.found) = (title, text, category, found)
        places = Self.shown(found, openNow: openNow)
        (self.openNow, self.loading) = (openNow, loading)
    }

    /// The same list with more known of its places.
    mutating func update(_ found: [SearchResult]) {
        self.found = found
        places = Self.shown(found, openNow: openNow)
    }

    /// The hours of some of them are known: "Open now" can pick.
    var knowsHours: Bool { found.contains { $0.openNow != nil } }
    /// Nothing was found while the places were not all on this device: looked for again once they are.
    var waitsForPlaces = false
    /// What stands in place of the rows when there are none.
    var emptyText: String {
        message ??
            (openNow ? String(localized: "Nothing open found here right now.") :
                String(localized: "Nothing found here."))
    }

    /// "1 place", "12 places".
    var count: String { places.count == 1 ? String(localized: "1 place") : String(localized: "\(places.count) places") }
    /// "Finding the best cafés here…"; for a typed text only that it is looked for.
    var findingText: String {
        category == nil ? String(localized: "Searching…") :
            String(localized: "Finding the best \(KindWord.inSentence(title)) here…")
    }

    static let farM = 30_000.0, enoughNear = 5

    /// The places a list shows: those over 30 km away only when there are fewer than five nearer ones.
    static func shown(_ places: [SearchResult], openNow: Bool) -> [SearchResult] {
        let near = places.filter { $0.distance.map { $0 <= farM } ?? true }
        let all = near.count >= enoughNear ? near : places
        return openNow ? PlaceSearch.openFirst(all) : all
    }

    /// The places the map is moved to when the list opens: the first eight, when none of the first five is in view.
    static func toFit(_ places: [SearchResult], view: SearchArea) -> [SearchResult] {
        places.isEmpty || places.prefix(5).contains { view.contains($0.position) } ? [] : Array(places.prefix(8))
    }

    /// Why a category has no places.
    static func nothing(of c: SearchCategory, answered: Bool, isOnline: Bool) -> String {
        if answered { return String(localized: "No \(KindWord.inSentence(c.label)) found here.") }
        return isOnline ? String(localized: "Places could not be loaded right now.") :
            String(localized: "No connection. Places load once you’re online.")
    }

    static func nothingInArea(_ text: String)
        -> String
    {
        String(localized: "Nothing found for “\(text)” in this part of the map.")
    }

    /// The rows with what `enrich` found out of them; what a row shows already stays.
    static func adding(_ found: [SearchResult], to rows: [SearchResult]) -> [SearchResult] {
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return rows.map { row in
            guard let f = byID[row.id] else { return row }
            var r = row
            if r.photo == nil { (r.photo, r.photoIsLogo) = (f.photo, f.photoIsLogo) }
            if let text = f.openText, !text.isEmpty { (r.openNow, r.openText) = (f.openNow, text) }
            for key in [PlaceInfo.openingHours, PlaceInfo.website, PlaceInfo.phone] {
                if let v = f.info[key] { r.info[key] = v }
            }
            return r
        }
    }

    /// The row that shows a search's places on the map: "See 12 pharmacies on the map"; nil when there are fewer than two or
    /// the best result is not a place.
    static func rowText(results: [SearchResult], category: String?, field: SearchField) -> String? {
        let n = results.count(where: \.isPlace)
        guard n >= 2, results.first?.isPlace == true, field != .via else { return nil }
        if field == .from { return String(localized: "Show \(n) places on the map") }
        return category
            .map { String(localized: "See \(n) \(KindWord.inSentence($0)) on the map") } ??
            String(localized: "See \(n) places on the map")
    }
}

/// What Enter takes of the rows for the typed text (apps/web/src/app/trip-ends.ts): the row on top that is saved or recent; else, when
/// the best result is a place and there are more, those on the map; else the first result.
nonisolated enum SearchEnter: Equatable {
    case saved(SavedPlace), history(HistoryEntry), places, result(SearchResult)

    static func row(saved: [SavedPlace], history: [HistoryEntry], results: [SearchResult],
                    assigning: Bool) -> SearchEnter?
    {
        if let s = saved.first { return .saved(s) }
        if let e = history.first { return .history(e) }
        if !assigning, results.first?.isPlace == true, results.count(where: \.isPlace) >= 2 { return .places }
        return results.first.map { .result($0) }
    }
}
