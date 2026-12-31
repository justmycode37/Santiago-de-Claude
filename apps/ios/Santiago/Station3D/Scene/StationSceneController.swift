import QuartzCore
import SceneKit
import simd

/// The 3D scene of a station: what is in it, which step or floor is shown, the camera, the play-through and the walk at
/// eye height (station3d-solid.ts). It holds no view: `StationSceneView` shows it and passes on the fingers.
final class StationSceneController {
    typealias V3 = SIMD3<Float>
    typealias XY = Station3D.XY
    typealias Route = StationRouter.Route

    struct Lift: Hashable { var arrow: String; var now: String; var to: String }
    struct State: Equatable {
        /// Nil: the whole way.
        var step: Int?
        var floor: Double?
        var playing = false
        var firstPerson = false
        /// The lift you are in, at eye height.
        var lift: Lift?
    }
    enum Mode: Equatable { case whole, step, floor(Double) }
    /// What the station is built for.
    struct Wish: Sendable {
        var route: Route?
        /// Counts the ways asked for: another number is another way.
        var way = 0
        var firstPerson = false
        /// The whole station, not only what lies round the way.
        var showsAll = false
        /// What stands round it, as clear blocks.
        var buildings = false
    }
    /// What to look at once a build is ready; nil: the same place as before it.
    enum Goal { case whole, floor(Double), you(distance: Float?) }

    let scene = SCNScene()
    let cameraNode = SCNNode()
    let device: any MTLDevice
    let model: Station3D.Model
    let solid: Station3D.Solid
    /// Reduce Motion: the play-through goes from step to step, and nothing shimmers.
    var still = false
    var onChange: ((State) -> Void)?
    /// Another way is shown.
    var onRoute: ((Route?) -> Void)?
    var onUser: ((StationFollower.State, _ following: Bool) -> Void)?
    /// Something is to be drawn.
    var wake: (() -> Void)?

    // what is shown
    /// Nothing but the floors until the first build is in its place.
    var plan: StationPlan
    var route: Route? { plan.route }
    var look: StationLook
    var step: Int?
    var mode = Mode.whole
    var firstPerson: Bool { plan.firstPerson }
    /// What was asked for, shown or still being built.
    var wish = Wish()
    var goal: Goal?
    /// To be framed anew, or played, once it is built.
    var reframes = false, plays = false
    /// Why the station as asked for last could not be laid out.
    private(set) var failure: (any Error)?
    var onFailure: (() -> Void)?
    private var shownWay = 0
    var platform: String?
    var labelScale: CGFloat = 1, pixelScale: CGFloat = 3
    private var generation = 0

    // nodes
    let world = SCNNode(), way = SCNNode(), active = SCNNode(), traffic = SCNNode(), signs = SCNNode()
    var bodies: [SCNMaterial] = [], holograms: [SCNMaterial] = [], zones: [SCNMaterial] = []
    var cutaway = StationCutaway(), cutY = StationCutaway.never * 10
    var skins: [VehicleMesh.Skin: CGImage] = [:]
    var trains: [StationVehicle] = [], ambient: [StationVehicle] = [], given = Set<StationTrain.Role>()
    let you = SCNNode(), accuracyDisc = SCNNode(), youArrow = SCNNode(), walker = SCNNode()
    lazy var car = StationLiftCar(look: look)

    // the camera
    var camera = StationCamera(eye: V3(0, 200, 200), target: .zero)
    var viewport = StationCamera.Viewport() { didSet { if viewport != oldValue { fitted(from: oldValue) } } }
    /// The traveller moved the camera away from what was shown.
    var moved = false
    private var shownAt = 0.0
    var touchedAt = -Double.infinity
    var flight: (from: StationCamera, to: StationCamera, start: Double, length: Double)?
    var glide: (velocity: SIMD2<Float>, at: SIMD2<Float>, last: Double)?
    var fieldOfView = StationCamera.fieldOfView

