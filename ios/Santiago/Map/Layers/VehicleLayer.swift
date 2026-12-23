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
    /// No answer for a while: all are drawn faded.
    var isStale: Bool { get }
    /// The one that is followed, or that you are on: ringed, the others step back.
    var focusedVehicle: String? { get }
    /// The one whose card is open: ringed.
    var openVehicle: String? { get }
    /// Shown however far the map is (a journey's own rides).
    var showsAtAnyZoom: Bool { get }
    /// The sectors of the platform a train is coming to.
    func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)]
    func vehicleTapped(_ id: String)
}

/// The vehicles (src/app/live-vehicles.ts): from zoom 14 a badge each, from 15 each part true to size along its way, with
/// the badge above, from 16 the line's name and from 17 where it goes. Drawn as Core Animation layers that are only moved:
/// one display link, which runs while vehicles are known and the map is seen.
final class VehicleLayer: MapLayer {
    private let source: VehicleSource
    private var surface: MapSurface?
    private var ground: MapGround?
    private let bodies = StillLayer(), rings = StillLayer(), signs = StillLayer(), badges = StillLayer(), letters = StillLayer()
    private var glyphs: [String: VehicleGlyph] = [:]
    private var link: CADisplayLink?
    private var drawnAt = 0.0, fastest = 0.0
    private var leaving: Task<Void, Never>?
    private var spokenOnes: [String: SpokenVehicle] = [:]
    private var drawnFrame: CFTimeInterval = -1
    /// The zoom the parts' pictures were drawn for: while the map zooms they are stretched, and drawn anew at rest.
    private var artZoom = 0.0
    private var active = true
    private var watches: [NSObjectProtocol] = []
    /// Where they lay when last worked out, and until when that is good enough: while the map moves, until one of them has
    /// gone half a point.
    private var placed: [VehicleLayout.Placed] = [], placedUntil = 0.0
    /// How long a frame of the moving map may make new pictures and layers (s).
    private static let newWork = 0.003
    private var turn = 0
    private static let signposts = OSSignposter(subsystem: "app.omniroute.santiago", category: "Vehicles")

