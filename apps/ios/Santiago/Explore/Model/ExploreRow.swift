import Foundation

/// The lists behind Explore's tiles; the events have one of their own (`SheetRoute.events`).
nonisolated enum ExploreList: String, Hashable, Sendable {
    case ski, mtb, hikes, trips
    /// The ski areas again, to plan a day in one (from the search).
    case skiDay

    var photoKind: String {
        switch self {
        case .ski, .skiDay: "ski"
        case .mtb: "mtb"
        case .hikes: "hike"
        case .trips: "trip"
        }
    }
}

/// A row of a list on Explore.
nonisolated struct ExploreRow: Identifiable, Hashable, Sendable {
    /// What it opens: an area, a hike's page or a place.
    var id: String
    var title: String
    var line: String
    /// As the crow flies; nil: yours, wherever they are.
    var km: Double?
    var place: ExploreData.Trip?

    private struct Area: Encodable { let lifts: Int, km: Double }

    /// Ski areas for a day, ranked by the same travel estimates as the cover.
    @concurrent
    static func worthADay(in data: ExploreData, here: SportPoint, most: Int = 5) async -> [ExploreRow] {
        let areas = data.ski.compactMap { a -> (ExploreData.Area, Double)? in
            guard a.lifts >= 5, let door = a.door else { return nil }
            return (a, SportGeo.distM(here, door) / 1000)
        }
        let ski = areas.map { Area(lifts: $0.0.lifts, km: $0.1) }
        let scores: [Int?] = Rules.ask(.explore, ["ski": ski]) ?? []
        return zip(areas, scores).compactMap { pair, score -> (row: ExploreRow, score: Int)? in
            guard let score else { return nil }
            let (a, km) = pair
            return (ExploreRow(id: a.id, title: a.name, line: ExploreText.area(a, .ski), km: km), score)
        }
        .sorted { ($0.score, $0.row.title) < ($1.score, $1.row.title) }.prefix(most).map(\.row)
    }

    private struct Entry: Encodable {
        var title: String, text = "", km: Double?, accessible = false, category = "", alias = "", towns: [String] = []
    }
    private struct Find: Encodable { var topic: String, query: String, free: Bool, rows: [Entry] }

    /// Keep the original catalogue objects for rendering and selection.
    @concurrent
    static func find(
        _ list: ExploreList,
        in data: ExploreData,
        query: String = "",
        isBarrierFree: Bool = false,
        here: SportPoint
    ) async -> [ExploreRow] {
        func km(_ p: SportPoint) -> Double {
            SportGeo.distM(here, p) / 1000
        }
        func order(_ rows: [Entry]) -> [Int] {
            let input = Find(
                topic: list == .skiDay ? "ski" : list.rawValue,
                query: query,
                free: isBarrierFree,
                rows: rows
            )
            return Rules.ask(.explore, ["find": input]) ?? []
        }
        switch list {
        case .ski, .skiDay, .mtb:
            let sport: Sport = list == .mtb ? .mtb : .ski
            let areas = data.areas(sport)
            let rows = areas.map { Entry(title: $0.name, km: $0.door.map(km), alias: $0.fullName, towns: $0.towns) }
            return order(rows).map { i in
                let a = areas[i]
                return ExploreRow(id: a.id, title: a.name, line: ExploreText.area(a, sport), km: rows[i].km)
            }
        case .hikes:
            let rows = data.hikes.map { h in
                Entry(title: h.title, text: [h.name, h.from, h.to].joined(separator: " "),
                      km: km(h.start), accessible: h.isBarrierFree)
            }
            return order(rows).map { i in
                let h = data.hikes[i]
                return ExploreRow(id: h.pageID, title: h.title, line: ExploreText.hike(h), km: rows[i].km)
            }
        case .trips:
            let rows = data.trips.map { t in
                Entry(title: t.name, text: [t.town, ExploreText.place(t.kind)].joined(separator: " "),
                      km: km(t.at), accessible: t.wheelchair == "yes", category: t.kind)
            }
            return order(rows).map { i in
                let t = data.trips[i]
                let line = [ExploreText.place(t.kind), t.town].filter { !$0.isEmpty }.joined(separator: " · ")
                return ExploreRow(id: t.id, title: t.name, line: line, km: rows[i].km, place: t)
            }
        }
    }
}
