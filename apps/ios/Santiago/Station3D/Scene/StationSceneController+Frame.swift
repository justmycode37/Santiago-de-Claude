import SceneKit
import simd

struct LabelPicture { var geometry: SCNGeometry; var width: Float; var height: Float }
final class LabelNode {
    let node: SCNNode
    var alpha: Float = 0
    var wanted = false
    /// Points to the side, so that all of it is in the view.
    var aside: Float = 0
    /// Points up, over another one; it goes there softly.
    var raise: Float = 0, raised: Float = 0
    init(_ g: SCNGeometry, order: Int) {
        node = SCNNode(geometry: g); node.renderingOrder = order; node.opacity = 0
    }
}

/// Each frame: the camera moves on, and the labels are put in their places.
extension StationSceneController {
    /// The holograms shimmer: a few frames a second are enough for that.
    var shimmers: Bool { !still && !holograms.isEmpty }

    /// Draws the scene as of now; true while it goes on moving by itself.
    @discardableResult
    func tick(_ t: Double) -> Bool {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        SCNTransaction.animationDuration = 0
        defer { SCNTransaction.commit() }
        let dt = Float(min(0.1, max(0, t - lastTick)))
        lastTick = t
        if let f = flight {
            let k = Float(min(1, max(0, (t - f.start) / f.length)))
            camera = f.from.towards(f.to, StationCamera.ease(k))
            if k >= 1 { flight = nil }
            labelsMoved = true
        }
        if let g = glide {
            // a map thrown goes on and slows down
            let k = exp(-Float(t - g.last) * 4), v = g.velocity * k, to = g.at + v * Float(t - g.last)
            camera.pan(from: g.at, to: to, in: viewport)
            hold()
            glide = length(v) < 12 ? nil : (v, g.at, t)
            labelsMoved = true
        }
        if playing { playFrame(t); labelsMoved = true }
        place(t)
        for h in holograms {
            h.setValue(NSNumber(value: Float(t.truncatingRemainder(dividingBy: 3600))), forKey: "clock")
        }
        let pulse = still ? 0.85 : 0.55 + 0.35 *
            (0.5 + 0.5 * sin(Float(t.truncatingRemainder(dividingBy: 3600)) / 0.38))
        for z in zones { z.setValue(NSNumber(value: pulse), forKey: "alphaScale") }
        let fading = placeLabels(dt)
        return flight != nil || glide != nil || playing || fading
    }

    func hold() {
        let b = model.bbox, lo = plan.scene(XY(b.x, b.w), 0), hi = plan.scene(XY(b.z, b.y), 0)
        camera.hold(in: lo - V3(60, 0, 60), hi + V3(60, 0, 60))
    }

    private func place(_ t: Double) {
        let eye = firstPerson, d = camera.distance, near: Float = eye ? 0.15 : min(1.5, max(0.2, d / 250)),
            far: Float = eye ? Self.fogFar + 30 : d + 2500
        cameraNode.simdTransform = camera.transform
        cameraNode.camera?.projectionTransform = SCNMatrix4(StationCamera.projection(
            viewport,
            fov: fieldOfView,
            near: near,
            far: far,
            shifted: !eye
        ))
        if eye {
            // the light goes as you go down
            let k = min(1, max(0, (0.8 - (camera.eye.y - Self.eyeHeight)) / 2.6)), sky = LinearColour.hex(look.sky),
                c = LinearColour.mix(
                    sky,
                    LinearColour.hex(look.under),
                    k
                )
            for b in bodies { b.setValue(StationMaterials.vector(c), forKey: "fog") }
            func s(_ v: Float) -> CGFloat {
                CGFloat(v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055)
            }
            scene.background.contents = CGColor(srgbRed: s(c.x), green: s(c.y), blue: s(c.z), alpha: 1)
        } else {
            // nothing stands between the eye and the step
            let open = (mode == .step && step != nil) || playing || following
            var y = camera.target.y
            if let step, let r = route, r.steps.indices.contains(step), !following { y = max(
                y,
                scenePoints(r.points[r.steps[step].from ... max(r.steps[step].from, r.steps[step].to)]).map(\.y)
                    .max() ?? y
            ) }
            let sight = StationMaterials.vector(SIMD4(camera.target, open ? 9 : 0)), level = NSNumber(value: y + 1.5)
            for b in bodies { b.setValue(sight, forKey: "sight"); b.setValue(level, forKey: "sightY") }
        }
    }