    init(source: VehicleSource) { self.source = source }

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.host.world?.vehicles = source
        for (n, l) in [letters, bodies, rings, signs, badges].enumerated() { l.zPosition = CGFloat(n) * 1000 }
        surface.observe { [weak self] in
            guard let self else { return }
            layoutChanged(Set(source.vehicles.map(\.id)))
            _ = (source.isStale, source.focusedVehicle, source.openVehicle, source.showsAtAnyZoom, surface.isCovered)
            wake()
        }
        let center = NotificationCenter.default
        for (name, on) in [(UIApplication.didEnterBackgroundNotification, false), (UIApplication.willEnterForegroundNotification, true)] {
            watches.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.active = on; self?.wake() }
            })
        }
        watches.append(center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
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
        guard let ground, let surface, !surface.isCovered else { return }
        // zoomed out they fade with the map, and are gone before they crowd it
        let strength = Float(source.showsAtAnyZoom || source.focusedVehicle != nil ? 1 : VehicleLook.strength(camera.zoom))
        guard strength > 0 else { rest(); return }
        if ground.content.opacity != strength { ground.content.opacity = strength }
        if world != nil || !goesAlong(ground, camera) { draw() }
        drawnFrame = CACurrentMediaTime()
    }

    /// On the flat map what was drawn a moment ago lies right when all of it is moved and scaled with the ground: that is one
    /// layer to change instead of thousands.
    private func goesAlong(_ ground: MapGround, _ camera: MapCameraFrame) -> Bool {
        guard let d = drawnFor, d.pitch == 0, camera.pitch == 0, abs(d.heading - camera.heading) < 0.01, abs(camera.zoom - d.zoom) < 0.08, CACurrentMediaTime() - drawnAt < Self.stands,
              drawnPlace?.latitude == ground.place.latitude, drawnPlace?.longitude == ground.place.longitude else { return false }
        let k = pow(2, camera.zoom - d.zoom)
        ground.content.setAffineTransform(k == 1 ? .identity : CGAffineTransform(scaleX: k, y: k))
        return true
    }
    private static let stands = 0.045
    private var drawnFor: MapCameraFrame?, drawnPlace: CLLocationCoordinate2D?

    func cameraSettled(_ viewport: MapViewport) {
        if ground != nil, active, !source.vehicles.isEmpty, !wanted { leave(); return }
        wake()
        if link != nil { draw() }
    }

    func themeChanged(_ theme: MapTheme) {
        for g in glyphs.values { g.forget() }
        if link != nil { draw() }
    }

    // MARK: When to draw

    private var wanted: Bool {
        guard active, let surface, !source.vehicles.isEmpty else { return false }
        return surface.camera.zoom >= VehicleLook.minZoom || source.showsAtAnyZoom || source.focusedVehicle != nil
    }

    private func layoutChanged(_ ids: Set<String>) { source.layout.keep(ids) }

    private func wake() {
        guard wanted, let surface else { rest(); return }
        if ground == nil {
            let g = surface.ground(band: .vehicles)
            for l in [letters, bodies, rings, signs, badges] { g.content.addSublayer(l) }
            g.elements = { [weak self] in self?.spoken(in: $0) ?? [] }
            ground = g
        }
        if leaving != nil {
            leaving?.cancel()
            leaving = nil
        }
        if !surface.isMoving, ground?.content.opacity != 1 { ground?.content.opacity = 1 }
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

    /// The map has come to rest where there are none: they fade out.
    private func leave() {
        guard leaving == nil, let content = ground?.content else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = content.opacity
        fade.duration = 0.2
        content.add(fade, forKey: "leave")
        content.opacity = 0
        leaving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            leaving = nil
            wake()
        }
    }

    /// Nothing to move: no display link, nothing on the map.
    private func rest() {
        leaving?.cancel()
        leaving = nil
        link?.invalidate()
        link = nil
        spokenOnes = [:]
        glyphs.values.forEach { $0.remove() }
        glyphs = [:]
        placed = []
        drawnFor = nil
        letters.sublayers = nil
        ground?.close()
        ground = nil
    }

    private final class Tick: NSObject {
        private let run: (CADisplayLink) -> Void
        init(_ run: @escaping (CADisplayLink) -> Void) { self.run = run }
        @objc func fire(_ l: CADisplayLink) { run(l) }
    }

    private func tick(_ l: CADisplayLink) {
        guard let surface else { return }
        let now = CACurrentMediaTime()
        // (while the map moves they are drawn with it: in between, they would be a frame ahead of it or behind)
        if now - drawnFrame < l.duration * 2.5 { return }
        let speed = fastest / max(surface.camera.metresPerPoint, 1e-6)
        // (the world moves them: here only the ring goes along)
        if world != nil, source.focusedVehicle ?? source.openVehicle == nil, now - drawnAt < 0.5 { return }
        guard VehicleLook.due(since: now - drawnAt, pointsPerSecond: speed, tilted: surface.camera.pitch > 3, free: source.focusedVehicle != nil) else { return }
        draw()
    }

    // MARK: Drawing

    private func draw() {
        guard let surface, let ground, let project = surface.projection() else { return }
        ground.recentre(project)
        guard let origin = ground.origin else { return }
        let state = Self.signposts.beginInterval("draw"), start = CACurrentMediaTime()
        defer { Self.signposts.endInterval("draw", state) }
        drawnAt = start
        (drawnFor, drawnPlace) = (surface.camera, ground.place)
        if !ground.content.affineTransform().isIdentity { ground.content.setAffineTransform(.identity) }
        let camera = surface.camera, zoom = camera.zoom, screen = surface.bounds, list = source.vehicles
        let wide = screen.insetBy(dx: -screen.width, dy: -screen.height)
        MapCost.time("v step") { source.layout.step(list, at: source.engineNow(), clock: start) { project.point($0).map(wide.contains) ?? false } }
        if !surface.isMoving || abs(zoom - artZoom) > 0.7 { artZoom = (zoom * 4).rounded() / 4 }
        fastest = 0
        if let world { drawMarks(world, project, origin); return }
        var seen = Set<String>()
        var scene = Scene(theme: surface.theme, camera: camera, project: project, origin: origin, artZoom: artZoom, focus: source.focusedVehicle,
                          open: source.openVehicle, stale: source.isStale)
        if zoom < VehicleLook.bodyZoom {
            placed = []
            let near = screen.insetBy(dx: -60, dy: -60)
            for v in list {
                guard let s = source.layout.shown[v.id], let p = project.point(s.coordinate), near.contains(p) else { continue }
                fastest = max(fastest, s.speed)
                seen.insert(v.id)
                glyph(v.id).badge(v, at: p, scene)
            }
        } else {
            let perMetre = 1 / camera.metresPerPoint
            if start >= placedUntil || placed.isEmpty {
                placed = MapCost.time("v place") {
                    source.layout.place(list, clock: start) { c, reach in
                        // (tilted, the middle of a long one may lie far below the screen, or behind the camera, and its front be in view)
                        if scene.tilted, LiveGeo.distM(c, camera.center) < reach + screen.height * camera.metresPerPoint { return .yes }
                        guard let p = project.point(c) else { return .no }
                        let pad = 60 + reach * perMetre
                        if screen.insetBy(dx: -pad, dy: -pad).contains(p) { return .yes }
                        return wide.contains(p) ? .near : .no
                    }
                }
                let most = placed.reduce(0) { max($0, $1.speed) } * perMetre * (scene.tilted ? 2 : 1)
                placedUntil = surface.isMoving ? start + min(0.05, 0.5 / max(most, 1)) : 0
            }
            if surface.isMoving {
                scene.until = CACurrentMediaTime() + Self.newWork
                turn += 1
                scene.turn = turn
            }
            MapCost.time("v draw") {
                for p in placed {
                    fastest = max(fastest, p.speed)
                    seen.insert(p.vehicle.id)
                    let g = glyph(p.vehicle.id)
                    // (what takes making waits for its turn while the map moves: until then it is a badge)
                    if g.hasBody || scene.hasTime {
                        g.body(p, scene)
                    } else if !scene.isAside(p.vehicle.id), let at = project.point(p.shown.coordinate) {
                        g.badge(p.vehicle, at: at, scene)
                    }
                }
            }
        }
        for (id, g) in glyphs where !seen.contains(id) {
            g.remove()
            glyphs[id] = nil
        }
        if zoom >= VehicleLook.signZoom { makeRoom() }
        drawSectors(scene)
    }

    // MARK: While the world draws them

    /// The world in 3D, if it draws the vehicles now.
    private var world: MapWorld? { surface?.host.world.flatMap { $0.drawsVehicles ? $0 : nil } }

    /// Only what marks the followed and the open one.
    private func drawMarks(_ world: MapWorld, _ project: MapProjection, _ origin: CGPoint) {
        guard let surface else { return }
        let marked = Set([source.focusedVehicle, source.openVehicle].compactMap(\.self))
        for (id, g) in glyphs where !marked.contains(id) || !g.isOnlyRing { g.remove(); glyphs[id] = nil }
        placed = []
        for v in source.vehicles where marked.contains(v.id) {
            guard let c = world.place(of: v.id), let p = project.point(c) else { glyphs[v.id]?.remove(); glyphs[v.id] = nil; continue }
            let wide = VehicleLook.width(v.make, zoom: surface.camera.zoom, pointsPerMetre: 1 / surface.camera.metresPerPoint), color = LineColors.color(for: v.line)
            fastest = max(fastest, source.layout.shown[v.id]?.speed ?? 0)
            glyph(v.id).onlyRing(at: CGPoint(x: p.x - origin.x, y: p.y - origin.y), radius: max(18, wide * 1.6), surface.theme.dark ? color.darkLine : color.bg)
        }
        drawSectors(Scene(theme: surface.theme, camera: surface.camera, project: project, origin: origin, artZoom: artZoom, focus: source.focusedVehicle, open: source.openVehicle, stale: source.isStale))
    }

    /// Where a finger finds a vehicle the world draws: its badge on the screen, and the line it lies along with half its width.
    private func seen(_ v: MapVehicle, _ world: MapWorld, _ project: MapProjection, _ camera: MapCameraFrame) -> (box: CGRect, line: [CGPoint], half: Double)? {
        guard let c = world.place(of: v.id), let p = project.point(c) else { return nil }
        guard camera.zoom >= VehicleLook.bodyZoom else { let r = MapIcon.vehicleDot(0).size.width / 2; return (CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r), [], 0) }
        let size = MapIcon.vehicle(v.line, extra: v.extra).size, half = VehicleLook.width(v.make, zoom: camera.zoom, pointsPerMetre: 1 / camera.metresPerPoint) / 2
        let way = source.layout.shown[v.id].flatMap { source.layout.bodies.body($0.hop, share: $0.f, length: v.make.length, before: $0.before) } ?? []
        return (CGRect(x: p.x - size.width / 2, y: p.y - 4 - (camera.pitch > 3 ? 2 * half : half) - size.height, width: size.width, height: size.height), way.compactMap(project.point), half + 2)
    }

    /// Where vehicles are close together only as many say where they go as have room beside all the badges; the open one always.
    private func makeRoom() {
        let seen = glyphs.filter(\.value.isSeen).sorted { ($0.value.z, $1.key) > ($1.value.z, $0.key) }
        var taken = seen.map { ($0.key, $0.value.box) }
        for (id, g) in seen {
            guard let r = g.signBox else { continue }
            // (one that went comes back only when there is plenty)
            let room = g.isSigned ? r : r.insetBy(dx: -10, dy: -5)
            let free = g.z > 0 || !taken.contains { $0.0 != id && $0.1.intersects(room) }
            g.setSigned(free)
            if free { taken.append((id, r)) }
        }
    }

    private func glyph(_ id: String) -> VehicleGlyph {
        if let g = glyphs[id] { return g }
        let g = VehicleGlyph(bodies: bodies, rings: rings, signs: signs, badges: badges)
        glyphs[id] = g
        return g
    }

    /// From close, the sectors of the platform the followed (or open) train is coming to, or stands at.
    private func drawSectors(_ s: Scene) {
        var out: [(String, CGPoint)] = []
        if s.camera.zoom >= 17, let id = s.focus ?? s.open, let shown = source.layout.shown[id], shown.hop.mode == .rail,
           LiveGeo.distM(shown.coordinate, shown.hop.to) <= 90 {
            out = source.sectors(at: shown.hop.to).compactMap { x in s.point(x.coordinate).map { (x.letter, $0) } }
        }
        while (letters.sublayers?.count ?? 0) > out.count { letters.sublayers?.last?.removeFromSuperlayer() }
        for (n, (letter, p)) in out.enumerated() {
            let l = letters.sublayers.flatMap { n < $0.count ? $0[n] : nil } ?? { let l = StillLayer(); letters.addSublayer(l); return l }()
            VehicleGlyph.show(MapNameStyle(size: 12, weight: .bold).image(letter, s.theme), on: l, at: p)
        }
    }

    /// What a frame's vehicles are drawn with.
    struct Scene {
        var theme: MapTheme, camera: MapCameraFrame, project: MapProjection, origin: CGPoint, artZoom: Double
        var focus: String?, open: String?, stale: Bool
        /// Until when this frame may draw new pictures and add layers.
        var until = CFTimeInterval.infinity
        var hasTime: Bool { CACurrentMediaTime() < until }
        /// Counts the frames while the map moves: whose turn it is to be laid out anew.
        var turn: Int?

        /// On the ground's content; nil: behind the camera.
        func point(_ c: CLLocationCoordinate2D) -> CGPoint? { project.point(c).map(place) }
        func place(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - origin.x, y: p.y - origin.y) }
        var tilted: Bool { camera.pitch > 3 }
        func isAside(_ id: String) -> Bool { focus != nil && focus != id }
        func alpha(_ v: MapVehicle, faded: Double) -> Double { isAside(v.id) ? 0.3 : stale || !v.live ? faded : 1 }
    }

    #if DEBUG
    /// What is drawn and where its zero lies on the screen, for the tests: nothing is drawn offscreen.
    var debugContent: (CALayer, CGPoint)? { ground.flatMap { g in g.origin.map { (g.content, $0) } } }
    /// Points between where a vehicle without a way is seen and where the map has its place.
    func debugOff(_ id: String, _ c: CLLocationCoordinate2D) -> Double? {
        guard let surface, let ground, let at = ground.seenAt, let p = glyphs[id]?.debugMiddle?.applying(ground.content.affineTransform()) else { return nil }
        let there = surface.point(for: c)
        return hypot(at.x + p.x - there.x, at.y + p.y - there.y)
    }
    /// Those that say where they go.
    var signed: [String] { glyphs.filter(\.value.isSigned).keys.sorted() }
    func isElement(_ e: UIAccessibilityElement, of id: String) -> Bool { spokenOnes[id] === e }
    #endif

    // MARK: Touch and VoiceOver

    func hits(at point: CGPoint) -> [MapHit<String>] {
        if let world, let surface, let project = surface.projection() {
            let marked = [source.focusedVehicle, source.openVehicle]
            return source.vehicles.compactMap { v in
                guard let s = seen(v, world, project, surface.camera) else { return nil }
                let d = min(MapTapPicker.distance(point, to: s.box), s.line.count > 1 ? max(0, MapTapPicker.distance(point, toLine: s.line) - s.half) : .infinity)
                return d <= MapTapPicker.reach ? MapHit(rank: .vehicle, distance: d, target: v.id, z: marked.contains(v.id) ? 1 : 0, centre: hypot(point.x - s.box.midX, point.y - s.box.midY)) : nil
            }
        }
        guard let origin = ground?.origin else { return [] }
        let p = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        return glyphs.compactMap { id, g in
            let d = g.distance(to: p)
            return d <= MapTapPicker.reach ? MapHit(rank: .vehicle, distance: d, target: id, z: g.z, centre: hypot(p.x - g.box.midX, p.y - g.box.midY)) : nil
        }
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) { source.vehicleTapped(id) }

    /// Those on the free part of the map, the nearest its middle first: one element each for as long as it is there, so
    /// that VoiceOver stays with the one it is on.
    private func spoken(in container: UIView) -> [UIAccessibilityElement] {
        guard let surface, let origin = ground?.origin else { return [] }
        let free = surface.host.freeRect, middle = CGPoint(x: free.midX - origin.x, y: free.midY - origin.y), there = free.offsetBy(dx: -origin.x, dy: -origin.y)
        let seen = source.vehicles.compactMap { v -> (vehicle: MapVehicle, far: Double)? in
            guard let box = box(of: v), box.intersects(there) else { return nil }
            return (v, hypot(box.midX - middle.x, box.midY - middle.y))
        }.sorted { $0.far < $1.far }
        let was = spokenOnes
        spokenOnes = [:]
        return seen.map { v, _ in
            let e = was[v.id] ?? SpokenVehicle(v.id, of: self, in: container)
            e.accessibilityContainer = container
            e.accessibilityLabel = v.headsign.isEmpty ? v.line.label : String(localized: "\(v.line.label) to \(v.headsign)")
            spokenOnes[v.id] = e
            return e
        }
    }

    /// Its badge on the ground's content; nil: it is not seen.
    private func box(of v: MapVehicle) -> CGRect? {
        if let world, let surface, let project = surface.projection(), let origin = ground?.origin { return seen(v, world, project, surface.camera)?.box.offsetBy(dx: -origin.x, dy: -origin.y) }
        return glyphs[v.id].flatMap { $0.isSeen ? $0.box : nil }
    }

    /// Its badge on the device's screen, this moment.
    private func frame(of id: String) -> CGRect {
        guard let surface, let origin = ground?.origin, let v = source.vehicles.first(where: { $0.id == id }), let box = box(of: v) else { return .zero }
        return UIAccessibility.convertToScreenCoordinates(box.offsetBy(dx: origin.x, dy: origin.y), in: surface.host.view)
    }

    private func open(_ id: String) -> Bool {
        guard let surface, let c = source.layout.shown[id]?.coordinate else { return false }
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
        override func accessibilityActivate() -> Bool { layer?.open(id) ?? false }
    }
}

