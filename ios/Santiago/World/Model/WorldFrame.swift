import CoreGraphics
import CoreLocation
import Foundation
import simd

/// What MapLibre says of its camera for one frame.
nonisolated struct MapCamera: Sendable, Equatable {
    var middle: CLLocationCoordinate2D
    /// Of 512-point tiles, as MapLibre counts.
    var zoom: Double
    /// Degrees.
    var pitch: Double, bearing: Double, fieldOfView: Double
    /// Degrees MapLibre's camera sees from the top of the map to its bottom.
    static let view = 36.86989764584402
    /// Points.
    var size: CGSize
    /// From the world's points (512·2^zoom round the earth, y to the south) and metres of height to clip space.
    var projection: simd_double4x4

    static func == (a: Self, b: Self) -> Bool {
        a.middle.latitude == b.middle.latitude && a.middle.longitude == b.middle.longitude && a.zoom == b.zoom && a.pitch == b.pitch
            && a.bearing == b.bearing && a.size == b.size && a.projection == b.projection
    }

    /// The camera MapLibre makes of the same numbers, without one: for tests.
    init(middle: CLLocationCoordinate2D, zoom: Double, pitch: Double, bearing: Double, fieldOfView: Double = MapCamera.view, size: CGSize) {
        (self.middle, self.zoom, self.pitch, self.bearing, self.fieldOfView, self.size) = (middle, zoom, pitch, bearing, fieldOfView, size)
        let f = 1 / tan(fieldOfView * .pi / 360), away = Double(size.height) / 2 * f, world = 512 * pow(2, zoom)
        let near = 1.0, far = away * 100, at = LocalFrame(middle)
        let lens = simd_double4x4(SIMD4(f * Double(size.height / size.width), 0, 0, 0), SIMD4(0, -f, 0, 0), SIMD4(0, 0, (far + near) / (near - far), -1), SIMD4(0, 0, 2 * far * near / (near - far), 0))
        func turn(_ degrees: Double, _ axis: SIMD3<Double>) -> simd_double4x4 { simd_double4x4(simd_quatd(angle: degrees * .pi / 180, axis: axis)) }
        func move(_ x: Double, _ y: Double, _ z: Double) -> simd_double4x4 { simd_double4x4(SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(x, y, z, 1)) }
        projection = lens * move(0, 0, -away) * turn(pitch, SIMD3(1, 0, 0)) * turn(-bearing, SIMD3(0, 0, 1)) * move(-at.x * world, -at.y * world, 0)
            * simd_double4x4(diagonal: SIMD4(1, 1, Self.pointsPerMetre(middle.latitude, zoom), 1))
    }

    init(middle: CLLocationCoordinate2D, zoom: Double, pitch: Double, bearing: Double, fieldOfView: Double, size: CGSize, projection: simd_double4x4) {
        (self.middle, self.zoom, self.pitch, self.bearing, self.fieldOfView, self.size, self.projection) = (middle, zoom, pitch, bearing, fieldOfView, size, projection)
    }

    /// Metres from the eye to the middle of the map.
    static func away(_ c: MapCamera) -> Double { Double(c.size.height) / 2 / tan(c.fieldOfView * .pi / 360) / pointsPerMetre(c.middle.latitude, c.zoom) }
    static func pointsPerMetre(_ latitude: Double, _ zoom: Double) -> Double { 512 * pow(2, zoom) / (LocalFrame.equatorM * cos(latitude * .pi / 180)) }
}

