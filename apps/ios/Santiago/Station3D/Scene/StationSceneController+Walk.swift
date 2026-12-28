import Foundation
import simd

/// Steps, the play-through and the walk at eye height.
extension StationSceneController {
    private static let chase: Float = 80, chasePitch: Float = 56 * .pi / 180, mostPitch: Float = 20 * .pi / 180

    var isPlaying: Bool { playing || stepper != nil }
    private func clamped(_ i: Int) -> Int {
        min((route?.steps.count ?? 1) - 1, max(0, i))
    }

    // MARK: - Asked for by the traveller

    /// Another way (or none), shown whole. Whoever turned to a step or a floor meanwhile, or asked for the walk at eye height,
    /// gets the new way there. `fly`: also when the traveller has moved the camera.
    func setRoute(_ r: Route?, fly: Bool = true) async {
        ask(for: r)
        if !wish.firstPerson {
            halt()
            goal = goal ?? .whole
            if fly { moved = false }
        }
        await rebuild()
    }

    /// Another way in place of this one: the view stays at the same spot (you turned the settings, the coach was chosen).
    func reaim(_ r: Route?) async {
        ask(for: r)
        await rebuild()
    }
    private func ask(for r: Route?) {
        wish.route = r
        wish.way += 1
        if r?.same ?? true { wish.firstPerson = false }
    }

    /// Where the traveller is, and what they look at.
    struct Spot {
        var step: Int?
        var mode: Mode
        var at: Station3D.XYL?
        /// Metres along the way, while it plays.
        var along: Double?
        var atEnd: Bool, playing: Bool, following: Bool, moved: Bool
        var camera: StationCamera
    }
    var spot: Spot {
        let r = route.flatMap { $0.same ? nil : $0 }, m = playing ? along : nil
        return Spot(
            step: step,
            mode: mode,
            at: r
                .flatMap { r in
                    step.flatMap { m.map(r.point) ?? (r.steps.indices.contains($0) ? r.points[r.steps[$0].from] : nil) }
                },
            along: m,
            atEnd: step != nil && step == r.map { $0.steps.count - 1 },
            playing: isPlaying,
            following: following,
            moved: moved,
            camera: camera
        )
    }

    /// A build is in its place: goes to what was asked for, else on from where the traveller was.
    func settle(_ was: Spot, newWay: Bool, newEye: Bool) {
        let goal = goal, plays = plays || was.playing, reframes = reframes
        (self.goal, self.plays, self.reframes) = (nil, false, false)
        if !newWay, !newEye, goal == nil {
            drawActive()
            if reframes, !moved, !firstPerson, !isPlaying, !following { reframe() } else { show() }
            return
        }
        quiet = true
        defer { quiet = false; changed() }
        halt()
        if newWay { follower.reset(); (step, mode) = (nil, .whole) }
        replayFix()
        if newEye, !firstPerson { leftEyeHeight() }
        switch goal {
        case .whole: whole()
        case .floor(let id): show(floor: id)
        case .you(let distance):
            stay(was, newWay: newWay)
            following = was.following
            aimAtYou(distance: distance)
            onUser?(follower.state, following)
            return
        case nil:
            stay(was, newWay: newWay)
            if plays { startPlaying() } else if was.following { setFollowing(true) }
        }
        if was.moved, !newEye, !firstPerson, !isPlaying, !following {
            // (moved by hand: it stays there)
            (camera, flight, moved) = (was.camera, nil, true)
        }
    }

