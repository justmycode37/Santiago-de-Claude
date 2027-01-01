import CoreGraphics
import CoreLocation
import Foundation

/// What lies over what on the map, lowest first.
nonisolated enum MapBand: Int, CaseIterable, Comparable, Sendable {
    /// Tiles under everything (hiking maps).
    case base
    /// Filled areas: ski areas, walking isochrones.
    case areas
    /// Lines that are not the journey: a friend's way, slopes, trails.
    case lines
    case journey
    case stops
    case places
    case vehicles
    case pins
    case user

    static func < (a: MapBand, b: MapBand) -> Bool {
        a.rawValue < b.rawValue
    }

    /// The z-priority (0…1000) of a marker in this band; `order` (0…1) sorts within it.
    func zPriority(order: Double) -> Float {
        Float(rawValue * 100) + Float(min(max(order, 0), 1) * 99)
    }
}

/// Which of the stops are drawn, fewest first.
nonisolated enum MapStops: Int, Comparable, Sendable {
    case none
    /// From near the platforms and bays with their numbers, without names or signs.
    case edges
    case all

    static func < (a: MapStops, b: MapStops) -> Bool {
        a.rawValue < b.rawValue
    }
}

/// What a tap means where several things lie under the finger: the first of these.
nonisolated enum MapTapRank: Int, Comparable, Sendable {
    case vehicle, pin, place, stop, line, area

    static func < (a: MapTapRank, b: MapTapRank) -> Bool {
        a.rawValue < b.rawValue
    }
}

/// Something under (or near) the finger.
nonisolated struct MapHit<Target> {
    var rank: MapTapRank
    /// Points from the finger to its edge; 0 on it.
    var distance: Double
    var target: Target
    /// How high it lies, and points from the finger to its middle: which of two alike is meant.
    var z = 0.0
    var centre = 0.0
}

/// Which of the things near a tap is meant.
nonisolated enum MapTapPicker {
    /// How far off a thing's edge a tap still means it: half of the 44 pt a finger covers.
    static let reach = 22.0
    /// Two things this much apart in distance are as near as each other: the rank decides.
    static let same = 8.0

    /// What the finger is on goes first, by rank; else the nearest within reach, by rank where two are about as near. An
    /// area is meant only where nothing else is within reach: it is under everything in it. Of two alike the upper one,
    /// then the one whose middle is nearer.
    static func pick<T>(_ hits: [MapHit<T>]) -> MapHit<T>? {
        let within = hits.filter { $0.distance <= reach }, things = within.filter { $0.rank != .area }
        let near = things.isEmpty ? within : things
        let on = near.filter { $0.distance <= 0 }
        if let hit = on.min(by: { ($0.rank, -$0.z, $0.centre) < ($1.rank, -$1.z, $1.centre) }) { return hit }
        guard let least = near.map(\.distance).min() else { return nil }
        return near.filter { $0.distance - least < same }.min { ($0.rank, $0.distance, -$0.z, $0.centre) < (
            $1.rank,
            $1.distance,
            -$1.z,
            $1.centre
        ) }
    }

    /// Points from `p` to the rectangle; 0 inside it.
    static func distance(_ p: CGPoint, to r: CGRect) -> Double {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }

    /// Points from `p` to a line on the screen.
    static func distance(_ p: CGPoint, toLine pts: [CGPoint]) -> Double {
        guard let first = pts.first else { return .infinity }
        if pts.count == 1 { return hypot(p.x - first.x, p.y - first.y) }
        var best = Double.infinity
        for (a, b) in zip(pts, pts.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
            let t = l2 > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2)) : 0
            best = min(best, hypot(a.x + dx * t - p.x, a.y + dy * t - p.y))
        }
        return best
    }
}
