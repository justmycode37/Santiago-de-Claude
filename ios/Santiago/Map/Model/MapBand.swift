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

/// Which signs of places have room of their own, whichever layer they are of: of two that would lie on each other only one is there, and the other comes when
/// the map is zoomed in.
nonisolated enum MapSignRoom {
    struct Sign {
        /// Tells two apart that count the same.
        var id: String
        /// Its middle: points of the whole world at this zoom, as they lie on the screen (`at`). So a pan changes nothing.
        var at: SIMD2<Double>
        var radius: Double
        /// Smaller goes first.
        var priority: Double
        /// One that is seen now goes before one that is not: none comes and goes while others come into view.
        var isShown = false
        /// It is there whatever it covers (the open one).
        var always = false
        /// Its middle on the screen, for what stays in its place there.
        var onScreen: CGPoint?
    }

    /// Two signs may touch, and this share of their size more.
    static let touch = 0.08

    /// Where a place is, for signs that are to be compared at the same zoom, heading and pitch.
    static func at(_ c: CLLocationCoordinate2D, zoom: Double, heading: Double, pitch: Double) -> SIMD2<Double> {
        let world = MapZoom.tile * pow(2, zoom), x = (c.longitude + 180) / 360 * world, y = MapFit.mercatorY(c.latitude) * world, h = heading * .pi / 180
        // (what lies behind each other is nearer together on a tilted map)
        return SIMD2(x * cos(h) + y * sin(h), (y * cos(h) - x * sin(h)) * cos(pitch * .pi / 180))
    }

    /// Whether each of them is there.
    /// - Parameter taken: room on the screen that no sign gets. One that would lie there takes none from the others either.
    static func shown(_ signs: [Sign], taken: [CGRect] = []) -> [Bool] {
        var out = [Bool](repeating: false, count: signs.count)
        // (whatever may touch a sign is in its own cell or one next to it)
        let cell = max(signs.reduce(0) { max($0, $1.radius) } * 2, 1)
        var there: [SIMD2<Int>: [Int]] = [:]
        func goesFirst(_ a: Int, _ b: Int) -> Bool {
            let (a, b) = (signs[a], signs[b])
            if a.always != b.always { return a.always }
            if a.isShown != b.isShown { return a.isShown }
            return (a.priority, a.id) < (b.priority, b.id)
        }
        for i in signs.indices.sorted(by: goesFirst) {
            let s = signs[i], c = SIMD2(Int((s.at.x / cell).rounded(.down)), Int((s.at.y / cell).rounded(.down)))
            if !s.always, let p = s.onScreen, taken.contains(where: { MapTapPicker.distance(p, to: $0) < s.radius }) { continue }
            let isTaken = !s.always && (-1...1).contains { x in (-1...1).contains { y in
                there[c &+ SIMD2(x, y)]?.contains { k in
                    let d = signs[k].at - s.at, least = (signs[k].radius + s.radius) * (1 - touch)
                    return d.x * d.x + d.y * d.y < least * least
                } ?? false
            } }
            if isTaken { continue }
            out[i] = true
            there[c, default: []].append(i)
        }
        return out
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
    }

    /// For each item the index of the place its name goes to, nil where it has no room.
    /// - Parameter taken: room that no name gets
    static func place(_ items: [Item], taken: [CGRect] = [], padding: CGFloat = 2) -> [Int?] {
        var out = [Int?](repeating: nil, count: items.count)
        var grid: [Int64: [(rect: CGRect, owner: Int)]] = [:]
        let cell: CGFloat = 80
        func cells(_ r: CGRect) -> [Int64] {
            let x0 = Int((r.minX / cell).rounded(.down)), x1 = Int((r.maxX / cell).rounded(.down))
            let y0 = Int((r.minY / cell).rounded(.down)), y1 = Int((r.maxY / cell).rounded(.down))
            guard x1 - x0 < 12, y1 - y0 < 12 else { return [] }
            return (x0...x1).flatMap { x in (y0...y1).map { y in Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) } }
        }
        func add(_ r: CGRect, _ i: Int) { for c in cells(r) { grid[c, default: []].append((r, i)) } }
        func free(_ r: CGRect, _ i: Int) -> Bool {
            let q = r.insetBy(dx: -padding, dy: -padding)
            return !cells(q).contains { c in grid[c]?.contains { $0.owner != i && $0.rect.intersects(q) } ?? false }
        }
        for r in taken { add(r, -1) }
        for (i, item) in items.enumerated() { add(item.icon, i) }
        for i in items.indices.sorted(by: { (items[$0].priority, $0) < (items[$1].priority, $1) }) {
            let places = items[i].places
            guard let k = places.indices.first(where: { free(places[$0], i) }) ?? (items[i].always && !places.isEmpty ? 0 : nil) else { continue }
            out[i] = k
            add(places[k], i)
        }
        return out
    }
}
