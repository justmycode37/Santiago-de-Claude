#if DEBUG && targetEnvironment(simulator)
import MapLibre
@preconcurrency import Metal
import UIKit

/// The simulator's chip cannot read in the map's pass what is drawn there (`FlatSight`). For pictures and films a second map does it: the same ground without lines and
/// names, under the first one and with its camera, copied after each of its frames. It is one frame late, and its cost says nothing about a phone.
final class SightStandIn: NSObject, MLNMapViewDelegate {
    private let map: MLNMapView, sight: FlatSight
    private var look = Look(identifier: "stand-in")
    private weak var first: MLNMapView?
    /// The flat map's picture has come.
    private let came: () -> Void

    init?(beside first: MLNMapView, style: String, sight: FlatSight, came: @escaping () -> Void) {
        guard let under = first.superview else { return nil }
        // (as the map itself: it starts with nothing on it, or its style would be there before anybody could hear of it)
        map = MLNMapView(frame: first.frame, styleJSON: MapStyle.empty)
        (self.first, self.sight, self.came) = (first, sight, came)
        super.init()
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        map.automaticallyAdjustsContentInset = false
        map.isUserInteractionEnabled = false
        map.accessibilityElementsHidden = true
        (map.showsLogoView, map.showsAttributionButton, map.showsCompassView) = (false, false, false)
        (map.minimumZoomLevel, map.maximumZoomLevel, map.maximumPitch) = (first.minimumZoomLevel, first.maximumZoomLevel, first.maximumPitch)
        map.delegate = self
        under.insertSubview(map, at: 0)
        map.styleJSON = style
        sight.isStoodIn = true
    }
    isolated deinit { map.removeFromSuperview() }

    /// Before each frame of the first map.
    func follow() {
        guard let first else { return }
        if map.contentInset != first.contentInset { map.contentInset = first.contentInset }
        map.setCamera(first.camera, animated: false)
    }

    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
        let all = style.layers
        let from = all.firstIndex { $0.identifier == MapStyle.shapes || $0 is MLNSymbolStyleLayer } ?? all.count
        for l in all[from...] { style.removeLayer(l) }
        look = Look(identifier: "stand-in")
        look.done = { [weak self] in self?.copied($0, $1) }
        style.addLayer(look)
        WorldStages.reach("stand-in's style", from > 0)
    }
    func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) { look.isWhole = fullyRendered }

    private func copied(_ picture: any MTLTexture, _ camera: MapCamera) {
        WorldStages.reach("stand-in's picture")
        sight.stand(in: picture, camera, isWhole: look.isWhole)
        came()
    }

    private final class Look: MLNCustomStyleLayer {
        var done: (any MTLTexture, MapCamera) -> Void = { _, _ in }
        var isWhole = false
        private var copy: (any MTLTexture)?, queue: (any MTLCommandQueue)?

        nonisolated override func preDraw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
            MainActor.assumeIsolated {
                guard let view = mapView.backendResource().mtkView, let commands = self.commandBuffer else { return }
                view.framebufferOnly = false
                guard let shown = view.currentDrawable?.texture else { return }
                let camera = MapCamera(context), device = commands.device
                commands.addCompletedHandler { [weak self] _ in Task { @MainActor [weak self] in self?.take(shown, camera, device) } }
            }
        }

        private func take(_ shown: any MTLTexture, _ camera: MapCamera, _ device: any MTLDevice) {
            guard !shown.isFramebufferOnly else { return }
            if queue == nil { queue = device.makeCommandQueue() }
            if copy?.width != shown.width || copy?.height != shown.height {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: shown.width, height: shown.height, mipmapped: true)
                d.usage = [.shaderRead, .renderTarget]
                d.storageMode = .private
                copy = device.makeTexture(descriptor: d)
            }
            guard let copy, let commands = queue?.makeCommandBuffer(), let e = commands.makeBlitCommandEncoder() else { return }
            e.copy(from: shown, sourceSlice: 0, sourceLevel: 0, to: copy, destinationSlice: 0, destinationLevel: 0, sliceCount: 1, levelCount: 1)
            e.generateMipmaps(for: copy)
            e.endEncoding()
            commands.addCompletedHandler { [weak self] _ in Task { @MainActor [weak self] in self?.done(copy, camera) } }
            commands.commit()
        }
    }
}
#endif
