import Foundation

/// What the 3D view shows of a station for one way through it: which floors and which part of them, where the walls and
/// doors are, and the way itself, smoothed (station3d-solid.ts). Made anew when the way changes; pure geometry in model
/// metres, without anything drawn.
nonisolated final class StationPlan: @unchecked Sendable {
    // (@unchecked: the caches fill while the scene is built off the main actor; afterwards only the main actor uses it)
    typealias XY = Station3D.XY
    typealias XYL = Station3D.XYL
    typealias Solid = Station3D.Solid

    let model: Station3D.Model
    let solid: Solid
    let levels: [Station3D.Level]
    let route: StationRouter.Route?
    /// Eye height walk-through: true heights, with walls and ceilings.
    let firstPerson: Bool
    /// How much the heights are drawn out.
    let stretch: Double
    let centre: XY

    /// The floors and the part of them round the way.
    struct Focus: Sendable { var levels: Set<Double>; var box: Plane.Box; var around: Plane.Box }
    let focus: Focus?

    static let stretched = 2.2
    static let focusM = 40.0, aroundM = 130.0, slabT = 0.4, trackSlabT = 1.2, roomMax = 3.4, doorM = 1.8, clearM = 0.65

    // caches
    private var grids: [String: SegmentGrid] = [:]
    private var slabBoxes: [Double: [(slab: Solid.Slab, box: Plane.Box)]] = [:]
    private var floorsOn: [Int: (floors: [Solid.Slab], shops: [Solid.Room])] = [:]
    var overLevels: [Double: Station3D.Level?] = [:]
    private let bedLevels: [Int: Double]
    private(set) var trackLevels: Set<Double> = []
    /// First person: the walls with their doorways, on each floor, and an index of them (tag: the room, -1 a wall, -2 a railing).
    var walls: [Double: SegmentGrid] = [:]
    var openWalls: [Double: [[XY]]] = [:]
    /// First person: the shops drawn as closed blocks (indices of rooms).
    private(set) var blocks: [Int] = []
    private(set) var smooth: SmoothWay?

    init(
        model: Station3D.Model,
        solid: Solid,
        route: StationRouter.Route?,
        showAll: Bool = false,
        firstPerson: Bool = false
    ) {
        self.model = model
        self.solid = solid
        self.route = route
        self.firstPerson = firstPerson
        stretch = firstPerson ? 1 : Self.stretched
        levels = solid.levels.sorted { $0.id < $1.id }
        bedLevels = Dictionary(
            solid.levels.map { (
                Int((($0.z - (solid.trackBedDepths[Int($0.id.rounded())] ?? 1.1)) * 100).rounded()),
                $0.id
            ) },
            uniquingKeysWith: { _, b in b }
        )
        centre = XY((model.bbox.x + model.bbox.z) / 2, (model.bbox.y + model.bbox.w) / 2)
        if let route, !route.same, !showAll {
            var lv = Set<Double>()
            for (i, p) in route.points.enumerated() {
                let next = i + 1 < route.points.count ? route.points[i + 1].level : p.level
                let a = levels.floor(of: min(p.level, next)), b = levels.floor(of: max(p.level, next))
                for l in levels where l.id >= a && l.id <= b { lv.insert(l.id) }
            }
            let box = Plane.Box(route.points.map(\.xy))
            focus = Focus(levels: lv, box: box.grown(Self.focusM), around: box.grown(Self.aroundM))
        } else { focus = nil }
        trackLevels = Set(solid.tracks.filter { $0.kind != "tram" }.map(trackLevel))
        if firstPerson {
            blocks = solid.rooms.indices
                .filter {
                    onLevel(solid.rooms[$0].level) && lineIn(solid.rooms[$0].ring) && !leadsThrough(solid.rooms[$0])
                }
            enclose()
        }
        smooth = makeSmooth()
    }

    // MARK: - Heights and floors

    func z(_ level: Double) -> Double {
        model.z(level)
    }
    func level(ofHeight z: Double) -> Double {
        levels.min { abs($0.z - z) < abs($1.z - z) }?.id ?? 0
    }
    func level(_ id: Double) -> Station3D.Level? {
        levels.first { $0.id == id }
    }
    func bedDepth(_ level: Double) -> Double {
        solid.trackBedDepths[Int(level.rounded())] ?? 1.1
    }
    func railLevel(_ z: Double) -> Double {
        bedLevels[Int((z * 100).rounded())] ?? level(ofHeight: z + 1.1)
    }
    func trackLevel(_ t: Solid.Track) -> Double {
        t.kind == "tram" ? level(ofHeight: t.z) : railLevel(t.z)
    }
    func slabThickness(_ level: Double) -> Double {
        firstPerson && trackLevels.contains(level) ? Self.trackSlabT : Self
            .slabT
    }

    // MARK: - What is shown

    func isShown(_ p: XY) -> Bool {
        focus?.box.contains(p) ?? true
    }
    func onLevel(_ level: Double) -> Bool {
        focus.map { $0.levels.contains(levels.floor(of: level)) } ?? true
    }
    func lineIn(_ line: [XY]) -> Bool {
        focus.map { f in f.box.overlaps(Plane.Box(line)) } ?? true
    }
    func keeps(_ level: Double, _ p: XY) -> Bool {
        onLevel(level) && isShown(p)
    }
    func isAround(_ ring: [XY]) -> Bool {
        focus.map { f in ring.contains(where: f.around.contains) } ?? true
    }
    func slabs(at level: Double) -> [Solid.Slab] {
        solid.slabs.filter { $0.level == level && !$0.rings.isEmpty }
    }
    func shownSlabs(at level: Double) -> [Solid.Slab] {
        slabs(at: level).filter { lineIn($0.rings[0]) }
    }
    var shownTracks: [Solid.Track] { solid.tracks.filter { onLevel(trackLevel($0)) && lineIn($0.line) } }

    /// The way leads through this room (a shop with two doors, a hall): it stays open.
    func leadsThrough(_ r: Solid.Room) -> Bool {
        guard let route else { return false }
        let level = Int(r.level.rounded()), ring = Plane.loop(r.ring)
        for (i, p) in route.points.enumerated() where Int(p.level.rounded()) == level {
            if Plane.isInside(p.xy, r.ring) { return true }
            guard i + 1 < route.points.count, Int(route.points[i + 1].level.rounded()) == level else { continue }
            if zip(ring, ring.dropFirst())
                .contains(where: { Plane.crosses(p.xy, route.points[i + 1].xy, $0, $1) }) { return true }
        }
        return false
    }
    func room(at p: XY, _ level: Double) -> Int? {
        blocks.first { solid.rooms[$0].level == level && Plane.isInside(
            p,
            solid.rooms[$0].ring
        ) }
    }

    /// Metres from a place to the way.
    func distanceToWay(_ p: XY) -> Double {
        guard let pts = route?.points, pts.count > 1 else { return .infinity }
        return zip(pts, pts.dropFirst()).reduce(.infinity) { min($0, Plane.distance(p, $1.0.xy, $1.1.xy)) }
    }
    /// The lifts of the way: where they are and the heights it uses.
    var wayLifts: [(xy: XY, zs: [Double])] {
        guard let route else { return [] }
        return route.steps.filter { $0.kind == .elevator }.map { (
            route.points[$0.from].xy,
            [z(route.points[$0.from].level), z(route.points[$0.to].level)]
        ) }
    }

    // MARK: - Indexes

    func grid(_ key: String, _ make: () -> SegmentGrid) -> SegmentGrid {
        if let g = grids[key] { return g }
        let g = make()
        grids[key] = g
        return g
    }
    static func grid(_ lines: [[XY]], tags: [Int]? = nil) -> SegmentGrid {
        let g = SegmentGrid()
        for (i, l) in lines.enumerated() { g.add(line: l, tag: tags?[i] ?? -1) }
        return g
    }
    func tracks(on level: Double)
        -> SegmentGrid
    {
        grid("t\(level)") { Self.grid(solid.tracks.filter { trackLevel($0) == level }.map(\.line)) }
    }
    func edges(on level: Double)
        -> SegmentGrid
    {
        grid("e\(level)") { Self.grid(slabs(at: level).map { Plane.loop($0.rings[0]) }) }
    }

    func isOnFloor(_ level: Double, _ p: XY) -> Bool {
        if slabBoxes[level] == nil { slabBoxes[level] = slabs(at: level).map { ($0, Plane.Box($0.rings[0])) } }
        return slabBoxes[level]!.contains { $0.box.contains(p) && Plane.isInside(p, $0.slab.rings[0]) }
    }

    /// Squares round the lifts at a height, those of the way left out.
    func liftBoxes(z: Double, r: Double) -> [[XY]] {
        let mine = wayLifts.map(\.xy)
        return solid.connectors.compactMap { c in
            guard c.kind == "elevator", let p = c.xy, c.zs.contains(where: { abs($0 - z) < 0.6 }),
                  !mine.contains(where: { Plane.length(
                      $0,
                      p
                  ) < 1.5 }) else { return nil }
            return Plane.loop([p + XY(-r, -r), p + XY(r, -r), p + XY(r, r), p + XY(-r, r)])
        }
    }

    /// What a walker keeps clear of on a floor: its edges, shops, walls, railings, pillars and lifts, but not lines with
    /// floor on both sides.
    func obstacles(on level: Int) -> SegmentGrid {
        grid("o\(level)") {
            let id = Double(level), own = slabs(at: id)
            var lines = shownSlabs(at: id).flatMap { $0.rings.map(Plane.loop) }
            lines += solid.rooms.filter { $0.level == id && !leadsThrough($0) }.map { Plane.loop($0.ring) }
            lines += solid.walls.filter { $0.level == id && ($0.kind == "wall" || $0.kind == "rail") }.map(\.line)
            if let av = solid.inside {
                lines += av.walls.filter { $0.level == id }.map(\.line) + av.pillars.filter { $0.level == id }
                    .map { Plane.loop($0.ring) }
            }
            lines += liftBoxes(z: self.level(id)?.z ?? 0, r: 1)
            func on(_ p: XY) -> Bool {
                own.contains { s in
                    Plane.isInside(p, s.rings[0]) && !s.rings.dropFirst().contains { Plane.isInside(
                        p,
                        $0
                    ) }
                }
            }
            let out = SegmentGrid()
            for l in lines {
                for (a, b) in zip(l, l.dropFirst()) {
                    let len = max(Plane.length(a, b), 1e-9), o = XY(-(b.y - a.y), b.x - a.x) / len * 0.3,
                        m = (a + b) / 2
                    if !(on(m + o) && on(m - o)) { out.add(a, b) }
                }
            }
            return out
        }
    }

    func isWalkable(_ level: Int, _ p: XY) -> Bool {
        if floorsOn[level] == nil {
            let id = Double(level)
            floorsOn[level] = (slabs(at: id), solid.rooms.filter { $0.level == id && !leadsThrough($0) })
        }
        let c = floorsOn[level]!
        return c.floors.contains { s in Plane.isInside(p, s.rings[0]) && !s.rings.dropFirst().contains { Plane.isInside(
            p,
            $0
        ) } } && !c.shops.contains { Plane.isInside(p, $0.ring) }
    }
}
