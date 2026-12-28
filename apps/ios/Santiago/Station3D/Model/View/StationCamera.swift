import Foundation
import simd

/// The camera of the station view: where the eye is and what it looks at, with the arithmetic of framing, moving and
/// projecting (station3d-solid.ts `frame`, `flyTo`; the gestures are those of a map).
nonisolated struct StationCamera: Hashable, Sendable {
    typealias V3 = SIMD3<Float>
    var eye: V3
    var target: V3

    static let fieldOfView: Float = 38, liftFieldOfView: Float = 64
    static let nearest: Float = 15, farthest: Float = 1600

    /// What the view covers, in points; `top` and `bottom` are hidden by the controls and the card.
    struct Viewport: Hashable, Sendable {
        var width: Float = 1, height: Float = 1, top: Float = 0, bottom: Float = 0
        /// What the buttons at the right cover; negative: they are at the left.
        var right: Float = 0
        /// How many points the picture's middle lies above the view's.
        var shift: Float { ((min(bottom, height * 0.7) - min(top, height * 0.4)) / 2).rounded() }
        /// How many points it lies to the left of the view's.
        var aside: Float { right / 2 }
        var aspect: Float { width / max(1, height) }
    }

    var distance: Float { simd_distance(eye, target) }
    /// Radians round the upward axis: 0 looks north, clockwise.
    var yaw: Float { get { let d = target - eye; return atan2(d.x, -d.z) } }
    /// Radians down from level.
    var pitch: Float { let d = eye - target; return atan2(d.y, hypot(d.x, d.z)) }

    init(eye: V3, target: V3) {
        self.eye = eye; self.target = target
    }
    init(target: V3, distance: Float, yaw: Float, pitch: Float) {
        self.target = target
        eye = target + V3(-sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) * distance
    }

    // MARK: - Framing

    /// Shows all the points, as near as they fit between the controls and the card. `elev`: degrees above them; `azimuth`: degrees
    /// (where the eye is seen from), nil: across the line they make. `pad`: air round them.
    static func frame(_ pts: [V3], elev: Float = 42, azimuth: Float? = nil, pad: Float = 1.25,
                      in v: Viewport) -> StationCamera
    {
        guard let first = pts.first, let last = pts.last else { return .init(eye: V3(0, 60, 60), target: .zero) }
        let d = last - first, e = elev * .pi / 180
        let az = azimuth.map { $0 * .pi / 180 } ?? (hypot(d.x, d.z) > 2 ? atan2(d.x, d.z) + .pi / 2 : .pi / 4)
        let back = V3(cos(e) * sin(az), sin(e), cos(e) * cos(az)), right = V3(cos(az), 0, -sin(az)), up = cross(
            back,
            right
        )
        let seen = max(0.3, (v.height - v.top - v.bottom) / max(1, v.height)), ty = tan(fieldOfView * .pi / 360),
            tx = ty * v.aspect * 0.9 / pad * (1 - abs(v.right) / max(
                1,
                v.width
            ))
        let all = pts.map { V3(dot($0, right), dot($0, up), dot($0, back)) }
        // the two planes on each side that touch the points meet where the eye must be
        func fit(_ k: Int, _ t: Float) -> (centre: Float, eye: Float) {
            let hi = all.map { $0[k] + $0.z * t }.max()!, lo = all.map { $0[k] - $0.z * t }.min()!
            return ((hi + lo) / 2, (hi - lo) / 2 / t)
        }
        let x = fit(0, tx), y = fit(1, ty * seen / pad), depth = all.map(\.z),
            middle = (depth.min()! + depth.max()!) / 2
        // (never nearer than a room of 25 m)
        let dist = max(x.eye - middle, y.eye - middle, 25 * pad / (min(tx, ty * seen) * pad)),
            target = right * x.centre + up * y.centre + back * middle
        return .init(eye: target + back * dist, target: target)
    }

    /// The same, from the side that brings all of it nearest: turned by up to `most` degrees from `azimuth`, a little turn preferred.
    static func frame(_ pts: [V3], elev: Float, around azimuth: Float?, most: Float, pad: Float,
                      in v: Viewport) -> StationCamera
    {
        let az = azimuth ?? 45
        let turns = stride(from: -most, through: most, by: 15).sorted { abs($0) < abs($1) }
        let all = turns.map { t in (
            cost: Float(1) + abs(t) / 400,
            camera: frame(pts, elev: elev, azimuth: az + t, pad: pad, in: v)
        ) }
        return all.min { $0.camera.distance * $0.cost < $1.camera.distance * $1.cost }!.camera
    }

    /// Part of the way to another camera: round and in, not through the floor.
    func towards(_ o: StationCamera, _ k: Float) -> StationCamera {
        if k >= 1 { return o }
        let d0 = max(0.01, distance), d1 = max(0.01, o.distance)
        return .init(target: target + (o.target - target) * k, distance: exp(log(d0) + (log(d1) - log(d0)) * k),
                     yaw: yaw + Self.wrap(o.yaw - yaw) * k, pitch: pitch + (o.pitch - pitch) * k)
    }
    static func wrap(_ a: Float) -> Float {
        let d = fmod(a, 2 * .pi); return d > .pi ? d - 2 * .pi : d <= -.pi ? d + 2 *
            .pi : d
    }
    /// Slow at both ends.
    static func ease(_ k: Float) -> Float {
        k < 0.5 ? 2 * k * k : 1 - pow(-2 * k + 2, 2) / 2
    }

    // MARK: - Projection

    var view: simd_float4x4 {
        let z = simd_normalize(eye - target), x0 = simd_cross(V3(0, 1, 0), z),
            x = simd_length(x0) < 1e-5 ? V3(1, 0, 0) : simd_normalize(x0), y = simd_cross(
                z,
                x
            )
        return simd_float4x4(columns: (
            SIMD4(x.x, y.x, z.x, 0),
            SIMD4(x.y, y.y, z.y, 0),
            SIMD4(x.z, y.z, z.z, 0),
            SIMD4(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)
        ))
    }
    /// The camera's place and turn in the scene.
    var transform: simd_float4x4 { view.inverse }
    /// OpenGL's convention, as SceneKit takes it. `shifted`: the picture's middle moved up out of the card.
    static func projection(_ v: Viewport, fov: Float, near: Float, far: Float, shifted: Bool = true) -> simd_float4x4 {
        let f = 1 / tan(fov * .pi / 360)
        var m = simd_float4x4(0)
        m[0][0] = f / v.aspect; m[1][1] = f
        m[2] = SIMD4(
            shifted ? 2 * v.aside / max(1, v.width) : 0,
            shifted ? -2 * v.shift / max(1, v.height) : 0,
            -(far + near) / (far - near),
            -1
        )
        m[3][2] = -2 * far * near / (far - near)
        return m
    }

    /// A ray through a point of the view.
    func ray(_ x: Float, _ y: Float, in v: Viewport, fov: Float = fieldOfView) -> V3 {
        let t = tan(fov * .pi / 360), nx = (2 * x / v.width - 1 + 2 * v.aside / v.width) * t * v.aspect,
            ny = (1 - 2 * y / v.height - 2 * v.shift / v.height) * t, m = transform
        return simd_normalize(simd_make_float3(m[0]) * nx + simd_make_float3(m[1]) * ny - simd_make_float3(m[2]))
    }
    /// Where that ray meets the plane at the target's height; nil above the horizon.
    func ground(_ x: Float, _ y: Float, in v: Viewport) -> V3? {
        let r = ray(x, y, in: v)
        guard r.y < -0.02 else { return nil }
        let t = (target.y - eye.y) / r.y
        return t > 0 && t < Self.farthest * 4 ? eye + r * t : nil
    }

    // MARK: - Gestures

    /// The ground under the finger stays under it.
    mutating func pan(from a: SIMD2<Float>, to b: SIMD2<Float>, in v: Viewport) {
        guard let p = ground(a.x, a.y, in: v), let q = ground(b.x, b.y, in: v) else { return }
        var d = p - q
        d.y = 0
        let most = distance * 0.5, l = simd_length(d)
        if l > most { d *= most / l }
        eye += d; target += d
    }
    /// Nearer by `scale` (2: twice as near), the place under the fingers kept.
    mutating func zoom(_ scale: Float, at p: SIMD2<Float>, in v: Viewport) {
        let d = distance, to = min(Self.farthest, max(Self.nearest, d / max(0.05, scale))), k = to / d
        let g = ground(p.x, p.y, in: v) ?? target
        eye = g + (eye - g) * k
        target = g + (target - g) * k
    }
    /// Turned by an angle about the place under the fingers (radians, clockwise as seen from above).
    mutating func turn(_ a: Float, about p: SIMD2<Float>? = nil, in v: Viewport) {
        let g = p.flatMap { ground($0.x, $0.y, in: v) } ?? target, c = cos(a), s = sin(a)
        func r(_ q: V3) -> V3 {
            let d = q - g; return g + V3(d.x * c - d.z * s, d.y, d.x * s + d.z * c)
        }
        eye = r(eye); target = r(target)
    }
    /// Raised or lowered by radians, between nearly level and straight down.
    mutating func tilt(_ a: Float) {
        self = .init(target: target, distance: distance, yaw: yaw, pitch: min(1.5, max(0.09, pitch + a)))
    }
    /// Keeps what is looked at within the station.
    mutating func hold(in lo: V3, _ hi: V3) {
        let t = simd_clamp(target, V3(lo.x, -.infinity, lo.z), V3(hi.x, .infinity, hi.z)), d = t - target
        target += d; eye += d
    }
}