    /// The same place on what is shown now: on another way the point of it that is nearest.
    private func stay(_ was: Spot, newWay: Bool) {
        guard let r = route, !r.same else { return whole() }
        if case .floor(let id) = was.mode, !firstPerson { return show(floor: id) }
        var to = (
            step: was.step,
            along: was.along,
            piece: was.along.map { m in r.dists.lastIndex { $0 <= m } ?? 0 } ?? 0
        )
        if newWay {
            to = (nil, nil, 0)
            if let at = was.at {
                var best = Double.infinity
                for k in r.points.indices.dropLast() {
                    let a = r.points[k], b = r.points[k + 1], t = Plane.along(at.xy, a.xy, b.xy)
                    let d = Plane
                        .length(a.xy + (b.xy - a.xy) * t, at.xy) + 30 *
                        abs(a.level + (b.level - a.level) * t - at.level)
                    // (where two pieces meet it is the later one: a step starts there)
                    if d <= best + 1e-6 { best = d; to = (nil, r.dists[k] + (r.dists[k + 1] - r.dists[k]) * t, k) }
                }
                to.step = was.atEnd ? r.steps.count - 1 : r.steps
                    .firstIndex { $0.from <= to.piece && to.piece < $0.to } ?? 0
            }
        }
        makePlay()
        guard let i = to.step.map(clamped) else { return firstPerson ? jump(to: 0) : whole() }
        if firstPerson { jump(to: i) } else { show(step: i) }
        let s = r.steps[i], span = r.dists[s.to] - r.dists[s.from]
        if let m = to.along, let pc = play?.piece(ofStep: i), span > 0, !was.atEnd {
            playT = pc.start + (pc.end - pc.start) * min(0.999, max(0, (m - r.dists[s.from]) / span))
            if firstPerson, let pose = play?.pose(at: playT) { aim(from: to.piece); look(from: eyePoint(place(pose))) }
        }
    }

    func go(to i: Int) {
        halt(); goal = nil; if firstPerson { jump(to: clamped(i)) } else { show(step: i) }
    }
    func next() {
        go(to: (step ?? -1) + 1)
    }
    func previous() {
        guard let step else { return }
        if firstPerson { if step > 0 { go(to: step - 1) } else { Task { await setFirstPerson(false) } } }
        else if step > 0 { go(to: step - 1) } else { showWhole() }
    }
    /// Back to what is shown, when the camera was moved away from it; else all of it.
    func recentre() {
        if moved { reset() } else { showWhole() }
    }
    func showWhole() {
        leaveEyeHeight(for: .whole)
    }
    func showFloor(_ id: Double?) {
        leaveEyeHeight(for: id.map { .floor($0) } ?? .whole)
    }
    private func leaveEyeHeight(for g: Goal) {
        halt()
        goal = firstPerson ? g : nil
        if !firstPerson { if case .floor(let id) = g { show(floor: id) } else { whole() } }
        guard wish.firstPerson else { return }
        wish.firstPerson = false
        Task { await rebuild() }
    }
    /// The whole station, not only what lies round the way.
    func setShowsAll(_ on: Bool) async {
        guard on != wish.showsAll else { return }
        wish.showsAll = on
        (reframes, moved) = (true, false)
        await rebuild()
    }
    func reset() {
        halt(); if firstPerson { jump(to: step ?? 0) } else { reframe() }
    }

    /// Everything that moves by itself stops.
    func halt() {
        follower.manualAt = now
        playing = false; playT = 0; plays = false
        setLift(nil)
        if following { setFollowing(false) }
        stepper?.cancel(); stepper = nil
        if !walker.isHidden { walker.isHidden = true; along = follower.along }
    }

    // MARK: - Playing

    func makePlay() {
        play = route.map { StationPlay($0, firstPerson: firstPerson, height: plan.z) }
    }

    func startPlaying() {
        guard let r = route, !r.same, !isPlaying else { return }
        goal = nil
        follower.manualAt = now
        if following { setFollowing(false) }
        if still {
            func go(_ i: Int) {
                if firstPerson { jump(to: i) } else { show(step: i) }
            }
            stepper = Task { [weak self] in
                while true {
                    try? await Task.sleep(for: .seconds(3.5))
                    guard let self, let r = self.route, !Task.isCancelled else { return }
                    let i = (self.step ?? -1) + 1
                    if i >= r.steps.count { break }
                    if self.firstPerson { self.jump(to: i) } else { self.show(step: i) }
                }
                self?.stepper = nil
                self?.changed()
            }
            if step == nil || step == r.steps.count - 1 { go(0) } else { changed() }
            return
        }
        makePlay()
        guard let play, !play.pieces.isEmpty else { return }
        let pc = step.flatMap { play.piece(ofStep: $0) },
            resumed = playT > 0 && playT < play.duration && pc.map { playT >= $0.start && playT < $0.end } ?? false
        if !resumed { playT = pc?.start ?? 0 }
        (playing, playLast, cueNext) = (true, now, true)
        flight = nil; glide = nil
        guard let p = play.pose(at: playT) else { return }
        if firstPerson {
            if !resumed, let pc = play.piece(ofStep: p.step) { aim(from: pc.first) }
        } else {
            walker.isHidden = false
            if let d = p.direction { heading = V3(Float(d.x), 0, Float(-d.y)) }
            let at = scenePlace(p)
            flight = (camera, StationCamera(eye: chasing(at), target: at), now, 0.65)
        }
        wake?()
    }

