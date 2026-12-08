import SceneKit
import UIKit

/// What is drawn over the station: names, your way (a tube in the walk's sun yellow with arrowheads every 9 m), the
/// walker of the play-through and the train at the platform as a hologram. Unlike the structure these are placed
/// with the vertical stretch applied (`k`), so they keep their shape.
nonisolated enum StationOverlay {
    typealias V = StationMesh.V

    static func scene(_ p: Station3D.XYL, _ model: Station3D.Model, _ k: Double, lift: Double = 0) -> V {
        V(Float(p.x), Float(model.z(p.level) * k + lift), Float(-p.y))
    }

    // MARK: Labels

    static func labelImage(_ text: String, color: UIColor, background: UIColor, bold: Bool) -> UIImage {
        let font = UIFont.systemFont(ofSize: 34, weight: bold ? .bold : .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attrs)
        let pad: CGFloat = 14
        let box = CGSize(width: ceil(size.width) + pad * 2, height: ceil(size.height) + pad)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 2
        return UIGraphicsImageRenderer(size: box, format: fmt).image { _ in
            let r = CGRect(origin: .zero, size: box)
            background.setFill()
            UIBezierPath(roundedRect: r, cornerRadius: box.height / 2).fill()
            (text as NSString).draw(at: CGPoint(x: pad, y: pad / 2), withAttributes: attrs)
        }
    }

    /// A name that always faces the camera; `height` in metres.
    static func label(_ text: String, color: UIColor, background: UIColor, height: CGFloat, bold: Bool = false) -> SCNNode {
        let img = labelImage(text, color: color, background: background, bold: bold)
        let plane = SCNPlane(width: height * img.size.width / max(img.size.height, 1), height: height)
        let m = SCNMaterial()
        m.diffuse.contents = img
        m.lightingModel = .constant
        m.isDoubleSided = true
        m.writesToDepthBuffer = false
        plane.materials = [m]
        let n = SCNNode(geometry: plane)
        n.constraints = [SCNBillboardConstraint()]
        n.renderingOrder = 50
        return n
    }

    // MARK: The way

    /// The whole way (thin), the step at hand (thicker with a white casing) and arrowheads.
    static func route(_ r: StationRouter.Route, model: Station3D.Model, k: Double, colors C: StationColors, step: Int?) -> SCNNode {
        let node = SCNNode()
        node.name = "route"
        let pts = r.points.map { scene($0, model, k, lift: 0.45) }
        var tube = StationMesh(), arrows = StationMesh()
        tube.tube(pts, radius: 0.28)
        // arrowheads every 9 m on the flat (not on lifts)
        var next = 4.5
        for i in 1..<max(1, pts.count) {
            let a = r.points[i - 1], b = r.points[i]
            let d0 = r.dists[i - 1], d1 = r.dists[i]
            while next < d1 && d1 > d0 {
                let f = (next - d0) / (d1 - d0)
                let p = pts[i - 1] + (pts[i] - pts[i - 1]) * Float(f)
                if hypot(b.x - a.x, b.y - a.y) > 0.5 { arrows.chevron(at: p + V(0, 0.32, 0), dir: pts[i] - pts[i - 1], size: 0.55) }
                next += 9
            }
        }
        if let n = tube.node(C.material(C.sun, lit: true), name: "way") { node.addChildNode(n) }
        if let n = arrows.node(C.material(C.navy, lit: false), name: "arrows") { node.addChildNode(n) }
        if let step, r.steps.indices.contains(step), r.steps[step].kind != .arrive {
            let st = r.steps[step]
            let part = Array(pts[min(st.from, pts.count - 1)...min(st.to, pts.count - 1)])
            if part.count >= 2 {
                var hi = StationMesh(), casing = StationMesh()
                hi.tube(part, radius: 0.5)
                casing.tube(part, radius: 0.68)
                let cm = C.material(.white, alpha: 0.9, lit: false, doubleSided: false)
                cm.cullMode = .front
                if let n = casing.node(cm, name: "casing") { node.addChildNode(n) }
                if let n = hi.node(C.material(C.sun, lit: false), name: "step") { node.addChildNode(n) }
            }
        }
        // the two ends
        if let s = pts.first, let e = pts.last {
            node.addChildNode(endMarker(at: s, color: C.navy))
            node.addChildNode(endMarker(at: e, color: C.tang))
        }
        return node
    }

    static func endMarker(at p: V, color: UIColor) -> SCNNode {
        let s = SCNSphere(radius: 0.75)
        s.firstMaterial?.diffuse.contents = color
        s.firstMaterial?.lightingModel = .constant
        let n = SCNNode(geometry: s)
        n.position = SCNVector3(p.x, p.y + 0.3, p.z)
        return n
    }

    /// The walker of the play-through: a navy body with a sun ring at its feet.
    static func walker(colors C: StationColors) -> SCNNode {
        let n = SCNNode()
        n.name = "walker"
        let body = SCNCapsule(capRadius: 0.32, height: 1.7)
        body.firstMaterial?.diffuse.contents = C.navy
        let b = SCNNode(geometry: body)
        b.position.y = 0.85
        n.addChildNode(b)
        let ring = SCNTorus(ringRadius: 0.9, pipeRadius: 0.12)
        ring.firstMaterial?.diffuse.contents = C.sun
        ring.firstMaterial?.lightingModel = .constant
        let r = SCNNode(geometry: ring)
        r.position.y = 0.1
        n.addChildNode(r)
        return n
    }

    // MARK: The train

    /// The train at its platform as a hologram: each coach a translucent body at its real length on the track, the
    /// chosen coach in the way's yellow with a marker at its door, class numerals over the coaches.
    static func train(_ layout: TrainLayout, model: Station3D.Model, k: Double, colors C: StationColors, chosen: Int?, door: TrainLayout.Door?,
                      typical: Bool) -> SCNNode {
        let node = SCNNode()
        node.name = "train"
        let base = model.z(layout.level) * k - 1.0
        let double = !layout.narrow && !typical
        let height = double ? 4.4 : 3.8, width = layout.narrow ? 2.65 : 2.95
        var bodies: [String: StationMesh] = [:]
        for car in layout.cars {
            let gap = 0.35
            let a = car.a + (car.b - car.a) / max((car.b - car.a).length, 1e-6) * gap
            let b = car.b - (car.b - car.a) / max((car.b - car.a).length, 1e-6) * gap
            let key: String
            if car.idx == chosen { key = "chosen" }
            else if car.coach?.closed == true { key = "closed" }
            else if car.coach?.kind == .loco { key = "loco" }
            else if car.coach?.kind == .restaurant { key = "restaurant" }
            else { key = "coach" }
            bodies[key, default: StationMesh()].box(from: a, to: b, width: width, y0: base, y1: base + height)
            // class numerals
            if let c = car.coach, let cls = c.classes {
                let text = c.kind == .restaurant ? "🍴" : cls == .first ? "1" : cls == .second ? "2" : "1 2"
                let mid = (car.a + car.b) / 2
                let l = label(text, color: cls == .first ? C.navy : C.text, background: C.label, height: 1.4, bold: true)
                l.position = SCNVector3(Float(mid.x), Float(base + height + 1.2), Float(-mid.y))
                node.addChildNode(l)
            }
        }
        let mats: [String: SCNMaterial] = [
            "coach": C.material(C.navy, alpha: 0.32, lit: false, depthWrite: false),
            "loco": C.material(C.navy, alpha: 0.5, lit: false, depthWrite: false),
            "restaurant": C.material(C.rose, alpha: 0.4, lit: false, depthWrite: false),
            "closed": C.material(C.shell, alpha: 0.25, lit: false, depthWrite: false),
            "chosen": C.material(C.sun, alpha: 0.6, lit: false, depthWrite: false),
        ]
        for (key, mesh) in bodies {
            if let n = mesh.node(mats[key]!, name: key) {
                n.renderingOrder = 30
                if key != "chosen" && typical { n.opacity = 0.6 }
                node.addChildNode(n)
            }
        }
        // the shimmer
        let shimmer = SCNAction.repeatForever(.sequence([.fadeOpacity(to: 0.75, duration: 1.2), .fadeOpacity(to: 1, duration: 1.2)]))
        node.runAction(shimmer)
        if let door {
            let disc = SCNCylinder(radius: 1.1, height: 0.06)
            disc.firstMaterial?.diffuse.contents = C.sun
            disc.firstMaterial?.lightingModel = .constant
            let d = SCNNode(geometry: disc)
            d.position = SCNVector3(Float(door.xy.x), Float(model.z(layout.level) * k + 0.1), Float(-door.xy.y))
            node.addChildNode(d)
        }
        return node
    }
}