/// One vehicle's layers.
final class VehicleGlyph {
    private let body = StillLayer(), top = StillLayer(), badge = StillLayer(), sign = StillLayer()
    /// The body from below: what joins the parts, their sides, their roofs.
    private let links = StillLayer(), walls = StillLayer(), roofs = StillLayer()
    private var cars: [(layer: CALayer, art: VehicleArt.Car?)] = [], joints: [CALayer] = []
    private var ring: CALayer?, dot: CALayer?
    /// On a tilted map the side one sees of each part, and the rear or front.
    private var sides: [CALayer] = [], end: CALayer?
    private weak var rings: CALayer?
    /// Each part from its rear to its front, on the body; nil: behind the camera.
    private var spans: [(CGPoint, CGPoint)?] = [], half = 0.0
    private var words: Words?
    /// The badge's frame on the ground's content.
    private(set) var box = CGRect.zero

    /// Where the sign with its destination is; nil: it has none.
    private(set) var signBox: CGRect?
    private(set) var isSigned = false
    /// The parts are there, though maybe unseen: from further away it is only a badge.
    var hasBody: Bool { !cars.isEmpty || dot != nil }
    /// The zoom its parts' pictures are drawn for.
    private var artZoom: Double?
    /// How the ground lay when the parts were laid out, and where the middle of them was. The parts are placed from the
    /// vehicle's own place, so that all of them can be moved, turned and scaled with the map as one: that is one layer to
    /// change instead of twenty.
    private var laid: (pose: Pose, middle: CGPoint, lift: CGFloat, tilted: Bool)?
    private let slot: Int
    private static var slots = 0
    /// While the map moves the parts are laid out anew every so many frames.
    private static let turns = 4