    func pause() {
        stepper?.cancel(); stepper = nil
        setLift(nil)
        guard playing else { return changed() }
        playing = false
        show(dirty: false)
    }

    private func chasing(_ p: V3) -> V3 {
        p - heading * (Self.chase * cos(Self.chasePitch)) + V3(
            0,
            Self.chase * sin(Self.chasePitch),
            0
        )
    }
    /// Where the walker is: on the smoothed way where it is walked.
    private func place(_ p: StationPlay.Pose) -> Station3D
        .XYL
    {
        route
            .map { $0.steps.indices.contains(p.step) && StationPlan.isWalk($0.steps[p.step].kind) } ?? false ? plan
            .smooth?
            .at(p.along) ?? p.point : p.point
    }
    private func scenePlace(_ p: StationPlay.Pose) -> V3 {
        plan.scene(place(p), lift: StationWayMesh.lift)
    }
    private func eyePoint(_ p: Station3D.XYL) -> V3 {
        plan.scene(p, lift: Self.eyeHeight)
    }

    /// The step shown changes while the camera goes on by itself.
    func cue(_ i: Int) {
        (step, mode) = (i, .step)
        cut(step: i)
        drawActive()
        show()
    }

    func playFrame(_ now: Double) {
        guard let play, let r = route else { playing = false; return }
        let dt = min(0.1, max(0, now - playLast))
        playLast = now
        playT = min(play.duration, playT + dt)
        guard let pose = play.pose(at: playT), r.steps.indices.contains(pose.step) else { playing = false; return }
        along = pose.along
        if pose.step != step || cueNext { cueNext = false; cue(pose.step) }
        else { labelsStale = labelsStale || Int(now * 2.5) != Int((now - dt) * 2.5) }
        if firstPerson {
            look(from: eyePoint(place(pose)), along: pose.along, inLift: pose.direction == nil, dt)
            let s = r.steps[pose.step]
            setLift(s.kind == .elevator ? s : nil, now: plan.level(ofHeight: plan.z(pose.point.level)))
        } else {
            if let d = pose.direction {
                let want = atan2(Float(-d.y), Float(d.x)), is0 = atan2(heading.z, heading.x),
                    a = is0 + StationCamera.wrap(want - is0) * min(
                        1,
                        Float(dt) * 3.5
                    )
                heading = V3(cos(a), 0, sin(a))
            }
            let p = scenePlace(pose)
            walker.simdPosition = p - V3(0, StationWayMesh.lift - 0.3, 0)
            walker.simdEulerAngles.y = atan2(-heading.z, heading.x)
            if flight == nil {
                let k = 1 - exp(-Float(dt) * 2.5)
                camera.target += (p - camera.target) * k
                camera.eye += (chasing(p) - camera.eye) * k
            }
        }
        guard playT >= play.duration else { return }
        (playing, playT, along) = (false, 0, nil)
        walker.isHidden = true
        if firstPerson {
            setLift(nil)
            facePlatform()
            look(from: camera.eye)
            cue(r.steps.count - 1)
        } else { show(step: r.steps.count - 1) }
    }

    // MARK: - Eye height

    /// The walk at eye height, or back to the view from above. `playing`: it walks on by itself once it is there.
    func setFirstPerson(_ on: Bool, playing: Bool = false) async {
        guard on != wish.firstPerson, !on || !(wish.route?.same ?? true) else { return }
        halt()
        (goal, plays, wish.firstPerson) = (nil, on && playing, on)
        await rebuild()
    }
    private func leftEyeHeight() {
        fieldOfView = StationCamera.fieldOfView
        camera = StationCamera(eye: camera.eye + V3(-18, 32, 16), target: camera.eye)
    }

