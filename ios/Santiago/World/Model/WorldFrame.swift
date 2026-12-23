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
    /// Points.
    var size: CGSize
    /// From the world's points (512·2^zoom round the earth, y to the south) and metres of height to clip space.
    var projection: simd_double4x4

    static func == (a: Self, b: Self) -> Bool {
        a.middle.latitude == b.middle.latitude && a.middle.longitude == b.middle.longitude && a.zoom == b.zoom && a.pitch == b.pitch
            && a.bearing == b.bearing && a.size == b.size && a.projection == b.projection
    }

    /// The camera MapLibre makes of the same numbers, without one: for tests.
    init(middle: CLLocationCoordinate2D, zoom: Double, pitch: Double, bearing: Double, fieldOfView: Double = 36.86989764584402, size: CGSize) {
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

    static func pointsPerMetre(_ latitude: Double, _ zoom: Double) -> Double { 512 * pow(2, zoom) / (LocalFrame.equatorM * cos(latitude * .pi / 180)) }
}

/// One frame of the world: where the camera is and what it sees.
///
/// Positions are metres east and north of an anchor near the camera (as Mercator's map has them at the anchor's latitude) and
/// true metres above the sea. They are doubles here. What goes to the graphics chip is measured from the eye (`offset`), so
/// its small numbers are exact where one looks closely, and nothing there depends on the anchor.
nonisolated struct WorldFrame: Sendable {
    let anchor: LocalFrame
    /// The middle of the map as a place, and in the world: at the height of the land there.
    let place: CLLocationCoordinate2D, middle: SIMD3<Double>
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

    /// Nothing nearer than this is drawn, metres.
    static let near = 1.0

    /// - Parameters:
    ///   - ground: how high above the sea the map's plane is
    ///   - raised: how much higher than the map has it the eye is, to stay above the land
    init(_ camera: MapCamera, anchor: LocalFrame, ground: Double, raised: Double = 0, scale: Double = 3, time: Double = 0, step: Double = 0) {
        self.anchor = anchor
        let world = 512 * pow(2, camera.zoom), points = world * anchor.metre
        // From metres round the anchor, the height counted from the map's plane.
        let m = camera.projection * simd_double4x4(SIMD4(points, 0, 0, 0), SIMD4(0, -points, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(anchor.x * world, anchor.y * world, 0, 1))
        func row(_ i: Int) -> SIMD4<Double> { SIMD4(m[0][i], m[1][i], m[2][i], m[3][i]) }
        // The eye is where everything meets: x, y and w are all 0 there. (So whatever the map does to its view, edges set
        // aside for a sheet for one, is in it.) w is how far in front of the eye something is, in points: in metres from here on.
        let x = row(0) / points, y = row(1) / points, w = row(3) / points
        func xyz(_ v: SIMD4<Double>) -> SIMD3<Double> { SIMD3(v.x, v.y, v.z) }
        rows = (xyz(x), xyz(y), xyz(w))
        let solve = simd_double3x3(rows: [rows.x, rows.y, rows.w])
        let from = solve.inverse * SIMD3(-x.w, -y.w, -w.w)
        eye = SIMD3(from.x, from.y, from.z + ground + raised)
        look = simd_normalize(rows.w)
        clip = simd_float4x4(rows: [SIMD4(SIMD3<Float>(rows.x), 0), SIMD4(SIMD3<Float>(rows.y), 0), SIMD4(0, 0, 0, Float(Self.near)), SIMD4(SIMD3<Float>(rows.w), 0)])
        place = camera.middle
        let at = anchor.metres(camera.middle)
        middle = SIMD3(at.x, at.y, ground)
        (zoom, pitch, bearing, size, self.scale) = (camera.zoom, camera.pitch, camera.bearing, camera.size, scale)
        focal = Double(camera.size.height) / 2 / tan(camera.fieldOfView * .pi / 360)
        (self.time, self.step) = (time, step)
    }

    // MARK: For the graphics chip

    /// How something measured in metres round `f` (heights above `height`) gets to the eye: metres round `f` times `scale`
    /// (east and north only) plus `offset`. Heights are the same everywhere, so tiles of all sizes meet.
    func place(_ f: LocalFrame, height: Double = 0) -> (offset: SIMD3<Float>, scale: Float) {
        let at = SIMD2(f.x - anchor.x, anchor.y - f.y) / anchor.metre
        return (SIMD3<Float>(SIMD3(at.x, at.y, height) - eye), Float(f.metre / anchor.metre))
    }

    // MARK: On the screen

    func metres(_ p: CLLocationCoordinate2D, height: Double) -> SIMD3<Double> {
        let m = anchor.metres(p)
        return SIMD3(m.x, m.y, height)
    }

    /// Points from the top left; nil behind the camera.
    func point(_ p: SIMD3<Double>) -> CGPoint? {
        let d = p - eye, w = simd_dot(rows.w, d)
        guard w > Self.near else { return nil }
        return CGPoint(x: (simd_dot(rows.x, d) / w + 1) / 2 * Double(size.width), y: (1 - simd_dot(rows.y, d) / w) / 2 * Double(size.height))
    }

    /// Points one metre at `p` is wide.
    func points(at p: SIMD3<Double>) -> Double { focal / max(Self.near, simd_dot(rows.w, p - eye)) }

    /// Whether a box may be on the screen: it is not when all of it is beyond one of the edges.
    func sees(low: SIMD3<Double>, high: SIMD3<Double>) -> Bool {
        let c = (low + high) / 2 - eye, h = (high - low) / 2
        @inline(__always) func inside(_ n: SIMD3<Double>, _ d: Double) -> Bool { simd_dot(n, c) + simd_dot(simd_abs(n), h) > d }
        return inside(rows.w, Self.near) && inside(rows.w + rows.x, 0) && inside(rows.w - rows.x, 0) && inside(rows.w + rows.y, 0) && inside(rows.w - rows.y, 0)
    }

    /// The ray from the eye through a point of the screen.
    func ray(_ p: CGPoint) -> SIMD3<Double> {
        let x = Double(p.x / size.width) * 2 - 1, y = 1 - Double(p.y / size.height) * 2
        let d = simd_double3x3(rows: [rows.x, rows.y, rows.w]).inverse * SIMD3(x, y, 1)
        return simd_normalize(d)
    }
}

/// What stays from frame to frame: the anchor, and how high the land under the middle of the map is.
///
/// The map's own plane is at the height of the land in the middle of the screen, so what one looks at stays where the flat
/// map has it. That height is followed softly: over a cliff the world does not jump.
nonisolated struct WorldAnchor: Sendable {
    private(set) var frame: LocalFrame?
    private(set) var ground = 0.0, raised = 0.0
    private var place = CLLocationCoordinate2D()
    private var known = false

    /// The anchor goes along when the map is this far away, metres.
    static let reach = 4000.0
    /// The eye stays this far above the land, metres.
    static let clearance = 12.0

    /// - Parameters:
    ///   - land: the height of the land at a place, metres above the sea; nil where it is not known yet
    ///   - step: seconds since the last frame
    /// - Returns: the frame, and whether the heights are where they should be: otherwise another one has to follow
    mutating func frame(for camera: MapCamera, scale: Double, time: Double, step: Double, land: (CLLocationCoordinate2D) -> Double?) -> (WorldFrame, settled: Bool) {
        var at = frame ?? LocalFrame(camera.middle)
        if frame == nil || simd_length(at.metres(camera.middle)) > Self.reach { at = LocalFrame(camera.middle) }
        frame = at
        let soft = 1 - exp(-min(step, 0.1) / 0.12)
        if let h = land(camera.middle) {
            // (the first height known, and one after a leap to another place, is taken as it is)
            if !known || simd_length(LocalFrame(place).metres(camera.middle)) > 3000 { (ground, known) = (h, true) } else { ground += (h - ground) * soft }
            if abs(h - ground) < 0.05 { ground = h }
        }
        place = camera.middle
        var out = WorldFrame(camera, anchor: at, ground: ground, scale: scale, time: time, step: step)
        let below = land(at.place(SIMD2(out.eye.x, out.eye.y))).map { max(0, $0 + Self.clearance - out.eye.z) } ?? 0
        raised = below > raised ? below : raised + (below - raised) * soft
        if raised < 0.05 { raised = 0 }
        if raised > 0 { out = WorldFrame(camera, anchor: at, ground: ground, raised: raised, scale: scale, time: time, step: step) }
        let settled = land(camera.middle).map { abs($0 - ground) < 0.05 } ?? true
        return (out, settled && abs(raised - below) < 0.05)
    }
}
