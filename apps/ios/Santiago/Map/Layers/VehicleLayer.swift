import CoreLocation
import OSLog
import UIKit

/// Who knows the vehicles (`LiveVehiclesStore`). The layer watches everything here but the clock.
protocol VehicleSource: AnyObject {
    var vehicles: [MapVehicle] { get }
    /// Where they are shown: the layer moves it on every frame, the source reads places from it.
    var layout: VehicleLayout { get }
    /// The engine's clock now (unix s).
    func engineNow() -> Double
    /// The one that is followed, or that you are on: nothing is drawn round it (up to version 15 a disc in the line's colour lay over it).
    var focusedVehicle: String? { get }
    /// The others step back from it: where somebody chose to follow it. Who is only on it sees them as ever.
    var stepsOthersBack: Bool { get }
    /// The one whose card is open: its badge has room first, and says where it goes.
    var openVehicle: String? { get }
    /// Shown however far the map is (a journey's own rides).
    var showsAtAnyZoom: Bool { get }
    /// The sectors of the platform a train is coming to.
    func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)]
    func vehicleTapped(_ id: String)
    /// Vehicles are drawn in this view: what lies under them may be looked for.
    func isSeen(_ view: LiveBox, _ camera: MapCameraFrame, clock: Double)
}

extension VehicleSource {
    var stepsOthersBack: Bool { focusedVehicle != nil }
    func isSeen(_: LiveBox, _: MapCameraFrame, clock _: Double) {}
}

/// Tells the map's engine where the vehicles are, which draws them. GroundView hosts VoiceOver only.
final class VehicleLayer: MapLayer {
    private let source: VehicleSource
    private var surface: MapSurface?
    private var ground: MapGround?
    private var link: CADisplayLink?
    /// Points a second: the one in the picture that goes the furthest on the screen.
    private var drawnAt = 0.0, fastest = 0.0
    /// The same of the one that is followed, or that you are on: only for it every frame is drawn, not for whatever else goes by.
    private var focusedGoes = 0.0
    private var spokenOnes: [String: SpokenVehicle] = [:], spokenOrder = SpokenOrder()
    private var drawnFrame: CFTimeInterval = -1
    private var active = true
    private var watches: [NSObjectProtocol] = []
    /// Where they lay when last worked out, and until when that is good enough: while the map moves, until one of them has
    /// gone half a point.
    private var placed: [VehicleLayout.Placed] = [], placedUntil = 0.0
    private static let signposts = OSSignposter(subsystem: "app.omniroute.santiago", category: "Vehicles")