    // the walk
    var play: StationPlay?
    var playing = false, playT = 0.0, playLast = 0.0, cueNext = false
    var stepper: Task<Void, Never>?
    var heading = V3(1, 0, 0)
    var along: Double?
    var lift: Lift?

    // you
    var follower = StationFollower(), lastFix: StationFollower.Fix?, following = false, youAt: V3?

    // labels
    var fixedLabels: [StationLabel] = [], labels: [StationLabel] = [], labelsStale = true, labelsMoved = true
    /// The labels for Rust, and the same encoded: they stay while the camera moves.
    var labelItems: [StationLabels.Item] = [], labelRows: Data?
    var pictures: [StationLabel: LabelPicture] = [:], labelNodes: [StationLabel: LabelNode] = [:]
    var lastTick = 0.0, quiet = false

    static let eyeHeight: Float = 1.65, fogFar: Float = 110

    init(model: Station3D.Model, solid: Station3D.Solid, look: StationLook) {
        self.model = model; self.solid = solid; self.look = look
        // (only its floors: the station itself is laid out once, by the first `rebuild`, off the main actor)
        plan = StationPlan(
            model: model,
            solid: .init(key: solid.key, name: solid.name, levels: solid.levels)
        )
        device = MTLCreateSystemDefaultDevice()!
        let c = SCNCamera()
        c.wantsHDR = false
        cameraNode.camera = c
        for n in [cameraNode, world, way, active, traffic, signs, you, walker] { scene.rootNode.addChildNode(n) }
        for n in [you, walker, car.node] { n.isHidden = true }
        scene.rootNode.addChildNode(car.node)
        makePucks()
    }

    var now: Double { CACurrentMediaTime() }
    var state: State {
        State(
            step: step,
            floor: { if step == nil, case .floor(let id) = mode { id } else { nil } }(),
            playing: isPlaying,
            firstPerson: firstPerson,
            lift: lift
        )
    }
    func changed() {
        if !quiet { onChange?(state) }
    }
    func show(dirty: Bool = true) {
        if dirty { labelsStale = true }
        wake?()
        changed()
    }

    // MARK: - Building

    /// (its nodes belong to no scene yet: whoever built them hands them over)
    struct Built: @unchecked Sendable { var plan: StationPlan; var nodes: [SCNNode]; var bodies: [SCNMaterial] }
    @concurrent
    static func build(_ model: Station3D.Model, _ solid: Station3D.Solid, _ w: Wish,
                      _ look: StationLook) async throws -> Built
    {
        let (plan, meshes) = try StationPlan.build(
            model,
            solid,
            route: w.route,
            showAll: w.showsAll,
            buildings: w.buildings,
            firstPerson: w.firstPerson,
            look: look
        )
        let (nodes, bodies) = nodes(of: meshes, look: look, eye: w.firstPerson)
        return Built(plan: plan, nodes: nodes, bodies: bodies)
    }
    /// (the tests have one that takes its time)
    var builder: @concurrent @Sendable (Station3D.Model, Station3D.Solid, Wish, StationLook) async throws
        -> Built = StationSceneController.build

    /// Builds the station as asked for (`wish`) off the main actor; until it is ready all goes on as it was. False when something
    /// newer was asked for meanwhile: that build has this wish in it too, and shows it.
    @discardableResult
    func rebuild() async -> Bool {
        generation += 1
        let g = generation, w = wish, b: Built
        do { b = try await builder(model, solid, w, look) } catch {
            guard g == generation, !Task.isCancelled else { return false }
            StationViewer.log
                .error("\(self.model.key, privacy: .public): \(String(describing: error), privacy: .public)")
            failure = error
            onFailure?()
            return false
        }
        guard g == generation, !Task.isCancelled else { return false }
        failure = nil
        let was = spot, newWay = w.way != shownWay, newEye = w.firstPerson != firstPerson
        plan = b.plan
        shownWay = w.way
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        install(b)
        ambient = StationVehicle.ambient(plan, given: given, shown: trains)
        drawTraffic()
        drawWay()
        fixedLabels = StationLabels.fixed(plan, platform: platform)
        labelsStale = true
        if newWay { onRoute?(plan.route) }
        settle(was, newWay: newWay, newEye: newEye)
        SCNTransaction.commit()
        return true
    }

