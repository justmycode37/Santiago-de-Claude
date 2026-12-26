import Foundation

/// The one owner of the map's camera: fingers move it, it runs on when they let go, and it goes where it is sent; as the web's map does it, frame by
/// frame (the handler manager and the camera of MapLibre GL JS, `Fixtures/map-tracks.json` is what they are held against). Seconds.
nonisolated struct MapSteer: Sendable {
    private(set) var eye: MapEye
    /// Reduce Motion: nothing runs on, and it is where it is sent at once.
    var isCalm = false
    private(set) var hand = MapHand()
    private(set) var glide: MapGlide?

    /// What the fingers did since the last frame, touch by touch, what of the map they have been moving, and when they last did something.
    private var waiting: (did: [(at: Double, change: MapHand.Change)], moved: Set<MapHand.Kind>, last: Double?) = ([], [], nil)
    private(set) var moving: Set<MapHand.Kind> = []
    /// What they began to move in the last step, also if they have let it go again since the one before.
    private(set) var began: Set<MapHand.Kind> = []
    /// How many of them dragged it last.
    private(set) var dragging = 0
    /// What they did in the last frames, for how it runs on.
    private var trail: [(at: Double, change: MapHand.Change)] = []

    init(_ eye: MapEye) { self.eye = eye }

    var isMoving: Bool { glide != nil || !moving.isEmpty || waiting.last != nil }
    /// Two fingers tilt it, and turn it.
    mutating func allow(tilting: Bool, turning: Bool) { (hand.tilts, hand.turns) = (tilting, turning) }

    // MARK: Fingers

    /// - Parameter fingers: all that are on the map now, in the order they came
    /// - Returns: two of them tapped: it goes a step out
    @discardableResult mutating func touch(_ phase: MapHand.Phase, _ fingers: [MapHand.Finger], at t: Double) -> Bool {
        let held = MapHand.Kind.allCases.filter(hand.holds), change = hand.touch(phase, fingers, at: t)
        if let p = change.tapped {
            drop()
            // (with the next frame, also where it is there at once)
            glide = MapGlide(eye, to: .init(zoom: eye.zoom - 1, around: eye.place(at: p)), at: t, takes: isCalm ? 0 : 0.3)
            return true
        }
        if change.isAny || held.contains(where: { !hand.holds($0) }) {
            if change.isAny || change.around != nil || change.pinch != nil { waiting.did.append((t, change)) }
            if change.zoom != nil { waiting.moved.insert(.zoom) }
            if change.drag != nil { waiting.moved.insert(.drag); dragging = fingers.count }
            if change.turn != nil { waiting.moved.insert(.turn) }
            if change.tilt != nil { waiting.moved.insert(.tilt) }
            waiting.last = t
        }
        if hand.holds || change.isAny { glide = nil }
        return false
    }

    /// They have nothing of it any more, whatever they do until they are lifted.
    mutating func drop() {
        hand.letGo()
        (waiting, moving, trail) = (([], [], nil), [], [])
    }

    // MARK: Frame by frame

    /// → whether the camera is somewhere else now
    @discardableResult mutating func step(to t: Double) -> Bool {
        let was = eye
        began = []
        if let last = waiting.last {
            let (did, moved, _) = waiting, change = did.reduce(into: MapHand.Change()) { $0.add($1.change) }
            waiting = ([], [], nil)
            if change.isAny {
                follow(change)
                for d in did { note(d.change, at: Self.seen(d.at, in: t)) }
            }
            let before = moving
            began = moved.subtracting(before)
            moving = before.union(moved).filter(hand.holds)
            if moving.isEmpty, !before.isEmpty || !moved.isEmpty { runOn(at: t, since: Self.seen(last, in: t)) }
        } else if let g = glide {
            eye = g.eye(eye, at: t)
            if t >= g.end { glide = nil }
        }
        return eye != was
    }

    /// The ground stays under the fingers.
    private mutating func follow(_ c: MapHand.Change) {
        glide = nil
        let at = c.pinch ?? c.around ?? eye.middle, isMiddle = Self.isSame(at, eye.middle), ground = isMiddle ? eye.place : eye.place(at: at - (c.drag ?? .zero))
        if let d = c.turn { eye.turn(to: eye.heading + d) }
        if let d = c.tilt { eye.tilt(to: eye.pitch + d) }
        if let d = c.zoom { eye.zoom(to: eye.zoom + d) }
        if !Self.isSame(at, eye.middle) { eye.put(ground, at: at) }
    }

    private static func isSame(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Bool { let d = a - b; return d.x * d.x + d.y * d.y < 1e-2 }

    // MARK: Running on

    /// Seconds a frame counts for how fast they were, and is kept.
    private static let window = 0.06, kept = 0.16

    /// The frame a touch belongs to: the one that shows it, as on the web. Where the app was busy and that came late, the one that would have been in time:
    /// touches that waited and come all at once were no faster for it.
    private static func seen(_ touch: Double, in frame: Double) -> Double { min(frame, touch + 1 / 60) }

    private mutating func note(_ c: MapHand.Change, at t: Double) {
        trail.removeAll { t - $0.at > Self.kept }
        if trail.last?.at == t { trail[trail.count - 1].change.add(c) } else { trail.append((t, c)) }
    }

    /// How far and how long something runs on that went `amount` in `time`: braked evenly.
    private static func run(_ amount: Double, in time: Double, brake: Double, most: Double) -> (amount: Double, takes: Double) {
        let linear = 0.3, speed = min(max(amount * linear / time, -most), most), takes = abs(speed) / (brake * linear)
        return (speed * takes / 2, takes)
    }

    /// - Parameter gone: when they let go
    private mutating func runOn(at t: Double, since gone: Double) {
        trail.removeAll { gone - $0.at > Self.kept }
        defer { trail = [] }
        var first = max(0, trail.count - 2)
        while first > 0, trail[first - 1].at >= gone - Self.window { first -= 1 }
        guard trail.count >= 2, !isCalm else { return }
        // (what the first did happened before it: it says only when it began)
        var sum = MapHand.Change(), around: SIMD2<Double>?, pinch: SIMD2<Double>?
        for s in trail[first...] { (around, pinch) = (s.change.around ?? around, s.change.pinch ?? pinch) }
        for s in trail[(first + 1)...] { sum.add(s.change) }
        let time = gone - trail[first].at
        guard sum.isAny, time > 0 else { return }

        var goal = MapGlide.Goal(), takes = 0.0, pace = MapGlide.Pace.curve(.thrown)
        func lasts(_ s: Double, _ p: MapGlide.Pace) { if takes < s { (takes, pace) = (s, p) } }
        // (there and back again: it goes nowhere)
        if let d = sum.drag, d != .zero {
            let long = (d.x * d.x + d.y * d.y).squareRoot(), r = Self.run(long, in: time, brake: 2500, most: 1400)
            // (never past the horizon: it would turn round there)
            (goal.place, goal.beside) = (eye.place, d / long * min(r.amount, eye.horizon * 0.75))
            lasts(r.takes, .curve(.thrown))
        }
        if let d = sum.zoom {
            let r = Self.run(d, in: time, brake: 20, most: 1400)
            goal.zoom = eye.zoom + r.amount
            lasts(r.takes, .curve(.thrown))
        }
        if let d = sum.turn {
            let speed = min(max(d / time, -1200), 1200), half = 0.14
            if abs(speed) >= 60 {
                let s = half * log2(abs(speed))
                goal.heading = eye.heading + min(max(speed * half / log(2) * (1 - exp2(-s / half)), -179), 179)
                lasts(s, .runsOut(half: half))
            }
        }
        if let d = sum.tilt {
            let r = Self.run(d, in: time, brake: 1000, most: 90)
            goal.pitch = eye.pitch + r.amount
            lasts(r.takes, .curve(.thrown))
        }
        guard takes > 0 else { return }
        if goal.zoom != nil || goal.heading != nil { goal.around = (pinch ?? around).map(eye.place(at:)) ?? eye.place }
        glide = MapGlide(eye, to: goal, at: t, takes: takes, pace: pace)
    }

    // MARK: Sent somewhere

    mutating func go(_ goal: MapGlide.Goal, at t: Double, takes: Double = MapGlide.usual, pace: MapGlide.Pace = .curve(.ease)) {
        send(MapGlide(eye, to: goal, at: t, takes: isCalm ? 0 : takes, pace: pace), at: t)
    }

    mutating func fly(_ goal: MapGlide.Goal, at t: Double, takes: Double? = nil, speed: Double = 1.2, most: Double = .infinity) {
        send(isCalm ? MapGlide(eye, to: goal, at: t, takes: 0) : MapGlide(flying: eye, to: goal, at: t, takes: takes, speed: speed, most: most), at: t)
    }

    private mutating func send(_ g: MapGlide, at t: Double) {
        glide = g
        if g.takes <= 0 { eye = g.eye(eye, at: t); glide = nil }
    }

    /// What it is on its way to is somewhere else now (the sheet moved meanwhile): there at the same moment.
    mutating func aim(_ goal: MapGlide.Goal) { glide = glide?.aimed(goal, land: eye.land) }

    /// It stands where it is.
    mutating func stop() { glide = nil }

    /// The map ends elsewhere: it is inside of that at once.
    mutating func set(land: GeoBox) { eye.set(land: land) }

    /// Somewhere else at once, or on another screen.
    mutating func put(_ e: MapEye) { (eye, glide) = (e, nil) }
}