    /// Where a place is on the content, and ten metres to the east and to the north of it.
    private struct Pose {
        var at: CGPoint, east: CGVector, north: CGVector

        init?(_ c: CLLocationCoordinate2D, _ s: VehicleLayer.Scene) {
            guard let p = s.point(c), let e = s.point(LiveGeo.offset(c, east: 10, north: 0)), let n = s.point(LiveGeo.offset(c, east: 0, north: 10)) else { return nil }
            (at, east, north) = (p, CGVector(dx: e.x - p.x, dy: e.y - p.y), CGVector(dx: n.x - p.x, dy: n.y - p.y))
        }

        /// What takes the ground round the place as it lay then to how it lies now.
        func turned(from old: Pose) -> CGAffineTransform {
            CGAffineTransform(a: old.east.dx, b: old.east.dy, c: old.north.dx, d: old.north.dy, tx: 0, ty: 0).inverted()
                .concatenating(CGAffineTransform(a: east.dx, b: east.dy, c: north.dx, d: north.dy, tx: 0, ty: 0))
        }
    }

    init(bodies: CALayer, rings: CALayer, signs: CALayer, badges: CALayer) {
        self.rings = rings
        Self.slots += 1
        slot = Self.slots % Self.turns
        sign.opacity = 0
        signs.addSublayer(sign)
        bodies.addSublayer(body)
        for l in [links, walls, roofs] { body.addSublayer(l) }
        badges.addSublayer(top)
        top.addSublayer(badge)
        for l in [body, top] {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = 0.25
            l.add(fade, forKey: "come")
        }
    }

