import Foundation

/// Indices into the original arrays keep each row's translated name, details and action intact.
nonisolated enum SearchRank {
    static let sameNameKm = 30.0

    private struct Row: Encodable {
        var title: String
        var id: String?, ll: [Double]?
        var kind = "", alias = "", role = "", source = "engine"
        var score = 0.0
        var km: Double?, distance: Double?, prominence: Int?
        var unnamed = false, place = false

        init(_ title: String, _ p: HistoryPlace? = nil) {
            self.title = title
            if let p { id = p.kanteID; ll = [p.lon, p.lat]; kind = p.origin == "address" ? "address" : p.kind }
        }

        init(_ r: SearchResult, source: String = "engine", here: LatLon? = nil) {
            self.init(r.title, r.historyPlace)
            self.source = source
            km = here?.km(to: r.position)
            distance = r.distance
            prominence = r.prominence
            unnamed = r.unnamed
            place = r.isPlace
        }
    }

    private struct Question: Encodable {
        var text: String, hits: [Row]
        var saved: [Row] = [], recent: [Row] = []
        var category = false
    }

    private struct Order: Decodable { var hits: [Int], saved: [Int], recent: [Int] }

    static func suggestions(_ text: String, results: [SearchResult], saved: [SavedPlace], recent: [HistoryEntry],
                            now: Double) -> (saved: [SavedPlace], recent: [HistoryEntry])?
    {
        var q = Question(text: text, hits: results.map { Row($0) })
        q.saved = saved.map { s in
            var row = Row(s.p.title, s.p)
            row.alias = s.name ?? ""
            row.role = s.role.rawValue
            return row
        }
        q.recent = recent.map { e in
            var row = Row(e.item.title)
            if case .place(let p) = e.item { row = Row(p.title, p) }
            row.score = HistoryLog.score(e, now: now)
            return row
        }
        guard let order: Order = Rules.ask("ranking", q) else { return nil }
        return (order.saved.map { saved[$0] }, order.recent.map { recent[$0] })
    }

    /// The sources' answers: swisstopo's rows, the places online with the category they recognised, the bundled places, the
    /// engine's rows. nil: no answer.
    struct Sources: Sendable {
        var swisstopo: [SearchResult]?
        var online: PlaceAnswer?
        var local = BundledPlaces.Matches()
        var kante: [SearchResult]?
    }

    struct Combined: Sendable {
        var results: [SearchResult]
        /// The kind of place the text asks for ("Pharmacies"); nil for a name.
        var category: String?
    }

    static func combine(text: String, _ sources: Sources, here: LatLon? = nil) -> Combined {
        var category = sources.online?.category
        let q = PlaceSearch.splitOpenNow(PlaceCategory.withoutNearPhrase(text)).text
        if category != nil, let top = sources.kante?.first, Folding.fold(top.title) == Folding.fold(q),
           PlaceCategory.match(q, whole: true) == nil { category = nil }
        let local = sources.local
        let found = (sources.online?.results ?? []).filter { p in
            !local.toilets || !local.toiletSpots.contains { $0.metres(to: p.position) < 50 }
        }
        let groups = [("engine", sources.kante ?? []), ("kind", local.kinds), ("online", found),
                      ("name", local.names), ("swiss", sources.swisstopo ?? [])]
        let rows = groups.flatMap { $0.1 }
        let hits = groups.flatMap { source, list in list.map { Row($0, source: source, here: here) } }
        let question = Question(text: text, hits: hits, category: !local.kinds.isEmpty || category != nil)
        if let order: Order = Rules.ask("ranking", question) {
            return Combined(results: order.hits.map { rows[$0] }, category: category)
        }
        // Builds without the library can still show the bundled places and public answers.
        var kept: [SearchResult] = []
        for row in rows where !kept.contains(where: { HistoryRules.samePlace($0.historyPlace, row.historyPlace) }) {
            kept.append(row)
        }
        if question.category { kept = kept.stableSorted { ($0.distance ?? .infinity) < ($1.distance ?? .infinity) } }
        return Combined(results: kept, category: category)
    }
}
