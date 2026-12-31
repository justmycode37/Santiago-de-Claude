import SceneKit
import simd

/// Trains, trams and buses, you, and the walker.
extension StationSceneController {
    /// Sets (or takes away) the vehicles at the ends of the way, all at once: each time everything of them is drawn again.
    func setVehicles(_ all: [(role: StationTrain.Role, vehicle: StationVehicle?)]) {
        for (role, v) in all {
            trains.removeAll { $0.role == role }
            if var v, !v.layout.cars.isEmpty {
                if v.layout.approx { v.targets = []; v.sector = nil; v.door = nil }
                trains.append(v)
            }
            given.insert(role)
        }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        ambient = StationVehicle.ambient(plan, given: given, shown: trains)
        drawTraffic()
        drawWay()
        SCNTransaction.commit()
        wake?()
    }

    func drawTraffic() {
        for n in traffic.childNodes { n.removeFromParentNode() }
        holograms = []; zones = []
        for t in trains + ambient { draw(t) }
    }

    private func draw(_ v: StationVehicle) {
        guard let (train, mesh) = VehicleMesh.make(v, in: plan) else { return }
        let y = train.foot
        let plain = LinearColour.hex(look.hologram(target: false)), mine = LinearColour.hex(look.hologram(target: true))
        var edges = mesh["edges"] ?? MeshData(), ground = mesh["ground"] ?? MeshData()
        var zone = mesh["zone"] ?? MeshData()
        zone.colours = Array(repeating: look.route, count: zone.positions.count)
        for i in edges.colours.indices {
            edges.colours[i] = edges.colours[i].z > 0 ? mine : plain
            edges.colours[i].w = look.dark ? 0.85 : 0.9
        }
        var gColor = plain
        gColor.w = look.dark ? 0.2 : 0.16
        ground.colours = Array(repeating: gColor, count: ground.positions.count)
        if var arrows = mesh["arrows"] {
            gColor.w = 0.6
            arrows.colours = Array(repeating: gColor, count: arrows.positions.count)
            ground.append(arrows)
        }
        func add(_ d: MeshData, _ m: SCNMaterial, order: Int, lines: Bool = false) {
            guard let g = StationMaterials.geometry(d, m, lines: lines) else { return }
            let n = SCNNode(geometry: g)
            n.renderingOrder = order
            traffic.addChildNode(n)
        }
        for k in train.skins {
            guard let mesh = mesh[k.name] else { continue }
            let m = StationMaterials.make(.hologram(skinPicture(k.marks)), look: look, eyeHeight: firstPerson)
            m.setValue(StationMaterials.vector(k.on ? mine : plain), forKey: "tint")
            m.setValue(NSNumber(value: 0 as Float), forKey: "clock")
            m.setValue(NSNumber(value: y), forKey: "foot")
            m.setValue(NSNumber(value: (look.dark ? 0.9 : 0.95) * (v.ambient ? 0.8 : 1) as Float), forKey: "strength")
            m.setValue(NSNumber(value: cutY), forKey: "cutY")
            holograms.append(m)
            add(mesh, m, order: 6)
        }
        func soft(_ kind: StationMaterials.Kind) -> SCNMaterial {
            StationMaterials.make(
                kind,
                look: look,
                eyeHeight: firstPerson,
                cutaway: false
            )
        }
        add(edges, soft(.line), order: 7, lines: true)
        let g = soft(.unlit)
        g.writesToDepthBuffer = false
        g.blendMode = .alpha
        add(ground, g, order: 6)
        let z = soft(.flat)
        zones.append(z)
        add(zone, z, order: 8)
    }

    private func skinPicture(_ s: VehicleMesh.Skin) -> CGImage {
        if let i = skins[s] { return i }
        if skins.count > 40 { skins = [:] }
        let i = StationPictures.skin(s)
        skins[s] = i
        return i
    }

    // MARK: - You