    /// Puts you at the start of a step, facing the way it goes.
    func jump(to i: Int) {
        guard let r = route, r.steps.indices.contains(i) else { return }
        let s = r.steps[i],
            p = (StationPlan.isWalk(s.kind) ? plan.smooth?.at(r.dists[s.from]) : nil) ?? r.points[s.from]
        aim(from: s.from)
        playT = play?.piece(ofStep: i)?.start ?? 0
        setLift(s.kind == .elevator && stepper != nil ? s : nil, now: plan.levels.floor(of: s.level))
        look(from: eyePoint(p))
        cue(i)
    }
    private func aim(from k: Int) {
        guard let r = route else { return }
        let a = r.points[k]
        if let b = r.points.dropFirst(k + 1)
            .first(where: { hypot($0.x - a.x, $0.y - a.y) > 1 })
        { heading = normalize(V3(
            Float(b.x - a.x),
            0,
            Float(a.y - b.y)
        )) } else { facePlatform() }
    }
    func look(from eye: V3) {
        flight = nil
        camera = StationCamera(eye: eye, target: eye + heading * 0.6)
        labelsMoved = true
        wake?()
    }
    private func look(from eye: V3, along: Double, inLift: Bool, _ dt: Double) {
        guard let r = route else { return }
        let far = step.map { r.steps[$0].kind == .walk } ?? false
        var ahead: Station3D.XYL?
        if !inLift {
            // (not through a wall at a corner: nearer then)
            for l in far ? [7, 5, 3.5, 2.2] : [2.5] {
                let a = plan.smooth?.at(along + l) ?? r.point(at: along + l), here = plan.place(eye)
                ahead = a
                if a.level.rounded() != plan.level(atSceneY: eye.y - Self.eyeHeight) || !plan.wallBetween(
                    here,
                    a.xy,
                    level: a.level.rounded(),
                    whole: true
                ) { break }
            }
        }
        if let ahead {
            let want = plan.scene(ahead, lift: Self.eyeHeight) - eye, h = hypot(want.x, want.z)
            if h > 0.5 {
                let k = 1 - exp(-Float(dt) * 3.5), yaw0 = atan2(heading.z, heading.x), pitch0 = asin(min(
                    1,
                    max(-1, heading.y)
                ))
                let yaw = yaw0 + StationCamera.wrap(atan2(want.z, want.x) - yaw0) * k, pitch = pitch0 + (min(
                    Self.mostPitch,
                    max(-Self.mostPitch, atan2(want.y, h))
                ) - pitch0) * k
                heading = V3(cos(pitch) * cos(yaw), sin(pitch), cos(pitch) * sin(yaw))
            }
        }
        camera = StationCamera(eye: eye, target: eye + heading * 0.6)
        labelsMoved = true
    }
    /// At the end: towards your coach's door, else along the platform.
    private func facePlatform() {
        guard let e = route?.points.last else { return }
        if let d = trains.first(where: { $0.role == .board && $0.door != nil })?.door {
            let v = d.inside - e.xy, l = hypot(v.x, v.y)
            if l > 0.5 && l < 40 { heading = V3(Float(v.x / l), 0, Float(-v.y / l)); return }
        }
        let z = plan.z(e.level)
        var best = 25.0, dir: XY?
        for t in solid.tracks where abs(t.z - z) <= 2 {
            for (a, b) in zip(t.line, t.line.dropFirst()) {
                let d = Plane.distance(e.xy, a, b); if d < best && Plane.length(
                    a,
                    b
                ) > 0.01 { best = d; dir = (b - a) / Plane.length(a, b) }
            }
        }
        guard let dir else { return }
        let v = V3(Float(dir.x), 0, Float(-dir.y))
        heading = dot(v, heading) < 0 ? -v : v
    }

    private func setLift(_ s: StationRouter.Step?, now level: Double = 0) {
        let l = s.map { s -> Lift in let a = StationLabels.arrow(s, in: plan.levels); return Lift(
            arrow: a.isEmpty ? "↕" : a,
            now: plan.levels.tag(level),
            to: StationLabels.levelName(s.toLevel, plan.levels)
        ) }
        if firstPerson {
            if let l {
                if car.node.isHidden {
                    heading = normalize(V3(heading.x, 0, heading.z))
                    car.node.simdEulerAngles.y = atan2(-heading.z, heading.x)
                    car.node.isHidden = false
                    fieldOfView = StationCamera.liftFieldOfView
                }
                car.node.simdPosition = camera.eye - V3(0, Self.eyeHeight, 0)
                car.say("\(l.arrow) \(l.now)")
            } else if !car.node
                .isHidden { car.node.isHidden = true; fieldOfView = StationCamera.fieldOfView; labelsStale = true }
        }
        if l != lift { lift = l; changed() }
    }
}