    private func install(_ b: Built) {
        for n in world.childNodes { n.removeFromParentNode() }
        for n in b.nodes { world.addChildNode(n) }
        bodies = b.bodies
        scene.background.contents = StationPictures.colour(look.sky)
        applyCut()
    }

    /// The station's meshes with their materials and pictures: at eye height too much for the main actor between two frames.
    nonisolated private static func nodes(of meshes: [String: MeshData], look: StationLook,
                                          eye: Bool) -> ([SCNNode], [SCNMaterial])
    {
        var nodes: [SCNNode] = [], bodies: [SCNMaterial] = []
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        defer { SCNTransaction.commit() }
        func add(
            _ d: MeshData,
            _ kind: @autoclosure () -> StationMaterials.Kind,
            order: Int = 0,
            cutaway: Bool = true,
            lines: Bool = false,
            oneSided: Bool = false
        ) {
            guard !d.isEmpty else { return }
            let kind = kind(), m = StationMaterials.make(kind, look: look, eyeHeight: eye, cutaway: cutaway)
            // (from inside a lift its glass is not seen, nor from the street the ceiling of the floor below)
            if eye, case .glass = kind { m.isDoubleSided = false }
            if oneSided { m.isDoubleSided = false }
            guard let g = StationMaterials.geometry(d, m, lines: lines) else { return }
            let n = SCNNode(geometry: g)
            n.renderingOrder = order
            nodes.append(n)
            bodies.append(m)
        }
        for (name, mesh) in meshes.sorted(by: { $0.key < $1.key }) {
            switch name {
            case "floors": add(mesh, .pattern(StationPictures.floorTiles(), glow: nil, strength: 0))
            case "walls": add(mesh, .pattern(StationPictures.wallPanel(), glow: nil, strength: 0))
            case "beds": add(mesh, .pattern(StationPictures.ballast(), glow: nil, strength: 0))
            case "ceilings":
                add(mesh, .pattern(StationPictures.ceilingPanel(glowing: false),
                                   glow: StationPictures.ceilingPanel(glowing: true), strength: 1.1), oneSided: true)
            case _ where name.hasPrefix("front:"):
                let kind = String(name.dropFirst("front:".count))
                add(mesh, .pattern(StationPictures.front(kind, glowing: false),
                                   glow: StationPictures.front(kind, glowing: true), strength: 0.9))
            case "lines": add(mesh, .line, order: 1, lines: true)
            // (the lifts of the way and their landings stay where the rest is cut away)
            case "wayMarks": add(mesh, .unlit, order: 1, cutaway: false)
            case "shell": add(mesh, .glass, order: 3)
            case "glass": add(mesh, .glass, order: 4)
            case "wayGlass": add(mesh, .glass, order: 5, cutaway: false)
            case "wayLines": add(mesh, .line, order: 5, cutaway: false, lines: true)
            default: add(mesh, .body)
            }
        }
        return (nodes, bodies)
    }

    func setLook(_ l: StationLook) async {
        guard l != look else { return }
        look = l
        pictures = [:]
        for n in labelNodes.values { n.node.removeFromParentNode() }
        labelNodes = [:]
        car.node.removeFromParentNode()
        car = StationLiftCar(look: l)
        car.node.isHidden = true
        scene.rootNode.addChildNode(car.node)
        for n in [accuracyDisc, youArrow, you, walker] { for c in n.childNodes { c.removeFromParentNode() } }
        makePucks()
        await rebuild()
    }

