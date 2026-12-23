import Foundation

/// Which areas a place is in, and which of them to look for a way in.
nonisolated enum SportAreas {
    /// The areas whose box holds p, or is within `margin` (degrees) of it: the one with the nearest lift or way first (of those
    /// loaded), then those that hold it, then the smallest.
    static func at(_ list: [SportAreaInfo], loaded: [String: SportArea], _ p: SportPoint, margin: Double = 0) -> [SportAreaInfo] {
        list.filter { $0.box.contains(p, margin: margin) }.enumerated().map { i, a in
            (a, loaded[a.id].map { nearest($0, p) } ?? .infinity, a.box.contains(p) ? 0 : 1, a.box.size, i)
        }
        .sorted { ($0.1, $0.2, $0.3, $0.4) < ($1.1, $1.2, $1.3, $1.4) }
        .map(\.0)
    }

    private static func nearest(_ area: SportArea, _ p: SportPoint) -> Double {
        min(area.lifts.reduce(.infinity) { min($0, SportGeo.beside($1.path, p).d) }, area.ways.reduce(.infinity) { min($0, SportGeo.beside($1.path, p).d) })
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
    static func pick(near: [SportArea], lost: [SportAreaInfo], start: SportStart?, you: SportPoint?, margin: Double, route: (SportArea, SportPoint) -> [SportRoute]) -> Pick? {
        guard let fallback = near.first else { return nil }
        let tries = toTry(near, start: start?.point, you: you, margin: margin)
        var best = Pick(area: tries.first ?? fallback, from: start, options: [])
        for (i, a) in tries.enumerated() {
            let from = start ?? you.flatMap { a.box.contains($0, margin: margin) ? .you($0) : nil }
            let options = from.map { route(a, $0.point) } ?? []
            if i == 0 || !options.isEmpty { best = Pick(area: a, from: from, options: options) }
            if !options.isEmpty { return best }
        }
        if let begin = start?.point ?? you, lost.contains(where: { $0.box.contains(begin, margin: margin) }) { return nil }
        return best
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
