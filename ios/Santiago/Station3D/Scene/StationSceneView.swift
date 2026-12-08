import SceneKit
import SwiftUI
import UIKit

/// The station in SceneKit: orbit with one finger, zoom with two, pan with two. The view follows the view model:
/// the walk and the step at hand, the floor in focus, the vertical stretch, the play-through (the camera follows
/// behind and above the walker, or at eye height in first person) and the train at the platform.
struct StationSceneView: UIViewRepresentable {
    let vm: Station3DViewModel
    /// Where you are, when you are at the station.
    var user: (point: Station3D.XYL, accuracy: Double)?
    @Environment(\.colorScheme) private var scheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.scene = context.coordinator.scene
        v.allowsCameraControl = true
        v.defaultCameraController.interactionMode = .orbitTurntable
        v.defaultCameraController.inertiaEnabled = true
        v.defaultCameraController.maximumVerticalAngle = 89
        v.defaultCameraController.minimumVerticalAngle = 5
        v.antialiasingMode = .multisampling4X
        v.preferredFramesPerSecond = 60
        v.rendersContinuously = false
        v.pointOfView = context.coordinator.camera
        v.isAccessibilityElement = true
        v.accessibilityLabel = "3D view of \(vm.name)"
        context.coordinator.view = v
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) {
        let c = context.coordinator
        // reading these here makes the view follow them
        let state = Coordinator.State(
            hasSolid: vm.solid != nil, dark: scheme == .dark, k: vm.exaggeration, routeID: vm.route.map { "\($0.points.count)|\($0.length)|\($0.seconds)|\($0.points.last.map { "\($0.x),\($0.y)" } ?? "")" },
            step: vm.step, focus: vm.effectiveFocus, manualFocus: vm.focusLevel != nil, cameraTick: vm.cameraTick, playTime: vm.playTime,
            playing: vm.playing, firstPerson: vm.firstPerson, trainID: vm.trainLayout.map { "\($0.ref)|\($0.cars.count)|\($0.cars.first?.s0 ?? 0)" },
            chosen: vm.chosenCar, typical: vm.typicalTrain)
        c.update(state, vm: vm)
        c.placeUser(user, vm: vm, k: vm.exaggeration, dark: scheme == .dark)
    }

    @MainActor
    final class Coordinator {
        struct State: Equatable {
            var hasSolid: Bool
            var dark: Bool
            var k: Double
            var routeID: String?
            var step: Int?
            var focus: Double?
            var manualFocus: Bool
            var cameraTick: Int
            var playTime: Double
            var playing: Bool
            var firstPerson: Bool
            var trainID: String?
            var chosen: Int?
            var typical: Bool
        }

        let scene = SCNScene()
        let camera = SCNNode()
        weak var view: SCNView?
        private var built: StationSceneBuilder.Built?
        private var builtDark: Bool?
        private let overlay = SCNNode()
        private let labels = SCNNode()
        private var labelNodes: [(node: SCNNode, level: Double)] = []
        private var routeNode: SCNNode?
        private var trainNode: SCNNode?
        private var walker: SCNNode?
        private var last: State?
        private var building = false
        private var lookYaw: Float = 0

        init() {
            let cam = SCNCamera()
            cam.zNear = 0.3
            cam.zFar = 4000
            cam.fieldOfView = 55
            camera.camera = cam
            camera.position = SCNVector3(0, 300, 300)
            camera.look(at: SCNVector3(0, 0, 0))
            scene.rootNode.addChildNode(camera)
            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 650
            scene.rootNode.addChildNode(ambient)
            let sun = SCNNode()
            sun.light = SCNLight()
            sun.light?.type = .directional
            sun.light?.intensity = 650
            sun.eulerAngles = SCNVector3(-Float.pi / 3, Float.pi / 5, 0)
            scene.rootNode.addChildNode(sun)
            overlay.addChildNode(labels)
            scene.rootNode.addChildNode(overlay)
        }

        func update(_ s: State, vm: Station3DViewModel) {
            let C = StationColors(dark: s.dark)
            scene.background.contents = C.background
            guard s.hasSolid, let solid = vm.solid, let model = vm.model else { return }
            if built == nil || builtDark != s.dark {
                guard !building else { return }
                building = true
                let dark = s.dark
                Task {
                    let box = await Task.detached(priority: .userInitiated) { StationSceneBuilder.build(solid, colors: StationColors(dark: dark)) }.value
                    self.built?.structure.removeFromParentNode()
                    self.built = box
                    self.builtDark = dark
                    self.scene.rootNode.addChildNode(box.structure)
                    self.building = false
                    self.last = nil
                    self.update(s, vm: vm)
                    if self.routeNode == nil && vm.route == nil { self.frameStation(animated: false) }
                }
                return
            }
            guard let built else { return }
            let prev = last
            last = s
            let kChanged = prev?.k != s.k || prev?.dark != s.dark
            if kChanged { built.structure.scale = SCNVector3(1, Float(s.k), 1) }
            if kChanged || prev == nil { placeLabels(built, model: model, k: s.k, colors: C, vm: vm) }
            if kChanged || prev?.routeID != s.routeID || prev?.step != s.step || prev == nil {
                routeNode?.removeFromParentNode()
                routeNode = vm.route.map { StationOverlay.route($0, model: model, k: s.k, colors: C, step: s.step) }
                if let routeNode { overlay.addChildNode(routeNode) }
                placeSectorLabels(model: model, k: s.k, colors: C, vm: vm)
            }
            if kChanged || prev?.trainID != s.trainID || prev?.chosen != s.chosen || prev?.typical != s.typical || prev == nil {
                trainNode?.removeFromParentNode()
                trainNode = vm.trainLayout.map { StationOverlay.train($0, model: model, k: s.k, colors: C, chosen: s.chosen, door: vm.chosenDoor, typical: s.typical) }
                if let trainNode { overlay.addChildNode(trainNode) }
            }
            if prev?.focus != s.focus || prev?.manualFocus != s.manualFocus || prev == nil { applyFocus(s.focus, manual: s.manualFocus) }
            // the walker and the first-person eye
            let showWalker = (s.playing || s.firstPerson || (prev?.playing == true)) && vm.timeline != nil && s.step != nil
            if showWalker, let tl = vm.timeline {
                if walker == nil { walker = StationOverlay.walker(colors: C); overlay.addChildNode(walker!) }
                let p = tl.position(at: s.playTime)
                walker!.position = SCNVector3(StationOverlay.scene(p, model, s.k))
                walker!.isHidden = s.firstPerson
            } else {
                walker?.removeFromParentNode()
                walker = nil
            }
            view?.allowsCameraControl = !(s.firstPerson && s.playing)
            scene.fogStartDistance = s.firstPerson ? 25 : 0
            scene.fogEndDistance = s.firstPerson ? 110 : 0
            scene.fogColor = C.background
            camera.camera?.fieldOfView = s.firstPerson ? 64 : 55
            if s.firstPerson, let tl = vm.timeline {
                eye(tl, model: model, t: s.playTime, animated: !s.playing)
            } else if s.playing, let tl = vm.timeline {
                follow(tl, model: model, t: s.playTime, k: s.k)
            } else if prev?.cameraTick != s.cameraTick || kChanged || (prev?.firstPerson == true && !s.firstPerson) {
                frame(vm, model: model, k: s.k)
            }
            view?.rendersContinuously = s.playing || vm.trainLayout != nil
        }

        // MARK: Where you are

        private var puck: SCNNode?

        /// A navy puck with its accuracy as a faint disc.
        func placeUser(_ user: (point: Station3D.XYL, accuracy: Double)?, vm: Station3DViewModel, k: Double, dark: Bool) {
            guard let user, let model = vm.model, built != nil else { puck?.removeFromParentNode(); puck = nil; return }
            let C = StationColors(dark: dark)
            if puck == nil {
                let n = SCNNode()
                n.name = "you"
                let dot = SCNCylinder(radius: 0.9, height: 0.25)
                dot.firstMaterial?.diffuse.contents = C.navy
                dot.firstMaterial?.lightingModel = .constant
                let ring = SCNCylinder(radius: 1.15, height: 0.2)
                ring.firstMaterial?.diffuse.contents = UIColor.white
                ring.firstMaterial?.lightingModel = .constant
                n.addChildNode(SCNNode(geometry: ring))
                let d = SCNNode(geometry: dot)
                d.position.y = 0.05
                n.addChildNode(d)
                let acc = SCNCylinder(radius: 1, height: 0.05)
                acc.firstMaterial?.diffuse.contents = C.navy.withAlphaComponent(0.15)
                acc.firstMaterial?.lightingModel = .constant
                acc.firstMaterial?.writesToDepthBuffer = false
                let a = SCNNode(geometry: acc)
                a.name = "accuracy"
                n.addChildNode(a)
                n.renderingOrder = 40
                overlay.addChildNode(n)
                puck = n
            }
            puck?.position = SCNVector3(StationOverlay.scene(user.point, model, k, lift: 0.3))
            let r = Float(max(2, min(40, user.accuracy)))
            puck?.childNode(withName: "accuracy", recursively: false)?.scale = SCNVector3(r, 1, r)
        }

        // MARK: Labels

        private func placeLabels(_ built: StationSceneBuilder.Built, model: Station3D.Model, k: Double, colors C: StationColors, vm: Station3DViewModel) {
            labels.childNodes.forEach { $0.removeFromParentNode() }
            labelNodes = []
            for l in built.labels where l.kind != "room" {
                let n = StationOverlay.label(l.text, color: l.kind == "platform" ? C.navy : C.text, background: C.label,
                                             height: l.kind == "platform" ? 2.6 : 2.0, bold: l.kind == "platform")
                n.position = SCNVector3(Float(l.xy.x), Float(model.z(l.level) * k + (l.z - model.z(l.level))), Float(-l.xy.y))
                labels.addChildNode(n)
                labelNodes.append((n, l.level))
            }
        }

        private var sectorLabels: [SCNNode] = []
        /// Sector letters on the platforms the way starts or ends at.
        private func placeSectorLabels(model: Station3D.Model, k: Double, colors C: StationColors, vm: Station3DViewModel) {
            sectorLabels.forEach { $0.removeFromParentNode() }
            sectorLabels = []
            guard let r = vm.route else { return }
            let refs = Set([r.fromStop?.ref, r.toStop?.ref, vm.train?.end.ref].compactMap { $0 }.map(StationRouter.platformKey))
            for s in model.sectors where refs.contains(StationRouter.platformKey(s.ref)) {
                guard let xy = s.xy else { continue }
                let level = model.stops.first { StationRouter.platformKey($0.ref) == StationRouter.platformKey(s.ref) }?.level ?? 0
                let n = StationOverlay.label(s.name, color: C.text, background: C.label, height: 1.6, bold: true)
                n.position = SCNVector3(Float(xy.x), Float(model.z(level) * k + 2.4), Float(-xy.y))
                overlay.addChildNode(n)
                sectorLabels.append(n)
            }
        }

        // MARK: Floors

        /// Everything above the floor in focus is lifted away (a ghost of it stays).
        private func applyFocus(_ focus: Double?, manual: Bool) {
            guard let built else { return }
            for (id, node) in built.levelNodes {
                let above = focus.map { id > $0 + 0.01 } ?? false
                node.opacity = above ? (manual ? 0.06 : 0.12) : 1
            }
            built.shell.isHidden = focus.map { $0 < 0 } ?? false
            for (n, level) in labelNodes { n.isHidden = focus.map { level > $0 + 0.01 } ?? false }
        }

        // MARK: Camera

        private func move(to pos: SCNVector3, lookAt target: SCNVector3, animated: Bool, duration: Double = 0.8) {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = animated ? duration : 0
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            camera.position = pos
            camera.look(at: target, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
            SCNTransaction.commit()
            view?.defaultCameraController.target = target
        }

        private func frameBox(_ pts: [SIMD3<Float>], animated: Bool, profile: SIMD3<Float>? = nil, minSize: Float = 30) {
            guard let f = pts.first else { return }
            var lo = f, hi = f
            for p in pts { lo = simd_min(lo, p); hi = simd_max(hi, p) }
            let c = (lo + hi) / 2
            let size = max(simd_length(hi - lo), minSize)
            let dist = size * 1.15
            // from the south and above; for a change of level, across it so the climb shows in profile
            var dir = simd_normalize(SIMD3<Float>(0.35, 0.85, 1))
            if let profile {
                let side = simd_normalize(SIMD3<Float>(-profile.z, 0, profile.x))
                dir = simd_normalize(side + SIMD3<Float>(0, 0.55, 0))
            }
            let pos = c + dir * dist
            move(to: SCNVector3(pos.x, pos.y, pos.z), lookAt: SCNVector3(c.x, c.y, c.z), animated: animated)
        }

        func frameStation(animated: Bool) {
            guard let b = built?.bounds else { return }
            let k = Float(last?.k ?? 2.2)
            frameBox([SIMD3(Float(b.minX), Float(b.minZ) * k, Float(-b.minY)), SIMD3(Float(b.maxX), Float(b.maxZ) * k, Float(-b.maxY))], animated: animated)
        }

        private func frame(_ vm: Station3DViewModel, model: Station3D.Model, k: Double) {
            guard let r = vm.route else { frameStation(animated: true); return }
            let all = r.points.map { StationOverlay.scene($0, model, k) }
            if let st = vm.currentStep, st.kind != .arrive {
                let part = Array(all[min(st.from, all.count - 1)...min(st.to, all.count - 1)])
                let profile: SIMD3<Float>? = st.kind == .walk || part.count < 2 ? nil : (part[part.count - 1] - part[0])
                frameBox(part, animated: true, profile: profile.flatMap { simd_length(SIMD2($0.x, $0.z)) > 0.5 ? $0 : nil }, minSize: st.kind == .walk ? 30 : 18)
            } else if let st = vm.currentStep, st.kind == .arrive, let e = all.last {
                frameBox([e - SIMD3(12, 0, 12), e + SIMD3(12, 0, 12)], animated: true)
            } else {
                frameBox(all, animated: true)
            }
        }

        /// Behind and above the walker.
        private func follow(_ tl: Station3DTimeline, model: Station3D.Model, t: Double, k: Double) {
            let p = StationOverlay.scene(tl.position(at: t), model, k)
            let ahead = StationOverlay.scene(tl.route.point(at: tl.metres(at: t) + 8), model, k)
            var d = SIMD3<Float>(ahead.x - p.x, 0, ahead.z - p.z)
            if simd_length(d) < 0.5 { d = SIMD3(sin(lookYaw), 0, -cos(lookYaw)) } else { d = simd_normalize(d); lookYaw = atan2(d.x, -d.z) }
            let pos = p - d * 22 + SIMD3(0, 16, 0)
            move(to: SCNVector3(pos.x, pos.y, pos.z), lookAt: SCNVector3(p.x, p.y + 1, p.z), animated: true, duration: 0.25)
        }

        /// First person: at eye height (1.65 m), looking where the way goes 7 m ahead (2.5 m on stairs and escalators).
        private func eye(_ tl: Station3DTimeline, model: Station3D.Model, t: Double, animated: Bool) {
            let here = tl.position(at: t)
            let st = tl.route.steps[tl.step(at: t)]
            let lookAhead = st.kind == .stairs || st.kind == .escalator ? 2.5 : 7
            let p = StationOverlay.scene(here, model, 1, lift: 1.65)
            let a = StationOverlay.scene(tl.route.point(at: tl.metres(at: t) + lookAhead), model, 1, lift: 1.65)
            var d = a - p
            let flat = simd_length(SIMD2(d.x, d.z))
            if flat < 0.3 { d = SIMD3(sin(lookYaw), 0, -cos(lookYaw)) } else {
                lookYaw = atan2(d.x, -d.z)
                let pitch = max(-0.35, min(0.35, atan2(d.y, flat)))   // at most 20°
                d = SIMD3(sin(lookYaw) * cos(pitch), sin(pitch), -cos(lookYaw) * cos(pitch))
            }
            let target = p + d * 5
            move(to: SCNVector3(p.x, p.y, p.z), lookAt: SCNVector3(target.x, target.y, target.z), animated: animated, duration: animated ? 0.6 : 0.12)
        }
    }
}
