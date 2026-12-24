import CoreGraphics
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

    static func < (a: MapBand, b: MapBand) -> Bool { a.rawValue < b.rawValue }

    /// The z-priority (0…1000) of a marker in this band; `order` (0…1) sorts within it.
    func zPriority(order: Double) -> Float { Float(rawValue * 100) + Float(min(max(order, 0), 1) * 99) }
}

/// Which of the stops are drawn, fewest first.
nonisolated enum MapStops: Int, Comparable, Sendable {
    case none
    /// From near the platforms and bays with their numbers, without names or signs.
    case edges
    case all

    static func < (a: MapStops, b: MapStops) -> Bool { a.rawValue < b.rawValue }
}

/// What a tap means where several things lie under the finger: the first of these.
nonisolated enum MapTapRank: Int, Comparable, Sendable {
    case vehicle, pin, place, stop, line, area

    static func < (a: MapTapRank, b: MapTapRank) -> Bool { a.rawValue < b.rawValue }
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
        return near.filter { $0.distance - least < same }.min { ($0.rank, $0.distance, -$0.z, $0.centre) < ($1.rank, $1.distance, -$1.z, $1.centre) }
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

/// Which names on the map have room: placed in order of importance, each where it covers no icon and no name before it.
nonisolated enum MapLabelLayout {
    struct Item {
        /// Smaller goes first.
        var priority: Double
        /// The marker's own icon on the screen.
        var icon: CGRect
        /// Where its name can go, the best place first.
        var places: [CGRect]
        /// The name is shown whatever it covers (the open pin's).
        var always = false
        /// It goes before the vehicles: what is chosen, and the traveller's own signs.
        var isFirst = false
        /// Its name is seen already.
        var isShown = false
        /// Its icon is there only with the name: neither takes room without the other.
        var isOne = false
        /// The place it is at and keeps while it is free, so that it does not hop.
        var stays: Int?
    }

    /// Between a name that comes and a vehicle's label: vehicles move, and a name must not come and go at every step.
    static let spare = CGSize(width: 8, height: 4)

    /// Names of the ground (`isOne`) shown at once at most: what a person reads at a glance, and what a city would fill the screen with otherwise.
    static let most = 40

    /// For each item the index of the place its name goes to, nil where it has no room.
    /// - Parameter taken: what the vehicles' labels cover: names give way to it, except the first
    /// - Parameter reserved: room that no name gets
    static func place(_ items: [Item], taken: [CGRect] = [], reserved: [CGRect] = [], padding: CGFloat = 2) -> [Int?] {
        var out = [Int?](repeating: nil, count: items.count)
        // (what is next to each other is in one square or in neighbours; those at the edge hold all beyond it too)
        let cell: CGFloat = 80, side = 24, west = items.reduce(CGFloat.infinity) { min($0, $1.icon.minX) } - cell, north = items.reduce(CGFloat.infinity) { min($0, $1.icon.minY) } - cell
        var grid = [[(rect: CGRect, owner: Int)]](repeating: [], count: side * side)
        func square(_ v: CGFloat) -> Int { Int(max(0, min(CGFloat(side - 1), (v / cell).rounded(.down)))) }
        func columns(_ r: CGRect) -> ClosedRange<Int> { square(r.minX - west)...square(r.maxX - west) }
        func rows(_ r: CGRect) -> ClosedRange<Int> { square(r.minY - north)...square(r.maxY - north) }
        func add(_ r: CGRect, _ i: Int) { for y in rows(r) { for x in columns(r) { grid[y * side + x].append((r, i)) } } }
        func free(_ r: CGRect, _ i: Int) -> Bool {
            let q = r.insetBy(dx: -padding, dy: -padding)
            for y in rows(q) { for x in columns(q) { for o in grid[y * side + x] where o.owner != i && o.rect.intersects(q) { return false } } }
            return true
        }
        func clear(_ r: CGRect, _ item: Item) -> Bool {
            guard !taken.isEmpty, !item.isFirst else { return true }
            let q = item.isShown ? r : r.insetBy(dx: -spare.width, dy: -spare.height)
            return !taken.contains { $0.intersects(q) }
        }
        var written = 0
        for r in reserved { add(r, -1) }
        for (i, item) in items.enumerated() where !item.isOne { add(item.icon, i) }
        for i in items.indices.sorted(by: { (items[$0].priority, $0) < (items[$1].priority, $1) }) {
            if items[i].isOne, written == most { continue }
            let places = items[i].places
            func fits(_ k: Int) -> Bool { free(places[k], i) && clear(places[k], items[i]) && (!items[i].isOne || free(items[i].icon, i)) }
            let kept = items[i].stays.flatMap { places.indices.contains($0) && fits($0) ? $0 : nil }
            guard let k = kept ?? places.indices.first(where: fits) ?? (items[i].always && !places.isEmpty ? 0 : nil) else { continue }
            out[i] = k
            add(places[k], i)
            if items[i].isOne { add(items[i].icon, i); written += 1 }
        }
        return out
    }
}