    // MARK: - Labels

    private func picture(_ l: StationLabel) -> LabelPicture {
        var key = l
        (key.at, key.priority, key.z, key.near, key.room) = (.zero, 0, 0, nil, nil)
        if let p = pictures[key] { return p }
        let p = StationPictures.label(l, look: look, scale: pixelScale, text: labelScale), w = Float(p.width),
            h = Float(p.height)
        let g = SCNPlane(width: CGFloat(w), height: CGFloat(h)), m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = p.image
        m.diffuse.mipFilter = .none
        m.blendMode = .alpha
        m.isDoubleSided = true
        m.readsFromDepthBuffer = false
        m.writesToDepthBuffer = false
        g.materials = [m]
        let out = LabelPicture(geometry: g, width: w, height: h)
        if pictures.count > 400 { pictures = [:] }
        pictures[key] = out
        return out
    }

    private func placeLabels(_ dt: Float) -> Bool {
        if labelsStale {
            labelsStale = false; labelsMoved = true
            labels = fixedLabels + trains.flatMap { $0.labels(plan) } + StationLabels.steps(
                plan,
                step: step,
                along: along ?? (follower.state.onWay && follower.state.step == step ? follower.along : nil)
            )
            // the next change of floor goes with you while you are on it
            if let i = labels.lastIndex(where: { $0.style == .next }), let step, let r = route, !firstPerson,
               StationLabels.manoeuvre(
                   r,
                   step: step,
                   in: plan.levels
               ) == step,
               let p = playing ? walker.simdPosition : follower.state.onWay && follower.state
                   .step == step ? youAt : nil
            { labels[i].at = p + V3(
                0,
                3.4,
                0
            ) }
        }
        let clip = StationCamera
            .projection(viewport, fov: fieldOfView, near: 0.1, far: 4000, shifted: !firstPerson) * camera.view,
            w = viewport.width, h = viewport.height
        let unit = 2 * tan(fieldOfView * .pi / 360) / h
        if labelsMoved {
            labelsMoved = false
            let eye = firstPerson, floor = camera.eye.y - Self.eyeHeight, dist = camera.distance,
                here = plan.place(camera.eye), level = eye ? plan.level(atSceneY: floor) : 0
            var aside: [Int: Float] = [:], foot: [Int: Float] = [:]
            let limits = StationLabels.limits(hasRoute: route != nil, focused: playing || eye, stepping: step != nil)
            var seen: [Int: StationLabels.Seen] = [:], behind: [Int] = []
            for (i, l) in labels.enumerated() where car.node.isHidden && l.priority >= limits.least {
                if eye, l.priority < 99,
                   abs(Float(l.z) * stretch - floor) > 2.8 || distance(camera.eye, l.at) > (l.near == nil ? 90 : 45)
                { continue }
                if !eye, let near = l.near, dist > near * 2.2 { continue }
                let c = clip * SIMD4(l.at, 1)
                guard c.w > 0.3 else { continue }
                let x = (c.x / c.w + 1) / 2 * w, y = (1 - c.y / c.w) / 2 * h
                guard x > -10, x < w + 10, y > viewport.top, y < h - viewport.bottom + 6 else { continue }
                if Float(l.z) * stretch > cutY || (l.priority < 80 && cutaway.takes(l.at - V3(0, 2, 0))) { continue }
                let p = picture(l)
                let half = p.width / 2 + 8, inside = half * 2 > w ? w / 2 : min(w - half, max(half, x))
                aside[i] = inside - x; foot[i] = y
                seen[i] = .init(x: inside, y: y, width: p.width, height: p.height)
                if eye, l.priority < 99 { behind.append(i) }
            }
            // (those that a wall hides)
            let hidden = plan.hidden(
                from: here,
                level: level,
                behind.map { (plan.place(labels[$0].at), labels[$0].room) }
            )
            for (i, isHidden) in zip(behind, hidden) where isHidden { seen[i] = nil }
            let shown = StationLabels.place(labels, most: limits.most, least: limits.least) { seen[$0] }
            for n in labelNodes.values { n.wanted = false }
            for i in shown.keys {
                let l = labels[i]
                if labelNodes[l] == nil {
                    let n = LabelNode(picture(l).geometry, order: 100 + l.priority)
                    n.node.simdPosition = l.at
                    signs.addChildNode(n.node)
                    labelNodes[l] = n
                    n.raised = foot[i]! - shown[i]!.y
                }
                labelNodes[l]!.wanted = true
                labelNodes[l]!.aside = aside[i] ?? 0
                labelNodes[l]!.raise = foot[i]! - shown[i]!.y
            }
        }
        // each faces the eye, at the size of a label on the screen, its foot on its place
        let m = camera.transform, right = simd_make_float3(m[0]), up = simd_make_float3(m[1]),
            back = simd_make_float3(m[2])
        var fading = false
        for (l, n) in labelNodes {
            let goal: Float = n.wanted ? 1 : 0
            if n.alpha != goal {
                n.alpha = still ? goal : n.alpha < goal ? min(goal, n.alpha + dt * 8) : max(goal, n.alpha - dt * 8)
                n.node.opacity = CGFloat(n.alpha)
                fading = true
                if n.alpha == 0 { n.node.removeFromParentNode(); labelNodes[l] = nil; continue }
            }
            if abs(n.raise - n.raised) >
                0.5 { n.raised += (n.raise - n.raised) * (still ? 1 : min(1, dt * 14)); fading = true }
            let depth = max(0.2, dot(camera.eye - l.at, back)), k = depth * unit, half = picture(l).height / 2 * k
            n.node.simdTransform = simd_float4x4(columns: (
                SIMD4(right * k, 0),
                SIMD4(up * k, 0),
                SIMD4(back * k, 0),
                SIMD4(l.at + up * (half + n.raised * k) + right * (n.aside * k), 1)
            ))
        }
        return fading
    }