    func remove() {
        body.removeFromSuperlayer()
        top.removeFromSuperlayer()
        sign.removeFromSuperlayer()
        ring?.removeFromSuperlayer()
    }

    /// Other colours: every picture is drawn anew.
    func forget() { clearBody() }

    private func clearBody() {
        for l in [links, walls, roofs] { l.sublayers = nil }
        (cars, joints, dot, sides, end) = ([], [], nil, [], nil)
        laid = nil
    }

    static func show(_ image: UIImage, on l: CALayer, at p: CGPoint, scale: CGFloat = 1) {
        let cg = image.cgImage
        if l.contents as! CGImage? !== cg { l.contents = cg; l.contentsScale = image.scale }
        l.bounds = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
        l.position = p
    }

    #if DEBUG
    var debugMiddle: CGPoint? { spans.first?.map { body.convert(CGPoint(x: ($0.0.x + $0.1.x) / 2, y: ($0.0.y + $0.1.y) / 2), to: body.superlayer) } }
    #endif
    var isSeen: Bool { !top.isHidden }
    var z: Double { top.zPosition }

    /// What its badge says, in the colours of the map, made when one of them changes: to measure and look up the words costs
    /// more than to move them.
    private struct Words {
        var line: ShownLine, extra: Bool, headsign: String?, theme: MapTheme
        var fill: UInt32, size: CGSize, badge: UIImage, sign: UIImage?
    }