    func makePucks() {
        func add(_ n: SCNNode, _ order: Int, _ make: (inout MeshData) -> Void) {
            var d = MeshData()
            make(&d)
            let m = StationMaterials.make(.flat, look: look, eyeHeight: false, cutaway: false)
            m.readsFromDepthBuffer = false
            let c = SCNNode(geometry: StationMaterials.geometry(d, m))
            c.renderingOrder = order
            n.addChildNode(c)
        }
        let accent = look.accent, white = look.white
        func arrow(_ d: inout MeshData, _ c: SIMD4<Float>) {
            d.triangle(
                V3(3.1, 0, 0),
                V3(1.2, 0, -1.25),
                V3(1.2, 0, 1.25),
                c
            )
        }
        add(accuracyDisc, 20) {
            $0.disc(radius: 1, LinearColour.hex(accent, alpha: look.dark ? 0.06 : 0.09), segments: 48)
        }
        add(youArrow, 21) { arrow(&$0, LinearColour.hex(accent, alpha: 0.9)) }
        you.addChildNode(accuracyDisc); you.addChildNode(youArrow)
        add(you, 22) { $0.disc(radius: 1.45, white, segments: 36) }
        add(you, 23) { $0.disc(radius: 1.05, LinearColour.hex(accent), segments: 36) }
        add(walker, 24) { arrow(&$0, look.routeCase) }
        add(walker, 25) { $0.disc(radius: 1.45, look.routeCase, segments: 36) }
        add(walker, 26) { $0.disc(radius: 1.05, white, segments: 36) }
    }

    /// Takes a position from the phone: your point, and the step you are at.
    func setUser(_ fix: StationFollower.Fix?) {
        lastFix = fix
        let turn = follower.take(fix, model: model, route: route, step: step ?? -1, playing: isPlaying, now: now)
        if !playing { along = follower.along }
        let s = follower.state
        if s.visible, let xy = s.xy {
            let p = plan.scene(xy, plan.z(s.shownLevel), lift: 0.3)
            youAt = p
            you.simdPosition = p
            you.isHidden = false
            accuracyDisc.simdScale = V3(repeating: Float(min(s.accuracy, 60)))
            youArrow.isHidden = s.heading == nil
            if let h = s.heading { youArrow.simdEulerAngles.y = .pi / 2 - Float(h) * .pi / 180 }
        } else { youAt = nil; you.isHidden = true }
        if let turn { cue(turn) }
        if following { aimAtYou() }
        labelsStale = true
        onUser?(s, following)
        wake?()
    }
    func replayFix() {
        guard let f = lastFix else { return }
        setUser(f)
    }
    func aimAtYou(distance: Float? = nil) {
        guard let p = youAt else { return }
        var off = camera.eye - camera.target
        if length(off) < 1 || off.y < 5 { off = V3(-0.45, 0.8, 0.4) }
        off = normalize(off) * (distance ?? min(110, max(40, length(off))))
        fly(to: StationCamera(eye: p + off, target: p))
    }
    func setFollowing(_ on: Bool) {
        following = on
        if on { lookAtYou() }
        onUser?(follower.state, following)
    }
    /// Shows where you are, once.
    func locate() {
        if youAt != nil { lookAtYou(distance: 80) }
    }
    private func lookAtYou(distance: Float? = nil) {
        if isPlaying { pause() }
        if !firstPerson { aimAtYou(distance: distance) }
        guard wish.firstPerson else { return }
        (goal, wish.firstPerson) = (firstPerson ? .you(distance: distance) : nil, false)
        Task { await rebuild() }
    }
}

/// The lift you ride in at eye height: steel walls, glass and a display over the door.
final class StationLiftCar {
    let node = SCNNode()
    private let display = SCNNode()
    private var said = ""

    init(look: StationLook) {
        let kinds: [String: StationMaterials.Kind] = ["solid": .plain, "light": .unlit, "glass": .glass]
        for (name, mesh) in StationViewer.meshes("car", [String: Int]()) {
            let n = SCNNode(geometry: StationMaterials.geometry(
                mesh,
                StationMaterials.make(kinds[name] ?? .plain, look: look, eyeHeight: true, cutaway: false)
            ))
            if name == "glass" { n.renderingOrder = 9 }
            node.addChildNode(n)
        }
        // (over the door)
        let p = SCNPlane(width: 0.5, height: 0.19)
        p.firstMaterial?.lightingModel = .constant
        display.geometry = p
        display.simdPosition = SIMD3(1.27, 2.08, 0)
        display.simdEulerAngles.y = -.pi / 2
        node.addChildNode(display)
    }

    func say(_ s: String) {
        guard s != said else { return }
        said = s
        display.geometry?.firstMaterial?.diffuse.contents = StationPictures.liftDisplay(s)
    }
}
