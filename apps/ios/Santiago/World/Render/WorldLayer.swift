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
    #if DEBUG
        /// When the world was done with its share of a frame, for `WorldStages`.
        private var prepared = 0.0
    #endif

    nonisolated override func preDraw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
        MainActor.assumeIsolated {
            guard let renderer, let commands = self.commandBuffer,
                  let size = mapView.backendResource().mtkView?.drawableSize else { return }
            #if DEBUG
                let began = CACurrentMediaTime()
                defer { WorldStages.took("prepare", since: began); prepared = CACurrentMediaTime() }
            #endif
            renderer.prepare(
                MapCamera(context),
                commands,
                pixels: SIMD2(Int(size.width), Int(size.height)),
                due: renderer.isBehind ? 1 / 60 : beat?.due ?? 1 / 60
            )
        }
    }

    nonisolated override func draw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
        MainActor.assumeIsolated {
            #if DEBUG
                // (in between MapLibre asks the system for the picture it draws into, and waits for it)
                if prepared > 0 { WorldStages.took("from prepare to the map's pass", since: prepared); prepared = 0 }
            #endif
            if let e = self.renderEncoder { renderer?.compose(e) }
        }
    }
}

extension MapCamera {
    init(_ context: MLNStyleLayerDrawingContext) {
        let m = context.projectionMatrix
        // (tilt and field of view come in radians, whatever MapLibre 7.1.0's header says; the direction in degrees)
        let degrees = 180 / Double.pi
        self.init(
            middle: context.centerCoordinate, zoom: context.zoomLevel, pitch: context.pitch * degrees,
            bearing: context.direction, fieldOfView: context.fieldOfView * degrees, size: context.size,
            projection: simd_double4x4(
                SIMD4(m.m00, m.m01, m.m02, m.m03),
                SIMD4(m.m10, m.m11, m.m12, m.m13),
                SIMD4(m.m20, m.m21, m.m22, m.m23),
                SIMD4(m.m30, m.m31, m.m32, m.m33)
            )
        )
    }
}

extension WorldLook {
    init(_ t: MapTheme) {
        self = t.dark ? .dark : .light
        (satellite, strong) = (t.satellite, t.strong)
    }
}

/// Right above the ground of the flat map: the world takes a picture of it there (`FlatSight`).
final class SightLayer: MLNCustomStyleLayer {
    weak var renderer: WorldRenderer?
    /// What it lies on (`WorldLook.ground`).
    var ground = 0

    nonisolated override func draw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
        MainActor.assumeIsolated {
            guard let renderer, let e = self.renderEncoder,
                  let size = mapView.backendResource().mtkView?.drawableSize else { return }
            renderer.take(e, pixels: SIMD2(Int(size.width), Int(size.height)), ground: ground)
        }
    }
}

/// How often the screen takes a new picture just now: not what it could do, but what the system grants (60 in Low Power Mode, on a warm phone, or
/// as it pleases). It listens only while the map is drawn.
@MainActor final class WorldBeat {
    private var link: CADisplayLink?, asked = 0.0, seconds: Double?
    /// Seconds between the frames the map's camera asks for while it moves by itself; 0: as many as the screen can.
    var pace: () -> Double = { 0 }

    /// Seconds from one picture to the next. Asked in every frame.
    var due: Double {
        asked = CACurrentMediaTime()
        link?.isPaused = false
        return Budget.due(screen: seconds, asked: pace())
    }

    init(rate: Int) {
        let l = CADisplayLink(target: Target { [weak self] in self?.tick($0) }, selector: #selector(Target.fire))
        l.preferredFrameRateRange = CAFrameRateRange(
            minimum: 60,
            maximum: Float(max(60, rate)),
            preferred: Float(max(60, rate))
        )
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
        init(_ run: @escaping (CADisplayLink) -> Void) {
            self.run = run
        }
        @objc func fire(_ l: CADisplayLink) {
            run(l)
        }
    }
}

/// The world in the app's map: what `MapHost` asks of it.
@MainActor final class WorldMap: MapWorld {
    let renderer: WorldRenderer
    let identifier = "world"
    private weak var host: MapHost?
    private weak var layerNow: WorldLayer?
    private let beat: WorldBeat
    private var watching: [any NSObjectProtocol] = []
    private let path = NWPathMonitor()
    private var isOffline = false, network: WorldDoor.Path?
    private let door: WorldDoor
    private let names = NamePart(), lines = LinePart(), traffic = TrafficPart(), levels = LevelPart()
    /// Nobody sees the map: the world asks for no frames, and for one when it is seen again.
    private var isCovered = false