    func drawWay() {
        let meshes = plan.wayMeshes(doors: trains.compactMap { $0.doorway(plan) }, look: look)
        fill(way, meshes, glow: 0.35, seenThrough: !firstPerson)
        labelsStale = true
    }
    /// The step shown lies brighter over the way; at eye height one walks on it.
    func drawActive() {
        fill(active, firstPerson ? [:] : step.map { plan.wayMeshes(step: $0, look: look) } ?? [:], glow: 0.5)
    }
    private func fill(_ node: SCNNode, _ meshes: [String: MeshData], glow: Float, seenThrough: Bool = false) {
        for n in node.childNodes { n.removeFromParentNode() }
        let eye = firstPerson
        func add(_ name: String, _ kind: StationMaterials.Kind, order: Int,
                 _ change: (SCNMaterial) -> Void = { _ in })
        {
            guard let mesh = meshes[name] else { return }
            let mat = StationMaterials.make(kind, look: look, eyeHeight: eye, cutaway: false)
            change(mat)
            guard let g = StationMaterials.geometry(mesh, mat) else { return }
            let n = SCNNode(geometry: g)
            n.renderingOrder = order
            node.addChildNode(n)
        }
        // (seen from inside only, so that it rims the line)
        add("case", .unlit, order: 0) { $0.isDoubleSided = false; $0.cullMode = .front }
        for name in ["core", "joints"] {
            if eye { add(name, .unlit, order: 2) } else {
                add(name, .plain, order: 0) { $0.setValue(NSNumber(value: glow), forKey: "glow") }
            }
        }
        add("line", .unlit, order: 2)
        add("marks", .unlit, order: 2)
        if seenThrough {
            add("core", .flat, order: 10) {
                $0.isDoubleSided = false
                $0.readsFromDepthBuffer = false
                $0.setValue(NSNumber(value: 0.4 as Float), forKey: "alphaScale")
            }
        }
    }

    // MARK: - The cutaway

    var stretch: Float { Float(plan.stretch) }
    func scenePoints(_ r: ArraySlice<Station3D.XYL>) -> [V3] {
        r.map { plan.scene($0, lift: StationPlan.wayLift) }
    }
    func cut(along pts: [V3], radius: Float = StationCutaway.radius) {
        cutaway = StationCutaway(
            along: pts,
            ceilings: plan.levels.map { Float($0.z) * stretch - Float(StationPlan.slabT) },
            way: StationPlan.wayLift,
            radius: radius
        )
        cutY = StationCutaway.never * 10
        applyCut()
    }
    func noCut(above y: Float = StationCutaway.never * 10) {
        cutaway = StationCutaway(); cutY = y; applyCut()
    }
    func cut(step i: Int) {
        guard let r = route, r.steps.indices.contains(i), !firstPerson else { return noCut() }
        let s = r.steps[i]
        cut(
            along: scenePoints(r.points[max(0, s.from - 3) ..< min(r.points.count, s.to + 4)]),
            radius: playing ? StationCutaway.playRadius : StationCutaway.radius
        )
    }
    private func applyCut() {
        guard !firstPerson else { return }
        let m = cutaway.map(), t = StationMaterials.texture(m, device: device)
        let frame = StationMaterials.vector(SIMD4(
            m.origin.x,
            m.origin.y,
            1 / (m.metres * Float(m.width)),
            1 / (m.metres * Float(m.height))
        ))
        for b in bodies {
            if let t { b.setValue(SCNMaterialProperty(contents: t), forKey: "cutMap") }
            b.setValue(frame, forKey: "cutFrame")
            b.setValue(NSNumber(value: cutY), forKey: "cutY")
        }
        for h in holograms { h.setValue(NSNumber(value: cutY), forKey: "cutY") }
        labelsMoved = true
    }

    // MARK: - What to look at

