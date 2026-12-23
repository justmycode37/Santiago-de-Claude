import CoreLocation
import MapLibre
import Metal
import MetalKit
import simd

/// The world as a layer of the map: the one place where it touches MapLibre. It draws on the main thread, as MapLibre does.
final class WorldLayer: MLNCustomStyleLayer {
    /// Kept outside: a style that is loaded again gets a new layer, and the world stays.
    @MainActor static var renderer: WorldRenderer?

    nonisolated override func didMove(to mapView: MLNMapView) {
        super.didMove(to: mapView)
        MainActor.assumeIsolated { Self.renderer?.wantsFrame = { [weak self] in
            // (not from within a frame: the map would take it as part of this one)
            DispatchQueue.main.async { self?.setNeedsDisplay() }
        } }
    }

    nonisolated override func preDraw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
        nonisolated(unsafe) let layer = self
        MainActor.assumeIsolated {
            guard let renderer = Self.renderer, let commands = layer.commandBuffer, let size = mapView.backendResource().mtkView?.drawableSize else { return }
            let m = context.projectionMatrix
            let camera = MapCamera(
                middle: context.centerCoordinate, zoom: context.zoomLevel, pitch: context.pitch, bearing: context.direction, fieldOfView: context.fieldOfView, size: context.size,
                projection: simd_double4x4(SIMD4(m.m00, m.m01, m.m02, m.m03), SIMD4(m.m10, m.m11, m.m12, m.m13), SIMD4(m.m20, m.m21, m.m22, m.m23), SIMD4(m.m30, m.m31, m.m32, m.m33)))
            let rate = mapView.window?.screen.maximumFramesPerSecond ?? 60
            renderer.prepare(camera, commands, pixels: SIMD2(Int(size.width), Int(size.height)), due: 1 / Double(rate))
        }
    }

    nonisolated override func draw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
        nonisolated(unsafe) let layer = self
        MainActor.assumeIsolated { if let e = layer.renderEncoder { Self.renderer?.compose(e) } }
    }
}
