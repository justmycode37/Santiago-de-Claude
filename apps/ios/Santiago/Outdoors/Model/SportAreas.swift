import Foundation

/// Which areas a place is in, and which of them to look for a way in.
nonisolated enum SportAreas {
    /// The areas whose box holds p, or is within `margin` (degrees) of it: the one with the nearest lift or way first (of those
    /// loaded), then those that hold it, then the smallest.
    static func at(_ list: [SportAreaInfo], loaded: [String: SportArea], _ p: SportPoint,
                   margin: Double = 0) -> [SportAreaInfo]
    {
        // (how near an area is, is the same for both sports)
        SportAround(list, loaded: loaded, p, margin: margin, .ski).at(margin: margin)
    }

    /// The areas to try a way in, those that hold its start (within `margin` degrees) first. With a start of your own, only those.
    static func toTry(_ near: [SportArea], start: SportPoint?, you: SportPoint?, margin: Double) -> [SportArea] {
        let order = attempts(near, [], start, you, margin).order
        return order.map { near[$0] }
    }

    private struct Attempts: Decodable {
        let order: [Int]
        let attempts: Int
        let fallback: Int?
        let from: Bool
    }

    private static func attempts(_ near: [SportArea], _ lost: [SportAreaInfo], _ start: SportPoint?,
                                 _ you: SportPoint?, _ margin: Double) -> Attempts
    {
        struct Areas: Encodable {
            let near, lost: [[Double]]
            let start, you: [Double]?
            let margin: Double
        }
        let request = Areas(near: near.map(\.box.trailBounds), lost: lost.map(\.box.trailBounds),
                            start: start?.trailPoint, you: you?.trailPoint, margin: margin)
        return Rules.ask(.trails, ["areas": request])!
    }

    struct Pick: Sendable {
        var area: SportArea
        /// Where it starts: the start asked for, or your position; nil: neither is in the area.
        var from: SportStart?
        var options: [SportRoute]
    }

    /// The first area with a way from the start, else the first tried without one; nil when none is loaded, or one that holds the
    /// start could not be.
    static func pick(
        near: [SportArea],
        lost: [SportAreaInfo],
        start: SportStart?,
        you: SportPoint?,
        margin: Double,
        route: (SportArea, SportPoint) -> [SportRoute]
    ) -> Pick? {
        let plan = attempts(near, lost, start?.point, you, margin)
        let from = start ?? (plan.from ? you.map(SportStart.you) : nil)
        if let from {
            for index in plan.order.prefix(plan.attempts) {
                let options = route(near[index], from.point)
                if !options.isEmpty { return Pick(area: near[index], from: from, options: options) }
            }
        }
        return plan.fallback.map { Pick(area: near[$0], from: from, options: []) }
    }
}

/// What of an area is near a place: all that a fix is asked about, from one pass over its lines.
nonisolated struct SportSight: Sendable {
    /// Metres to the nearest lift, run or trail.
    var nearest = Double.infinity
    /// The run or trail your speed is measured on there, if one is within `snapM`.
    var way: (index: Int, at: SportGeo.Beside)?
    /// Metres to the nearest lift you may be on instead.
    var lift = Double.infinity
}

nonisolated extension SportArea {
    func sight(_ p: SportPoint, _ sport: Sport) -> SportSight {
        var s = SportSight()
        for (i, w) in ways.enumerated() {
            let at = SportGeo.beside(w.path, p)
            s.nearest = min(s.nearest, at.d)
            // Runs of a known difficulty, skied one way; any trail.
            if sport == .mtb || (w.grade != nil && !w.twoWay), at.d < s.way?.at.d ?? sport.snapM { s.way = (i, at) }
        }
        for l in lifts {
            let d = SportGeo.beside(l.path, p).d
            s.nearest = min(s.nearest, d)
            // (on skis only a cabin goes down)
            if sport == .mtb || l.ridesDown { s.lift = min(s.lift, d) }
        }
        return s
    }
}

/// The areas around a place, looked at once for all who ask.
nonisolated struct SportAround: Sendable {
    let point: SportPoint
    /// In the order of `SportAreas.at`.
    private let areas: [(info: SportAreaInfo, sight: SportSight?)]

    /// - Parameter margin: degrees round an area's box: nobody may ask for a wider one later.
    init(_ list: [SportAreaInfo], loaded: [String: SportArea], _ p: SportPoint, margin: Double, _ sport: Sport) {
        point = p
        struct Area: Encodable { let bounds: [Double]; let distance: Double? }
        struct Rank: Encodable { let point: [Double]; let areas: [Area] }
        let near = list.filter { $0.box.contains(p, margin: margin) }.map { a in
            (info: a, sight: loaded[a.id]?.sight(p, sport))
        }
        let request = Rank(point: p.trailPoint, areas: near.map { a in
            Area(bounds: a.info.box.trailBounds, distance: a.sight.flatMap { $0.nearest.isFinite ? $0.nearest : nil })
        })
        let order: [Int] = Rules.ask(.trails, ["rank": request])!
        areas = order.map { near[$0] }
    }

    func at(margin: Double) -> [SportAreaInfo] {
        areas.filter { $0.info.box.contains(point, margin: margin) }
            .map(\.info)
    }
    func sight(of area: String) -> SportSight? {
        areas.first { $0.info.id == area }?.sight
    }
    /// Whether a run, trail or lift is within so many metres.
    func isNear(within m: Double) -> Bool {
        areas.contains { a in a.sight.map { $0.nearest <= m } == true && a.info.box.contains(
            point,
            margin: m / SportGeo.mPerDeg
        ) }
    }
}

/// Where a way starts: a named place, or your position.
nonisolated enum SportStart: Hashable, Sendable {
    case you(SportPoint)
    case place(String, SportPoint)

    var point: SportPoint {
        switch self { case .you(let p), .place(_, let p): return p }
    }
    /// "your position", or the place's name.
    var title: String {
        switch self {
        case .you: return String(localized: "your position")
        case .place(let name, _): return name
        }
    }
}
