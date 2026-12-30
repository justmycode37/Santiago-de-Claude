import Foundation

/// Indices into the original arrays keep each row's translated name, details and action intact.
nonisolated enum SearchRank {
    private struct Row: Encodable {
        var detail = "", building = false
        var open: Bool?
        var title: String
        var id: String?, ll: [Double]?
        var kind = "", alias = "", role = "", source = "engine"
        var score = 0.0
        var distance: Double?, prominence: Int?
        var unnamed = false, place = false

        init(_ title: String, _ p: HistoryPlace? = nil) {
            self.title = title
            if let p { id = p.kanteID; ll = [p.lon, p.lat]; kind = p.origin == "address" ? "address" : p.kind }
        }

        init(_ r: SearchResult, source: String = "engine") {
            self.init(r.title, r.historyPlace)
            self.source = source
            distance = r.distance
            prominence = r.prominence
            unnamed = r.unnamed
            place = r.isPlace
        }
    }

    private struct Question: Encodable {
        var text: String, hits: [Row]
        var saved: [Row] = [], recent: [Row] = []
        var category = false, stops = false
        var category_label: String?, toilet_spots: [[Double]] = []
        var best: String?, list: String?, limit: Int?
        var here: [Double]?, view: [Double]?
    }

    private struct Order: Decodable { var hits: [Int], saved: [Int], recent: [Int], category_label: String? }

    static func engine(_ places: [Kante_V1_Place], stops: Bool) -> [Kante_V1_Place] {
        let hits = places.map { p in
            var row = Row(p.name)
            row.detail = p.detail
            row.kind = p.kind == .station ? "station" : ""
            return row
        }
        let order: Order = Rules.ask(.ranking, Question(text: "", hits: hits, stops: stops))!
        return order.hits.map { places[$0] }
    }

    static func list(_ mode: String, _ rows: [SearchResult], from: LatLon? = nil, limit: Int? = nil) -> [SearchResult] {
        let hits = rows.map { r in
            var row = Row(r.title)
            row.id = r.id
            row.ll = [r.position.lon, r.position.lat]
            row.unnamed = r.unnamed
            row.building = r.building
            row.open = r.openNow
            return row
        }
        let order: Order = Rules.ask(.ranking, Question(text: "", hits: hits, list: mode, limit: limit,
                                                        here: from.map { [$0.lon, $0.lat] }))!
        return order.hits.map { rows[$0] }
    }

    static func best(_ rows: [SearchResult], key: String, from: LatLon, view: SearchArea,
                     limit: Int?) -> [SearchResult]
    {
        let hits = rows.map { r in
            var row = Row(r.title)
            row.score = r.score ?? 0
            row.id = r.id
            row.ll = [r.position.lon, r.position.lat]
            row.unnamed = r.unnamed
            return row
        }
        let order: Order = Rules.ask(.ranking, Question(text: "", hits: hits, best: key, limit: limit,
                                                        here: [from.lon, from.lat],
                                                        view: [view.west, view.south, view.east, view.north]))!
        return order.hits.map { rows[$0] }
    }

    static func suggestions(_ text: String, results: [SearchResult], saved: [SavedPlace], recent: [HistoryEntry],
                            now: Double) -> (saved: [SavedPlace], recent: [HistoryEntry])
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
        let order: Order = Rules.ask(.ranking, q)!
        return (order.saved.map { saved[$0] }, order.recent.map { recent[$0] })
    }

    /// Rows from the local search index, map tiles and station directory.
    struct Sources: Sendable {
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
        let local = sources.local
        let found = sources.online?.results ?? []
        let groups = [("engine", sources.kante ?? []), ("kind", local.kinds), ("online", found),
                      ("name", local.names)]
        let rows = groups.flatMap { $0.1 }
        let hits = groups.flatMap { source, list in list.map { Row($0, source: source) } }
        let question = Question(text: text, hits: hits, category: !local.kinds.isEmpty,
                                category_label: sources.online?.category,
                                toilet_spots: local.toilets ? local.toiletSpots.map { [$0.lon, $0.lat] } : [],
                                here: here.map { [$0.lon, $0.lat] })
        let order: Order = Rules.ask(.ranking, question)!
        return Combined(results: order.hits.map { rows[$0] }, category: order.category_label)
    }
}

/// Local rule requests only. Rows, task handles and field bindings stay on the host.
nonisolated enum SearchFlow {
    static func ask<T: Decodable>(_ event: String, _ input: some Encodable, as _: T.Type = T.self) -> T? {
        Rules.ask(.searchIntent, ["flow": [event: input]])
    }

    struct Edit: Encodable {
        var text: String
        var kept = false, available = false
        var gap = 0.0, pause: Double?
        var asks = 0, busy = false, fitting = 0, via = false
    }
    struct Plan: Decodable {
        var active: Bool, delay: Double, pause: Double, ahead: Double?, preview: Bool
        var paint: Double, tiles: Double, intent: KanteSearch.Query, limit: UInt32, stationMs: Double, placesMs: Double
    }
    static func begin(_ edit: Edit) -> Plan? {
        ask("begin", edit)
    }

    struct Progress: Encodable {
        var engine: Bool, places: Bool, pending: Int, offline: Bool, rows: Int, engineRows: Bool
        var firstPlace: Bool, firstKm: Double?, kindsKnown: Bool, kind: Bool, text: String
        var missing: String?, opened: Bool
    }
    struct Reply: Encodable {
        var ticket: Int, current: Int, scope: String, active: String, progress: Progress?
    }
    struct Status: Decodable {
        var accept: Bool, done: Bool?, partial: Bool?, message: String?
        var certain: Bool?, retryOnline: Bool?, missingEngine: Bool?, retryEngine: Bool?
    }
    static func response(_ reply: Reply) -> Status? {
        ask("response", reply)
    }

    struct Selection: Encodable {
        var assigning = false, field = "to", line = false, category = false, saved = false, recent = false
        var waiting = false, places = 0, first = false, place = false, tap = false, direct = false, labelled = false
    }
    struct Action: Decodable { var action: String, map: Bool, collapsed: Int }
    static func select(_ selection: Selection) -> Action? {
        ask("select", selection)
    }

    struct Feature: Encodable {
        var name = "", detail = "", category = "", tag = "", icon = "", cuisine = "", diet = "", stars = ""
        var id = "", origin = "", kind = ""
        var filterCategory: String?
    }
    struct Description: Decodable {
        var kind: SearchKind, tagKind: SearchKind, what: String, address: String, serves: String, category: String
        var place: Bool, building: Bool, unnamed: Bool, searchable: Bool
    }
    static func describe(_ rows: [Kante_V1_Place], category: String? = nil) -> [Description] {
        let input = rows.map { p in
            Feature(name: p.name, detail: p.detail, category: p.category, tag: p.tag, icon: p.icon,
                    cuisine: p.info.cuisine, diet: p.info.diet, stars: p.info.stars, id: p.id, origin: "kante",
                    filterCategory: category)
        }
        return ask("features", input)!
    }

    private struct Origin: Encodable {
        var center: [Double], view: [Double], start: [Double]?, gps: [Double]?, destination: Bool
    }
    struct Frame: Decodable { var point: [Double], radiusKm: Double }
    static func frame(_ c: SearchContext, _ field: SearchField) -> Frame {
        let view = c.view
        let input = Origin(center: [c.center.lon, c.center.lat], view: [view.west, view.south, view.east, view.north],
                           start: c.start.map { [$0.lon, $0.lat] }, gps: c.gps.map { [$0.lon, $0.lat] },
                           destination: field == .to)
        return ask("origin", input)!
    }
}
