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
        let l = v.layout, floor = Float(plan.z(l.level)) * stretch,
            y = l.kind == .train ? Float(plan.z(l.level) - plan.bedDepth(l.level)) * stretch + 0.15 : floor
        let plain = LinearColour.hex(look.hologram(target: false)), mine = LinearColour.hex(look.hologram(target: true))
        func at(_ p: XY, _ up: Float = 0) -> V3 {
            var s = plan.scene(p, 0); s.y = y + up; return s
        }
        struct Key: Hashable { var skin: VehicleMesh.Skin; var on: Bool }
        var shells: [Key: MeshData] = [:], edges = MeshData(), ground = MeshData(), zone = MeshData()
        for car in l.cars {
            let a = at(car.a), b = at(car.b), d = b - a, len = length(d), on = v.targets.contains(car.idx)
            if len < 3 { continue }
            var skin = VehicleMesh.skin(car, in: l)
            skin.length = ((len - 0.4) * 2).rounded() / 2 // (coaches of nearly one length share a picture)
            let (body, edge) = VehicleMesh.shell(skin), f = d / len, side = V3(-f.z, 0, f.x),
                fit = (len - 0.4) / skin.length
            func turned(_ m: MeshData, _ c: SIMD4<Float>) -> MeshData {
                var m = m
                for i in m.positions.indices {
                    let p = m.positions[i], n = m.normals[i]
                    m.positions[i] = a + f * (p.x * fit + 0.2) + side * p.z + V3(0, p.y, 0)
                    m.normals[i] = f * n.x + side * n.z + V3(0, n.y, 0)
                    m.colours[i] = c
                    m.extra[i] = SIMD2(y + 1, 0)
                }
                return m
            }
            shells[Key(skin: skin, on: on), default: MeshData()].append(turned(body, SIMD4(repeating: 1)))
            var line = on ? mine : plain
            line.w = look.dark ? 0.85 : 0.9
            edges.append(turned(edge, line))
            var g = plain
            g.w = look.dark ? 0.2 : 0.16
            ground.band(a, b, 3.4, lift: 0.2, g)
            if on {
                let s = V3(Float(l.side.x), 0, Float(-l.side.y)) * 3
                zone.band(a + d * 0.08 + s, b - d * 0.08 + s, 1.7, lift: floor - y + 0.1, look.route)
            }
        }
        // the way it leaves
        if let h = v.heading, let lo = l.cars.first?.s0, let hi = l.cars.last?.s1 {
            let dm = l.dir((lo + hi) / 2), k = sin(h * .pi / 180) * dm.x + cos(h * .pi / 180) * dm.y
            if abs(k) >= 0.3 {
                let sg = k > 0 ? 1.0 : -1, end = k > 0 ? hi : lo
                var c = plain
                c.w = 0.6
                for m in [2.5, 6.0] {
                    let p = at(l.at(end + sg * m), floor - y + 0.12), q = at(
                        l.at(end + sg * (m - 1)),
                        floor - y + 0.12
                    ),
                        f = normalize(p - q) * 2.5, s = V3(
                            -f.z,
                            0,
                            f.x
                        )
                    ground.triangle(p + f * 0.75, p - f * 0.45 - s * 0.45, p - f * 0.2, c); ground.triangle(
                        p + f * 0.75,
                        p - f * 0.2,
                        p - f * 0.45 + s * 0.45,
                        c
                    )
                }
            }
        }
        func add(_ d: MeshData, _ m: SCNMaterial, order: Int, lines: Bool = false) {
            guard let g = StationMaterials.geometry(d, m, lines: lines) else { return }
            let n = SCNNode(geometry: g)
            n.renderingOrder = order
            traffic.addChildNode(n)
        }
        for (k, mesh) in shells {
            let m = StationMaterials.make(.hologram(skinPicture(k.skin)), look: look, eyeHeight: firstPerson)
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
        add(accuracyDisc, 20) { $0.ring(
            .zero,
            inner: 0,
            outer: 1,
            LinearColour.hex(accent, alpha: look.dark ? 0.06 : 0.09),
            segments: 48
        ) }
        add(youArrow, 21) { arrow(&$0, LinearColour.hex(accent, alpha: 0.9)) }
        you.addChildNode(accuracyDisc); you.addChildNode(youArrow)
        add(you, 22) { $0.ring(.zero, inner: 0, outer: 1.45, white, segments: 36) }
        add(you, 23) { $0.ring(.zero, inner: 0, outer: 1.05, LinearColour.hex(accent), segments: 36) }
        add(walker, 24) { arrow(&$0, look.routeCase) }
        add(walker, 25) { $0.ring(.zero, inner: 0, outer: 1.45, look.routeCase, segments: 36) }
        add(walker, 26) { $0.ring(.zero, inner: 0, outer: 1.05, white, segments: 36) }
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
        typealias V3 = SIMD3<Float>
        var solid = MeshData(), glass = MeshData(), bright = MeshData()
        let D: Float = 1.6, W: Float = 1.4, H: Float = 2.3, x0: Float = -0.3, x1 = D - 0.3, xm = (x0 + x1) / 2,
            w = W / 2, DW: Float = 0.9, DH: Float = 1.95, h2 = DH - 1.25, hy = 1.05 + (DH - 1.25) / 2
        let steel = LinearColour.hex(0xB9BEC5), door = LinearColour.hex(0x9BA2AB), dark = LinearColour.hex(0x2B2E33),
            rail = LinearColour.hex(0x8C9198), pane = LinearColour.hex(
                0xCFE6F2,
                alpha: 0.22
            )
        func box(
            _ sx: Float,
            _ sy: Float,
            _ sz: Float,
            _ x: Float,
            _ y: Float,
            _ z: Float,
            _ c: SIMD4<Float>,
            both: Bool = false
        ) {
            for s: Float in both ? [1, -1] :
                [1]
            { if c.w < 1 { glass.box(V3(x, y, z * s), V3(sx, sy, sz), c) } else { solid.box(
                V3(x, y, z * s),
                V3(sx, sy, sz),
                c
            ) } }
        }
        box(D, 0.04, W, xm, -0.02, 0, dark); box(D, 0.04, W, xm, H + 0.02, 0, steel)
        bright.box(V3(xm, H - 0.005, 0), V3(0.9, 0.01, 0.6), LinearColour.hex(0xFFF8E6))
        box(0.03, H, W, x0, H / 2, 0, steel); box(0.05, 0.05, W - 0.2, x0 + 0.06, 0.92, 0, rail); box(
            0.03,
            H - DH,
            W,
            x1,
            DH + (H - DH) / 2,
            0,
            steel
        )
        box(0.035, DH, 0.012, x1 - 0.02, DH / 2, 0, dark); box(
            0.03,
            0.34,
            0.12,
            x1 - 0.03,
            1.15,
            -(DW / 2 + 0.13),
            dark
        )
        box(D, 1, 0.03, xm, 0.5, w, steel, both: true); box(D, H - 1, 0.02, xm, 1 + (H - 1) / 2, w, pane, both: true)
        box(0.04, H - 1, 0.05, x1 - 0.02, 1 + (H - 1) / 2, w, steel, both: true); box(
            D - 0.2,
            0.05,
            0.05,
            xm,
            0.92,
            w - 0.06,
            rail,
            both: true
        )
        box(0.03, DH, (W - DW) / 2, x1, DH / 2, DW / 2 + (W - DW) / 4, steel, both: true)
        box(0.025, 1, DW / 2 - 0.01, x1 - 0.01, 0.5, DW / 4, door, both: true); box(
            0.02,
            h2,
            DW / 2 - 0.12,
            x1 - 0.01,
            hy,
            DW / 4,
            pane,
            both: true
        )
        box(0.025, 0.25, DW / 2 - 0.01, x1 - 0.01, DH - 0.125, DW / 4, door, both: true); box(
            0.025,
            h2,
            0.06,
            x1 - 0.01,
            hy,
            DW / 2 - 0.03,
            door,
            both: true
        )
        box(0.025, h2, 0.05, x1 - 0.01, hy, 0.03, door, both: true)
        for (d, k) in [(solid, StationMaterials.Kind.plain), (bright, .unlit), (glass, .glass)] {
            let n = SCNNode(geometry: StationMaterials.geometry(
                d,
                StationMaterials.make(k, look: look, eyeHeight: true, cutaway: false)
            ))
            if case .glass = k { n.renderingOrder = 9 }
            node.addChildNode(n)
        }
        let p = SCNPlane(width: 0.5, height: 0.19)
        p.firstMaterial?.lightingModel = .constant
        display.geometry = p
        display.simdPosition = V3(x1 - 0.03, DH + 0.13, 0)
        display.simdEulerAngles.y = -.pi / 2
        node.addChildNode(display)
    }

    func say(_ s: String) {
        guard s != said else { return }
        said = s
        display.geometry?.firstMaterial?.diffuse.contents = StationPictures.liftDisplay(s)
    }
}
