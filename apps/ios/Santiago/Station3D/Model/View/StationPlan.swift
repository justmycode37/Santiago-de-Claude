import Foundation
import simd

/// What the 3D view shows of a station for one way through it. Made anew when the way changes; without anything drawn.
nonisolated struct StationPlan: Sendable {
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
    private(set) var world = StationWorld()

    /// `wayLift`: how far the way floats above its floor in the scene.
    static let stretched = 2.2, slabT = 0.4, wayLift: Float = 0.55

    /// Only its floors.
    init(model: Station3D.Model, solid: Solid, route: StationRouter.Route? = nil, firstPerson: Bool = false) {
        self.model = model
        self.solid = solid
        self.route = route
        self.firstPerson = firstPerson
        stretch = firstPerson ? 1 : Self.stretched
        levels = solid.levels.sorted { $0.id < $1.id }
        centre = XY((model.bbox.x + model.bbox.z) / 2, (model.bbox.y + model.bbox.w) / 2)
    }

    private struct Request: Encodable {
        let station: UInt64, route: StationViewer.Route
        let focused: Bool, buildings: Bool, pov: Bool, centre: XY, stretch: Double, colors: [String: UInt32]
    }

    /// The whole station for a way, and its parts to draw by their names.
    static func build(
        _ model: Station3D.Model,
        _ solid: Solid,
        route: StationRouter.Route?,
        showAll: Bool = false,
        buildings: Bool = false,
        firstPerson: Bool = false,
        look: StationLook
    ) throws -> (plan: StationPlan, meshes: [String: MeshData]) {
        var plan = StationPlan(model: model, solid: solid, route: route, firstPerson: firstPerson)
        let request = Request(
            station: try model.drawn(with: solid), route: plan.way,
            focused: !showAll && route.map { !$0.same } ?? false, buildings: buildings && !firstPerson,
            pov: firstPerson,
            centre: plan.centre, stretch: plan.stretch, colors: look.station
        )
        let (world, bytes) = try StationViewer.request("world", request, as: StationWorld.self)
        plan.world = world
        return (plan, StationViewer.meshes(world.groups, bytes))
    }

    /// The way as the viewer takes it.
    var way: StationViewer.Route { .init(route, height: z) }

    // MARK: - Heights and floors

    func z(_ level: Double) -> Double {
        model.z(level)
    }
    func level(ofHeight z: Double) -> Double {
        solid.level(ofHeight: z)
    }
    func level(_ id: Double) -> Station3D.Level? {
        levels.first { $0.id == id }
    }
    /// The floor at a height in the scene.
    func level(atSceneY y: Float) -> Double {
        level(ofHeight: Double(y) / stretch)
    }

    // MARK: - The scene

    /// A place in the scene: metres from the station's middle, x east, y up, z south.
    func scene(_ p: XY, _ z: Double, lift: Float = 0) -> SIMD3<Float> {
        SIMD3(Float(p.x - centre.x), Float(z * stretch) + lift, Float(-(p.y - centre.y)))
    }
    func scene(_ p: XYL, lift: Float = 0) -> SIMD3<Float> {
        scene(p.xy, z(p.level), lift: lift)
    }
    /// And back.
    func place(_ v: SIMD3<Float>) -> XY {
        XY(Double(v.x) + centre.x, Double(-v.z) + centre.y)
    }

    /// Which places on a floor a wall hides, at eye height. A closed room's own walls don't hide what is in it.
    func hidden(from eye: XY, level: Double, _ places: [(at: XY, room: Int?)]) -> [Bool] {
        struct Sight: Encodable { let from: XY, to: [[Double]], walls: [[Double]] }
        guard !places.isEmpty, let walls = world.walls.first(where: { $0.level == level })?.lines else {
            return places.map { _ in false }
        }
        let to = places.map { [$0.at.x, $0.at.y, Double($0.room ?? -1)] }
        return StationViewer.ask("sight", Sight(from: eye, to: to, walls: walls)) ?? places.map { _ in false }
    }

    // MARK: - The way

    /// The way as drawn, or only a step of it to lie over the rest.
    func wayMeshes(step: Int? = nil, doors: [StationViewer.Door] = [], look: StationLook) -> [String: MeshData] {
        struct Line: Encodable {
            let route: StationViewer.Route, way: StationWorld.Way?, doors: [StationViewer.Door], step: Int?
            let only: Bool, centre: XY, pov: Bool, stretch: Double, colors: [String: UInt32]
        }
        let line = Line(route: way, way: world.way, doors: doors, step: step, only: step != nil, centre: centre,
                        pov: firstPerson, stretch: stretch, colors: look.way)
        return StationViewer.meshes("route", line)
    }
}
