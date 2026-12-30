import CoreLocation
import Foundation

/// What the board of a stop, or of one of its boarding points, lists (`draw` of apps/web/src/app/platforms.ts).
nonisolated struct DepartureList: Sendable {
    struct Row: Identifiable, Sendable {
        var id: String
        var departure: BoardDeparture
        /// The platform to say: on the board of a whole stop, and where it leaves from another one than this.
        var platform: String?
        /// It leaves from `platform` instead of this one.
        var insteadOf: String?
        /// The vehicle's card ("tripID|serviceDate"); nil where the engine did not say which trip it is.
        var vehicle: String?
    }
    var rows: [Row]
    /// Above the rows, or instead of them.
    var note: String?
    var hasMore: Bool

    /// The platform a board is of: its key, and its boarding points by their place in `BoardStop.edges`.
    struct Edge: Equatable, Encodable, Sendable {
        var key: String
        var points: [Int]

        init(key: String, points: [Int]) {
            (self.key, self.points) = (key, points)
        }

        /// Two points can have one name (a bus stop's "A" on either side): the one nearest `near`, or both.
        init(_ ref: String, of all: [PlatformEdge], near: CLLocationCoordinate2D? = nil) {
            let key = QuayText.key(ref), same = all.indices.filter { all[$0].key == key }
            let one = near
                .flatMap { c in same.min { GuidanceMath.distance(all[$0].coordinate, c) < GuidanceMath.distance(
                    all[$1].coordinate,
                    c
                ) } }
            self.init(key: key, points: one.map { [$0] } ?? same)
        }
    }

    static var nothing: String { String(localized: "No departures in the next hours.") }
    static var others: String { String(localized: "From other platforms:") }

    /// `edge`: the platform the board is of; nil for the whole stop.
    init(_ board: [BoardDeparture], edge: Edge?, now: Date, limit: Int) {
        struct Item: Encodable {
            let id: String, dep: UInt32, label: String, planned: String?, edges: [Int]
        }
        struct Query: Encodable { let rows: [Item], now: Double, edge: Edge?, limit: Int }
        struct Choice: Decodable { let index: Int, `repeat`: Int, show: Bool, changed: Bool }
        struct Page: Decodable { let rows: [Choice], active: Int, others: Bool, more: Bool }
        let items = board.map { d in
            Item(id: d.id, dep: d.api.dep, label: d.platform ?? "",
                 planned: d.plannedPlatform, edges: d.edges)
        }
        let query = Query(rows: items, now: now.timeIntervalSince1970, edge: edge, limit: limit)
        let page: Page? = Rules.ask(.board, ["list": query])
        rows = (page?.rows ?? []).map { choice in
            let d = board[choice.index]
            return Row(
                id: choice.repeat == 0 ? d.id : "\(d.id)+\(choice.repeat)",
                departure: d,
                platform: choice.show ? d.platform : nil,
                insteadOf: choice.changed ? d.plannedPlatform : nil,
                vehicle: d.api.tripID.isEmpty ? nil : "\(d.api.tripID)|\(d.api.serviceDate)"
            )
        }
        note = page?.active == 0 ? Self.nothing : page?.others == true ? Self.others : nil
        hasMore = page?.more == true
    }
}

nonisolated extension BoardDeparture {
    /// Where it goes: its headsign, else the direction the engine gives.
    var towards: String { headsign.isEmpty ? api.towards : headsign }
}

nonisolated extension DepartureBoard {
    /// The boarding points to choose from: those the board has departures from, by number and letter.
    static func choices(_ board: [BoardDeparture]) -> [String] {
        Station.refs(board.compactMap(\.platform))
    }
}
