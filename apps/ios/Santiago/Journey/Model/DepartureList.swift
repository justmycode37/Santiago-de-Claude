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
    struct Edge: Equatable, Sendable {
        var key: String
        var points: [Int]

        init(key: String, points: [Int]) {
            (self.key, self.points) = (key, points)
        }

        /// Two points can have one name (a bus stop's "A" on either side): the one nearest `near`, or both.
        init(_ ref: String, of all: [PlatformEdge], near: CLLocationCoordinate2D? = nil) {
            let key = QuayText.key(ref), same = all.indices.filter { all[$0].key == key }
            let one = near
                .flatMap { c in same.min { OutsideModel.distanceM(all[$0].coordinate, c) < OutsideModel.distanceM(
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
        let all = board.filter { $0.date >= now }
        func movedAway(_ d: BoardDeparture) -> Bool {
            guard let edge, !edge.key.isEmpty, let planned = d.plannedPlatform else { return false }
            return QuayText.key(planned) == edge.key && !d.edges.contains(where: edge.points.contains)
        }
        // (a stop the map does not know has no edges: its platforms go by their name)
        func isHere(_ d: BoardDeparture, _ e: Edge) -> Bool {
            d.edges
                .contains(where: e.points.contains) || movedAway(d) ||
                (d.edges.isEmpty && !e.key.isEmpty && QuayText.key(d.platform ?? "") == e.key)
        }
        let here = edge.map { e in all.filter { isHere($0, e) } } ?? all
        let pool = here.isEmpty ? all : here
        var seen: [String: Int] = [:]
        rows = pool.prefix(limit).map { d in
            let label = d.platform ?? "",
                other = edge == nil || here.isEmpty || QuayText.key(label) != edge!.key || d.changedPlatform
            let n = seen[d.id, default: 0]
            seen[d.id] = n + 1
            return Row(
                id: n == 0 ? d.id : "\(d.id)+\(n)",
                departure: d,
                platform: other && !label.isEmpty ? label : nil,
                insteadOf: label.isEmpty ? nil : d.plannedPlatform,
                vehicle: d.api.tripID.isEmpty ? nil : "\(d.api.tripID)|\(d.api.serviceDate)"
            )
        }
        note = all.isEmpty ? Self.nothing : here.isEmpty ? Self.others : nil
        hasMore = pool.count > limit
    }
}

nonisolated extension BoardDeparture {
    /// Where it goes: its headsign, else the direction the engine gives.
    var towards: String { headsign.isEmpty ? api.towards : headsign }
}

nonisolated extension DepartureBoard {
    /// The boarding points to choose from: those the board has departures from, by number and letter.
    static func choices(_ board: [BoardDeparture]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for d in board { if let p = d.platform, seen.insert(QuayText.key(p)).inserted { out.append(p) } }
        return out.map { p in
            // ("7AB" and "7" are one platform with its sectors)
            let k = QuayText.key(p)
            return k.isEmpty ? p : k
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