    private func words(_ v: MapVehicle, signed: Bool, _ s: VehicleLayer.Scene) -> Words {
        let headsign = signed && !v.headsign.isEmpty ? v.headsign : nil
        if let w = words, w.line == v.line, w.extra == v.extra, w.headsign == headsign, w.theme == s.theme { return w }
        if let w = words, w.line == v.line, w.theme == s.theme, !s.hasTime { return w } // (its turn comes)
        let c = LineColors.color(for: v.line), icon = MapIcon.vehicle(v.line, extra: v.extra)
        let w = Words(line: v.line, extra: v.extra, headsign: headsign, theme: s.theme, fill: s.theme.dark ? c.darkLine : c.bg, size: icon.size,
                      badge: icon.image(s.theme), sign: headsign.map { MapNameStyle(size: 11, ink: 0x444444, darkInk: 0xE5E5E5, maxWidth: 160).image("→ \($0)", s.theme) })
        words = w
        return w
    }

    // MARK: From further away

    func badge(_ v: MapVehicle, at p: CGPoint, _ s: VehicleLayer.Scene) {
        if !body.isHidden { body.isHidden = true }
        let c = s.place(p), marked = s.focus == v.id || s.open == v.id
        top.isHidden = false // (from near, those beside the one that is followed have none)
        // a dot in the line's colour; the followed one says which it is
        let size: CGSize, fill: UInt32
        if marked {
            let w = words(v, signed: false, s)
            (size, fill) = (w.size, w.fill)
            Self.show(w.badge, on: badge, at: c)
        } else {
            let icon = dotIcon(v, s.theme), scale = VehicleLook.dotScale(s.camera.zoom)
            (size, fill) = (CGSize(width: icon.size.width * scale, height: icon.size.height * scale), 0)
            Self.show(icon.image, on: badge, at: c, scale: scale)
        }
        signBox = nil
        setSigned(false)
        top.opacity = Float(s.alpha(v, faded: 0.45))
        top.zPosition = marked ? 1 : 0
        (spans, laid) = ([], nil)
        box = CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
        setRing(marked ? size.width / 2 + 8 : nil, at: c, fill)
    }

    private var far: (line: ShownLine, theme: MapTheme, size: CGSize, image: UIImage)?
    private func dotIcon(_ v: MapVehicle, _ theme: MapTheme) -> (size: CGSize, image: UIImage) {
        if let f = far, f.line == v.line, f.theme == theme { return (f.size, f.image) }
        let c = LineColors.color(for: v.line), icon = MapIcon.vehicleDot(theme.dark ? c.darkLine : c.bg), image = icon.image(theme)
        far = (v.line, theme, icon.size, image)
        return (icon.size, image)
    }

    private func setRing(_ radius: CGFloat?, at c: CGPoint, _ color: UInt32) {
        guard let radius else { ring?.removeFromSuperlayer(); ring = nil; return }
        let l = ring ?? { let l = StillLayer(); rings?.addSublayer(l); ring = l; return l }()
        l.backgroundColor = UIColor(hex: color).withAlphaComponent(0.22).cgColor
        l.bounds = CGRect(x: 0, y: 0, width: 2 * radius, height: 2 * radius)
        l.cornerRadius = radius
        l.position = c
    }

    /// The world draws the vehicle: here is only what marks it.
    private(set) var isOnlyRing = false
    func onlyRing(at c: CGPoint, radius: CGFloat, _ color: UInt32) {
        if !isOnlyRing { isOnlyRing = true; body.isHidden = true; top.isHidden = true }
        setRing(radius, at: c, color)
    }

    // MARK: True to size

