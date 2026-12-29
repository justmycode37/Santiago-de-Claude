#if DEBUG && targetEnvironment(simulator)
    import MapLibre
    @preconcurrency import Metal
    import UIKit

    /// The simulator's chip cannot read in the map's pass what is drawn there (`FlatSight`). For pictures and films a second map does it: the same ground without lines and
    /// names, under the first one and with its camera, copied after each of its frames. It is one frame late, and its cost says nothing about a phone.
    @MainActor final class SightStandIn: NSObject, MLNMapViewDelegate {
        private let map: MLNMapView, sight: FlatSight, ground: Int
        private var look = Look(identifier: "stand-in")
        private weak var first: MLNMapView?
        /// The flat map's picture has come.
        private let came: () -> Void

        init?(beside first: MLNMapView, style: String, ground: Int, sight: FlatSight, came: @escaping () -> Void) {
            guard let under = first.superview else { return nil }
            // (as the map itself: it starts with nothing on it, or its style would be there before anybody could hear of it)
            map = MLNMapView(frame: first.frame, styleJSON: MapStyle.empty)
            (self.first, self.ground, self.sight, self.came) = (first, ground, sight, came)
            super.init()
            map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            map.automaticallyAdjustsContentInset = false
            map.isUserInteractionEnabled = false
            map.accessibilityElementsHidden = true
            (map.showsLogoView, map.showsAttributionButton, map.showsCompassView) = (false, false, false)
            (map.minimumZoomLevel, map.maximumZoomLevel, map.maximumPitch) = (
                first.minimumZoomLevel,
                first.maximumZoomLevel,
                first.maximumPitch
            )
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
            look.isAlong = true
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            let all = style.layers, over = MapStyle.overGround(all)
            for l in all[(all.firstIndex { $0 === over } ?? all.count)...] { style.removeLayer(l) }
            // (the first map may have drawn before this one's style was there, and stand still by now)
            let isAlong = look.isAlong
            look = Look(identifier: "stand-in")
            look.isAlong = isAlong
            look.done = { [weak self] in self?.copied($0, $1, isWhole: $2) }
            style.addLayer(look)
            WorldStages.reach("stand-in's style", !all.isEmpty)
        }
        func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) {
            look.frame?.isWhole = fullyRendered
        }

        private func copied(_ picture: any MTLTexture, _ camera: MapCamera, isWhole: Bool) {
            WorldStages.reach("stand-in's picture")
            sight.stand(in: picture, camera, isWhole: isWhole, ground: ground)
            came()
        }

        private final class Look: MLNCustomStyleLayer {
            /// Whether all tiles were there in a frame: known when it has been drawn, long before its picture is copied.
            final class Frame { var isWhole = false }
            private(set) var frame: Frame?
            /// It has the first map's camera. (Before that it looks at the sea, where no tile is missing.)
            var isAlong = false
            var done: (any MTLTexture, MapCamera, Bool) -> Void = { _, _, _ in }
            /// In turn: one is being written while the world still reads the one before.
            private var copies: [any MTLTexture] = [], turn = 0, queue: (any MTLCommandQueue)?

            nonisolated override func preDraw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
                MainActor.assumeIsolated {
                    guard let view = mapView.backendResource().mtkView,
                          let commands = self.commandBuffer else { return }
                    let frame = Frame()
                    self.frame = frame
                    view.framebufferOnly = false
                    let began = CACurrentMediaTime()
                    guard isAlong, let shown = view.currentDrawable?.texture else { return }
                    WorldStages.took("stand-in: waits for the screen's picture", since: began)
                    // (one from before that line cannot be copied: another frame, or a map that is whole would never tell)
                    guard !shown.isFramebufferOnly else { return mapView.triggerRepaint() }
                    let camera = MapCamera(context), device = commands.device
                    if queue == nil { queue = device.makeCommandQueue() }
                    if copies.first?.width != shown.width || copies.first?.height != shown.height {
                        let d = MTLTextureDescriptor.texture2DDescriptor(
                            pixelFormat: .bgra8Unorm,
                            width: shown.width,
                            height: shown.height,
                            mipmapped: true
                        )
                        d.usage = [.shaderRead, .renderTarget]
                        d.storageMode = .private
                        copies = (0 ..< 4).compactMap { _ in device.makeTexture(descriptor: d) }
                    }
                    guard copies.count == 4, let queue else { return }
                    turn = (turn + 1) % 4
                    let copy = copies[turn]
                    // (at once, on whatever thread that is: a few frames later the screen's picture is drawn over)
                    commands.addCompletedHandler { @Sendable [weak self] _ in
                        guard let c = queue.makeCommandBuffer(), let e = c.makeBlitCommandEncoder() else { return }
                        e.copy(
                            from: shown,
                            sourceSlice: 0,
                            sourceLevel: 0,
                            to: copy,
                            destinationSlice: 0,
                            destinationLevel: 0,
                            sliceCount: 1,
                            levelCount: 1
                        )
                        e.generateMipmaps(for: copy)
                        e.endEncoding()
                        c.addCompletedHandler { @Sendable [weak self] _ in Task { @MainActor [weak self] in self?.done(
                            copy,
                            camera,
                            frame.isWhole
                        ) } }
                        c.commit()
                    }
                }
            }
        }
    }
#endif
