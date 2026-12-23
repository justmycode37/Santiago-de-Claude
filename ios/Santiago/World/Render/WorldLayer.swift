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
    weak var beat: WorldBeat?

    nonisolated override func preDraw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
        MainActor.assumeIsolated {
            guard let renderer, let commands = self.commandBuffer, let size = mapView.backendResource().mtkView?.drawableSize else { return }
            let m = context.projectionMatrix
            // (tilt and field of view come in radians, whatever MapLibre 7.1.0's header says; the direction in degrees)
            let degrees = 180 / Double.pi
            let camera = MapCamera(
                middle: context.centerCoordinate, zoom: context.zoomLevel, pitch: context.pitch * degrees, bearing: context.direction, fieldOfView: context.fieldOfView * degrees, size: context.size,
                projection: simd_double4x4(SIMD4(m.m00, m.m01, m.m02, m.m03), SIMD4(m.m10, m.m11, m.m12, m.m13), SIMD4(m.m20, m.m21, m.m22, m.m23), SIMD4(m.m30, m.m31, m.m32, m.m33)))
            renderer.prepare(camera, commands, pixels: SIMD2(Int(size.width), Int(size.height)), due: beat?.due ?? 1 / 60)
        }
    }

    nonisolated override func draw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
        MainActor.assumeIsolated { if let e = self.renderEncoder { renderer?.compose(e) } }
    }
}

/// How often the screen takes a new picture just now: not what it could do, but what the system grants (60 in Low Power Mode, on a warm phone, or
/// as it pleases). It listens only while the map is drawn.
final class WorldBeat {
    private var link: CADisplayLink?, asked = 0.0, seconds: Double?

    /// Seconds from one picture to the next. Asked in every frame.
    var due: Double {
        asked = CACurrentMediaTime()
        link?.isPaused = false
        return seconds ?? 1 / 60
    }

    init(rate: Int) {
        let l = CADisplayLink(target: Target { [weak self] in self?.tick($0) }, selector: #selector(Target.fire))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: Float(max(60, rate)), preferred: Float(max(60, rate)))
        l.isPaused = true
        l.add(to: .main, forMode: .common)
        link = l
    }
    isolated deinit { link?.invalidate() }

    private func tick(_ l: CADisplayLink) {
        let s = l.targetTimestamp - l.timestamp
        if s > 0.004, s < 0.1 { seconds = s }
        if CACurrentMediaTime() - asked > 0.5 { l.isPaused = true }
    }

    private final class Target: NSObject {
        private let run: (CADisplayLink) -> Void
        init(_ run: @escaping (CADisplayLink) -> Void) { self.run = run }
        @objc func fire(_ l: CADisplayLink) { run(l) }
    }
}

/// The world in the app's map: what `MapHost` asks of it.
final class WorldMap: MapWorld {
    let renderer: WorldRenderer
    let identifier = "world"
    private weak var host: MapHost?
    private weak var layerNow: WorldLayer?
    private let beat: WorldBeat
    private var watching: [any NSObjectProtocol] = []
    private let path = NWPathMonitor()
    private let prefetch: WorldPrefetch
    private var isOffline = false
    private let names = WorldNamesLayer(), lines = LinePart()
    /// Nobody sees the map: the world asks for no frames, and for one when it is seen again.
    private var isCovered = false

    init?(_ host: MapHost, device: (any MTLDevice)?) {
        guard let device, let r = WorldRenderer(device: device, feed: TileFeed()) else { return nil }
        // (the map may not be in a window yet)
        let screen = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.screen }.first
        (self.host, renderer, beat, prefetch) = (host, r, WorldBeat(rate: screen?.maximumFramesPerSecond ?? 60), WorldPrefetch(feed: r.context.feed))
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
            let offline = p.status != .satisfied, lean = p.isConstrained
            Task { @MainActor in self?.network(offline, lean) }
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
        watchFlatRest()
        // (saved Home and Work, once the first screen has settled; never in Low Data Mode)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self else { return }
            let saved = SavedPlaces()
            let places = [saved.get(.home), saved.get(.work)].compactMap { $0.map { CLLocationCoordinate2D(latitude: $0.p.lat, longitude: $0.p.lon) } }
            if !places.isEmpty { self.prefetch.setSaved(places) }
        }
        // (for the next start; not while the map is still being drawn for the first time)
        Task(priority: .background) {
            try? await Task.sleep(for: .seconds(20))
            await BuildingSets.ask(TileFeed.web)
            await DatedSet.askAll(TileFeed.web)
        }
    }

    isolated deinit {
        watching.forEach(NotificationCenter.default.removeObserver)
        path.cancel()
        prefetch.stop()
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

    private func watchFlatRest() {
        guard let host else { return }
        let viewport = withObservationTracking { host.model.viewport } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.watchFlatRest() }
        }
        if let v = viewport, !isCovered, v.pitch <= WorldFrame.flat, v.zoom >= 13.5 {
            prefetch.setFlatRest(v.center)
        } else {
            prefetch.setFlatRest(nil)
        }
    }

    private func network(_ offline: Bool, _ lean: Bool) {
        renderer.context.lean = lean
        renderer.context.feed.isConstrained = lean
        prefetch.setNetwork(offline: offline, lean: lean)
        if !offline, !lean, !WorldLoadMode.legacy { TileFeed.warmConnections() }
        if isOffline, !offline { renderer.context.feed.again() }
        isOffline = offline
    }

    private func strain() {
        let p = ProcessInfo.processInfo
        renderer.strain(p.thermalState == .critical ? .much : p.thermalState == .serious || p.isLowPowerModeEnabled ? .some : .none)
    }

    func layer() -> MLNStyleLayer {
        let l = WorldLayer(identifier: identifier)
        (l.renderer, l.beat) = (renderer, beat)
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

    func fly(to c: CLLocationCoordinate2D, takes: Double) {
        prefetch.setDestination(c)
        renderer.fly(to: c, takes: takes)
    }
    func stop() { renderer.stop() }

    var highestPitch: Double { renderer.camera.map(renderer.highest) ?? MapZoom.pitch }

    func themeChanged(_ t: MapTheme) {
        var look = t.dark ? WorldLook.dark : .light
        look.satellite = t.satellite
        renderer.context.look = look
        draw(t)
    }

    func shapesChanged() {
        guard let host else { return }
        draw(host.theme)
        var stops: [CLLocationCoordinate2D] = []
        for placed in host.shapes where placed.shape.band == .journey {
            if case let .line(coords) = placed.shape.geometry {
                if let first = coords.first { stops.append(first) }
                if let last = coords.last { stops.append(last) }
            }
        }
        prefetch.setJourneyStops(stops)
    }

    /// The map's lines and the edges of its areas. (Not in the world: what fills an area, and tiles.)
    private func draw(_ t: MapTheme) {
        lines.lines = (host?.shapes ?? []).compactMap { p in
            let s = p.shape, o = p.outline
            guard let c = s.stroke?.resolvedColor(with: t.traits) else { return nil }
            // (the way itself, not its drawn part: the dots stay where they are as one goes along it)
            var way = WorldLine(ways: o.rings.isEmpty ? o.lines : o.rings)
            if case .line(let all) = s.geometry { way = WorldLine(ways: [all], trim: s.trim, tunnels: s.tunnels, on: s.on) }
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
