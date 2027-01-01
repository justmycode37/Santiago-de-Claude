import CoreGraphics
import simd

/// ARKit's camera at one picture: where a point of its world lies on the screen that the picture fills. The sensor lies along the phone's
/// long side, with its left where the screen's top is; the camera looks along −z of its transform, with x to the right and y up in the picture.
nonisolated struct CameraLens: Sendable {
    let transform: simd_float4x4, intrinsics: simd_float3x3, resolution: CGSize

    /// Nil where the point lies behind the camera, or so near that it has no place in the picture. `scale`: points of the screen per metre there.
    func place(_ p: SIMD3<Float>, on screen: CGSize) -> (at: CGPoint, scale: Double)? {
        let c = transform.inverse * SIMD4(p, 1), deep = Double(-c.z)
        guard deep > 0.1, let fit = ScreenFit(
            picture: CGSize(width: resolution.height, height: resolution.width),
            screen: screen
        ) else { return nil }
        let f = Double(intrinsics[0][0])
        let x = f * Double(c.x) / deep + Double(intrinsics[2][0])
        let y = -Double(intrinsics[1][1]) * Double(c.y) / deep + Double(intrinsics[2][1])
        // (a quarter turn to the right, so that the picture stands upright)
        return (
            CGPoint(x: fit.x + (Double(resolution.height) - y) * fit.scale, y: fit.y + x * fit.scale),
            f * fit.scale / deep
        )
    }
}

/// Three chevrons lying on the ground ahead, one after the other, pointing the way.
nonisolated struct GroundArrow: Sendable {
    /// How far ahead the first one lies, how far apart they are and how far below the camera the ground is, metres.
    static let ahead: Float = 1.8, apart: Float = 0.75, down: Float = 1.25
    static let count = 3
    /// One of them in metres, the tip ahead.
    private static let outline: [SIMD2<Float>] = [
        [0, 0.28], [0.42, -0.1], [0.42, -0.32], [0, 0.06], [-0.42, -0.32], [-0.42, -0.1],
    ]

    private(set) var position = SIMD3<Float>.zero
    /// Which way it points: degrees from north.
    private(set) var bearing: Double?

    /// Lies ahead of the camera on the way to go, about where the ground is.
    mutating func point(_ to: Double?, from camera: simd_float4x4) {
        guard let to else { bearing = nil; return }
        let θ = Float(to * .pi / 180), p = camera.columns.3
        let at = SIMD3(p.x + Self.ahead * sin(θ), p.y - Self.down, p.z - Self.ahead * cos(θ))
        // (eased, so that a fix a few metres off does not make it jump)
        if let old = bearing {
            position += (at - position) * 0.2
            bearing = old + GuidanceMath.turn(toward: to, from: old) * 0.2
        } else {
            position = at
            bearing = to
        }
    }

    /// The corners of chevron `i` (0: the nearest) in ARKit's world: x to the east, −z to the north.
    func corners(_ i: Int) -> [SIMD3<Float>] {
        guard let bearing else { return [] }
        let θ = Float(bearing * .pi / 180), ahead = SIMD3(sin(θ), 0, -cos(θ)), right = SIMD3(cos(θ), 0, sin(θ))
        return Self.outline.map { position + right * $0.x + ahead * ($0.y + Float(i) * Self.apart) }
    }

    /// Chevron `i` on the screen, and how wide its edge is there; nil while any of it lies behind the camera.
    func outline(_ i: Int, seen lens: CameraLens, on screen: CGSize) -> (path: CGPath, edge: Double)? {
        let places = corners(i).compactMap { lens.place($0, on: screen) }
        guard places.count == Self.outline.count else { return nil }
        let path = CGMutablePath()
        path.addLines(between: places.map(\.at))
        path.closeSubpath()
        return (path, 0.035 * places.map(\.scale).reduce(0, +) / Double(places.count))
    }
}