    func body(_ p: VehicleLayout.Placed, _ s: VehicleLayer.Scene) {
        let v = p.vehicle, make = v.make, zoom = s.camera.zoom, perMetre = 1 / s.camera.metresPerPoint
        let W = CGFloat(VehicleLook.width(make, zoom: zoom, pointsPerMetre: perMetre)), words = words(v, signed: zoom >= VehicleLook.signZoom, s), fill = words.fill
        let marked = s.focus == v.id || s.open == v.id
        let pose = Pose(p.shown.coordinate, s)
        if let turn = s.turn, turn % Self.turns != slot, !marked, !body.isHidden, let pose, let laid, laid.tilted == s.tilted, cars.count == p.cars?.count ?? 0 {
            let t = pose.turned(from: laid.pose), m = laid.middle.applying(t)
            body.position = pose.at
            body.setAffineTransform(t)
            label(words, above: CGPoint(x: pose.at.x + m.x, y: pose.at.y + m.y - laid.lift), s)
            return
        }
        // (one whose own place is behind the camera has its parts where they are on the content)
        let zero = pose?.at ?? .zero
        var s = s
        s.origin.x += zero.x
        s.origin.y += zero.y
        body.position = zero
        body.setAffineTransform(.identity)
        body.opacity = Float(s.alpha(v, faded: 0.55))
        var middle = s.point(p.shown.coordinate), lift = W / 2
        if let parts = p.cars {
            if dot != nil || cars.count != parts.count { clearBody() }
            middle = draw(parts, under: p.tunnel, v, W: W, fill: fill, doors: marked && zoom >= 17, s)
            if s.tilted { lift = 2 }
        } else {
            if dot == nil { clearBody(); let l = StillLayer(); roofs.addSublayer(l); dot = l }
            let r = W * 0.8, centre = middle ?? .zero
            dot?.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
            dot?.cornerRadius = r
            dot?.position = centre
            dot?.backgroundColor = UIColor(hex: fill).cgColor
            (spans, half) = (middle.map { [($0, $0)] } ?? [], r)
        }
        body.isHidden = middle == nil
        laid = pose.flatMap { pose in middle.map { (pose, $0, lift, s.tilted) } }
        guard let centre = middle.map({ CGPoint(x: zero.x + $0.x, y: zero.y + $0.y) }) else { // all of it is behind the camera
            top.isHidden = true
            signBox = nil
            setSigned(false)
            setRing(nil, at: .zero, fill)
            return
        }
        setRing(marked ? max(16, W * 1.6) : nil, at: centre, fill)
        top.isHidden = s.isAside(v.id)
        top.opacity = s.stale || !v.live ? 0.7 : 1
        top.zPosition = marked ? 1 : 0
        label(words, above: CGPoint(x: centre.x, y: centre.y - lift), s)
    }

    private func label(_ w: Words, above p: CGPoint, _ s: VehicleLayer.Scene) {
        let scale: CGFloat = s.camera.zoom >= 16 ? 1 : 0.85, size = CGSize(width: w.size.width * scale, height: w.size.height * scale)
        box = CGRect(x: p.x - size.width / 2, y: p.y - 4 - size.height, width: size.width, height: size.height)
        Self.show(w.badge, on: badge, at: CGPoint(x: box.midX, y: box.midY), scale: scale)
        guard let image = w.sign, !top.isHidden else { signBox = nil; setSigned(false); return }
        Self.show(image, on: sign, at: CGPoint(x: box.midX, y: box.minY - 2 - image.size.height / 2))
        signBox = sign.frame
        if isSigned { sign.opacity = top.opacity }
    }

    func setSigned(_ on: Bool) {
        guard on != isSigned else { return }
        isSigned = on
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = sign.opacity
        fade.duration = 0.2
        sign.opacity = on ? top.opacity : 0
        sign.add(fade, forKey: "come")
    }