    // MARK: - Fingers

    /// The traveller takes over: whatever moved by itself stops.
    func touched() {
        follower.manualAt = now
        touchedAt = now
        moved = true
        flight = nil; glide = nil
        if isPlaying { pause() }
        if following { setFollowing(false) }
    }
    func pan(from a: CGPoint, to b: CGPoint) {
        let p = SIMD2(Float(a.x), Float(a.y)), q = SIMD2(Float(b.x), Float(b.y))
        if firstPerson {
            // the picture moves with the finger: you turn the other way
            let k = 2 * tan(fieldOfView * .pi / 360) / viewport.height,
                yaw = atan2(heading.z, heading.x) - (q.x - p.x) * k, pitch = min(
                    1.2,
                    max(-1.2, asin(min(1, max(-1, heading.y))) + (q.y - p.y) * k)
                )
            heading = V3(cos(pitch) * cos(yaw), sin(pitch), cos(pitch) * sin(yaw))
            camera.target = camera.eye + heading * 0.6
        } else { camera.pan(from: p, to: q, in: viewport); hold() }
        labelsMoved = true
        wake?()
    }
    func thrown(_ v: CGPoint, at p: CGPoint) {
        guard !firstPerson, !still, hypot(v.x, v.y) > 120 else { return }
        glide = (SIMD2(Float(v.x), Float(v.y)), SIMD2(Float(p.x), Float(p.y)), now)
        wake?()
    }
    func zoom(_ k: CGFloat, at p: CGPoint) {
        guard !firstPerson else { return }
        camera.zoom(Float(k), at: SIMD2(Float(p.x), Float(p.y)), in: viewport)
        labelsMoved = true
        wake?()
    }
    func zoomed(_ k: Float, at p: CGPoint) {
        guard !firstPerson else { return }
        var c = camera
        c.zoom(k, at: SIMD2(Float(p.x), Float(p.y)), in: viewport)
        fly(to: c, seconds: 0.35)
        moved = true
    }
    func turn(_ a: CGFloat, about p: CGPoint) {
        guard !firstPerson else { return }
        camera.turn(Float(a), about: SIMD2(Float(p.x), Float(p.y)), in: viewport)
        labelsMoved = true
        wake?()
    }
    func tilt(_ points: CGFloat) {
        guard !firstPerson else { return }
        camera.tilt(Float(points) * 0.006)
        labelsMoved = true
        wake?()
    }
}