/// One frame of the world: where the camera is and what it sees.
///
/// Positions are metres east and north of an anchor near the camera (as Mercator's map has them at the anchor's latitude) and
/// up from the map's plane. They are doubles here. What goes to the graphics chip is measured from the eye (`place`), so
/// its small numbers are exact where one looks closely, and nothing there depends on the anchor.
///
/// A height above the sea stands `(height - shift) · rise` above the plane: `shift` is the land's in the middle of the map, and
/// `rise` lets the land and all that stands on it grow out of the flat map as it tilts.
nonisolated struct WorldFrame: Sendable {
    let anchor: LocalFrame
    /// The middle of the map.
    let middle: CLLocationCoordinate2D
    let shift: Double, rise: Double
    let eye: SIMD3<Double>, look: SIMD3<Double>
    /// From metres round the eye to clip space. Its depth is `near` / distance: 1 at the front, 0 infinitely far away.
    let clip: simd_float4x4
    let zoom: Double, pitch: Double, bearing: Double
    /// Points, and pixels a point.
    let size: CGSize, scale: Double
    /// Points something of one metre is wide, one metre away.
    let focal: Double
    /// Seconds, of the system's clock, and since the frame before.
    let time: Double, step: Double

    private let rows: (x: SIMD3<Double>, y: SIMD3<Double>, w: SIMD3<Double>)
    /// Precomputed frustum planes (`p`, `|p|`, and `dot(p, eye) + near`) so `sees`/`fullySees` run branch-free dot products without per-box plane math.
    private let p0: SIMD3<Double>, p1: SIMD3<Double>, p2: SIMD3<Double>, p3: SIMD3<Double>, p4: SIMD3<Double>
    private let ap0: SIMD3<Double>, ap1: SIMD3<Double>, ap2: SIMD3<Double>, ap3: SIMD3<Double>, ap4: SIMD3<Double>
    private let d0: Double, d1: Double, d2: Double, d3: Double, d4: Double

    /// Nothing nearer than this is drawn, metres.
    static let near = 1.0
    /// The tilt the world comes in at, still flat, and the one it stands at its full height at, degrees.
    static let flat = 2.0, risen = 15.0
    /// What the graphics chip gets of all heights at least: on a map that lies flat they still say what is above what (a deck above the tracks and its own underside, a roof above its
    /// floor), and `clipOf` lays it flat on the screen.
    static let least = 0.01
    /// `rise`, or `least`.
    var order: Double { max(rise, Self.least) }

    static func rise(pitch: Double) -> Double {
        let t = min(1, max(0, (pitch - flat) / (risen - flat)))
        return t * t * (3 - 2 * t)
    }

    /// - Parameters:
    ///   - shift: how high above the sea the map's plane is
    ///   - raised: how much higher than the map has it the eye is
    ///   - rise: nil: as the tilt says
    init(_ camera: MapCamera, anchor: LocalFrame, shift: Double, raised: Double = 0, rise: Double? = nil, scale: Double = 3, time: Double = 0, step: Double = 0) {
        self.anchor = anchor
        self.shift = shift
        self.rise = rise ?? Self.rise(pitch: camera.pitch)
        let world = 512 * pow(2, camera.zoom), points = world * anchor.metre
        let m = camera.projection * simd_double4x4(SIMD4(points, 0, 0, 0), SIMD4(0, -points, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(anchor.x * world, anchor.y * world, 0, 1))
        func row(_ i: Int) -> SIMD4<Double> { SIMD4(m[0][i], m[1][i], m[2][i], m[3][i]) }
        // The eye is where everything meets: x, y and w are all 0 there. (So whatever the map does to its view, edges set
        // aside for a sheet for one, is in it.) w is how far in front of the eye something is, in points: in metres from here on.
        let x = row(0) / points, y = row(1) / points, w = row(3) / points
        func xyz(_ v: SIMD4<Double>) -> SIMD3<Double> { SIMD3(v.x, v.y, v.z) }
        rows = (xyz(x), xyz(y), xyz(w))
        let from = simd_double3x3(rows: [rows.x, rows.y, rows.w]).inverse * SIMD3(-x.w, -y.w, -w.w)
        eye = SIMD3(from.x, from.y, from.z + raised)
        look = simd_normalize(rows.w)
        clip = simd_float4x4(rows: [SIMD4(SIMD3<Float>(rows.x), 0), SIMD4(SIMD3<Float>(rows.y), 0), SIMD4(0, 0, 0, Float(Self.near)), SIMD4(SIMD3<Float>(rows.w), 0)])
        p0 = rows.w; p1 = rows.w + rows.x; p2 = rows.w - rows.x; p3 = rows.w + rows.y; p4 = rows.w - rows.y
        ap0 = simd_abs(p0); ap1 = simd_abs(p1); ap2 = simd_abs(p2); ap3 = simd_abs(p3); ap4 = simd_abs(p4)
        d0 = simd_dot(p0, eye) + Self.near; d1 = simd_dot(p1, eye); d2 = simd_dot(p2, eye); d3 = simd_dot(p3, eye); d4 = simd_dot(p4, eye)
        middle = camera.middle
        (zoom, pitch, bearing, size, self.scale) = (camera.zoom, camera.pitch, camera.bearing, camera.size, scale)
        focal = Double(camera.size.height) / 2 / tan(camera.fieldOfView * .pi / 360)
        (self.time, self.step) = (time, step)
    }

    /// Copy with a lifted eye height without repeating the 3×3 matrix inversion.
    func withRaised(_ raised: Double) -> WorldFrame {
        guard raised != 0 else { return self }
        return WorldFrame(copying: self, eye: SIMD3(eye.x, eye.y, eye.z + raised))
    }

    private init(copying o: WorldFrame, eye: SIMD3<Double>) {
        anchor = o.anchor; middle = o.middle; shift = o.shift; rise = o.rise
        self.eye = eye; look = o.look; clip = o.clip
        zoom = o.zoom; pitch = o.pitch; bearing = o.bearing; size = o.size; scale = o.scale; focal = o.focal
        time = o.time; step = o.step; rows = o.rows
        p0 = o.p0; p1 = o.p1; p2 = o.p2; p3 = o.p3; p4 = o.p4
        ap0 = o.ap0; ap1 = o.ap1; ap2 = o.ap2; ap3 = o.ap3; ap4 = o.ap4
        d0 = simd_dot(p0, eye) + Self.near; d1 = simd_dot(p1, eye); d2 = simd_dot(p2, eye); d3 = simd_dot(p3, eye); d4 = simd_dot(p4, eye)
    }

    // MARK: For the graphics chip

    /// How something measured in metres round `f`, its heights counted from `height` above the sea, gets to the eye.
    func place(_ f: LocalFrame, height: Double = 0) -> WorldPlace {
        let at = SIMD2(f.x - anchor.x, anchor.y - f.y) / anchor.metre
        return WorldPlace(offset: SIMD3<Float>(SIMD3(at.x, at.y, (height - shift) * order) - eye), scale: Float(f.metre / anchor.metre), rise: Float(order))
    }

    // MARK: On the screen

    func metres(_ p: CLLocationCoordinate2D, height: Double) -> SIMD3<Double> {
        let m = anchor.metres(p)
        return SIMD3(m.x, m.y, up(height))
    }
    /// A height above the sea in the world.
    func up(_ height: Double) -> Double { (height - shift) * rise }

    /// Points from the top left; nil behind the camera.
    func point(_ p: SIMD3<Double>) -> CGPoint? {
        let d = p - eye, w = simd_dot(rows.w, d)
        guard w > Self.near else { return nil }
        return CGPoint(x: (simd_dot(rows.x, d) / w + 1) / 2 * Double(size.width), y: (1 - simd_dot(rows.y, d) / w) / 2 * Double(size.height))
    }

    /// Clip-space `(x, y, w)` relative to the eye, for fast near-plane clipping in `HorizonCull`.
    @inline(__always) func clipCoords(_ p: SIMD3<Double>) -> SIMD3<Double> {
        let d = p - eye
        return SIMD3(simd_dot(rows.x, d), simd_dot(rows.y, d), simd_dot(rows.w, d))
    }

    /// Points one metre at `p` is wide.
    func points(at p: SIMD3<Double>) -> Double { focal / max(Self.near, simd_dot(rows.w, p - eye)) }

    /// Whether a box may be on the screen: it is not when all of it is beyond one of the edges.
    @inline(__always) func sees(low: SIMD3<Double>, high: SIMD3<Double>) -> Bool {
        let c = (low + high) * 0.5, h = (high - low) * 0.5
        return simd_dot(p0, c) + simd_dot(ap0, h) > d0
            && simd_dot(p1, c) + simd_dot(ap1, h) > d1
            && simd_dot(p2, c) + simd_dot(ap2, h) > d2
            && simd_dot(p3, c) + simd_dot(ap3, h) > d3
            && simd_dot(p4, c) + simd_dot(ap4, h) > d4
    }

    /// Whether the entire box lies strictly inside all five frustum planes (no child or sub-part can be clipped).
    @inline(__always) func fullySees(low: SIMD3<Double>, high: SIMD3<Double>) -> Bool {
        let c = (low + high) * 0.5, h = (high - low) * 0.5
        return simd_dot(p0, c) - simd_dot(ap0, h) > d0
            && simd_dot(p1, c) - simd_dot(ap1, h) > d1
            && simd_dot(p2, c) - simd_dot(ap2, h) > d2
            && simd_dot(p3, c) - simd_dot(ap3, h) > d3
            && simd_dot(p4, c) - simd_dot(ap4, h) > d4
    }

    /// The ray from the eye through a point of the screen.
    func ray(_ p: CGPoint) -> SIMD3<Double> {
        let x = Double(p.x / size.width) * 2 - 1, y = 1 - Double(p.y / size.height) * 2
        return simd_normalize(simd_double3x3(rows: [rows.x, rows.y, rows.w]).inverse * SIMD3(x, y, 1))
    }

    /// Where the ray through a point of the screen meets the land; nil: the sky, or land that is not known.
    /// - Parameter land: its height above the sea
    func meet(_ p: CGPoint, reach: Double = 60_000, land: (CLLocationCoordinate2D) -> Double?) -> (place: CLLocationCoordinate2D, height: Double)? {
        let d = ray(p)
        /// How far above the land the ray is, `t` metres along.
        func above(_ t: Double) -> (gap: Double, place: CLLocationCoordinate2D, height: Double)? {
            let q = eye + d * t, place = anchor.place(SIMD2(q.x, q.y))
            return land(place).map { (q.z - up($0), place, $0) }
        }
        // In steps of the height left, as nothing rises that steeply, then halved down to a few centimetres.
        var t = 0.0, before = 0.0
        while t < reach {
            guard let a = above(t) else { return nil }
            if a.gap <= 0 {
                guard t > 0 else { return nil }
                var (low, high, out) = (before, t, a)
                while high - low > 0.02 {
                    guard let m = above((low + high) / 2) else { return nil }
                    if m.gap > 0 { low = (low + high) / 2 } else { (high, out) = ((low + high) / 2, m) }
                }
                return (out.place, out.height)
            }
            before = t
            t += max(t * 0.002 + 1, a.gap * 0.35)
            // (above the highest mountain and still going up)
            if d.z >= 0, a.gap > 5000 { return nil }
        }
        return nil
    }
}

/// How a tile's own metres get to the eye: `Place` in the shaders.
nonisolated struct WorldPlace {
    var offset: SIMD3<Float>, scale: Float, rise: Float
    /// For the part's own use.
    var a: Float = 0, b: Float = 0, c: Float = 0
    /// Explicit tail padding so `size == stride == sizeof(Place)` in Metal (48 B).
    var pad0: Float = 0, pad1: Float = 0, pad2: Float = 0
}

/// What the camera goes along with stands so high: the map's plane goes with that (`WorldAnchor.follow`).
nonisolated enum WorldLead: Sendable, Equatable {
    /// With nothing: the plane stands still while the map moves.
    case none
    /// Metres above the sea, as it is drawn: rails, a deck, a tunnel's floor.
    case at(Double)
    /// On the land in the middle of the map.
    case land
    /// Somewhere nobody knows the height of yet, as in a tunnel whose rails are still being read: the plane stays where it is.
    case unknown
}

/// The plane on its way with something that climbs and descends: with it on a steady climb, calm over bumps, and softly over to a height that is another at once (finer land has come, or its rails
/// are known now).
nonisolated private struct WorldRider {
    private var goal: Double, rate = 0.0, easing = Easing<SIMD2<Double>>(takes: WorldRider.over)
    /// Seconds it takes over to another height; and in which it knows how steeply it goes.
    private static let over = 1.2, learns = 0.5
    /// Metres a second no climb is faster than, not even a cable car's: more is another height at once.
    private static let fastest = 12.0

    init(from shift: Double, to height: Double) { goal = height; easing.left.x = shift - height }

    /// How far it still is from there, metres.
    var left: Double { abs(easing.left.x) }

    mutating func step(to height: Double, _ dt: Double) -> Double {
        guard dt > 1e-4 else { return goal + easing.left.x }
        let seen = (height - goal) / dt, was = rate
        if abs(seen) <= Self.fastest { rate += (seen - rate) * (1 - exp(-dt / Self.learns)) }
        easing.step(dt)
        easing.left.x += goal + was * dt - height
        easing.pace.x += was - rate
        goal = height
        return height + easing.left.x
    }
}

/// What stays from frame to frame: the anchor, and how high above the sea the map's plane is.
///
/// The land in the middle of the screen lies on the plane, so what one looks at is where the flat map has it. While a finger
/// moves the map the plane stands still, or the land would slip away under it. `rest` puts it right after that. While the camera
/// goes along with something the plane goes with the height of that (`follow`): left where it began, a climb of 300 m would take a
/// train out of the picture and bring the mountain up to the eye.
nonisolated struct WorldAnchor: Sendable {
    private(set) var frame: LocalFrame?
    private(set) var shift = 0.0, raised = 0.0
    private var known = false, place = CLLocationCoordinate2D()
    /// `from`: nil: nobody saw the world when it began.
    private var flight: (from: Double?, to: Double, over: CLLocationCoordinate2D?, began: Double, takes: Double, evenly: Bool)?
    private var due: Rest?
    /// How much of its height the world has, 0…1, besides what the tilt says: it grows out of a flat map that lies tilted already.
    var grown = 1.0
    private func rise(_ c: MapCamera) -> Double { grown * WorldFrame.rise(pitch: c.pitch) }
    /// What the camera goes along with, frame by frame.
    private(set) var lead = WorldLead.none
    private var rider: WorldRider?
    /// Nobody saw it for a while (`leap`).
    private var leaps = false
    /// What a camera that is sent on from second to second follows stands here, not in the middle of the map: a followed trip looks ahead.
    private var stand: CLLocationCoordinate2D?
    /// The height in the middle is not finely known yet: the plane goes along with what is known of it.
    private(set) var isLoose = true

    /// The anchor goes along when the map is this far away, metres.
    static let reach = 4000.0
    /// The eye stays this far above the land, metres.
    static let clearance = 15.0

    /// The same picture from a camera whose middle lies on the land.
    struct Rest: Sendable, Equatable {
        var latitude: Double, longitude: Double, zoom: Double, shift: Double
        var middle: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    }

    /// The camera goes somewhere: the plane goes from where it is to the land at the end in one curve, not over the land between, so that the
    /// place it goes to is in the middle there. In no time: at once.
    /// - Parameters:
    ///   - evenly: for a camera that follows, from second to second
    ///   - isShown: the world is seen. Else the plane is where it ends from the start (it may have been left kilometres higher or lower), and
    ///     goes along with what becomes known of the land there
    ///   - place: where it ends; evenly: where that stands which it follows, and the plane stays with the land there
    mutating func fly(to height: Double, at time: Double, takes: Double, evenly: Bool = false, isShown: Bool = true, over place: CLLocationCoordinate2D? = nil) {
        (rider, stand) = (nil, evenly ? place : nil)
        guard takes > 0 else { (shift, flight, due, isLoose, known) = (height, nil, nil, true, true); return }
        let isSeen = isShown && known
        flight = (isSeen ? shift : nil, height, place, time, takes, evenly)
        if !isSeen { (shift, due, known) = (height, nil, true) }
    }
    /// It goes somewhere, and how high the land is there is not known yet: the plane follows as that comes.
    mutating func lose() { (flight, due, stand, isLoose) = (nil, nil, nil, true) }

    /// The camera goes along with something in each frame, or (`none`) with nothing any more: then the plane stays where it is until `rest`.
    mutating func follow(_ l: WorldLead) {
        // (nor stays it with the land under what a camera followed from second to second)
        if l == .none, stand != nil { stop() }
        guard l != lead else { return }
        if lead == .none { (flight, due, stand, rider) = (nil, nil, nil, nil) }
        if l == .none { (rider, leaps, isLoose) = (nil, false, false) }
        lead = l
    }

    /// Nobody sees the world for a while: what it goes along with is somewhere else after that, and the plane is there with the next height that is known.
    mutating func leap() { leaps = lead != .none }

    /// Where the plane is, or is on its way to.
    var plane: Double { if case .at(let h) = lead { h } else { flight?.to ?? shift } }

    /// The flight was broken off: the plane stays where it is. `rest` puts it right once the finger is off.
    mutating func stop() { stand = nil; if flight != nil { (flight, isLoose) = (nil, false) } }

    /// - Parameter land: the height of the land at a place, metres above the sea; nil where it is not known yet
    /// - Parameter isClear: whether the land in the middle is known finely enough. Coarse land is off by hundreds of metres: from there the
    ///   plane follows as finer land comes, and only then it stands still
    /// - Parameter isShown: the world is seen: the plane does not jump then
    /// - Returns: the frame, and whether the plane is where it should be: otherwise another one has to follow
    mutating func frame(for camera: MapCamera, scale: Double, time: Double, step: Double, isClear: Bool = true, isShown: Bool = true, land: (CLLocationCoordinate2D) -> Double?) -> (WorldFrame, settled: Bool) {
        var at = frame ?? LocalFrame(camera.middle)
        if simd_length(at.metres(camera.middle)) > Self.reach { at = LocalFrame(camera.middle) }
        frame = at
        if let d = due {
            // (the map has gone where `rest` said: the plane goes with it, in the same frame)
            if abs(d.latitude - camera.middle.latitude) < 1e-7, abs(d.longitude - camera.middle.longitude) < 1e-7 { shift = d.shift; due = nil }
        }
        var stray = 0.0
        // As long as the world is flat nobody sees the plane move: it goes along. So it does with a leap to another place.
        let isFlat = WorldFrame.rise(pitch: camera.pitch) == 0, leapt = known && flight == nil && simd_length(LocalFrame(place).metres(camera.middle)) > 20_000
        if let f = flight {
            let t = min(1, max(0, (time - f.began) / f.takes))
            if let from = f.from { shift = from + (f.to - from) * (f.evenly ? t : t * t * (3 - 2 * t)) } else {
                let goal = f.over.flatMap(land) ?? f.to
                shift = isShown && !isFlat ? shift + (goal - shift) * (1 - exp(-min(step, 0.1) / 0.1)) : goal
            }
            if t >= 1 { (flight, isLoose) = (nil, true) }
        } else if lead != .none {
            let goal: Double? = switch lead { case .at(let h): h; case .land: land(camera.middle); default: nil }
            if let goal, goal.isFinite {
                // (nobody saw where it was: it is there at once)
                if isFlat || leapt || leaps || !known || !isShown || step == 0 || step >= 1 { (shift, known, rider, leaps) = (goal, true, WorldRider(from: goal, to: goal), false) } else {
                    var r = rider ?? WorldRider(from: shift, to: goal)
                    shift = r.step(to: goal, min(step, 0.1))
                    rider = r
                    // (while the camera moves the next frame comes by itself)
                    if place.latitude == camera.middle.latitude, place.longitude == camera.middle.longitude { stray = r.left }
                }
                isLoose = false
            }
        } else if let h = land(stand ?? camera.middle) {
            if isFlat { stand = nil }
            if leapt || !known || !isShown { isLoose = true }
            if isFlat || leapt || !known || !isShown { (shift, known) = (h, true) } else if isLoose { shift += (h - shift) * (1 - exp(-min(step, 0.1) / 0.1)) }
            stray = isLoose ? abs(h - shift) : 0
            if isClear, stray < 0.05 { isLoose = false }
        }
        place = camera.middle
        // The last resort, softly: out of the way of land that comes near, and back down more slowly; never inside it.
        let baseFrame = WorldFrame(camera, anchor: at, shift: shift, rise: rise(camera), scale: scale, time: time, step: step)
        let under = Self.under(baseFrame, land: land), room = Self.clearance * 0.8
        raised = max(under - room, raised + (under - raised) * (1 - exp(-min(step, 0.1) / (under > raised ? 0.08 : 0.4))))
        if under == 0, raised < 0.05 { raised = 0 }
        return (baseFrame.withRaised(raised), flight == nil && stray < 0.05 && abs(raised - under) < 0.05)
    }

    /// How far the eye would be inside the land with some room: only where `highest(…)` was not enough.
    private static func under(_ f: WorldFrame, land: (CLLocationCoordinate2D) -> Double?) -> Double {
        guard f.rise > 0, let h = land(f.anchor.place(SIMD2(f.eye.x, f.eye.y))) else { return 0 }
        return max(0, f.up(h) + clearance * f.rise - f.eye.z)
    }

    /// Once the map stands still: the point of the land in the middle of the screen becomes the map's middle, and the zoom and the
    /// plane go with it, so that the picture stays the same to the pixel. The caller moves the map there without an animation.
    /// - Returns: nil: it is right as it is, or the middle is sky
    mutating func rest(_ camera: MapCamera, land: (CLLocationCoordinate2D) -> Double?) -> Rest? {
        guard let at = frame, flight == nil, lead == .none, stand == nil, !isLoose, grown == 1, camera.pitch > WorldFrame.flat else { return nil }
        let f = WorldFrame(camera, anchor: at, shift: shift)
        // (the middle of the map, wherever on the screen edges set aside put it)
        guard let p = f.point(SIMD3(at.metres(camera.middle), 0)), let hit = f.meet(p, land: land) else { return nil }
        let on = SIMD3(at.metres(hit.place), f.up(hit.height)), old = SIMD3(at.metres(camera.middle), 0)
        let before = simd_length(old - f.eye), now = simd_length(on - f.eye)
        guard now > 20, simd_length(on - old) > 0.3 else { return nil }
        // As many points a metre as before, that much nearer or further, and in the map's measure at the new latitude.
        let zoom = camera.zoom + log2(before / now)
        let out = Rest(latitude: hit.place.latitude, longitude: hit.place.longitude, zoom: zoom, shift: hit.height)
        due = out
        return out
    }

    /// The most the map may tilt here for the eye to stay above the land, degrees.
    func highest(_ camera: MapCamera, most: Double = 60, land: (CLLocationCoordinate2D) -> Double?) -> Double {
        guard let at = frame else { return most }
        let middle = at.metres(camera.middle), b = camera.bearing * .pi / 180
        let away = Double(camera.size.height) / 2 / tan(camera.fieldOfView * .pi / 360) / (512 * pow(2, camera.zoom) * at.metre)
        func clears(_ pitch: Double) -> Bool {
            let p = pitch * .pi / 180, back = away * sin(p)
            guard let h = land(at.place(SIMD2(middle.x - sin(b) * back, middle.y - cos(b) * back))) else { return true }
            let rise = WorldFrame.rise(pitch: pitch)
            return away * cos(p) >= ((h - shift) + Self.clearance) * rise
        }
        // (from the top down: what lies behind a ridge does not count when the way there does not clear it)
        var free = WorldFrame.risen
        while free + 1 <= most, clears(free + 1) { free += 1 }
        return min(most, free)
    }

    /// How much further away than wished, in steps of zoom, a camera has to look at what it follows for its eye to be above the land: 0 nearly always. In a tunnel, or with a wall of rock behind
    /// it, it goes back along its own line of sight, so that the tilt stays and what is followed stays in the middle.
    /// - Parameters:
    ///   - shot: as it is wished
    ///   - height: points the map is high
    ///   - view: degrees it sees of them
    ///   - plane: how high above the sea that stands which it looks at, metres
    ///   - pace: where that goes, metres a second to the east and to the north: what comes in the next seconds counts already
    static func back(_ shot: MapShot, height: Double, view: Double = MapCamera.view, plane: Double, pace: SIMD2<Double> = .zero, land: (CLLocationCoordinate2D) -> Double?) -> Double {
        let p = shot.pitch * .pi / 180, b = shot.heading * .pi / 180, rise = WorldFrame.rise(pitch: shot.pitch), at = LocalFrame(shot.center)
        guard rise > 0, height > 0, view > 0, plane.isFinite, shot.zoom.isFinite else { return 0 }
        // (what stands still will be nowhere else; and the map goes no further away than it can)
        let times = simd_length_squared(pace) < 0.25 ? [0] : coming, most = min(furthest, max(0, shot.zoom - MapZoom.min))
        // (what the map really sees of its height; `MapZoom.distance` counts with less, as the web app does)
        let away = height / 2 / tan(view * .pi / 360) * MapZoom.metresPerPoint(zoom: shot.zoom, latitude: shot.center.latitude)
        func clears(_ steps: Double) -> Bool {
            let far = away * pow(2, steps), up = far * cos(p), eye = SIMD2(-sin(b), -cos(b)) * far * sin(p)
            // (near the ground, less: from there the houses are looked at from between them)
            let room = max(clearance, min(roomBehind, up / 4))
            return times.allSatisfy { t in land(at.place(eye + pace * t)).map { !$0.isFinite || up >= ($0 - plane + room) * rise } ?? true }
        }
        guard !clears(0) else { return 0 }
        var out = 0.25
        while out < most, !clears(out) { out += 0.25 }
        var low = out - 0.25
        for _ in 0..<4 { let m = (low + out) / 2; if clears(m) { out = m } else { low = m } }
        return min(out, most)
    }
    /// Seconds from now at which the land under the eye is looked at.
    private static let coming = [0.0, 1, 2, 3, 4]
    /// Metres it keeps above the land then, and the most steps of zoom it goes back.
    private static let roomBehind = 40.0, furthest = 5.0
}
