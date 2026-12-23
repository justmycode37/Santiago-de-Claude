import CoreLocation
import MapLibre
import Metal
import MetalKit
import Network
import simd

/// The world as a layer of the map: the one place where the drawing touches MapLibre. It draws on the main thread, as MapLibre does.
final class WorldLayer: MLNCustomStyleLayer {
    /// Kept outside: a change of style takes the layer with it, and the world stays.
    weak var renderer: WorldRenderer?

    nonisolated override func preDraw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
        MainActor.assumeIsolated {
            guard let renderer, let commands = self.commandBuffer, let size = mapView.backendResource().mtkView?.drawableSize else { return }
            let m = context.projectionMatrix
            // (tilt and field of view come in radians, whatever MapLibre 7.1.0's header says; the direction in degrees)
            let degrees = 180 / Double.pi
            let camera = MapCamera(
                middle: context.centerCoordinate, zoom: context.zoomLevel, pitch: context.pitch * degrees, bearing: context.direction, fieldOfView: context.fieldOfView * degrees, size: context.size,
                projection: simd_double4x4(SIMD4(m.m00, m.m01, m.m02, m.m03), SIMD4(m.m10, m.m11, m.m12, m.m13), SIMD4(m.m20, m.m21, m.m22, m.m23), SIMD4(m.m30, m.m31, m.m32, m.m33)))
            let rate = mapView.window?.screen.maximumFramesPerSecond ?? 60
            renderer.prepare(camera, commands, pixels: SIMD2(Int(size.width), Int(size.height)), due: 1 / Double(rate))
        }
    }

    nonisolated override func draw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
        MainActor.assumeIsolated { if let e = self.renderEncoder { renderer?.compose(e) } }
    }
}

/// The world in the app's map: what `MapHost` asks of it.
final class WorldMap: MapWorld {
    let renderer: WorldRenderer
    let identifier = "world"
    private weak var host: MapHost?
    private weak var layerNow: WorldLayer?
    private var watching: [any NSObjectProtocol] = []
    private let path = NWPathMonitor()
    private var isOffline = false
    private let names = WorldNamesLayer(), lines = LinePart()
    /// Nobody sees the map: the world asks for no frames, and for one when it is seen again.
    private var isCovered = false

    init?(_ host: MapHost, device: (any MTLDevice)?) {
        guard let device, let r = WorldRenderer(device: device, feed: TileFeed()) else { return nil }
        (self.host, renderer) = (host, r)
        themeChanged(host.theme)
        r.wantsFrame = { [weak self] in
            // (not from within a frame: the map would take it as part of this one)
            DispatchQueue.main.async { if let self, !self.isCovered { self.layerNow?.setNeedsDisplay() } }
        }
        r.covering = { [weak host] all in host?.showsFlat = !all }
        r.heightsMoved = { [weak host] in DispatchQueue.main.async { host?.heightsChanged() } }
        r.middleMoved = { [weak host] in DispatchQueue.main.async { host?.middleMoved() } }
        let center = NotificationCenter.default
        watching = [
            center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak r] _ in MainActor.assumeIsolated { r?.shrink() } },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak r] _ in MainActor.assumeIsolated { r?.shrink() } },
            center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.strain() } },
            center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.strain() } },
        ]
        // (out of a tunnel: what failed is asked for at once, not after its pause)
        path.pathUpdateHandler = { [weak self] p in
            let offline = p.status != .satisfied
            Task { @MainActor in self?.network(offline) }
        }
        path.start(queue: .global(qos: .utility))
        strain()
        WorldParts.add(to: r)
        // (after the solid things and before the vehicles: seen through houses, not through a train)
        r.add(lines)
        r.add(names.part)
        host.attach(names)
        r.showing = { [weak self] in self?.names.isShown = $0 }
        cover()
        // (for the next start; not while the map is still being drawn for the first time)
        Task(priority: .background) {
            try? await Task.sleep(for: .seconds(20))
            await BuildingSets.ask(TileFeed.web)
        }
    }

    isolated deinit {
        watching.forEach(NotificationCenter.default.removeObserver)
        path.cancel()
        host?.detach(names)
    }

    private func cover() {
        guard let host else { return }
        let was = isCovered
        isCovered = withObservationTracking { host.model.isCovered } onChange: { [weak self] in
            // (it says so before the value is the new one)
            Task { @MainActor [weak self] in self?.cover() }
        }
        if was, !isCovered { layerNow?.setNeedsDisplay() }
    }

    private func network(_ offline: Bool) {
        if isOffline, !offline { renderer.context.feed.again() }
        isOffline = offline
    }

    private func strain() {
        let p = ProcessInfo.processInfo
        renderer.strain(p.thermalState == .critical ? .much : p.thermalState == .serious || p.isLowPowerModeEnabled ? .some : .none)
    }

    func layer() -> MLNStyleLayer {
        let l = WorldLayer(identifier: identifier)
        l.renderer = renderer
        layerNow = l
        return l
    }

    func land(at c: CLLocationCoordinate2D) -> Double? { renderer.context.height(at: c) }
    var landVersion: Int { renderer.context.ground?.version ?? 0 }
    func up(_ sea: Double) -> Double { renderer.blend > 0 ? renderer.frame?.up(sea) ?? 0 : 0 }

    func isHidden(_ c: CLLocationCoordinate2D, above: Double) -> Bool {
        guard renderer.blend > 0, let f = renderer.frame else { return false }
        return f.hides(c, above: above) { renderer.context.height(at: $0) }
    }

    /// (the vehicles are the map's own still)
    var labels: [CGRect] { [] }

    func place(under p: CGPoint) -> CLLocationCoordinate2D? {
        guard renderer.blend > 0, let f = renderer.frame else { return nil }
        return f.meet(p) { renderer.context.height(at: $0) }?.place
    }

    func rest() -> (center: CLLocationCoordinate2D, zoom: Double)? {
        guard renderer.blend == 1, let c = renderer.camera, let r = renderer.rest(c) else { return nil }
        return (r.middle, r.zoom)
    }

    func fly(to c: CLLocationCoordinate2D, takes: Double) { renderer.fly(to: c, takes: takes) }

    var highestPitch: Double { renderer.camera.map(renderer.highest) ?? MapZoom.pitch }

    func themeChanged(_ t: MapTheme) {
        var look = t.dark ? WorldLook.dark : .light
        look.satellite = t.satellite
        renderer.context.look = look
        draw(t)
    }

    func shapesChanged() { if let host { draw(host.theme) } }

    /// The map's lines and the edges of its areas. (Not in the world: what fills an area, and tiles.)
    private func draw(_ t: MapTheme) {
        lines.lines = (host?.shapes ?? []).compactMap { p in
            let s = p.shape, o = p.outline
            guard let c = s.stroke?.resolvedColor(with: t.traits) else { return nil }
            // (the way itself, not its drawn part: the dots stay where they are as one goes along it)
            var way = WorldLine(ways: o.rings.isEmpty ? o.lines : o.rings)
            if case .line(let all) = s.geometry { way = WorldLine(ways: [all], trim: s.trim, tunnels: s.tunnels) }
            var (r, g, b, a) = (CGFloat(), CGFloat(), CGFloat(), CGFloat())
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            let ink = SIMD4(Float(r), Float(g), Float(b), Float(a * s.alpha))
            return LinePart.Line(way: way) { zoom in
                LinePart.Look(colour: s.zooms.contains(zoom) ? ink : SIMD4(ink.x, ink.y, ink.z, 0), width: s.width.value(at: zoom), dash: s.dash, isRound: s.cap == .round)
            }
        }
        layerNow?.setNeedsDisplay()
    }
}