    func fly(to c: StationCamera, seconds: Double = 0.65) {
        glide = nil
        moved = false
        if still || lastTick == 0 { camera = c; flight = nil } else { flight = (camera, c, now, seconds) }
        labelsMoved = true
        wake?()
    }
    /// The screen turned, or the card came up while the view opened: what is shown is framed anew, at once.
    private func fitted(from old: StationCamera.Viewport) {
        labelsMoved = true
        wake?()
        if old.width <= 1 { shownAt = now }
        guard old.width != viewport.width || (now - shownAt < 1.5 && touchedAt < shownAt), !isPlaying, !firstPerson,
              !following else { return }
        reframe()
        if let f = flight { camera = f.to; flight = nil }
    }
    /// Where the camera is going.
    var pendingCamera: StationCamera? { flight?.to }
    private var trainPoints: [V3] {
        trains.flatMap { t in
            let on = t.layout.cars.filter { t.targets.contains($0.idx) },
                end = t.role == .board ? route?.points.last : route?.points.first
            // (which coach is not known: the part of it next to the way, not all of a train of 400 m)
            let near = end.map { e in t.layout.cars.filter { Plane.distance(e.xy, $0.a, $0.b) < 60 } }
            return (on.isEmpty ? near ?? t.layout.cars : on).flatMap { c in [
                plan.scene(c.a, plan.z(t.layout.level), lift: 4.6),
                plan.scene(c.b, plan.z(t.layout.level))
            ] }
        }
    }

    func whole() {
        (step, mode) = (nil, .whole)
        drawActive()
        if let r = route, r.points.count > 1 {
            let pts = scenePoints(r.points[...])
            cut(along: pts)
            fly(to: .frame(trainPoints + pts, elev: 34, around: across(pts), most: 60, pad: 1.1, in: viewport))
        } else { noCut(); overview() }
        show()
    }
    private func overview() {
        var pts = solid.slabs.flatMap { s in (s.rings.first ?? []).map { plan.scene($0, s.z) } }
        if pts
            .isEmpty
        { pts = solid.tracks.flatMap { t in
            t.line.map { plan.scene($0, t.z) }
        } + solid.labels.map { plan.scene(
            XY($0.x, $0.y),
            $0.z
        ) } }
        fly(to: .frame(pts, elev: 32, around: 0, most: 75, pad: 1, in: viewport))
    }
    /// The side a way is best seen from: across it.
    private func across(_ pts: [V3]) -> Float? {
        guard let a = pts.first, let z = pts.last, hypot(z.x - a.x, z.z - a.z) > 2 else { return nil }
        return atan2(z.x - a.x, z.z - a.z) * 180 / .pi + 90
    }
    func show(step i: Int) {
        guard let r = route, !r.steps.isEmpty else { return }
        let i = min(r.steps.count - 1, max(0, i)), s = r.steps[i],
            conn = !s.kind.isWalk && s.kind != .elevator
        (step, mode) = (i, .step)
        drawActive()
        cut(step: i)
        let near = scenePoints(conn ? r.points[s.from ... max(s.from, s.to)] : r.points[max(0, s.from - 1) ..< min(
            r.points.count,
            s.to + 2
        )])
        fly(to: .frame(
            near.count > 1 ? near : scenePoints(r.points[...]),
            elev: s.kind == .walk ? 45 : conn ? 40 : 30,
            pad: conn ? 0.9 : 1.3,
            in: viewport
        ))
        show()
    }
    func show(floor id: Double) {
        guard let lv = plan.level(id) else { return }
        (step, mode) = (nil, .floor(id))
        // (just over its walls)
        noCut(above: Float(lv.z) * stretch + 2.7)
        let pts = solid.slabs(at: id).flatMap { s in s.rings[0].map { plan.scene($0, s.z) } }
        fly(to: .frame(
            pts.isEmpty ? [plan.scene(plan.centre, lv.z)] : pts,
            elev: 55,
            around: 0,
            most: 75,
            pad: 1,
            in: viewport
        ))
        drawActive()
        show()
    }
    func reframe() {
        if case .floor(let id) = mode { show(floor: id) } else if let step { show(step: step) } else { whole() }
    }
}
