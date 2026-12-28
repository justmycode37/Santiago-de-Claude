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
        let world = MapZoom.tile * pow(2, zoom), x = (c.longitude + 180) / 360 * world,
            y = MapFit.mercatorY(c.latitude) * world, h = heading * .pi / 180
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
            if !s.always, let p = s.onScreen,
               taken.contains(where: { MapTapPicker.distance(p, to: $0) < s.radius }) { continue }
            let isTaken = !s.always && (-1 ... 1).contains { x in (-1 ... 1).contains { y in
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
nonisolated struct MapLabelLayout {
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
        var l = MapLabelLayout(
            from: CGPoint(x: items.reduce(.infinity) { min($0, $1.icon.minX) }, y: items.reduce(.infinity) { min(
                $0,
                $1.icon.minY
            ) }),
            taken: taken,
            padding: padding
        )
        for r in reserved { l.stands(r, -1) }
        for (i, item) in items.enumerated() where !item.isOne { l.stands(item.icon, i) }
        for i in items.indices.sorted(by: { (items[$0].priority, $0) < (items[$1].priority, $1) })
            where !(items[i].isOne && l.isFull)
        { out[i] = l.fit(
            items[i],
            i
        ) }
        return out
    }

    // One after the other, for who has them in their order: what comes after the last that has room need not be looked at.

    private let west: CGFloat, north: CGFloat, taken: [CGRect], padding: CGFloat
    /// What is next to each other is in one square or in neighbours; those at the edge hold all beyond it too.
    private var grid: [[(rect: CGRect, owner: Int)]]
    private var written = 0
    private static let cell: CGFloat = 80, side = 24

    /// - Parameter from: the upper left corner of where the most are
    init(from: CGPoint, taken: [CGRect] = [], padding: CGFloat = 2) {
        (west, north, self.taken, self.padding) = (from.x - Self.cell, from.y - Self.cell, taken, padding)
        grid = [[(rect: CGRect, owner: Int)]](repeating: [], count: Self.side * Self.side)
    }

    /// As many names of the ground are written as there may be.
    var isFull: Bool { written >= Self.most }

    /// An icon that is there whether its name is or not: all of them before the first name.
    mutating func stands(_ icon: CGRect, _ owner: Int) {
        add(icon, owner)
    }

    /// The place the item's name goes to; nil: it has no room. The most important first.
    mutating func fit(_ item: Item, _ owner: Int) -> Int? {
        let places = item.places
        func fits(_ k: Int) -> Bool {
            isFree(places[k], owner) && isClear(places[k], item) && (!item.isOne || isFree(
                item.icon,
                owner
            ))
        }
        let kept = item.stays.flatMap { places.indices.contains($0) && fits($0) ? $0 : nil }
        guard let k = kept ?? places.indices.first(where: fits) ?? (item.always && !places.isEmpty ? 0 : nil)
        else { return nil }
        add(places[k], owner)
        if item.isOne { add(item.icon, owner); written += 1 }
        return k
    }

    private static func square(_ v: CGFloat) -> Int {
        Int(max(0, min(CGFloat(side - 1), (v / cell).rounded(.down))))
    }
    private func columns(_ r: CGRect) -> ClosedRange<Int> {
        Self.square(r.minX - west) ... Self.square(r.maxX - west)
    }
    private func rows(_ r: CGRect) -> ClosedRange<Int> {
        Self.square(r.minY - north) ... Self.square(r.maxY - north)
    }

    private mutating func add(_ r: CGRect, _ i: Int) {
        for y in rows(r) { for x in columns(r) { grid[y * Self.side + x].append((
            r,
            i
        )) } }
    }

    private func isFree(_ r: CGRect, _ i: Int) -> Bool {
        let q = r.insetBy(dx: -padding, dy: -padding)
        for y in rows(q) {
            for x in columns(q) {
                for o in grid[y * Self.side + x] where o.owner != i && o.rect.intersects(q) { return false }
            }
        }
        return true
    }

    private func isClear(_ r: CGRect, _ item: Item) -> Bool {
        guard !taken.isEmpty, !item.isFirst else { return true }
        let q = item.isShown ? r : r.insetBy(dx: -Self.spare.width, dy: -Self.spare.height)
        return !taken.contains { $0.intersects(q) }
    }
}
