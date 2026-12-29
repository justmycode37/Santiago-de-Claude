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
        guard let begin = start ?? you else { return near }
        let holding = near.filter { $0.box.contains(begin, margin: margin) }
        return start != nil ? holding : holding + near.filter { a in !holding.contains { $0 === a } }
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
        guard let fallback = near.first else { return nil }
        let tries = toTry(near, start: start?.point, you: you, margin: margin)
        var best = Pick(area: tries.first ?? fallback, from: start, options: [])
        for (i, a) in tries.enumerated() {
            let from = start ?? you.flatMap { a.box.contains($0, margin: margin) ? .you($0) : nil }
            let options = from.map { route(a, $0.point) } ?? []
            if i == 0 || !options.isEmpty { best = Pick(area: a, from: from, options: options) }
            if !options.isEmpty { return best }
        }
        if let begin = start?.point ?? you,
           lost.contains(where: { $0.box.contains(begin, margin: margin) }) { return nil }
        return best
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
        let near = list.filter { $0.box.contains(p, margin: margin) }.enumerated().map { i, a in (
            info: a,
            sight: loaded[a.id]?.sight(p, sport),
            i: i
        ) }
        func rank(_ a: (info: SportAreaInfo, sight: SportSight?, i: Int)) -> (Double, Int, Double, Int) {
            (a.sight?.nearest ?? .infinity, a.info.box.contains(p) ? 0 : 1, a.info.box.size, a.i)
        }
        areas = near.sorted { rank($0) < rank($1) }.map { ($0.info, $0.sight) }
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
