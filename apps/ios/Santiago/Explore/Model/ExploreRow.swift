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
        let scores: [Int?] = Rules.ask("explore", ["ski": ski]) ?? []
        return zip(areas, scores).compactMap { pair, score -> (row: ExploreRow, score: Int)? in
            guard let score else { return nil }
            let (a, km) = pair
            return (ExploreRow(id: a.id, title: a.name, line: ExploreText.area(a, .ski), km: km), score)
        }
        .sorted { ($0.score, $0.row.title) < ($1.score, $1.row.title) }.prefix(most).map(\.row)
    }

    /// All of a list that have every word of the search, the nearest first; ski and bike areas also by the towns they are in (`Area.isFound`).
    @concurrent
    static func find(
        _ list: ExploreList,
        in data: ExploreData,
        query: String = "",
        isBarrierFree: Bool = false,
        here: SportPoint
    ) async -> [ExploreRow] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init), plain = Folding.plain(query)
        func fits(_ texts: String...) -> Bool {
            words.allSatisfy { w in
                texts.contains { $0.localizedStandardContains(w) }
            }
        }
        func km(_ p: SportPoint) -> Double {
            SportGeo.distM(here, p) / 1000
        }
        func areas(_ sport: Sport) -> [ExploreRow] {
            // (one that no stop is near has no place to measure to, and comes last)
            data.areas(sport).filter { fits($0.name) || $0.isFound(by: plain) }.map { ExploreRow(
                id: $0.id,
                title: $0.name,
                line: ExploreText.area($0, sport),
                km: $0.door.map(km)
            ) }
        }
        let categories = list == .trips ? ExploreQuestion.categories(data.trips) : [:]
        let rows: [ExploreRow] = switch list {
        case .ski, .skiDay: areas(.ski)
        case .mtb: areas(.mtb)
        case .hikes:
            data.hikes.filter { $0.isBarrierFree == isBarrierFree && fits($0.name, $0.from, $0.to) }
                .map { ExploreRow(id: $0.pageID, title: $0.title, line: ExploreText.hike($0), km: km($0.start)) }
        case .trips:
            // (a park, a bridge or a fountain is no day trip, but can be looked for)
            data.trips
                .filter {
                    (!isBarrierFree || $0.wheelchair == "yes") &&
                        (!words.isEmpty || categories[$0.kind] != "stroll") &&
                        fits(
                            $0.name,
                            $0.town,
                            ExploreText.place($0.kind)
                        )
                }
                .map { ExploreRow(
                    id: $0.id,
                    title: $0.name,
                    line: [ExploreText.place($0.kind), $0.town].filter { !$0.isEmpty }.joined(separator: " · "),
                    km: km($0.at),
                    place: $0
                ) }
        }
        return rows.sorted { ($0.km ?? .infinity, $0.title) < ($1.km ?? .infinity, $1.title) }
    }
}