    /// Lays each part along its stretch of the way; returns the middle of the vehicle on the screen, or of what is in front of
    /// the camera of it.
    private func draw(_ parts: [(CLLocationCoordinate2D, CLLocationCoordinate2D)], under: [Bool], _ v: MapVehicle, W: CGFloat, fill: UInt32, doors: Bool, _ s: VehicleLayer.Scene) -> CGPoint? {
        let make = v.make, n = parts.count
        if artZoom == nil || artZoom != s.artZoom && s.hasTime { artZoom = s.artZoom }
        let art = artZoom ?? s.artZoom, artMetre = 1 / MapZoom.metresPerPoint(zoom: art, latitude: s.camera.center.latitude)
        let artW = (CGFloat(VehicleLook.width(make, zoom: art, pointsPerMetre: artMetre)) * 2).rounded() / 2
        let widthM = Double(W) * s.camera.metresPerPoint
        let up = s.tilted ? CGFloat((make.road ? 3.1 : v.hop.mode == .tram ? 3.4 : 4.1) * min(2, widthM / make.width) * sin(s.camera.pitch * .pi / 180)) : 0
        spans = []
        half = W / 2 + 2
        var start = 0.0
        for (i, (a, b)) in parts.enumerated() {
            let length = make.parts[i]
            defer { start += length + make.gap }
            // (what is behind the camera would come out mirrored, right across the screen)
            let h = LiveGeo.bearing(a, b) * .pi / 180, e = s.camera.heading * .pi / 180
            guard var p = s.point(a), var q = s.point(b), let r = s.point(LiveGeo.offset(a, east: cos(h) * widthM, north: -sin(h) * widthM)),
                  let across = s.point(LiveGeo.offset(a, east: cos(e) * 10, north: -sin(e) * 10)) else {
                spans.append(nil)
                if i < cars.count { cars[i].layer.isHidden = true } else { cars.append((part(), nil)) }
                if i < sides.count { sides[i].isHidden = true }
                continue
            }
            let dx = q.x - p.x, dy = q.y - p.y, l = max(hypot(dx, dy), 0.01)
            var side = CGVector(dx: -dy / l * W, dy: dx / l * W) // (to its right, as wide as it is)
            if s.tilted {
                side = CGVector(dx: r.x - p.x, dy: r.y - p.y)
                // how large a metre is here, across the screen: nearer ones are larger
                let lift = up * hypot(across.x - p.x, across.y - p.y) / 10
                let near: CGFloat = side.dy >= 0 ? 0.5 : -0.5 // the side one sees
                while sides.count <= i { sides.append(wall()) }
                let on = i < n - 1 ? 1 + make.gap / length : 1 // (over the joint)
                Self.stand(sides[i], VehicleArt.side(fill), from: CGPoint(x: p.x + side.dx * near, y: p.y + side.dy * near), CGVector(dx: dx * on, dy: dy * on), lift)
                // its rear or its front, whichever looks this way
                if i == (dy >= 0 ? n - 1 : 0) {
                    let l = end ?? wall(), c = dy >= 0 ? q : p
                    end = l
                    Self.stand(l, VehicleArt.end(fill), from: CGPoint(x: c.x - side.dx / 2, y: c.y - side.dy / 2), side, lift)
                }
                p.y -= lift
                q.y -= lift
            }
            spans.append((p, q))
            let artL = max(1, (CGFloat(length * artMetre) * 2).rounded() / 2)
            let picture = VehicleArt.Car(fill: fill, length: artL, width: artW, front: i == n - 1, back: i == 0 && make.cabs == 2,
                                     tunnel: i < under.count && under[i], doors: doors ? make.doors.filter { $0 >= start && $0 <= start + length }.map { CGFloat(($0 - start) / length) * artL } : [])
            if i >= cars.count { cars.append((part(), nil)) }
            if cars[i].art != picture {
                cars[i].art = picture
                set(cars[i].layer, picture)
            }
            let c = cars[i].layer
            if c.isHidden { c.isHidden = false }
            c.position = CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
            c.setAffineTransform(CGAffineTransform(a: (q.x - p.x) / artL, b: (q.y - p.y) / artL, c: side.dx / artW, d: side.dy / artW, tx: 0, ty: 0))
        }
        for i in 1..<max(n, 1) { // what joins the parts
            if joints.count < i {
                let l = StillLayer()
                links.addSublayer(l)
                joints.append(l)
            }
            let j = joints[i - 1]
            guard let a = spans[i - 1]?.1, let b = spans[i]?.0 else { j.isHidden = true; continue }
            if j.isHidden { j.isHidden = false }
            j.backgroundColor = UIColor(hex: VehicleLook.shade(fill, 0.6)).cgColor
            j.bounds = CGRect(x: 0, y: 0, width: hypot(b.x - a.x, b.y - a.y) + 1, height: W * 0.74)
            j.position = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            j.setAffineTransform(CGAffineTransform(rotationAngle: atan2(b.y - a.y, b.x - a.x)))
        }
        if !s.tilted, !sides.isEmpty { walls.sublayers = nil; (sides, end) = ([], nil) }
        let k = n / 2, middle = n % 2 == 1 ? spans[k] : spans[k - 1].flatMap { rear in spans[k].map { (rear.1, $0.0) } }
        let seen = middle ?? spans.indices.filter { spans[$0] != nil }.min { abs($0 - k) < abs($1 - k) }.flatMap { spans[$0] }
        return seen.map { CGPoint(x: ($0.0.x + $0.1.x) / 2, y: ($0.0.y + $0.1.y) / 2) }
    }

    private func part() -> CALayer {
        let l = StillLayer()
        l.allowsEdgeAntialiasing = true
        l.isHidden = true
        roofs.addSublayer(l)
        return l
    }

    private func set(_ l: CALayer, _ art: VehicleArt.Car) {
        let image = VehicleArt.image(art)
        l.contents = image.cgImage
        l.contentsScale = image.scale
        l.bounds = CGRect(origin: .zero, size: image.size)
    }

    private func wall() -> CALayer {
        let l = StillLayer()
        l.allowsEdgeAntialiasing = true
        walls.addSublayer(l)
        return l
    }

    /// Puts a picture upright on the ground, from a point along a line, `up` points high.
    private static func stand(_ l: CALayer, _ image: UIImage, from p: CGPoint, _ along: CGVector, _ up: CGFloat) {
        let cg = image.cgImage, w = image.size.width, h = image.size.height
        if l.isHidden { l.isHidden = false }
        if l.contents as! CGImage? !== cg { l.contents = cg; l.contentsScale = image.scale; l.bounds = CGRect(origin: .zero, size: image.size) }
        l.position = CGPoint(x: p.x + along.dx / 2, y: p.y + along.dy / 2 - up / 2)
        l.setAffineTransform(CGAffineTransform(a: along.dx / w, b: along.dy / w, c: 0, d: up / h, tx: 0, ty: 0))
    }

    /// Points from `p` to its body or badge.
    func distance(to p: CGPoint) -> Double {
        var d = top.isHidden ? .infinity : MapTapPicker.distance(p, to: box)
        guard !body.isHidden else { return d }
        let p = body.convert(p, from: body.superlayer)
        for case let (a, b)? in spans { d = min(d, max(0, MapTapPicker.distance(p, toLine: [a, b]) - half)) }
        return d
    }
}