    init?(_ host: MapHost, device: (any MTLDevice)?) {
        #if DEBUG
            // (`-santiago.map.slow 1.5`: each answer of the network comes so many seconds later)
            let late = UserDefaults.standard.double(forKey: "santiago.map.slow")
            let door = late > 0 ?
                WorldDoor { url in
                    try await Task.sleep(for: .seconds(late)); return try await MapFiles.shared.file(url)
                } :
                WorldDoor(MapFiles.shared.file)
        #else
            let door = WorldDoor(MapFiles.shared.file)
        #endif
        guard let device, let r = WorldRenderer(device: device, feed: TileFeed(fetch: door.fetch)) else { return nil }
        // (the map may not be in a window yet)
        let screen = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.screen }.first
        (self.host, renderer, self.door, beat) = (host, r, door, WorldBeat(rate: screen?.maximumFramesPerSecond ?? 60))
        themeChanged(host.theme)
        r.wantsFrame = { [weak self] in
            // (not from within a frame: the map would take it as part of this one)
            DispatchQueue.main.async { self?.asksForFrame() }
        }
        r.isHeld = { [weak host] in host?.isHeld ?? false }
        // (only the world the map has: one that was before it would hide what nobody shows again)
        r
            .covering = { [weak self, weak host] all in
                if let host, let self, host.world === self { host.showsFlat = !all }
            }
        r
            .naming = { [weak self, weak host] own in
                if let host, let self, host.world === self { host.showsFlatNames = !own }
            }
        r.heightsMoved = { [weak host] in DispatchQueue.main.async { host?.heightsChanged() } }
        rides.changed = { [weak host] in host?.heightsChanged() }
        hangs
            .changed = { [weak self, weak host] in
                host?.heightsChanged(); if self?.hasRopes == true { self?.shapesChanged() }
            }
        r.middleMoved = { [weak host] in DispatchQueue.main.async { host?.middleMoved() } }
        let center = NotificationCenter.default
        watching = [
            center
                .addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [
                    weak self,
                    weak r
                ] _ in MainActor.assumeIsolated { r?.watch?.warned(); r?.shrink(); self?.rides.clear() } },
            center
                .addObserver(forName: UIApplication.willResignActiveNotification, object: nil,
                             queue: .main)
                { [weak r] _ in
                    MainActor.assumeIsolated { r?.watch?.isAway = true }
                },
            center
                .addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [
                    weak self
                ] _ in
                    MainActor
                        .assumeIsolated {
                            self?.renderer.watch?.isAway = false; self?.renderer.isBack(at: CACurrentMediaTime()); self?
                                .asksForFrame()
                        }
                },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [
                weak self,
                weak r
            ] _ in MainActor.assumeIsolated { r?.context.feed.rest(); r?.shrink(); self?.rides.clear() } },
            center
                .addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil,
                             queue: .main)
                { [weak self] _ in
                    MainActor.assumeIsolated { self?.strain(); self?.renderer.watch?.heated() }
                },
            center.addObserver(
                forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak r] _ in MainActor.assumeIsolated { r?.context.isCalm = UIAccessibility.isReduceMotionEnabled } },
            center
                .addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.strain() }
                },
        ]
        // (out of a tunnel: what failed is asked for at once, not after its pause)
        path.pathUpdateHandler = { [weak self] p in
            let offline = p.status != .satisfied, path = WorldDoor.Path(
                isConstrained: p.isConstrained,
                isExpensive: p.isExpensive
            )
            Task { @MainActor [weak self] in self?.heard(offline, path) }
        }
        path.start(queue: .global(qos: .utility))
        strain()
        // (as much as it could the last time, and at first what any phone can)
        r.start(room: WorldDiary.last()?.room ?? Budget.light.calls)
        beat.pace = { [weak host] in host?.beat ?? 0 }
        let watch = WorldWatch()
        r.watch = watch
        watch.tooMuch = { [weak host] in
            #if DEBUG
                if DebugScene.requested != nil { return } // (pictures are taken on a Mac that has other things to do)
            #endif
            DispatchQueue.main.async { host?.model.giveUp3D() }
        }
        // (begun in the background, by a place or a notice, the app is ended without a word)
        watch.isAway = UIApplication.shared.applicationState == .background
        r.isBehind = host.model.isAway
        mayFetch()
        if !host.model.isAsleep { watch.wanted(CACurrentMediaTime()) }
        r.context.isCalm = UIAccessibility.isReduceMotionEnabled
        WorldParts.add(to: r, levels: levels)
        // (after the solid things and before the vehicles: seen through houses, not through a train)
        r.add(lines)
        r.add(traffic)
        traffic.blend = { [weak r] in r?.blend ?? 0 }
        traffic.gives = { [weak host] in host?.drivesChanged() }
        r.add(names)
        cover()
        Task { [weak self] in let t = await RailTunnels.loadHeights(); self?.tunnels = t }
        // (for the next start; not while the map is still being drawn for the first time)
        dated = Task(priority: .background) {
            guard (try? await Task.sleep(for: .seconds(20))) != nil else { return }
            await BuildingSets.ask(door.fetch)
            await DatedSet.askAll(door.fetch)
        }
    }

    private var dated: Task<Void, Never>?

    isolated deinit {
        dated?.cancel()
        renderer.end()
        watching.forEach(NotificationCenter.default.removeObserver)
        path.cancel()
    }

    private func cover() {
        guard let host else { return }
        let was = isCovered
        isCovered = withObservationTracking { host.model.isCovered } onChange: { [weak self] in
            // (it says so before the value is the new one)
            Task { @MainActor [weak self] in self?.cover() }
        }
        if was, !isCovered { asksForFrame() }
    }

    /// The one place for it. (None in the background: iOS ends an app whose graphics chip works there. What came meanwhile is drawn once it is in front again.)
    /// - Parameter always: the map asks, not the world: also while it is covered
    private func asksForFrame(always: Bool = false) {
        guard let host, !host.model.isBehind, always || !isCovered || renderer.isBehind else { return }
        asks += 1
        layerNow?.setNeedsDisplay()
    }
    /// For the tests.
    private(set) var asks = 0

    private func heard(_ offline: Bool, _ path: WorldDoor.Path) {
        (renderer.context.lean, network) = (path.isConstrained, path)
        mayFetch()
        if isOffline, !offline { renderer.context.feed.again() }
        isOffline = offline
    }

    /// (what failed at the closed door is asked for at once)
    private func mayFetch() {
        guard let model = host?.model else { return }
        if door
            .open(WorldDoor.isOpen(isAway: model.isAway, path: network, isUsed: model.usesMap))
        {
            renderer.context.feed.again()
        }
    }

    private func strain() {
        let p = ProcessInfo.processInfo
        renderer
            .strain(p.thermalState == .critical ? .much : p.thermalState == .serious || p
                .isLowPowerModeEnabled ? .some : .none)
    }

    func layer() -> MLNStyleLayer {
        let l = WorldLayer(identifier: identifier)
        (l.renderer, l.beat) = (renderer, beat)
        layerNow = l
        return l
    }

    func ground() -> MLNStyleLayer? {
        let l = SightLayer(identifier: identifier + "-sight")
        l.renderer = renderer
        if let host { l.ground = WorldLook(host.theme).ground }
        #if DEBUG && targetEnvironment(simulator)
            if let host { standIn = SightStandIn(
                beside: host.view.map,
                style: MapStyle(host.theme).json,
                ground: l.ground,
                sight: renderer.context.sight
            ) { [weak renderer] in renderer?.wantsFrame() } }
            renderer.takes = { [weak self] in self?.standIn?.follow() }
        #endif
        return l
    }
    #if DEBUG && targetEnvironment(simulator)
        private var standIn: SightStandIn?
    #endif
    func drawn(whole: Bool) {
        renderer.drawn(whole: whole)
    }
    var isSeen: Bool { renderer.blend > 0 }

    func land(at c: CLLocationCoordinate2D) -> Double? {
        renderer.context.height(at: c)
    }
    var landVersion: Int { renderer.context.ground?.version ?? 0 }

    /// For "Walk uphill" the land has to be known so exactly, metres: from level 16 on (0.8 m for 95 of 100 points; measured in four towns, no word was wrong with it).
    private static let hillError = 1.0
    /// By the land and the map tile that are here for the picture: nothing is loaded for it.
    func hill(of way: WalkParts) -> Task<WalkCues.Hill?, Never>? {
        guard let origin = way.coordinates.first, let ground = renderer.context.ground else { return nil }
        guard let key = NearStreets.key(origin), let plan = WalkCues.hillSamples(way) else { return Task { nil } }
        guard let tile = names.tile(key),
              plan.coverage.allSatisfy({ ground.off(at: $0).map { $0 <= Self.hillError } ?? false })
        else { return nil }
        let heights = ground.heights
        return Task.detached(priority: .utility) {
            WalkCues
                .hill(plan, height: { heights($0) }) {
                    VectorSource.tile(tile, names: ["transportation"]).map { NearStreets.pieces(
                        $0,
                        key
                    ) } ?? []
                }
        }
    }

    var standVersion: Int {
        landVersion &* 1024 &+ (renderer.context.rails?.railsVersion ?? 0) &* 16 &+ renderer.context
            .carriers &+ CablewayRopes.shared.version &* 512
    }
    var eye: (place: CLLocationCoordinate2D, height: Double)? {
        renderer.blend > 0 ? renderer.frame?.eyePlace : nil
    }
    func up(_ sea: Double) -> Double {
        renderer.blend > 0 ? renderer.frame
            .map { (sea - renderer.plane($0)) * $0.rise } ?? 0 : 0
    }

    /// (each who asks keeps a copy of its own: it remembers the portals)
    private var tunnels: TunnelHeights?
    func height(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, _ mode: Kante_V1_Mode, under: Bool) -> Double {
        guard renderer.blend > 0, let f = renderer.frame else { return 0 }
        return stand(at: c, toward: toward, mode, under: under).map { ($0.sea - renderer.plane(f)) * f.rise } ?? 0
    }
    func stand(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, _ mode: Kante_V1_Mode,
               under: Bool) -> (sea: Double, before: Float)?
    {
        let world = renderer.context, way: WorldWay? = switch mode {
        case .rail, .tram, .metro, .funicular, .rack: .rail
        case .boat, .cableway, .lift: nil
        default: .road
        }
        // (seen from so far that it is only a mark: how it hangs is `heights(of:near:)`'s)
        if mode == .cableway, let f = renderer.frame, let s = CablewayRopes.shared.stand(
            at: c,
            toward: toward,
            zoom: f.zoom,
            rise: f.rise,
            land: { world.height(at: c) }
        ) { return (s.sea, s.hangs == 1 ? 0 : world.before(at: c) * Float(1 - s.hangs)) }
        guard let way else { return world.height(at: c).map { ($0, world.before(at: c)) } }
        if under, way == .rail, let h = tunnels?.height(
            at: c,
            mode,
            version: landVersion,
            way: { world.way(at: $0, toward: $1, on: .rail)?.height }
        ) { return (h, 0) }
        return world.way(at: c, toward: toward, on: way).map { ($0.height, $0.before) }
    }

    func footings(at c: CLLocationCoordinate2D, toward: SIMD2<Double>) -> [Footing.Place] {
        let world = renderer.context
        var out: [Footing.Place] = []
        if let h = world.height(at: c) { out.append(.init(on: .land, sea: h, at: c)) }
        if let r = world.rails?.rail(at: c) { out.append(.init(on: .rails, way: .rail, sea: r.height, at: c)) }
        for way in [WorldWay.rail, .road, .path] {
            if let f = world.tunnels?.index?.floors.floor(at: c, toward: toward, on: way) { out.append(.init(
                on: .floor,
                way: way,
                sea: f,
                at: c
            )) }
            guard let d = world.decks?.deck(at: c, toward: toward, on: way)?.height else { continue }
            out.append(.init(
                on: .deck,
                way: way,
                sea: d,
                at: Self
                    .over(c, toward) { p in
                        world.decks?.deck(at: p, toward: .zero, on: way).map { abs($0.height - d) < 1.5 } ?? false
                    }
            ))
        }
        return out
    }
    /// The place itself, or the next one to its side that is on the deck.
    private static func over(
        _ c: CLLocationCoordinate2D,
        _ toward: SIMD2<Double>,
        _ isOn: (CLLocationCoordinate2D) -> Bool
    ) -> CLLocationCoordinate2D {
        guard toward != .zero, !isOn(c) else { return c }
        let side = simd_normalize(SIMD2(toward.y, -toward.x))
        for m in 1 ... 9 { for s in [Double(m), -Double(m)] {
            func at(_ m: Double) -> CLLocationCoordinate2D {
                LiveGeo.offset(c, east: side.x * m, north: side.y * m)
            }
            guard isOn(at(s)) else { continue }
            let further = at(s + (s < 0 ? -1 : 1))
            return isOn(further) ? further : at(s)
        } }
        return c
    }
    func height(along way: [CLLocationCoordinate2D], _ mode: Kante_V1_Mode, metres: Double,
                at c: CLLocationCoordinate2D) -> Double?
    {
        way.count > 1 ? lines.height(along: way, mode, metres: metres, land: renderer.context.height(at: c)) : nil
    }

    /// (built is not drawn: it comes into the picture together with the other parts, and until then the map goes on drawing the vehicles)
    private var draws: Bool { traffic.canDraw && renderer.parts.contains { $0 === traffic } }
    var drives: Double { draws ? traffic.share : 0 }
    var takes: Bool { draws && renderer.context.ground?.isThere == true }
    func drive(_ t: Traffic, now: Bool) {
        traffic.drive(t)
        if now, !isCovered, traffic.isNew, renderer.blend > 0 { asksForFrame() }
    }

    /// (made only while somebody sees the world)
    private let rides = WorldRides()
    func puts(first ride: RideWay?) {
        rides.first = ride
    }
    func awaits(_ ride: RideWay, near metres: Double) -> Bool {
        renderer.blend > 0 && ride.mode != .cableway && rides.awaits(ride, near: metres, renderer.context)
    }
    /// Those on ropes.
    private let hangs = CablewayRides()
    func heights(of ride: RideWay, near metres: Double) -> RideHeights? {
        guard renderer.blend > 0 else { return nil }
        guard ride.mode == .cableway else { return rides.heights(of: ride, near: metres, renderer.context) }
        return CablewayRopes.shared.index.flatMap { hangs.heights(
            of: ride,
            $0,
            over: renderer.context.ground.map { g in (g.version, { g.height(at: $0) }) }
        ) }
    }

    func isHidden(_ c: CLLocationCoordinate2D, above: Double) -> Bool {
        guard renderer.blend > 0, let f = renderer.frame else { return false }
        return f.hides(c, above: above) { renderer.context.height(at: $0) }
    }

    /// (the vehicles are the map's own still)
    var labels: [CGRect] { [] }
    func laidOut(_ signs: [WorldSign], reserved: [CGRect]) {
        if names.stand(
            beside: signs,
            labels: labels,
            reserved: reserved
        ), renderer.blend > 0 { asksForFrame(always: true) }
    }

    func place(under p: CGPoint) -> CLLocationCoordinate2D? {
        guard renderer.blend > 0, let f = renderer.frame else { return nil }
        return f.meet(p) { renderer.context.height(at: $0) }?.place
    }

    func rest() -> (center: CLLocationCoordinate2D, zoom: Double)? {
        guard renderer.blend == 1, let c = renderer.camera, let r = renderer.rest(c) else { return nil }
        return (r.middle, r.zoom)
    }

    func fly(to c: CLLocationCoordinate2D, takes: Double, evenly: Bool) {
        renderer.fly(
            to: c,
            takes: takes,
            evenly: evenly
        )
    }
    func asleep(_ now: Bool) {
        guard now else { asksForFrame(always: true); return }
        renderer.isBehind = false
        renderer.sleep()
        rides.clear()
    }
    func behind(_ now: Bool) {
        renderer.isBehind = now
        if !now { renderer.hurry() }
        mayFetch()
        asksForFrame(always: true)
    }
    var isWhole: Bool { renderer.isDone(alone: isOffline || !door.isOpen) }
    var isBare: Bool { renderer.isBare }
    func stop() {
        renderer.stop()
    }
    func goAlong(with lead: WorldLead) {
        renderer.follow(lead)
    }
    func leap() {
        renderer.leap()
    }
    func away(from shot: MapShot, pace: SIMD2<Double>) -> Double {
        guard renderer.blend > 0, let host else { return 0 }
        return WorldAnchor.back(
            shot,
            height: Double(host.view.bounds.height),
            view: renderer.camera?.fieldOfView ?? MapCamera.view,
            plane: renderer.plane(at: shot.center),
            pace: pace
        ) { renderer.context.foot(at: $0) }
    }

    var highestPitch: Double { renderer.camera.map(renderer.highest) ?? MapZoom.pitch }

    func themeChanged(_ t: MapTheme) {
        renderer.context.look = WorldLook(t)
        draw(t)
    }

    var heights: WorldHeights? { renderer.context.ground?.heights }
    func look(into scene: LevelScene?, floor: Int?) {
        levels.stand(scene)
        levels.show(floor)
        asksForFrame()
    }
    func opened(_ station: String, _ floor: Int) -> Double {
        levels.opened(station, floor)
    }

    func linesMoved() {
        if renderer.blend > 0, !isCovered { asksForFrame() }
    }

    func shapesChanged() {
        // (a map that stands still and has no room asks for it less and less often: something new does not wait for that)
        renderer.gpu.arena.pause = WorldArena.soonest
        if let host { draw(host.theme) }
    }

    /// The map's lines and the edges of its areas. (Not in the world: what fills an area, and tiles.)
    private func draw(_ t: MapTheme) {
        let ropes = CablewayRopes.shared.index
        hasRopes = host?.shapes.contains { $0.shape.on == .rope } == true
        var unknown: [[CLLocationCoordinate2D]] = [], own: [(line: Int, isClosed: Bool)] = [], journeys: Set<Int> = []
        lines.lines = (host?.shapes ?? []).flatMap { p -> [LinePart.Line] in
            let s = p.shape
            guard let c = s.stroke?.resolvedColor(with: t.traits) else { return [] }
            var (r, g, b, a) = (CGFloat(), CGFloat(), CGFloat(), CGFloat())
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            let ink = SIMD4(Float(r), Float(g), Float(b), Float(a * s.alpha))
            let paper = s.flows ? LinePart.paper(dark: t.dark, satellite: t.satellite) : nil
            func line(_ way: WorldLine, _ lift: Lift = .land) -> LinePart.Line {
                LinePart.Line(way: way) { [weak renderer = self.renderer] zoom in
                    let there = !s.zooms.contains(zoom) ? 0 : lift == .land ? 1 : Float(CablewayPart.line(
                        at: zoom,
                        isSlim: lift == .slim,
                        rise: renderer?.frame?.rise ?? 1
                    ))
                    return LinePart.Look(
                        colour: SIMD4(ink.x, ink.y, ink.z, ink.w * there),
                        width: s.width.value(at: zoom),
                        dash: s.dash,
                        isRound: s.cap == .round,
                        passed: s.passed?.now(renderer?.frame?.time ?? CACurrentMediaTime()),
                        pale: s.passed?.pale ?? 1,
                        paper: paper,
                        isEdge: s.isEdge,
                        piece: s.piece
                    )
                }
            }
            // (the way itself, not its drawn part: the dots stay where they are as one goes along it)
            // (what goes on a rope is drawn on it, wherever the timetable has its way)
            if case .line(let all) = s.geometry {
                var way = all
                if s.on == .rope, let ropes, case let path = EncodedPath(Polyline.encode(
                    all,
                    precision: Polyline.hopPrecision
                )), let hung = hangs.way(path, ropes) { way = hung; journeys.formUnion(hangs.lines(path)) }
                return [line(WorldLine(
                    ways: [way],
                    trim: s.trim,
                    tunnels: s.tunnels,
                    on: s.on,
                    heights: way.count == s.heights.count ? s.heights : [],
                    ride: s.ride,
                    plain: s.plain
                ))]
            }
            let ways = p.outline.rings.isEmpty ? p.outline.lines : p.outline.rings
            guard s.on == .rope, ropes != nil else { return [line(WorldLine(ways: ways))] }
            return Dictionary(grouping: ways) { way in
                guard let ends = Self.ends(way) else { return Lift.land }
                guard let known = lifts[ends] else { unknown.append(way); return .land }
                if let n = known.line { own.append((n, s.isClosed)) }
                return known.lift
            }.sorted { $0.key.rawValue < $1.key.rawValue }.map { line(WorldLine(ways: $0.value), $0.key) }
        }
        CablewayRopes.shared.lifts = CablewayRopes.lifts(own, along: journeys)
        if let ropes { look(for: unknown, ropes) }
        asksForFrame(always: true)
        guard ropes == nil, !isWaitingForRopes, hasRopes else { return }
        isWaitingForRopes = true
        Task { [weak self] in
            await CablewayRopes.shared.load()
            if CablewayRopes.shared.index != nil { self?.shapesChanged() }
        }
    }
    /// Whether the world has the ropes of a lift of the ski map, and whether these are thin ones; and which cableway it is, by the lift's two ends.
    private nonisolated enum Lift: Int { case land, rope, slim }
    private nonisolated struct Known { var lift: Lift, line: Int? }
    private var lifts: [SIMD4<Double>: Known] = [:], isLooking = false
    private nonisolated static func ends(_ way: [CLLocationCoordinate2D]) -> SIMD4<Double>? {
        way.first.flatMap { a in way.last.map { SIMD4(a.latitude, a.longitude, $0.latitude, $0.longitude) } }
    }
    /// Looks for the ropes of lifts, once for each and away from the main thread: from afar there are hundreds. Until it is known a lift's line lies on the land.
    private func look(for ways: [[CLLocationCoordinate2D]], _ ropes: CablewayIndex) {
        guard !ways.isEmpty, !isLooking else { return }
        isLooking = true
        Task { [weak self] in
            let found = await Self.found(ways, ropes)
            guard let self else { return }
            isLooking = false
            lifts.merge(found) { $1 }
            shapesChanged()
        }
    }
    @concurrent private nonisolated static func found(_ ways: [[CLLocationCoordinate2D]],
                                                      _ ropes: CablewayIndex) async -> [SIMD4<Double>: Known]
    {
        var out: [SIMD4<Double>: Known] = [:]
        for way in ways {
            guard let ends = ends(way) else { continue }
            let line = ropes.line(along: way)
            out[ends] = Known(
                lift: line.map { CablewayMesh.isSlim(ropes.file.lines[$0].kind) ? .slim : .rope } ?? .land,
                line: line
            )
        }
        return out
    }
    /// Some line of the map goes on a cableway; and the file with these is being read for it.
    private var hasRopes = false, isWaitingForRopes = false
}
