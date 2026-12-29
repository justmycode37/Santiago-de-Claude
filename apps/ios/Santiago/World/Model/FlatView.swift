import simd

/// Where the flat map's picture has each place of the ground: it was drawn with this camera, and all of it lies on the map's plane.
nonisolated struct FlatView: Sendable {
    /// From a place on Mercator's map (x, y, 1) to the place in the picture, 0…1 from the top left, times the third.
    private let from: simd_double3x3
    private let camera: MapCamera

    init(_ c: MapCamera) {
        camera = c
        let world = 512 * pow(2, c.zoom), p = c.projection
        func seen(_ v: SIMD4<Double>) -> SIMD3<Double> {
            SIMD3((v.x + v.w) / 2, (v.w - v.y) / 2, v.w)
        }
        from = simd_double3x3(seen(p.columns.0) * world, seen(p.columns.1) * world, seen(p.columns.3))
    }

    /// How far another camera is from this one: 0 is the same, from 1 on the picture says nothing any more (half a screen away, a zoom level, or turned as much).
    func away(_ now: MapCamera) -> Double {
        let a = LocalFrame(camera.middle), b = LocalFrame(now.middle), points = 512 * pow(2, max(camera.zoom, now.zoom))
        let turn = abs((now.bearing - camera.bearing).remainder(dividingBy: 360))
        return max(
            hypot(a.x - b.x, a.y - b.y) * points / (min(now.size.width, now.size.height) / 2),
            abs(now.zoom - camera.zoom),
            turn / 45,
            abs(now.pitch - camera.pitch) / 20
        )
    }

    /// The same for a frame's shaders, from metres round the eye (x, y, 1). How high something is does not count: it has the colour of the ground under it.
    func seen(from f: WorldFrame) -> simd_float3x3 {
        let m = f.anchor.metre, x = f.anchor.x + f.eye.x * m, y = f.anchor.y - f.eye.y * m
        let c = simd_double3x3(
            from.columns.0 * m,
            -from.columns.1 * m,
            from.columns.0 * x + from.columns.1 * y + from.columns.2
        )
        return simd_float3x3(SIMD3<Float>(c.columns.0), SIMD3<Float>(c.columns.1), SIMD3<Float>(c.columns.2))
    }
}