    init(source: VehicleSource) {
        self.source = source
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.observe { [weak self] in
            guard let self else { return }
            _ = (
                source.vehicles.count,
                source.focusedVehicle,
                source.stepsOthersBack,
                source.openVehicle,
                source.showsAtAnyZoom,
                surface.isCovered
            )
            wake()
        }
        let center = NotificationCenter.default
        for (name, on) in [
            (UIApplication.didEnterBackgroundNotification, false),
            (UIApplication.willEnterForegroundNotification, true)
        ] {
            watches.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.active = on; self?.wake() }
            })
        }
        watches
            .append(center
                .addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.pace() }
                })
    }

    func detach() {
        watches.forEach(NotificationCenter.default.removeObserver)
        watches = []
        rest()
        surface = nil
    }

    func cameraMoved(_ camera: MapCameraFrame) {
        if link == nil { wake() }
        guard wanted else { rest(); return }
        guard surface?.isCovered == false else { return }
        draw()
        drawnFrame = CACurrentMediaTime()
    }
    func cameraSettled(_ viewport: MapViewport) {
        if let surface {
            let c = surface.camera, follows = surface.host.model.isFollowing ? source.focusedVehicle ?? "" : nil
            spokenOrder.rests(at: .init(
                center: c.center,
                zoom: c.zoom,
                heading: c.heading,
                pitch: c.pitch,
                metresPerPoint: c.metresPerPoint,
                follows: follows
            ))
        }
        wake()
        if link != nil { draw() }
    }

    func themeChanged(_ theme: MapTheme) {
        if link != nil { draw() }
    }

    // MARK: When to draw

    private var wanted: Bool {
        guard active, let surface, !source.vehicles.isEmpty else { return false }
        return surface.camera.zoom >= VehicleLook.minZoom || source.showsAtAnyZoom || source.focusedVehicle != nil
    }

    private func wake() {
        guard wanted, let surface else { rest(); return }
        if ground == nil {
            let g = surface.ground(band: .vehicles)
            g.elements = { [weak self] in self?.spoken(in: $0) ?? [] }
            ground = g
        }
        if link == nil {
            let l = CADisplayLink(target: Tick { [weak self] in self?.tick($0) }, selector: #selector(Tick.fire(_:)))
            l.add(to: .main, forMode: .common)
            link = l
            drawnAt = 0
            pace()
        }
        // (what is there stays: a strip of the map is seen above the sheet)
        if link?.isPaused != surface.isCovered { link?.isPaused = surface.isCovered }
    }

    private func pace() {
        let most: Float = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, most / 2), maximum: most, preferred: most)
    }

    /// Nothing to move: no display link, nothing on the map.
    private func rest() {
        if ground != nil { surface?.host.view.engine.update(channel: "vehicles", json: "{}") }
        link?.invalidate()
        link = nil
        spokenOnes = [:]
        spokenOrder = SpokenOrder()
        placed = []
        ground?.close()
        ground = nil
    }

    private final class Tick: NSObject {
        private let run: (CADisplayLink) -> Void
        init(_ run: @escaping (CADisplayLink) -> Void) {
            self.run = run
        }
        @objc func fire(_ l: CADisplayLink) {
            run(l)
        }
    }

    private func tick(_ l: CADisplayLink) {
        guard let surface else { return }
        let now = CACurrentMediaTime()
        // (while the map moves they are drawn with it: in between, they would be a frame ahead of it or behind)
        if now - drawnFrame < l.duration * 2.5 { return }
        guard VehicleLook.due(
            since: now - drawnAt,
            pointsPerSecond: fastest,
            tilted: surface.camera.pitch > 3,
            free: focusedGoes > 0 || isComing
        ) else { return }
        draw()
    }

    // MARK: Drawing

    /// One in the picture goes so many points a second.
    private func note(_ id: String, _ points: Double) {
        fastest = max(fastest, points)
        if id == source.focusedVehicle { focusedGoes = points }
    }

    private func draw() {
        guard let surface, let ground else { return }
        ground.recentre()
        let state = Self.signposts.beginInterval("draw"), start = CACurrentMediaTime()
        defer { Self.signposts.endInterval("draw", state) }
        drawnAt = start
        let camera = surface.camera, zoom = camera.zoom, screen = surface.bounds, list = source.vehicles,
            engine = surface.host.view.engine, isTilted = camera.pitch > 3, focus = source.focusedVehicle
        let wide = screen.insetBy(dx: -screen.width, dy: -screen.height)
        let model = surface.host.model
        // (the camera goes along with it: it is laid anew in every frame, however little it has gone)
        let led = !model.isFollowing ? nil : model.follows == .vehicle ? focus : model.carried?.vehicle
        // (tilted one sees further)
        let reach = 1.5 * hypot(screen.width, screen.height) * camera.metresPerPoint * (isTilted ? 3 : 1),
            isCalm = UIAccessibility.isReduceMotionEnabled
        MapCost.time("v step") {
            source.layout.step(list, at: source.engineNow(), clock: start, focus: focus,
                               view: LiveBox(round: camera.center, metres: reach), isCalm: isCalm)
        }
        source.isSeen(LiveBox(round: camera.center, metres: reach / 3), camera, clock: start)
        (fastest, focusedGoes, isComing) = (0, 0, false)
        let carried = surface.host.model.showsUser ? surface.host.model.carried : nil
        var picture = Picture(focus: focus, open: source.openVehicle, carried: carried?.vehicle,
                              aside: source.stepsOthersBack, anyZoom: source.showsAtAnyZoom, reduced: isCalm,
                              strong: surface.theme.strong)
        // (tilted, what is near goes further on the screen)
        let perMetre = (isTilted ? 2 : 1) / camera.metresPerPoint
        source.layout.drawsBodies = zoom >= VehicleLook.bodyZoom
        if zoom < VehicleLook.bodyZoom {
            placed = []
            let near = screen.insetBy(dx: -VehicleLook.edge, dy: -VehicleLook.edge), shown = source.layout.shown
            for v in list {
                guard let s = shown[v.id], let p = engine.spot(s.coordinate)?.at, near.contains(p) else { continue }
                note(v.id, s.speed * perMetre)
                picture.rows.append(row(v, s))
                isComing = isComing || s.change != nil
            }
        } else {
            if start >= placedUntil || placed.isEmpty {
                placed = MapCost.time("v place") {
                    source.layout.place(
                        list,
                        clock: start,
                        slack: surface.isMoving ? 0 : VehicleLook.step / perMetre,
                        exact: led ?? focus
                    ) { c, reach in
                        // (tilted, the middle of a long one may lie far below the screen, or behind the camera, and its front be in view)
                        if isTilted, LiveGeo.distM(c, camera.center) < reach + screen.height * camera.metresPerPoint {
                            return .yes
                        }
                        guard let p = engine.spot(c)?.at else { return .no }
                        let pad = VehicleLook.edge + reach / camera.metresPerPoint
                        return screen.insetBy(dx: -pad, dy: -pad).contains(p) ? .yes : wide.contains(p) ? .near : .no
                    }
                }
                let most = placed.reduce(0) { max($0, $1.speed) } * perMetre
                placedUntil = surface.isMoving ? start + min(0.05, 0.5 / max(most, 1)) : 0
            } else if let led, let n = placed.firstIndex(where: { $0.vehicle.id == led }) {
                placed[n] = source.layout.again(placed[n])
            }
            for p in placed {
                note(p.vehicle.id, p.speed * perMetre)
                picture.rows.append(row(p))
                isComing = isComing || p.shown.change != nil
            }
        }
        #if DEBUG
            debugRows = Dictionary(uniqueKeysWithValues: picture.rows.map { ($0.id, $0) })
        #endif
        carry()
        if carried != nil { picture.seat = surface.host.carried.map(VehicleBodies.point) }
        engine.update(channel: "vehicles", picture)
    }

    private struct Picture: Encodable {
        var focus, open, carried: String?, seat: [Double]?
        var aside, anyZoom, reduced, strong: Bool
        var rows: [Row] = []
    }
    struct Row: Encodable {
        var id: String, mode: Int, at: [Double], colors: [UInt32], label, headsign: String
        var live, extra, stale: Bool, strength: Double
        var make: VehicleMake?, cars: [[[Double]]]?, seen: [Int]?
        var tunnel: [Bool] = []
        var platform: Platform?
    }
    struct Platform: Encodable {
        var to: [Double], sectors: [Sector]
    }
    struct Sector: Encodable {
        var label: String, at: [Double]
        func encode(to encoder: Encoder) throws {
            var array = encoder.unkeyedContainer()
            try array.encode(label)
            try array.encode(at)
        }
    }
    private func row(_ v: MapVehicle, _ s: VehicleLayout.Mark) -> Row {
        let c = LineColors.color(for: v.line)
        var r = Row(id: v.id, mode: v.hop.mode.rawValue, at: VehicleBodies.point(s.coordinate),
                    colors: [c.bg, c.fg, c.line, c.darkLine], label: v.line.label, headsign: v.headsign,
                    live: v.live, extra: v.extra, stale: s.stale, strength: s.strength)
        if v.id == (source.focusedVehicle ?? source.openVehicle), v.hop.mode == .rail {
            r.platform = Platform(to: VehicleBodies.point(s.to), sectors: source.sectors(at: s.to).map {
                Sector(label: $0.letter, at: VehicleBodies.point($0.coordinate))
            })
        }
        return r
    }
    /// The same with its parts, where they lie.
    private func row(_ p: VehicleLayout.Placed) -> Row {
        var r = row(p.vehicle, p.shown)
        (r.at, r.tunnel) = (VehicleBodies.point(p.middle), p.tunnel)
        guard let parts = p.cars else { return r }
        let make = p.vehicle.make
        r.cars = parts.map { [VehicleBodies.point($0.0), VehicleBodies.point($0.1)] }
        r.make = make
        // (the flat map knows no heights: there the survey says which end of a funicular is the upper one)
        if make.facesUp { for i in make.looks.indices where i < parts.count {
            r.make?.looks[i].isTurned = FunicularTracks.app.climbs(from: parts[i].0, to: parts[i].1) == false
        } }
        r.seen = [p.seen.lowerBound, p.seen.upperBound]
        return r
    }

    /// The traveller's dot sits in the vehicle they are in: at its place in it, on its track.
    private func carry() {
        guard let host = surface?.host, let c = host.model.carried else { return }
        let to = seat(c, host)
        // (the map does not have it any more, as after the ride of a journey: the dot is where the fixes are, not where that was last)
        if to != nil || host.carried != nil { host.carry(to) }
    }
    private func seat(_ c: MapModel.Carried, _ host: MapHost) -> CLLocationCoordinate2D? {
        guard let v = source.vehicles.first(where: { $0.id == c.vehicle }) else { return nil }
        if source.layout.isGoing(c.vehicle) || c.isEntering, let at = host.model.carriedPlace() { return at }
        if source.layout.isGoing(c.vehicle) { return nil }
        return placed.first { $0.vehicle.id == c.vehicle }?.place(ahead: c.metres)
            ?? source.layout.middle(of: v, ahead: c.metres)
    }

    /// One is just appearing, or changes its track: frame by frame.
    private(set) var isComing = false

    private struct Target: Decodable {
        var id: String, badge, sign: [Double]?, bounds: [Double], z: Double
        func rect(_ b: [Double]) -> CGRect {
            CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1])
        }
        var box: CGRect { rect(badge ?? bounds) }
    }
    private func read<T: Decodable>(_ point: CGPoint) -> [T] {
        guard let text = surface?.host.view.engine.hit(channel: "vehicles", at: point) else { return [] }
        return (try? JSONDecoder().decode([T].self, from: Data(text.utf8))) ?? []
    }
    private var targets: [Target] { read(CGPoint(x: -1, y: -1)) }

    #if DEBUG
        /// What the map was last told of each.
        private(set) var debugRows: [String: Row] = [:]
        var isOnMap: Bool { ground != nil }
        var signed: [String] { targets.filter { $0.sign != nil }.map(\.id).sorted() }
        func debugPlace(_ id: String) -> CGPoint? {
            guard let t = targets.first(where: { $0.id == id }) else { return nil }
            let b = t.rect(t.bounds)
            return CGPoint(x: b.midX, y: b.midY)
        }
        func debugBox(_ id: String) -> CGRect? {
            guard let t = targets.first(where: { $0.id == id }), let b = t.badge else { return nil }
            return t.rect(b)
        }
        func debugOff(_ id: String, _ c: CLLocationCoordinate2D) -> Double? {
            guard let surface, let p = debugPlace(id) else { return nil }
            let there = surface.point(for: c)
            return hypot(p.x - there.x, p.y - there.y)
        }
        func isElement(_ e: UIAccessibilityElement, of id: String) -> Bool {
            spokenOnes[id] === e
        }
    #endif

    // MARK: Touch and VoiceOver

    func hits(at point: CGPoint) -> [MapHit<String>] {
        struct Pick: Decodable { var id: String, distance, z, centre: Double }
        let picks: [Pick] = read(point)
        return picks.map { MapHit(rank: .vehicle, distance: $0.distance, target: $0.id, z: $0.z, centre: $0.centre) }
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        source.vehicleTapped(id)
    }

    /// Those on the free part of the map, the nearest its middle first when the map was last moved (`SpokenOrder`): one element
    /// each for as long as it is there, so that VoiceOver stays with the one it is on.
    private func spoken(in container: UIView) -> [UIAccessibilityElement] {
        guard let surface else { return [] }
        let free = surface.host.freeRect, middle = CGPoint(x: free.midX, y: free.midY)
        let boxes = Dictionary(targets.map { ($0.id, $0.box) }, uniquingKeysWith: { _, new in new })
        var seen: [String: MapVehicle] = [:], far: [String: Double] = [:]
        // (from near the others step back from the one that is followed, without their badges)
        let isAlone = source.stepsOthersBack && surface.camera.zoom >= VehicleLook.bodyZoom
        for v in source.vehicles {
            guard let box = boxes[v.id], box.intersects(free),
                  !isAlone || v.id == source.focusedVehicle || v.id == source.openVehicle else { continue }
            // (the boxes are those of the last picture, and the map may have been put elsewhere since)
            let at = source.layout.mark(v.id).map { surface.point(for: $0.coordinate) }
                ?? CGPoint(x: box.midX, y: box.midY)
            (seen[v.id], far[v.id]) = (v, hypot(at.x - middle.x, at.y - middle.y))
        }
        let was = spokenOnes
        spokenOnes = [:]
        return spokenOrder.take(far).compactMap { seen[$0] }.map { v in
            let e = was[v.id] ?? SpokenVehicle(v.id, of: self, in: container)
            e.accessibilityContainer = container
            let line = "\(v.line.mode.word) \(v.line.label)"
            e.accessibilityLabel = v.headsign.isEmpty ? line : String(localized: "\(line) to \(v.headsign)")
            e.accessibilityValue = v.live ? nil : String(localized: "No live data for this trip")
            spokenOnes[v.id] = e
            return e
        }
    }

    /// Its badge on the device's screen, this moment.
    private func frame(of id: String) -> CGRect {
        guard let surface, let t = targets.first(where: { $0.id == id }) else { return .zero }
        return UIAccessibility.convertToScreenCoordinates(t.box, in: surface.host.view)
    }

    private func open(_ id: String) -> Bool {
        guard let surface, let c = source.layout.mark(id)?.coordinate else { return false }
        surface.host.activated(id, of: surface, at: c)
        return true
    }

    private final class SpokenVehicle: UIAccessibilityElement {
        private let id: String
        private weak var layer: VehicleLayer?

        init(_ id: String, of layer: VehicleLayer, in container: UIView) {
            self.id = id
            self.layer = layer
            super.init(accessibilityContainer: container)
            accessibilityTraits = .button
        }

        override var accessibilityFrame: CGRect {
            get { layer?.frame(of: id) ?? .zero }
            set {}
        }
        override func accessibilityActivate() -> Bool {
            layer?.open(id) ?? false
        }
    }
}
