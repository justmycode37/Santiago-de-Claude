import CoreLocation
import OSLog
import simd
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
}

extension VehicleSource {
    var stepsOthersBack: Bool { focusedVehicle != nil }
}

/// The vehicles (apps/web/src/app/live-vehicles.ts): from zoom 14 a badge each, from 15 each part true to size along its way, with
/// the badge above, from 16 the line's name and from 17 where it goes. Drawn as Core Animation layers that are only moved:
/// one display link, which runs while vehicles are known and the map is seen. In 3D the parts are the world's to draw (`Traffic`), and only badges
/// and signs are layers.
final class VehicleLayer: MapLayer {
    private let source: VehicleSource
    private var surface: MapSurface?
    private var ground: MapGround?
    /// (those that are not on the level whose plan the flat map shows end at its edge: `pit`)
    private let aside = StillLayer(), here = StillLayer(), pit = FlatPit()
    private let bodies = StillLayer(), signs = StillLayer(), badges = StillLayer(), letters = StillLayer()
    private var glyphs: [String: VehicleGlyph] = [:]
    private var link: CADisplayLink?
    /// Points a second: the one in the picture that goes the furthest on the screen.
    private var drawnAt = 0.0, fastest = 0.0
    /// The same of the one that is followed, or that you are on: only for it every frame is drawn, not for whatever else goes by.
    private var focusedGoes = 0.0
    private var leaving: Task<Void, Never>?
    private var spokenOnes: [String: SpokenVehicle] = [:], spokenOrder = SpokenOrder()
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
    /// What the world draws of them, and whether it has any.
    private let traffic = Traffic()
    private var isDriven = false
    /// Below this tilt (degrees) the parts' layers are kept as they should be, although the world draws them still: it may be gone in a moment.
    private static let nearlyFlat = 8.0
    private static let signposts = OSSignposter(subsystem: "app.omniroute.santiago", category: "Vehicles")

    init(source: VehicleSource) {
        self.source = source
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        bodies.addSublayer(aside)
        bodies.addSublayer(here)
        for (n, l) in [letters, bodies, signs, badges].enumerated() { l.zPosition = CGFloat(n) * 1000 }
        surface.observe { [weak self] in
            guard let self else { return }
            layoutChanged(Set(source.vehicles.map(\.id)))
            _ = (
                source.isStale,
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
        guard let ground, let surface, !surface.isCovered else { return }
        // zoomed out they fade with the map, and are gone before they crowd it
        let strength = Float(source.showsAtAnyZoom || source.focusedVehicle != nil ? 1 : VehicleLook
            .strength(camera.zoom))
        guard strength > 0 else { rest(); return }
        if ground.content.opacity != strength { ground.content.opacity = strength }
        if !goesAlong(ground, camera) { draw() }
        drawnFrame = CACurrentMediaTime()
    }

    /// On the flat map what was drawn a moment ago lies right when all of it is moved and scaled with the ground: that is one
    /// layer to change instead of thousands.
    private func goesAlong(_ ground: MapGround, _ camera: MapCameraFrame) -> Bool {
        guard !isDriven, let d = drawnFor, d.pitch == 0, camera.pitch == 0, abs(d.heading - camera.heading) < 0.01,
              abs(camera.zoom - d.zoom) < 0.08, CACurrentMediaTime() - drawnAt < stands(camera),
              drawnPlace?.latitude == ground.place.latitude,
              drawnPlace?.longitude == ground.place.longitude else { return false }
        let k = pow(2, camera.zoom - d.zoom)
        ground.content.setAffineTransform(k == 1 ? .identity : CGAffineTransform(scaleX: k, y: k))
        return true
    }
    /// Seconds. The one the camera goes along with stands still on the screen while the ground goes by: moved with the ground it would tremble.
    private func stands(_ camera: MapCameraFrame) -> Double {
        guard let id = source.focusedVehicle, let v = source.layout.shown[id]?.speed else { return 0.045 }
        return min(0.045, 0.2 * camera.metresPerPoint / max(v, 0.01))
    }
    private var drawnFor: MapCameraFrame?, drawnPlace: CLLocationCoordinate2D?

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
        if ground != nil, active, !source.vehicles.isEmpty, !wanted { leave(); return }
        wake()
        if link != nil { draw() }
    }

    func heightsChanged() {
        ground3D += 1
        if link != nil, let surface, !surface.isCovered { draw() }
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

    private func layoutChanged(_ ids: Set<String>) {
        source.layout.keep(ids)
    }

    private func wake() {
        guard wanted, let surface else { rest(); return }
        if ground == nil {
            let g = surface.ground(band: .vehicles)
            for l in [letters, bodies, signs, badges] { g.content.addSublayer(l) }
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
        spokenOrder = SpokenOrder()
        glyphs.values.forEach { $0.remove() }
        glyphs = [:]
        placed = []
        drawnFor = nil
        // (who comes back later is not laid out by what was seen then)
        (look, behind, looks, looksAt, roomAt, roomNames, isRoomOld, isSettling) = (nil, [], [], 0, 0, [], true, false)
        letters.sublayers = nil
        ground?.close()
        ground = nil
        park()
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
            free: focusedGoes > 0 || isComing || isSettling,
            least: isDriven ? 1 / 30 : 0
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
        guard let surface, let ground, let project = surface.projection() else { return }
        ground.recentre(project)
        guard let origin = ground.origin else { return }
        let state = Self.signposts.beginInterval("draw"), start = CACurrentMediaTime()
        defer { Self.signposts.endInterval("draw", state) }
        #if DEBUG
            MapCost.add("v draws", 0.001)
        #endif
        MapCost.time("v all") { draw(surface, ground, project, origin, start) }
        #if DEBUG
            if !bodies.isHidden { MapCost.add("v paints", 0.001) }
            MapCost.add("v vehicles", Double(placed.count) / 1000)
        #endif
    }

    private func draw(
        _ surface: MapSurface,
        _ ground: MapGround,
        _ project: MapProjection,
        _ origin: CGPoint,
        _ start: CFTimeInterval
    ) {
        drawnAt = start
        (drawnFor, drawnPlace) = (surface.camera, ground.place)
        if !ground.content.affineTransform().isIdentity { ground.content.setAffineTransform(.identity) }
        let camera = surface.camera, zoom = camera.zoom, screen = surface.bounds, list = source.vehicles
        let wide = screen.insetBy(dx: -screen.width, dy: -screen.height)
        // (the camera has moved the one it goes along with: a moment later it would be ahead of the camera)
        let led = surface.host.leads ? surface.host.isSteered ? surface.host.model.carried?.vehicle : source
            .focusedVehicle : nil
        MapCost
            .time("v step") {
                source.layout
                    .step(list, at: source.engineNow(), clock: start, led: led) {
                        project.point($0).map(wide.contains) ?? false
                    }
            }
        if !surface.isMoving || abs(zoom - artZoom) > 0.7 { artZoom = (zoom * 4).rounded() / 4 }
        (fastest, focusedGoes) = (0, 0)
        var seen = Set<String>()
        var scene = Scene(
            theme: surface.theme,
            camera: camera,
            project: project,
            origin: origin,
            artZoom: artZoom,
            focus: source.focusedVehicle,
            stepsBack: source.stepsOthersBack,
            open: source.openVehicle,
            stale: source.isStale
        )
        // (laid flat the map has them again only once the world has gone)
        let drives = surface.host.world?.drives ?? 0
        scene.carried = surface.host.model.showsUser ? surface.host.model.carried : nil
        scene.world = camera.pitch > 0 || drives > 0 ? surface.host.world : nil
        (scene.drives, share) = (drives, drives)
        // (it knows them before its first picture)
        scene.fills = drives > 0 || camera.pitch > WorldFrame.flat && scene.world?.takes == true
        scene.paints = scene.drives < 1 || camera.pitch < Self.nearlyFlat
        if bodies.isHidden == scene.paints { bodies.isHidden = !scene.paints }
        if bodies.opacity != Float(1 - scene.drives) { bodies.opacity = Float(1 - scene.drives) }
        if scene.fills {
            // (measured from one place for as long as the camera is near it: the parts stay as they are then, wherever it looks)
            if zero.map({ LiveGeo.distM($0, camera.center) > 2000 }) ?? true { zero = camera.center }
            traffic.begin(round: zero ?? camera.center)
            scene.zero = traffic.zero
        }
        isComing = false
        look(at: scene.fills ? surface.host.model.levels.sight(from: scene.world?.eye) : nil)
        // (as long as the map draws any of them; and while it closes, the one that was)
        let plan = scene.drives < 1 ? surface.host.model.levels.sight(from: nil) : nil
        if pit.lies(on: plan, over: aside, scene, now: start, opens: scene.drives == 0) { isComing = true }
        let shown = pit.plan, open = pit.open(start)
        scene.ground = ground3D &+ (scene.world?.standVersion ?? 0) &* 4096
        let look = Look(scene, isMoving: surface.isMoving)
        scene.isStill = !surface.isMoving && look == self.look
        self.look = look
        MapCost.time("v land") { hideBehindLand(scene) }
        let picture = screen.insetBy(dx: -VehicleLook.edge, dy: -VehicleLook.edge)
        source.layout.drawsBodies = zoom >= VehicleLook.bodyZoom
        if zoom < VehicleLook.bodyZoom {
            (placed, isSettling) = ([], false)
            let perMetre = (scene.tilted ? 2 : 1) / camera.metresPerPoint
            for v in list {
                guard let s = source.layout.shown[v.id] else { continue }
                // (the one that is followed or open: in a tunnel, not on the mountain over it)
                let isUnder = scene.world != nil && scene.isMarked(v.id) && v.make.rail && source.layout.isUnder(v)
                if v.id == led { surface.host.stood(scene.lead(s, at: s.coordinate, under: isUnder), isExact: false) }
                guard let p = project.point(s.coordinate, height: scene.height(s, under: isUnder)),
                      picture.contains(p) else { continue }
                note(v.id, s.speed * perMetre)
                seen.insert(v.id)
                if behind.contains(v.id), !scene.isMarked(v.id) { glyph(v.id).hide(); continue }
                let g = glyph(v.id)
                g.wasDrawn = true
                _ = g.show(1)
                g.badge(v, at: p, there: s.strength, scene)
                isComing = isComing || s.change != nil
            }
        } else {
            let perMetre = 1 / camera.metresPerPoint,
                decks = scene.world.map { w in { (ride: RideWay, metres: Double) in w.heights(
                    of: ride,
                    near: metres
                ) } }
            if start >= placedUntil || placed.isEmpty {
                placed = MapCost.time("v place") {
                    let slack = surface.isMoving ? 0 : VehicleLook.step * camera.metresPerPoint / (scene.tilted ? 2 : 1)
                    return source.layout.place(
                        list,
                        clock: start,
                        slack: slack,
                        exact: led ?? source.focusedVehicle,
                        decks: decks
                    ) { c, reach in
                        // (tilted, the middle of a long one may lie far below the screen, or behind the camera, and its front be in view)
                        if scene.tilted,
                           LiveGeo.distM(c, camera.center) < reach + screen.height * camera
                               .metresPerPoint { return .yes }
                        // (its own height is known only once it is laid out: under a mountain it is anywhere from the map's plane up to the land)
                        let land = scene.world?.height(at: c) ?? 0, ends = [
                            project.point(c, height: land),
                            land == 0 ? nil : project.point(c)
                        ].compactMap { $0 }
                        guard let a = ends.first, let b = ends.last else { return .no }
                        let pad = VehicleLook.edge + reach * perMetre
                        if screen.insetBy(dx: -pad, dy: -pad).intersects(CGRect(
                            x: min(a.x, b.x),
                            y: min(a.y, b.y),
                            width: abs(a.x - b.x) + 1,
                            height: abs(a.y - b.y) + 1
                        )) { return .yes }
                        return wide.contains(a) || wide.contains(b) ? .near : .no
                    }
                }
                let most = placed.reduce(0) { max($0, $1.speed) } * perMetre * (scene.tilted ? 2 : 1)
                placedUntil = surface.isMoving ? start + min(0.05, 0.5 / max(most, 1)) : 0
            } else if let led, let n = placed.firstIndex(where: { $0.vehicle.id == led }) {
                placed[n] = source.layout.again(placed[n], decks: decks)
            }
            if let world = scene.world {
                world.puts(first: scene.focus.flatMap { id in placed.first { $0.vehicle.id == id }?.ride })
            }
            if let led, let p = placed.first(where: { $0.vehicle.id == led }) { surface.host.stood(scene.lead(p)) }
            isComing = isComing || source.layout.isEasing
            if surface.isMoving, scene.paints {
                scene.until = CACurrentMediaTime() + Self.newWork
                // (the world is given all of them in each frame: then nobody waits for a turn)
                if !scene.fills { turn += 1; scene.turn = turn }
            }
            scene.art.until = CACurrentMediaTime() + Self.newWork
            MapCost.time("v draw") {
                for p in placed {
                    seen.insert(p.vehicle.id)
                    let g = glyph(p.vehicle.id)
                    if behind.contains(p.vehicle.id), !scene.isMarked(p.vehicle.id),
                       !scene.isUnder(p) { isRoomOld = isRoomOld || g.isInPicture; g.hide(); continue }
                    // (on the plan of a level only what runs there)
                    let on = shown.map { onPlan(p, $0, isUnder: scene.isUnder(p)) } ?? (true, 1),
                        there = scene.isMarked(p.vehicle.id) ? 1 : 1 - open * (1 - min(1, on.there * 4))
                    if there <= 0 { isRoomOld = isRoomOld || g.isInPicture; g.hide(); continue }
                    g.lies(in: shown != nil && on.isHere ? here : aside)
                    if !scene.fills { isRoomOld = g.show(there) || isRoomOld }
                    // (one in a tunnel comes into the picture on its track, not up on the land to sink from there)
                    if !g.wasDrawn, scene.awaits(p) { g.hide(); isComing = true; continue }
                    g.wasDrawn = true
                    // (who is that far from the picture is not laid out before it can be there)
                    if scene.isStill, start < g.awayUntil { continue }
                    if scene.isStill, g.stays(p, scene) {
                        if g.isIn(picture, origin, speed: p.speed) {
                            note(p.vehicle.id, p.speed * g.perMetre)
                            if scene.fills { give(
                                g,
                                marked: scene.isMarked(p.vehicle.id) ? p.vehicle.make : nil,
                                most: there
                            ) }
                        }
                        continue
                    }
                    let was = g.isInPicture
                    // (what takes making waits for its turn while the map moves: until then it is a badge)
                    if g.hasBody || !scene.paints || scene.hasTime {
                        g.body(p, scene)
                    } else if scene.fills {
                        var s = scene
                        s.paints = false
                        g.body(p, s)
                    } else if !scene.isAside(p.vehicle.id), let at = project.point(
                        p.middle,
                        height: scene.height(p, scene.heights(p))
                    ) {
                        g.badge(p.vehicle, at: at, there: p.shown.strength, scene)
                    }
                    isComing = isComing || g.isComing
                    // (who is out of the picture neither asks for a frame nor changes one)
                    let isIn = g.isIn(picture, origin, speed: p.speed)
                    if isIn || was { isRoomOld = true }
                    guard isIn else { g.goes(from: picture, origin, speed: p.speed, now: start); continue }
                    note(p.vehicle.id, p.speed * g.perMetre)
                    if scene.fills { give(g, marked: scene.isMarked(p.vehicle.id) ? p.vehicle.make : nil, most: there) }
                }
            }
        }
        carry(scene)
        for (id, g) in glyphs where !seen.contains(id) {
            g.remove()
            glyphs[id] = nil
            isRoomOld = true
        }
        if zoom >= VehicleLook.bodyZoom { MapCost.time("v room") { makeRoom(start, origin, isStill: scene.isStill) } }
        if scene.paints { MapCost.time("v order") { nearestLast(start, isTilted: scene.tilted) } }
        if scene.fills { isDriven = true; scene.world?.drive(traffic, now: !surface.isMoving) }
        else if isDriven { park() }
        drawSectors(scene)
    }

    /// Metres over the rails at which one sits.
    fileprivate static let seatM = 1.5
    /// The traveller's dot sits in the vehicle they are in: at its place in it, on its track, as high as it.
    private func carry(_ scene: Scene) {
        guard let host = surface?.host, let c = host.model.carried else { return }
        let to = seat(c, scene, host)
        // (the map does not have it any more, as after the ride of a journey: the dot is where the fixes are, not where that was last)
        if to != nil || host.carried != nil { host.carry(to) }
    }
    private func seat(_ c: MapModel.Carried, _ scene: Scene,
                      _ host: MapHost) -> (at: CLLocationCoordinate2D, sea: Double?)?
    {
        guard let v = source.vehicles.first(where: { $0.id == c.vehicle }) else { return nil }
        if source.layout.isGoing(c.vehicle) { return host.model.carriedPlace(0).map { ($0, nil) } }
        if let p = placed.first(where: { $0.vehicle.id == c.vehicle }), let (at, along) = p.place(ahead: c.metres) {
            let at = c.isEntering ? host.model.carriedPlace(0) ?? at : at
            // (where one sits, not on the rails)
            let sea = scene.world == nil ? nil : scene.heights(p)
                .map { $0.at(along, now: CACurrentMediaTime()).sea + Self.seatM }
            return (at, sea)
        }
        return ((c.isEntering ? host.model.carriedPlace(0) : nil) ?? source.layout.middle(of: v, ahead: c.metres))
            .map { ($0, nil) }
    }

    /// All that the vehicles are laid out by but themselves: when nothing of it is another, only those are laid out again that have moved.
    private struct Look: Equatable {
        private let numbers: [Double], theme: MapTheme, focus: String?, open: String?, isOn: [Bool], ground: Int,
                    zero: LocalFrame?

        init(_ s: Scene, isMoving: Bool) {
            let c = s.camera
            // (as high as the world draws the sea and a mountain: it grows as it comes, and moves with its middle)
            numbers = [
                c.center.latitude,
                c.center.longitude,
                c.zoom,
                c.heading,
                c.pitch,
                s.artZoom,
                s.drives,
                Double(s.origin.x),
                Double(s.origin.y),
                s.world?.up(0) ?? 0,
                s.world?.up(1000) ?? 0,
                s.carried?.metres ?? -1e6
            ]
            (theme, focus, open, isOn, ground, zero) = (
                s.theme,
                s.focus,
                s.open,
                [s.stale, s.paints, s.fills, s.world == nil, isMoving, s.stepsBack],
                s.ground,
                s.zero
            )
        }
    }
    private var look: Look?, zero: CLLocationCoordinate2D?
    /// Another number whenever the world says that heights have changed.
    private var ground3D = 0

    /// One is just appearing in the world, or glides to another height: frame by frame.
    private(set) var isComing = false

    /// How much of them the world drew when it last said so.
    private var share = 0.0

    /// In the middle of its frame: what the map draws of them gives way in the same one.
    func drivesChanged() {
        let now = surface?.host.world?.drives ?? 0, was = share
        guard now != was else { return }
        share = now
        bodies.opacity = Float(1 - now)
        // (what neither drew has to be laid out again, or put away)
        if [now, was]
            .contains(where: { $0 == 0 || $0 == 1 })
        { DispatchQueue.main.async { [weak self] in
            self?.heightsChanged()
        } }
    }

    /// The level of a station that is looked at, and since when; and the one that was until a moment ago.
    private var sight: LevelSight?, sightAt = -Double.infinity, left: LevelSight?
    /// How far the world has opened each of them: it begins once it has the pit, which may be a while after the level was chosen.
    private var opened: (sight: Float, left: Float) = (0, 0)
    /// Seconds for which it is asked in each frame whether the pit is there.
    private static let digs = 10.0
    private func look(at new: LevelSight?) {
        if new?.floor != sight?.floor || new?.scene.key != sight?.scene.key {
            (left, sightAt) = (sight ?? left, drawnAt)
            // (opened again while it was closing)
            if left?.floor == new?.floor, left?.scene.key == new?.scene.key { left = nil }
        }
        sight = new
        let world = surface?.host.world
        func open(_ l: LevelSight?) -> Float {
            l.map { Float(world?.opened($0.scene.key, $0.floor) ?? 0) } ?? 0
        }
        opened = (open(sight), open(left))
        if opened.left == 0, drawnAt - sightAt > LevelStay.takes { left = nil }
        if left != nil || sight != nil && opened.sight < 1 && drawnAt - sightAt < Self.digs { isComing = true }
    }
    /// Hands a vehicle to the world. Where one looks at a level of a station, all but those on it are left out within its rim (`LevelSight`), and with the last of one its badge goes, as far as the world has opened it; that of the one
    /// that is followed or open stays: it says where the train is.
    /// - Parameters:
    ///   - marked: the one that is followed or open, as what it is
    ///   - most: how much of its badge there is by the flat map's plan, while the map still draws some of it
    private func give(_ g: VehicleGlyph, marked: VehicleMake?, most: Float) {
        if let marked { g.keepArt(marked) }
        guard let look = sight ?? left, !g.coaches.isEmpty else {
            g.level.leave(drawnAt)
            traffic.add(g.coaches)
            isRoomOld = g.show(most) || isRoomOld
            return
        }
        let isHere = sight != nil && look.has(g.coaches, round: traffic.zero)
        if g.level.go(isHere, isNew: drawnAt - sightAt <= LevelStay.takes, now: drawnAt) { isComing = true }
        let seen = look.seen(g.coaches, round: traffic.zero, on: g.level.on)
        traffic.add(seen)
        // (its last quarter takes the badge with it)
        var there: Float = 1
        if marked == nil { for (l, open) in [(sight, opened.sight), (left, opened.left)] {
            if let l, open > 0 { there -= open * (1 - min(1, l.out(seen, round: traffic.zero) * 4)) }
        } }
        isRoomOld = g.show(min(most, max(0, there))) || isRoomOld
    }

    /// On the flat map: whether it is on the level whose plan is shown, and how much of it is to be seen. What is not on it goes under the plan's edge (`FlatPit`).
    private func onPlan(_ p: VehicleLayout.Placed, _ plan: LevelSight, isUnder: Bool) -> (isHere: Bool, there: Float) {
        guard let parts = p.cars else {
            let isHere = plan.sees(p.middle, isUnder: isUnder)
            return (isHere, isHere ? 1 : plan.out([(p.middle, p.middle)]))
        }
        return plan.has(parts, isUnder: isUnder) ? (true, 1) : (false, plan.out(parts))
    }

    /// The world has none of them any more.
    private func park() {
        guard isDriven else { return }
        isDriven = false
        traffic.begin(round: traffic.zero.place(.zero))
        surface?.host.world?.drive(traffic, now: true)
    }

    /// Those a mountain stands before, and who is looked at next: a few in each frame, so that all have had their turn within a second (`VehicleLook.looks`).
    private var behind = Set<String>(), looks: [String] = [], looksOf = 0, looksAt = 0.0, lookedAt = 0.0
    private static let stands3D = 6.0

    private func hideBehindLand(_ s: Scene) {
        guard let world = s.world else { if !behind.isEmpty { behind = [] }; looks = []; return }
        let since = drawnAt - lookedAt
        lookedAt = drawnAt
        if looks.isEmpty {
            // (on the resting map once a second)
            guard !s.isStill || drawnAt - looksAt >= 1 else { return }
            (looks, looksOf, looksAt) = (Array(glyphs.keys), glyphs.count, drawnAt)
        }
        for _ in 0 ..< VehicleLook.looks(of: looksOf, since: since) {
            guard let id = looks.popLast() else { return }
            guard let c = source.layout.shown[id]?.coordinate else { behind.remove(id); continue }
            // (a cabin hangs far above the land)
            let above = glyphs[id]?.hangsAt.flatMap { h in world.land(at: c).map { h - $0 } } ?? 0
            if world.isHidden(c, above: max(Self.stands3D, above)) { behind.insert(id) } else { behind.remove(id) }
        }
    }

    /// Where vehicles are close together their badges move along them until each has room, the open one's first; one without any
    /// goes. So they do beside the names of railway stations (`MapHost.stationNames`), and of nothing else on the map. Then as many say where they go as have room beside all the badges.
    private func makeRoom(_ now: CFTimeInterval, _ origin: CGPoint, isStill: Bool) {
        let names = (surface?.host.stationNames ?? []).map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
        if names != roomNames { (roomNames, isRoomOld) = (names, true) }
        // (where only they move ten times a second, and only after one of them has; and as long as one goes along its vehicle)
        guard !isStill || isRoomOld && now - roomAt >= 0.1 || now < roomAt || isSettling else { return }
        isRoomOld = false
        let seen = glyphs.filter { $0.value.isSeen && $0.value.isInPicture }.sorted { ($0.value.rank, $1.key) > (
            $1.value.rank,
            $0.key
        ) }
        let dt = min(0.1, max(0, now - roomAt))
        roomAt = now
        var taken: [(String, CGRect)] = []
        taken.reserveCapacity(seen.count * 2 + names.count)
        taken += names.map { ("", $0) }
        for (id, g) in seen {
            let at = g.z > 0 ? 0 : g.places
                .first { p in let box = g.box(at: p); return !taken.contains { $0.1.intersects(box) } }
            g.settle(at, dt)
            if at != nil { taken.append((id, g.box)) }
        }
        isSettling = seen.contains { $0.value.isSettling }
        #if DEBUG
            debugRooms += 1
        #endif
        for (id, g) in seen {
            guard let r = g.signBox else { continue }
            // (one that went comes back only when there is plenty)
            let room = g.isSigned ? r : r.insetBy(dx: -10, dy: -5)
            let free = g.z > 0 || g.hasRoom && !taken.contains { $0.0 != id && $0.1.intersects(room) }
            g.setSigned(free)
            if free { taken.append((id, r)) }
        }
    }
    private var roomAt = 0.0, orderedAt = 0.0, isRoomOld = true, roomNames: [CGRect] = []
    /// A badge is on its way along its vehicle to where there is room: frame by frame.
    private(set) var isSettling = false

    /// On the tilted map what stands nearer covers what is behind it: of two bodies the one lower on the screen where they meet.
    /// A few times a second are enough.
    private func nearestLast(_ now: CFTimeInterval, isTilted: Bool) {
        guard now - orderedAt > 0.2 || now < orderedAt else { return }
        orderedAt = now
        guard isTilted else { for g in glyphs.values { g.setDepth(0) }; return }
        let all = glyphs.values.compactMap { g in g.outline.map { (g, $0.line, $0.box) } }
            .sorted { $0.2.maxY < $1.2.maxY }
        var z = Array(0 ..< all.count), pairs: [(near: Int, far: Int)] = []
        for i in all.indices { for j in all.indices.dropFirst(i + 1) where all[i].2.intersects(all[j].2) {
            if let d = VehicleLook.nearer(all[i].1, all[j].1) { pairs.append(d > 0 ? (i, j) : (j, i)) }
        } }
        for _ in 0 ..< 4 {
            var isDone = true
            for p in pairs where z[p.near] <= z[p.far] { z[p.near] = z[p.far] + 1; isDone = false }
            if isDone { break }
        }
        for (n, a) in all.enumerated() { a.0.setDepth(z[n]) }
    }

    private func glyph(_ id: String) -> VehicleGlyph {
        if let g = glyphs[id] { return g }
        let g = VehicleGlyph(bodies: aside, signs: signs, badges: badges)
        glyphs[id] = g
        return g
    }

    /// From close, the sectors of the platform the followed (or open) train is coming to, or stands at.
    private func drawSectors(_ s: Scene) {
        var out: [(String, CGPoint)] = []
        if s.camera.zoom >= 17, let id = s.focus ?? s.open, let shown = source.layout.shown[id],
           shown.hop.mode == .rail,
           LiveGeo.distM(shown.coordinate, shown.hop.to) <= 90
        {
            out = source.sectors(at: shown.hop.to).compactMap { x in s.point(
                x.coordinate,
                height: s.world?.height(at: x.coordinate) ?? 0
            ).map { (x.letter, $0) } }
        }
        while (letters.sublayers?.count ?? 0) > out.count { letters.sublayers?.last?.removeFromSuperlayer() }
        for (n, (letter, p)) in out.enumerated() {
            let l = letters.sublayers
                .flatMap { n < $0.count ? $0[n] : nil } ?? { let l = StillLayer(); letters.addSublayer(l); return l }()
            VehicleGlyph.show(MapNameStyle(size: 12, weight: .bold).image(letter, s.theme), on: l, at: p)
        }
    }

    /// What a frame's vehicles are drawn with.
    struct Scene {
        var theme: MapTheme, camera: MapCameraFrame, project: MapProjection, origin: CGPoint, artZoom: Double
        var focus: String?, stepsBack: Bool, open: String?, stale: Bool
        /// The one the traveller is in, and where in it their dot is.
        var carried: MapModel.Carried?
        /// The land they stand on; nil on the flat map.
        var world: MapWorld?
        /// Until when this frame may draw new pictures and add layers.
        var until = CFTimeInterval.infinity
        var hasTime: Bool { CACurrentMediaTime() < until }
        /// The real vehicles' pictures take longer to draw, and those of a whole train come at once: a few in each frame, also of a map at rest.
        final class Art {
            var until = CFTimeInterval.infinity, drawn = 0
            /// Whether one more may be drawn now: one always may, so that all get their turn.
            func next() -> Bool {
                defer { drawn += 1 }; return drawn == 0 || CACurrentMediaTime() < until
            }
        }
        let art = Art()
        /// Counts the frames while the map moves: whose turn it is to be laid out anew.
        var turn: Int?
        /// How much of the parts the world draws, 0…1, what their places in it are measured from, and whether their layers are laid out as well.
        var drives = 0.0, zero: LocalFrame?, paints = true
        /// Whether the world gets them: also a moment before it draws any.
        var fills = false
        /// Another number whenever they may stand on something else.
        var ground = 0
        /// The map rests, and nothing but the vehicles themselves is another than when they were last drawn.
        var isStill = false

        /// On the ground's content; nil: behind the camera.
        /// - Parameter height: metres above the map's plane
        func point(_ c: CLLocationCoordinate2D,
                   height: Double = 0) -> CGPoint?
        {
            project.point(c, height: height).map(place)
        }
        /// How high one is that is a single point; between its places it goes about straight.
        func height(_ v: VehicleMotion.Shown, under: Bool = false) -> Double {
            guard let world else { return 0 }
            let d = LiveGeo.xy(v.hop.to, from: v.hop.from)
            return world.height(at: v.coordinate, toward: SIMD2(d.x, d.y), v.hop.mode, under: under)
        }
        /// How high the one stands that the camera goes along with: as it is drawn.
        func lead(_ v: VehicleMotion.Shown, at c: CLLocationCoordinate2D, under: Bool) -> WorldLead {
            guard let world else { return .land }
            let d = LiveGeo.xy(v.hop.to, from: v.hop.from)
            guard let sea = world.stand(at: c, toward: SIMD2(d.x, d.y), v.hop.mode, under: under)?.sea
            else { return .unknown }
            // (in a tunnel whose rails are not known yet that is the land over it: not up there for the moment until they are)
            if under, let top = world.land(at: c), abs(sea - top) < 0.5 { return .unknown }
            return .at(sea)
        }
        func lead(_ p: VehicleLayout.Placed) -> WorldLead {
            guard world != nil, let h = heights(p), let rear = p.along.first?.0,
                  let front = p.along.last?.1
            else { return lead(
                p.shown,
                at: p.middle,
                under: p.tunnel.contains(true)
            ) }
            return .at(h.at((rear + front) / 2, now: CACurrentMediaTime()).sea)
        }
        /// The heights of the way it lies on, when they are known.
        func heights(_ p: VehicleLayout.Placed) -> RideHeights? {
            guard let world, let ride = p.ride, let rear = p.along.first?.0,
                  let front = p.along.last?.1 else { return nil }
            var h = world.heights(of: ride, near: (rear + front) / 2)
            h?.arm = p.vehicle.make.arm
            return h
        }
        /// How high the middle of one is.
        func height(_ p: VehicleLayout.Placed, _ h: RideHeights?) -> Double {
            guard let world, let h, let rear = p.along.first?.0, let front = p.along.last?.1 else { return height(
                p.shown,
                under: p.tunnel.contains(true)
            ) }
            return world.up(h.at((rear + front) / 2, now: CACurrentMediaTime()).sea)
        }
        /// Whether a train in a tunnel has no heights yet, and will in a moment.
        func awaits(_ p: VehicleLayout.Placed) -> Bool {
            guard let world, let ride = p.ride, p.vehicle.make.rail, p.tunnel.contains(true),
                  let rear = p.along.first?.0, let front = p.along.last?.1 else { return false }
            return world.awaits(ride, near: (rear + front) / 2)
        }
        /// Whether any of it is under the ground: as its heights say, which are what it is drawn by; until they are known, as OpenStreetMap says.
        func isUnder(_ p: VehicleLayout.Placed) -> Bool {
            guard let h = heights(p) else { return p.tunnel.contains(true) }
            let now = CACurrentMediaTime()
            return p.along.contains { h.at(($0.0 + $0.1) / 2, now: now).under }
        }
        func isMarked(_ id: String) -> Bool {
            focus == id || open == id
        }
        func place(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x - origin.x, y: p.y - origin.y)
        }
        var tilted: Bool { camera.pitch > 3 }
        func isAside(_ id: String) -> Bool {
            stepsBack && focus != nil && focus != id
        }
        /// How strongly the flat map draws it. (Not fainter without live data: its badge or dot says that, and pale is what is under the ground.)
        func alpha(_ v: MapVehicle, faded: Double) -> Double {
            isAside(v.id) ? 0.3 : stale ? faded : 1
        }
    }

    #if DEBUG
        /// What is drawn and where its zero lies on the screen, for the tests: nothing is drawn offscreen.
        var debugContent: (CALayer, CGPoint)? { ground.flatMap { g in g.origin.map { (g.content, $0) } } }
        /// How often room was made for the badges.
        private(set) var debugRooms = 0
        /// How each part of one is drawn on the flat map.
        func debugArt(_ id: String) -> [VehicleArt.Car] {
            glyphs[id]?.debugArt ?? []
        }
        /// Of each part that is seen: whether its roof is its model's, and whether its side is.
        func debugModel(_ id: String) -> [(roof: Bool, side: Bool)] {
            glyphs[id]?.debugModel ?? []
        }
        /// How strongly each part's roof is drawn.
        func debugRoofs(_ id: String) -> [Float] {
            glyphs[id]?.debugRoofs ?? []
        }
        /// The edge of a level's plan: how far it is open, whether it lies over those that are not on the level, whether one is among those that are, and where the mask is on the content.
        func debugPit(_ id: String) -> (open: Float, isMasked: Bool, isHere: Bool, at: CGPoint) {
            (
                pit.open(CACurrentMediaTime()),
                aside.mask != nil && pit.debugVeil == 0,
                glyphs[id]?.isIn(here) == true,
                pit.debugAt
            )
        }
        /// Points between where a vehicle without a way is seen and where the map has its place.
        func debugOff(_ id: String, _ c: CLLocationCoordinate2D) -> Double? {
            guard let surface, let ground, let at = ground.seenAt,
                  let p = glyphs[id]?.debugMiddle?.applying(ground.content.affineTransform()) else { return nil }
            let there = surface.point(for: c)
            return hypot(at.x + p.x - there.x, at.y + p.y - there.y)
        }
        /// How strongly the flat map draws a vehicle's body, and its badge or dot.
        func debugStrength(_ id: String) -> (body: Float, badge: Float)? {
            glyphs[id]?.debugStrength
        }
        /// Where its body lies among the others: the higher, the nearer.
        func debugDepth(_ id: String) -> Double? {
            glyphs[id].flatMap { $0.debugMiddle == nil ? nil : $0.debugDepth }
        }
        /// Where on the screen a vehicle's last part is drawn, or its badge.
        func debugPlace(_ id: String) -> CGPoint? {
            guard let ground, let at = ground.seenAt, let g = glyphs[id] else { return nil }
            let p = (g.debugMiddle ?? CGPoint(x: g.box.midX, y: g.box.midY)).applying(ground.content.affineTransform())
            return CGPoint(x: at.x + p.x, y: at.y + p.y)
        }
        /// Its badge on the map's view; nil: it has no room for one.
        func debugBox(_ id: String) -> CGRect? {
            glyphs[id].flatMap { g in
                g.hasRoom && g.isSeen ? ground?.origin.map { g.box.offsetBy(
                    dx: $0.x,
                    dy: $0.y
                ) } : nil
            }
        }
        /// How much of the parts the map itself draws.
        var debugBodies: Float { bodies.isHidden ? 0 : bodies.opacity }
        /// Those that say where they go.
        var signed: [String] { glyphs.filter(\.value.isSigned).keys.sorted() }
        func isElement(_ e: UIAccessibilityElement, of id: String) -> Bool {
            spokenOnes[id] === e
        }
    #endif

    // MARK: Touch and VoiceOver

    func hits(at point: CGPoint) -> [MapHit<String>] {
        guard let origin = ground?.origin else { return [] }
        let p = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        return glyphs.compactMap { id, g in
            let d = g.distance(to: p)
            return d <= MapTapPicker.reach ? MapHit(
                rank: .vehicle,
                distance: d,
                target: id,
                z: g.z,
                centre: hypot(p.x - g.box.midX, p.y - g.box.midY)
            ) : nil
        }
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        source.vehicleTapped(id)
    }

    /// Those on the free part of the map, the nearest its middle first when the map was last moved (`SpokenOrder`): one element
    /// each for as long as it is there, so that VoiceOver stays with the one it is on.
    private func spoken(in container: UIView) -> [UIAccessibilityElement] {
        guard let surface, let origin = ground?.origin else { return [] }
        let free = surface.host.freeRect, middle = CGPoint(x: free.midX - origin.x, y: free.midY - origin.y),
            there = free.offsetBy(
                dx: -origin.x,
                dy: -origin.y
            )
        var seen: [String: MapVehicle] = [:], far: [String: Double] = [:]
        for v in source.vehicles {
            guard let g = glyphs[v.id], g.isSeen, g.box.intersects(there) else { continue }
            (seen[v.id], far[v.id]) = (v, hypot(g.box.midX - middle.x, g.box.midY - middle.y))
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
        guard let surface, let origin = ground?.origin, let g = glyphs[id] else { return .zero }
        return UIAccessibility.convertToScreenCoordinates(
            g.box.offsetBy(dx: origin.x, dy: origin.y),
            in: surface.host.view
        )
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
        override func accessibilityActivate() -> Bool {
            layer?.open(id) ?? false
        }
    }
}

/// One vehicle's layers.
final class VehicleGlyph {
    private let body = StillLayer(), top = StillLayer(), badge = StillLayer(), sign = StillLayer()
    /// The body from below: what joins the parts, their sides, their roofs.
    private let links = StillLayer(), walls = StillLayer(), roofs = StillLayer()
    private var cars: [(layer: CALayer, art: VehicleArt.Car?)] = [], joints: [CALayer] = []
    private var dot: CALayer?
    /// On a tilted map the side one sees of each part, and the rear or front.
    private var sides: [CALayer] = [], ends: [CALayer] = []
    /// Each part from its rear to its front, on the body; nil: behind the camera.
    private var spans: [(CGPoint, CGPoint)?] = [], half = 0.0
    /// Some of the parts that are to be seen are behind the camera, others before it. (Those left out of a long train have no place either.)
    private var isCutByCamera = false
    private var words: Words?
    /// The badge's frame on the ground's content.
    private(set) var box = CGRect.zero

    /// How far along the vehicle from its middle the badge is (a share of its length), and whether there is room for it.
    private var along = 0.0, wanted = 0.0
    private(set) var hasRoom = true
    /// Where it may be: where it is, else in the middle, else nearer one of the ends.
    var places: [Double] { spans.count < 2 ? [0] : wanted == 0 ? [0, 0.25, -0.25, 0.42, -0.42] : [
        wanted,
        0,
        0.25,
        -0.25,
        0.42,
        -0.42
    ] }
    /// Who gets room first: the open one, then the longer, then who had it.
    var rank: Double { z * 1000 + Double(spans.count) + (hasRoom ? 0.5 : 0) }
    private var badgeSize = CGSize.zero

    /// Where the sign with its destination is; nil: it has none.
    private(set) var signBox: CGRect?
    private(set) var isSigned = false
    /// The parts are there, though maybe unseen: from further away it is only a badge.
    var hasBody: Bool { !cars.isEmpty || dot != nil }
    /// The zoom its parts' pictures are drawn for.
    private var artZoom: Double?
    /// Which way a funicular went where it was last steep enough to tell.
    private var climbs: Bool?
    /// Its parts for the world to draw, and since when it is there.
    private(set) var coaches: [Traffic.Coach] = []
    /// How high above the sea it hangs on its rope; nil: it stands on something.
    private(set) var hangsAt: Double?
    private let born = CACurrentMediaTime()
    private(set) var isComing = false
    /// Points on the screen for each metre it goes, where it is.
    private(set) var perMetre = 0.0
    /// As what it was last laid out (`VehicleLayout.Placed.stamp`), and by which heights; nil: it has to be again.
    private var laidAs: (stamp: Int, heights: Int?)?
    /// What its parts in the world were made of, how high each end of each stands above the sea, and which are under the ground.
    private struct Stood { var stamp: Int, heights: Int?, ground: Int, zero: LocalFrame?, width: Double, colour: UInt32,
                               flags: UInt32, doors: Bool, high: Double
    }
    private var stood: Stood?, seas: [(rear: Double?, front: Double?)] = [], under: [Bool] = []
    private static let comes = 0.25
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

        init?(_ c: CLLocationCoordinate2D, height: Double, _ s: VehicleLayer.Scene) {
            guard let p = s.point(c, height: height), let e = s.point(
                LiveGeo.offset(c, east: 10, north: 0),
                height: height
            ), let n = s.point(LiveGeo.offset(c, east: 0, north: 10), height: height) else { return nil }
            (at, east, north) = (p, CGVector(dx: e.x - p.x, dy: e.y - p.y), CGVector(dx: n.x - p.x, dy: n.y - p.y))
        }

        /// What takes the ground round the place as it lay then to how it lies now.
        func turned(from old: Pose) -> CGAffineTransform {
            CGAffineTransform(a: old.east.dx, b: old.east.dy, c: old.north.dx, d: old.north.dy, tx: 0, ty: 0).inverted()
                .concatenating(CGAffineTransform(a: east.dx, b: east.dy, c: north.dx, d: north.dy, tx: 0, ty: 0))
        }
    }

    init(bodies: CALayer, signs: CALayer, badges: CALayer) {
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

    /// It has been in the picture, or could have been.
    var wasDrawn = false
    /// A mountain is before it.
    func hide() {
        (laidAs, isInPicture, awayUntil) = (nil, false, 0)
        (body.isHidden, top.isHidden) = (true, true)
        signBox = nil
        setSigned(false)
    }

    func remove() {
        body.removeFromSuperlayer()
        top.removeFromSuperlayer()
        sign.removeFromSuperlayer()
    }

    /// Other colours: every picture is drawn anew.
    func forget() {
        clearBody(); (laidAs, stood) = (nil, nil)
    }

    /// It lies where it lay, and on the resting map nothing about it has changed.
    func stays(_ p: VehicleLayout.Placed, _ s: VehicleLayer.Scene) -> Bool {
        guard let laidAs, laidAs.stamp == p.stamp, !isComing else { return false }
        return s.heights(p)?.version == laidAs.heights
    }

    /// Whether any of it is to be seen on this part of the screen.
    /// - Parameter speed: metres a second: a fast one counts as being in it a moment earlier, or it would come up well inside it (`VehicleLook.ahead`)
    func isIn(_ screen: CGRect, _ origin: CGPoint, speed: Double) -> Bool {
        let more = VehicleLook.ahead(speed * perMetre), screen = screen.insetBy(dx: -more, dy: -more)
        isInPicture = if spans.isEmpty { !top.isHidden && screen.intersects(box.offsetBy(dx: origin.x, dy: origin.y)) }
        else if isCutByCamera { true }
        else { outline.map { screen.intersects($0.box.offsetBy(dx: origin.x, dy: origin.y)) } ?? false }
        awayUntil = 0
        return isInPicture
    }

    /// Whether it was when it was last asked, and until when it cannot be: not before then is it laid out again on the resting map.
    private(set) var isInPicture = false, awayUntil = 0.0

    /// It is out of the picture: how long it takes to come there at least.
    func goes(from screen: CGRect, _ origin: CGPoint, speed: Double, now: Double) {
        guard let b = outline?.box.offsetBy(dx: origin.x, dy: origin.y)
        else { return } // (behind the camera nobody knows)
        let gap = max(screen.minX - b.maxX, b.minX - screen.maxX, screen.minY - b.maxY, b.minY - screen.maxY)
        awayUntil = now + VehicleLook.away(gap, speed: speed, pointsPerMetre: perMetre)
    }

    private func clearBody() {
        for l in [links, walls, roofs] { l.sublayers = nil }
        (cars, joints, dot, sides, ends) = ([], [], nil, [], [])
        laid = nil
    }

    static func show(_ image: UIImage, on l: CALayer, at p: CGPoint, scale: CGFloat = 1) {
        let cg = image.cgImage
        if l.contents as! CGImage? !== cg { l.contents = cg; l.contentsScale = image.scale }
        l.bounds = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
        l.position = p
    }

    #if DEBUG
        var debugStrength: (body: Float, badge: Float) { (body.opacity, top.opacity) }
        var debugDepth: Double { body.zPosition }
        var debugRoofs: [Float] { cars.map { $0.layer.isHidden ? 0 : $0.layer.opacity } }
        func isIn(_ l: CALayer) -> Bool {
            body.superlayer === l
        }
        var debugArt: [VehicleArt.Car] { cars.compactMap(\.art) }
        var debugModel: [(roof: Bool, side: Bool)] {
            zip(cars, sides).filter { !$0.0.layer.isHidden }.compactMap { c, side in
                // (one that lies flat has no sides)
                c.art.map { a in (
                    a.top != nil,
                    side.isHidden ? a.top != nil : a.top.flatMap(VehicleTops.shared.walls).map {
                        side.contents as! CGImage? === $0.side || side.contents as! CGImage? === $0.left
                    } ?? false
                ) }
            }
        }
        var debugMiddle: CGPoint? { spans.first?.map { body.convert(
            CGPoint(x: ($0.0.x + $0.1.x) / 2, y: ($0.0.y + $0.1.y) / 2),
            to: body.superlayer
        ) } }
    #endif
    var isSeen: Bool { !top.isHidden && shown > 0 }
    /// How far it is on the level of a station that is looked at.
    var level = LevelStay()
    /// How strong its badge is by itself, and how much of that is left of it as it goes under a level's rim.
    private var strength: Float = 1, shown: Float = 1
    /// (with none of it left it is only not seen: hidden, it would be laid out anew in each frame)
    /// - Returns: whether it takes room now and did not, or the other way round
    func show(_ share: Float) -> Bool {
        let was = shown
        shown = share
        if (was > 0) != (share > 0) { body.opacity = share > 0 ? solid : 0 }
        if top.opacity != strength * share {
            top.opacity = strength * share
            if isSigned { sign.opacity = top.opacity }
        }
        return (was > 0) != (share > 0)
    }
    /// How strong its body is by itself: nothing while it waits for its pictures.
    private var solid: Float = 1
    /// Into which layer its parts go.
    func lies(in l: CALayer) {
        if body.superlayer !== l { l.addSublayer(body) }
    }
    var z: Double { top.zPosition }

    /// What its badge says, in the colours of the map, made when one of them changes: to measure and look up the words costs
    /// more than to move them.
    private struct Words {
        var line: ShownLine, extra: Bool, live: Bool, headsign: String?, theme: MapTheme
        var fill: UInt32, size: CGSize, badge: UIImage, sign: UIImage?
    }

    private func words(_ v: MapVehicle, signed: Bool, _ s: VehicleLayer.Scene) -> Words {
        let headsign = signed && !v.headsign.isEmpty ? v.headsign : nil
        if let w = words, w.line == v.line, w.extra == v.extra, w.live == v.live, w.headsign == headsign,
           w.theme == s.theme { return w }
        if let w = words, w.line == v.line, w.theme == s.theme, !s.hasTime { return w } // (its turn comes)
        let c = LineColors.color(for: v.line), icon = MapIcon.vehicle(v.line, extra: v.extra, isLive: v.live)
        let w = Words(
            line: v.line,
            extra: v.extra,
            live: v.live,
            headsign: headsign,
            theme: s.theme,
            fill: s.theme.dark ? c.darkLine : c.bg,
            size: icon.size,
            badge: icon.image(s.theme),
            sign: headsign.map { MapNameStyle(size: 11, ink: 0x444444, darkInk: 0xE5E5E5, maxWidth: 160).image(
                "→ \($0)",
                s.theme
            ) }
        )
        words = w
        return w
    }

    // MARK: From further away

    /// - Parameter there: how much of it is there, less while it changes its track
    func badge(_ v: MapVehicle, at p: CGPoint, there: Double = 1, _ s: VehicleLayer.Scene) {
        if !body.isHidden { body.isHidden = true }
        coaches.removeAll(keepingCapacity: true)
        (laidAs, stood) = (nil, nil)
        var c = s.place(p)
        let marked = s.focus == v.id || s.open == v.id
        top.isHidden = false // (from near, those beside the one that is followed have none)
        // a dot in the line's colour; the followed one says which it is
        let size: CGSize
        if marked {
            let w = words(v, signed: false, s)
            size = w.size
            // (above the traveller's dot, which would hide what it says)
            if s.carried?.vehicle == v.id { c.y -= Self.dotRoom + size.height / 2 }
            Self.show(w.badge, on: badge, at: c)
        } else {
            let icon = dotIcon(v, s.theme), scale = VehicleLook.dotScale(s.camera.zoom)
            size = CGSize(width: icon.size.width * scale, height: icon.size.height * scale)
            Self.show(icon.image, on: badge, at: c, scale: scale)
        }
        signBox = nil
        setSigned(false)
        (along, wanted) = (0, 0)
        settle(0, 0)
        strength = Float(s.alpha(v, faded: 0.45) * there)
        top.opacity = strength * shown
        top.zPosition = marked ? 1 : 0
        (spans, laid) = ([], nil)
        box = CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
    }

    private var far: (line: ShownLine, live: Bool, theme: MapTheme, size: CGSize, image: UIImage)?
    private func dotIcon(_ v: MapVehicle, _ theme: MapTheme) -> (size: CGSize, image: UIImage) {
        if let f = far, f.line == v.line, f.live == v.live, f.theme == theme { return (f.size, f.image) }
        let icon = MapIcon.vehicleDot(LineColors.color(for: v.line), isLive: v.live), image = icon.image(theme)
        far = (v.line, v.live, theme, icon.size, image)
        return (icon.size, image)
    }

    // MARK: True to size

    func body(_ p: VehicleLayout.Placed, _ s: VehicleLayer.Scene) {
        let v = p.vehicle, make = v.make, zoom = s.camera.zoom, perMetre = 1 / s.camera.metresPerPoint
        let W = CGFloat(VehicleLook.width(make, zoom: zoom, pointsPerMetre: perMetre)), words = words(
            v,
            signed: zoom >= VehicleLook.signZoom,
            s
        ), fill = words.fill
        let marked = s.focus == v.id || s.open == v.id
        let heights = s.heights(p), height = s.height(p, heights), at = p.middle, pose = Pose(at, height: height, s)
        let there = p.shown.strength
        isComing = p.shown.change != nil
        sits = s.carried?.vehicle == v.id ? p.place(ahead: s.carried!.metres).flatMap { s.point(
            $0.at,
            height: heights == nil ? height : height + VehicleLayer.seatM
        ) } : nil
        laidAs = (p.stamp, heights?.version)
        if !isComing, let turn = s.turn, turn % Self.turns != slot, !marked, !body.isHidden, let pose, let laid,
           laid.tilted == s.tilted, cars.count == p.cars?.count ?? 0
        {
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
        solid = Float(s.alpha(v, faded: 0.55) * there)
        var middle = s.point(at, height: height), lift = W / 2
        if let parts = p.cars {
            if s.paints, dot != nil || cars.count != parts.count {
                // (it has been seen: it goes on as a plain one, and is not gone while the pictures of what it is now come)
                if hasBody, waits == nil { waits = -.infinity }
                clearBody()
            }
            stand(parts, p, v, heights, W: W, fill: fill, doors: marked && zoom >= 17, s)
            middle = draw(parts, p, v, W: W, fill: fill, doors: marked && zoom >= 17, pose, s)
            if s.tilted { lift = 2 }
        } else if !s.paints {
            disc(p, W: W, fill: fill, s)
            (spans, half) = (middle.map { [($0, $0)] } ?? [], W * 0.8)
        } else {
            disc(p, W: W, fill: fill, s)
            if dot == nil { clearBody(); let l = StillLayer(); roofs.addSublayer(l); dot = l }
            let r = W * 0.8, centre = middle ?? .zero
            dot?.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
            dot?.cornerRadius = r
            dot?.position = centre
            dot?.backgroundColor = UIColor(hex: fill).cgColor
            (spans, half) = (middle.map { [($0, $0)] } ?? [], r)
        }
        self.perMetre = zip(spans, make.parts).reduce(0) { most, x in x.0.map { max(
            most,
            hypot($0.1.x - $0.0.x, $0.1.y - $0.0.y) / x.1
        ) } ?? most }
        body.opacity = shown > 0 ? solid : 0
        if p.cars == nil { self.perMetre = (s.tilted ? 2 : 1) / s.camera.metresPerPoint }
        body.isHidden = middle == nil
        laid = pose.flatMap { pose in middle.map { (pose, $0, lift, s.tilted) } }
        guard let centre = middle.map({ CGPoint(x: zero.x + $0.x, y: zero.y + $0.y) })
        else { // all of it is behind the camera
            top.isHidden = true
            signBox = nil
            setSigned(false)
            return
        }
        top.isHidden = s.isAside(v.id)
        strength = Float((s.stale ? 0.7 : 1) * there)
        top.opacity = strength * shown
        top.zPosition = marked ? 1 : 0
        label(words, above: CGPoint(x: centre.x, y: centre.y - lift), s)
    }

    /// Above its middle, or a share of its length further along.
    private func label(_ w: Words, above middle: CGPoint, _ s: VehicleLayer.Scene) {
        let scale: CGFloat = s.camera.zoom >= 16 ? 1 : 0.85
        badgeSize = CGSize(width: w.size.width * scale, height: w.size.height * scale)
        middlePoint = middle
        box = box(at: along)
        Self.show(w.badge, on: badge, at: CGPoint(x: box.midX, y: box.midY), scale: scale)
        guard let image = w.sign, !top.isHidden else { signBox = nil; setSigned(false); return }
        Self.show(image, on: sign, at: CGPoint(x: box.midX, y: box.minY - 2 - image.size.height / 2))
        signBox = sign.frame
        if isSigned { sign.opacity = top.opacity }
    }

    private var middlePoint = CGPoint.zero
    /// The traveller's dot in it, on the ground's content, and the room round its middle (its radius and a little).
    private var sits: CGPoint?
    private static let dotRoom: CGFloat = 14
    /// Its badge is on its way along it to where there is room.
    var isSettling: Bool { along != wanted }

    /// To where it is along the vehicle now, its sign with it.
    private func moveBadge() {
        let was = box
        box = box(at: along)
        let by = CGPoint(x: box.minX - was.minX, y: box.minY - was.minY)
        badge.position = CGPoint(x: badge.position.x + by.x, y: badge.position.y + by.y)
        guard signBox != nil else { return }
        sign.position = CGPoint(x: sign.position.x + by.x, y: sign.position.y + by.y)
        signBox = sign.frame
    }

    func box(at share: Double) -> CGRect {
        var p = middlePoint
        if share != 0, let a = place(share), let m = place(0) { p.x += a.x - m.x; p.y += a.y - m.y }
        let r = CGRect(
            x: p.x - badgeSize.width / 2,
            y: p.y - 4 - badgeSize.height,
            width: badgeSize.width,
            height: badgeSize.height
        )
        // (the traveller's dot would hide what it says: it is above that wherever in it they sit, or it would jump from one side to the other as that is learned. On its way to where there is room it only keeps clear of it)
        guard let sits, share == 0 || r.insetBy(dx: -Self.dotRoom, dy: -Self.dotRoom).contains(sits) else { return r }
        return r.offsetBy(dx: sits.x - r.midX, dy: sits.y - Self.dotRoom - r.maxY)
    }

    /// On the body, a share of what is seen of it from its middle.
    private func place(_ share: Double) -> CGPoint? {
        guard let first = spans.firstIndex(where: { $0 != nil }),
              let last = spans.lastIndex(where: { $0 != nil }) else { return nil }
        let x = (share + 0.5) * Double(last - first + 1), i = min(first + Int(x), last), t = x - Double(i - first)
        return spans[i]
            .map {
                CGPoint(x: $0.0.x + ($0.1.x - $0.0.x) * t, y: $0.0.y + ($0.1.y - $0.0.y) * t)
                    .applying(body.affineTransform())
            }
    }

    /// Its badge goes along it to where there is room (nil: nowhere).
    func settle(_ at: Double?, _ dt: Double) {
        if let at { wanted = at }
        if along !=
            wanted
        {
            along += (wanted - along) * min(1, dt * 8); if abs(along - wanted) < 0.01 { along = wanted }; moveBadge()
        }
        guard (at != nil) != hasRoom else { return }
        hasRoom = at != nil
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = badge.opacity
        fade.duration = 0.2
        badge.opacity = hasRoom ? 1 : 0
        badge.add(fade, forKey: "room")
    }

    /// The seen parts on the ground's content, from its rear to its front.
    var outline: (line: [CGPoint], box: CGRect)? {
        guard !body.isHidden else { return nil }
        let t = body.affineTransform(), at = body.position,
            line = spans.compactMap { $0 }.flatMap { [$0.0, $0.1] }.map { p in let q = p.applying(t); return CGPoint(
                x: q.x + at.x,
                y: q.y + at.y
            ) }
        guard let first = line.first else { return nil }
        let box = line.dropFirst()
            .reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        return (line, box.insetBy(dx: -half, dy: -2 * half))
    }

    /// Most of it is in a tunnel: then it lies under all that is not, however near it is. (Pale over another train the two looked like one that is there twice.)
    private var isDeep: Bool { under.count(where: \.self) * 2 > under.count }
    /// Among those that are as deep.
    func setDepth(_ z: Int) {
        let z = CGFloat(isDeep ? z : z + 10000)
        if body.zPosition != z { body.zPosition = z }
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

    /// How much is seen of a train's roof under the ground: the same train, only paler. And of its front, sides and joints: less, or they would stand on the street alone.
    private static let pale: Float = 0.4, deep: Float = 0.25
    /// A part goes under the ground or comes out of it, or is seen no more: softly, but for one that has only just been made.
    private static func ease(_ l: CALayer, _ to: Float, isNew: Bool = false) {
        guard l.opacity != to else { return }
        if !isNew, !l.isHidden {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = l.presentation()?.opacity ?? l.opacity
            fade.duration = 0.3
            l.add(fade, forKey: "seen")
        }
        l.opacity = to
    }

    /// Metres: as high as it is, and more from further away, as it is wider there.
    private static func high(_ v: MapVehicle,
                             _ widthM: Double) -> Double
    {
        (v.make.road ? 3.1 : v.hop.mode == .tram ? 3.4 : 4.1) * min(
            2,
            widthM / v.make.width
        )
    }

    /// How much of it is there in the world, less in the moment in which it comes or changes its track.
    private func there(_ p: VehicleLayout.Placed, _ s: VehicleLayer.Scene) -> Double {
        guard s.fills else { return 1 }
        let come = min(1, (CACurrentMediaTime() - born) / Self.comes)
        if come < 1 { isComing = true }
        return VehicleLook.inWorld(p.vehicle, isAside: s.isAside(p.vehicle.id), isStale: s.stale).share * come * p.shown
            .strength
    }

    /// Whether it steps back from another one, or nothing is heard of any: hidden, that is all the same but for the first.
    private func flags(_ v: MapVehicle, _ s: VehicleLayer.Scene) -> UInt32 {
        VehicleLook.inWorld(
            v,
            isAside: s.isAside(v.id),
            isStale: s.stale
        ).flags
    }

    /// How much nearer to the eye than it is one end of a part counts as being. The line of its ride is smooth and the drawn land is not: where that lies a little over the line, a train would sink into it,
    /// and what has sunk would be drawn as hidden. (What lies much higher is another way that goes over it.)
    /// - Parameters:
    ///   - on: what is drawn there
    ///   - sea: how high the ride is there
    nonisolated static func before(_ on: (sea: Double, before: Float)?, _ sea: Double) -> Float {
        guard let on else { return 5 }
        let deep = on.sea - sea
        return deep > 0 && deep < 3 ? min(5, on.before + 2 * Float(deep)) : on.before
    }

    /// One whose way is not known, for the world.
    private func disc(_ p: VehicleLayout.Placed, W: CGFloat, fill: UInt32, _ s: VehicleLayer.Scene) {
        coaches.removeAll(keepingCapacity: true)
        let at = p.shown.coordinate, r = Double(W) * 0.8 * s.camera.metresPerPoint
        // (which way it goes tells the bridge it is on from the ground under it, as for its badge)
        let d = LiveGeo.xy(p.shown.hop.to, from: p.shown.hop.from)
        guard s.fills, let zero = s.zero, let on = s.world?.stand(
            at: at,
            toward: SIMD2(d.x, d.y),
            p.vehicle.hop.mode,
            under: false
        ) else { return }
        let m = SIMD3(zero.metres(at), on.sea), e = SIMD3(r, 0, 0)
        coaches.append(Traffic.Coach(
            rear: SIMD3(m - e),
            width: Float(2 * r),
            front: SIMD3(m + e),
            height: Float(Self.high(p.vehicle, p.vehicle.make.width)),
            colour: Traffic.colour(fill, there(p, s)),
            flags: Traffic.Coach.disc | self.flags(p.vehicle, s),
            before: on.before
        ))
    }

    /// How high its parts stand, and those the world gets: made anew when the vehicle has moved, stands on something else or looks otherwise, not when only the camera has.
    private func stand(
        _ parts: [(CLLocationCoordinate2D, CLLocationCoordinate2D)],
        _ lies: VehicleLayout.Placed,
        _ v: MapVehicle,
        _ heights: RideHeights?,
        W: CGFloat,
        fill: UInt32,
        doors: Bool,
        _ s: VehicleLayer.Scene
    ) {
        let make = v.make, n = parts.count, seen = lies.seen, now = CACurrentMediaTime(), colour = Traffic.colour(
            fill,
            there(lies, s)
        ), widthM = Double(W) * s.camera.metresPerPoint, high = Self.high(v, widthM)
        // (other heights have come and are glided to)
        if let heights, heights.settles > now { isComing = true }
        // (as wide as before, give or take a hundredth: a metre is not quite as long on the map everywhere)
        if !isComing, let o = stood, o.stamp == lies.stamp, o.heights == heights?.version, o.ground == s.ground,
           o.zero == (s.fills ? s.zero : nil), o.colour == colour, o.flags == flags(
               v,
               s
           ), o.doors == doors,
           abs(o.width - widthM) < 0.01 * widthM { return }
        stood = isComing ? nil : Stood(
            stamp: lies.stamp,
            heights: heights?.version,
            ground: s.ground,
            zero: s.fills ? s.zero : nil,
            width: widthM,
            colour: colour,
            flags: flags(v, s),
            doors: doors,
            high: high
        )
        let flags = flags(v, s)
        under = lies.tunnel
        hangsAt = nil
        seas.removeAll(keepingCapacity: true)
        coaches.removeAll(keepingCapacity: true)
        var start = 0.0, sea: Double?, ahead: Float?
        // (as much higher as it is drawn from further away: `look`)
        let tall = min(2, widthM / make.width)
        for (i, (a, b)) in parts.enumerated() {
            let length = make.parts[i]
            defer { start += length + make.gap }
            var look = i < make.looks.count ? make.looks[i] : nil
            let h = LiveGeo.bearing(a, b) * .pi / 180, toward = SIMD2(sin(h), cos(h))
            let isUnder: Bool, before: Float
            var from: Double?, to: Double?
            if let heights, let world = s.world {
                let rear = heights.at(lies.along[i].0, now: now), front = heights.at(lies.along[i].1, now: now)
                isUnder = rear.under || front.under
                if i < under.count { under[i] = isUnder }
                (from, to) = (rear.sea, front.sea)
                // (it hangs from its middle, and nothing is under it)
                if heights
                    .rope !=
                    nil
                {
                    let m = heights.at((lies.along[i].0 + lies.along[i].1) / 2, now: now).sea - make.arm * (tall - 1); (
                        from,
                        to,
                        hangsAt
                    ) = (m, m, m)
                }
                if isUnder || heights.rope != nil || !s.fills || !seen.contains(i) { (before, ahead) = (0, nil) } else {
                    // (its rear is where the front of the one behind it is)
                    let next = Self.before(world.stand(at: b, toward: toward, v.hop.mode, under: false), front.sea)
                    before = max(
                        ahead ?? Self.before(world.stand(at: a, toward: toward, v.hop.mode, under: false), rear.sea),
                        next
                    )
                    ahead = next
                }
            } else {
                isUnder = i < under.count && under[i]
                let rear = s.world?.stand(at: a, toward: toward, v.hop.mode, under: isUnder), front = s.world?.stand(
                    at: b,
                    toward: toward,
                    v.hop.mode,
                    under: isUnder
                )
                (from, to, before) = (rear?.sea, front?.sea, min(rear?.before ?? 5, front?.before ?? 5))
            }
            // (over the higher one of its ends: it does not go into the slope)
            if make.hangs, let a = from, let b = to { (from, to) = (max(a, b), max(a, b)) }
            seas.append((from, to))
            if make.facesUp {
                // (the flat map knows no heights: there the survey says which end is the upper one)
                let known = climbs ?? FunicularTracks.app.climbs(from: a, to: b)
                climbs = if let from, let to { VehicleMake.climbs(
                    rear: from,
                    front: to,
                    length: length,
                    before: known ?? true
                ) } else { FunicularTracks.app.climbs(from: a, to: b) ?? known }
                look?.isTurned = climbs == false
            }
            // (where the land is not known it is as high as the part before)
            guard s.fills, seen.contains(i), let zero = s.zero, let aft = from ?? sea ?? to else { continue }
            let fore = to ?? aft, q = zero.metres(b)
            sea = fore
            var c = Traffic.Coach(
                rear: SIMD3(SIMD3(zero.metres(a), aft)),
                width: Float(widthM),
                front: SIMD3(SIMD3(q, fore)),
                height: Float(high),
                colour: colour,
                flags: flags,
                before: before
            )
            if let look {
                // (as much wider and higher than it is as the whole vehicle is drawn from further away)
                let wider = widthM / make.width
                (c.width, c.height, c.flags) = (
                    Float(look.width * wider),
                    Float(look.height * min(2, wider)),
                    flags | Traffic.Coach.model(look)
                )
            }
            if i == seen.upperBound - 1 { c.flags |= Traffic.Coach.cabFront } else if i + 1 < n,
                                                                                      look?
                                                                                          .isJoined !=
                                                                                          false
            {
                c
                    .link =
                    Float(simd_length(zero
                            .metres(parts[i + 1].0) - q))
            }
            if i == seen
                .lowerBound
            {
                c.flags |= make.cabs == 2 ? Traffic.Coach.cabRear | Traffic.Coach.tail : Traffic.Coach.tail
            }
            if heights?.rope != nil { c.link = -1 }
            if doors {
                for (k, d) in make.doors.filter({ $0 >= start && $0 <= start + length }).prefix(4)
                    .enumerated() { c.doors[k] = Float(d - start) }
            }
            coaches.append(c)
        }
        Traffic.closeUp(&coaches)
        // The bar from a cabin's roof to its rope, for as long as it is a box: its model has one of its own (`TrafficPart`).
        if let c = coaches.first, heights?.rope != nil, case let arm = Float(make.arm * tall), arm > c.height {
            let m = (c.rear + c.front) / 2 + SIMD3(0, 0, c.height), t = simd_normalize(c.front - c.rear) * 0.08
            coaches.append(Traffic.Coach(
                rear: m - t,
                width: 0.16,
                front: m + t,
                height: arm - c.height,
                colour: colour,
                flags: flags | Traffic.Coach.joint,
                before: c.before
            ))
        }
    }

    /// Lays each part along its stretch of the way; returns the middle of the vehicle on the screen, or of what is in front of
    /// the camera of it.
    private func draw(
        _ parts: [(CLLocationCoordinate2D, CLLocationCoordinate2D)],
        _ lies: VehicleLayout.Placed,
        _ v: MapVehicle,
        W: CGFloat,
        fill: UInt32,
        doors: Bool,
        _ pose: Pose?,
        _ s: VehicleLayer.Scene
    ) -> CGPoint? {
        let make = v.make, n = parts.count, seen = lies.seen
        if artZoom == nil || artZoom != s.artZoom && s.hasTime { artZoom = s.artZoom }
        let artMetre = 1 / MapZoom.metresPerPoint(
            zoom: artZoom ?? s.artZoom,
            latitude: s.camera.center.latitude
        )
        let artW = (CGFloat(VehicleLook.width(make, zoom: artZoom ?? s.artZoom, pointsPerMetre: artMetre)) * 2)
            .rounded() / 2
        let widthM = Double(W) * s.camera.metresPerPoint
        let tallest = s.tilted ? make.looks.reduce(0) { max($0, $1.height) } : 0,
            real = tallest > 0 ? tallest * min(2, widthM / make.width) : nil
        let art3 = s.paints ? pictures(make, seen, fill: fill, metre: artMetre, width: artW, doors: doors, s) : [],
            stands = s.tilted && (!s.paints || !isFlat)
        let up = stands ? CGFloat((real ?? Self.high(v, widthM)) * sin(s.camera.pitch * .pi / 180)) : 0
        spans.removeAll(keepingCapacity: true)
        half = W / 2 + 2
        let e = s.camera.heading * .pi / 180
        // how large a metre is where it is, across the screen
        let metre = pose.map { hypot(
            $0.east.dx * cos(e) - $0.north.dx * sin(e),
            $0.east.dy * cos(e) - $0.north.dy * sin(e)
        ) / 10 }
        ends.forEach { $0.isHidden = true }
        for (i, (a, b)) in parts.enumerated() {
            let length = make.parts[i], isSeen = seen.contains(i), isUnder = i < under.count && under[i]
            var look = i < make.looks.count ? make.looks[i] : nil
            let own = look?.colour ?? fill
            if make.facesUp { look?.isTurned = climbs == false }
            let ha = seas[i].rear.flatMap { s.world?.up($0) } ?? 0, hb = seas[i].front.flatMap { s.world?.up($0) } ?? 0
            // (where the world draws it, it needs no more than its roof's line: for its badge, and for taps)
            if !s.paints, s.tilted, let metre {
                spans.append(isSeen ? s.point(a, height: ha).flatMap { p in s.point(b, height: hb).map { (
                    CGPoint(x: p.x, y: p.y - up * metre),
                    CGPoint(x: $0.x, y: $0.y - up * metre)
                ) } } : nil)
                continue
            }
            // (what is behind the camera would come out mirrored, right across the screen)
            let h = LiveGeo.bearing(a, b) * .pi / 180
            guard var p = s.point(a, height: ha), var q = s.point(b, height: hb), let r = s.point(
                      LiveGeo.offset(a, east: cos(h) * widthM, north: -sin(h) * widthM),
                      height: ha
                  ),
                  let across = s.point(LiveGeo.offset(a, east: cos(e) * 10, north: -sin(e) * 10), height: ha)
            else {
                spans.append(nil)
                guard s.paints else { continue }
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
                if !s
                    .paints
                {
                    spans
                        .append(isSeen ? (CGPoint(x: p.x, y: p.y - lift), CGPoint(x: q.x, y: q.y - lift)) :
                            nil); continue
                }
                let near: CGFloat = side.dy >= 0 ? 0.5 : -0.5 // the side one sees
                while sides.count <= i { sides.append(wall()); sides.last?.opacity = isUnder ? Self.deep : 1 }
                // (all of it as its model, its roof and its walls, or all of it plain)
                let isTurned = look?.isTurned == true, isReal = art3[i].top != nil,
                    walls = isReal && i < faces.count ? faces[i] : nil
                let on = i < n - 1 && !isReal ? 1 + make.gap / length : 1 // (over the joint)
                var foot = CGPoint(x: p.x + side.dx * near, y: p.y + side.dy * near),
                    way = CGVector(dx: dx * on, dy: dy * on)
                if isTurned, walls != nil {
                    foot = CGPoint(x: foot.x + way.dx, y: foot.y + way.dy)
                    way = CGVector(dx: -way.dx, dy: -way.dy)
                }
                if let walls { sideArt(i, (near > 0) != isTurned ? walls.side : walls.left) }
                Self.stand(
                    sides[i],
                    walls != nil ? wallArt[i]! : VehicleArt.side(own),
                    from: foot,
                    way,
                    lift
                )
                // its rear or its front, whichever looks this way
                if sides[i].isHidden == (isSeen && stands) { sides[i].isHidden = !isSeen || !stands }
                Self.ease(sides[i], isUnder ? Self.deep : 1)
                for isFront in [false, true]
                    where stands && i == (isFront ? seen.upperBound - 1 : seen.lowerBound) && (dy >= 0) == isFront
                {
                    while ends.count < 2 { ends.append(wall()); ends.last?.isHidden = true }
                    let l = ends[isFront ? 1 : 0], isNew = l.contents == nil, c = isFront ? q : p,
                        face = isFront != isTurned ? walls?.front : walls?.rear
                    // (each picture is painted as one sees it who stands before it: at the front that is from its left)
                    let turn: CGFloat = isFront && face != nil ? -1 : 1
                    Self.stand(
                        l,
                        face.map { endArt(isFront, $0) } ?? VehicleArt.end(own),
                        from: CGPoint(x: c.x - side.dx / 2 * turn, y: c.y - side.dy / 2 * turn),
                        CGVector(dx: side.dx * turn, dy: side.dy * turn),
                        lift
                    )
                    Self.ease(l, isUnder ? Self.deep : 1, isNew: isNew)
                }
                p.y -= lift
                q.y -= lift
            }
            spans.append(isSeen ? (p, q) : nil)
            guard s.paints else { continue }
            let picture = art3[i], artL = picture.length
            if i >= cars.count { cars.append((part(), nil)) }
            if cars[i].art != picture {
                cars[i].art = picture
                set(cars[i].layer, VehicleArt.image(picture))
            }
            let c = cars[i].layer, size = cars[i].art.map { CGSize(width: $0.length, height: $0.width) } ?? CGSize(
                width: artL,
                height: artW
            )
            let there: Float = !isSeen ? 0 : isUnder ? Self.pale : 1
            if c.isHidden { (c.isHidden, c.opacity) = (false, there) }
            Self.ease(c, there)
            c.position = CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
            c.setAffineTransform(CGAffineTransform(
                a: (q.x - p.x) / size.width,
                b: (q.y - p.y) / size.width,
                c: side.dx / size.height,
                d: side.dy / size.height,
                tx: 0,
                ty: 0
            ))
        }
        if s.paints { for i in 1 ..< max(n, 1) { // what joins the parts
            if joints.count < i {
                let l = StillLayer()
                l.isHidden = true
                links.addSublayer(l)
                joints.append(l)
            }
            let j = joints[i - 1]
            guard let a = spans[i - 1]?.1, let b = spans[i]?.0,
                  make.looks.isEmpty || make.looks[i - 1].isJoined else { j.isHidden = true; continue }
            let there: Float = i < under.count && (under[i] || under[i - 1]) ? Self.deep : 1
            if j.isHidden { (j.isHidden, j.opacity) = (false, there) }
            j.backgroundColor = UIColor(hex: make.looks.isEmpty ? VehicleLook.shade(fill, 0.6) : 0x45484A).cgColor
            Self.ease(j, there)
            j.bounds = CGRect(x: 0, y: 0, width: hypot(b.x - a.x, b.y - a.y) + 1, height: W * 0.74)
            j.position = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            j.setAffineTransform(CGAffineTransform(rotationAngle: atan2(b.y - a.y, b.x - a.x)))
        } }
        if !s.tilted, !sides.isEmpty { walls.sublayers = nil; (sides, ends) = ([], []) }
        isCutByCamera = seen.contains { spans[$0] == nil } && seen.contains { spans[$0] != nil }
        let k = (seen.lowerBound + seen.upperBound) / 2,
            middle = seen.count % 2 == 1 ? spans[k] : spans[k - 1].flatMap { rear in spans[k].map { (
                rear.1,
                $0.0
            ) } }
        let nearest = middle ?? spans.indices.filter { spans[$0] != nil }.min { abs($0 - k) < abs($1 - k) }
            .flatMap { spans[$0] }
        return nearest.map { CGPoint(x: ($0.0.x + $0.1.x) / 2, y: ($0.0.y + $0.1.y) / 2) }
    }

    /// What each part is drawn as: all of a vehicle as its model, or all of it plain. It goes over from one to the other in one frame, once each of its pictures is there; until then it stays what it was: on a map that is just being
    /// tilted it lies flat until its walls are there, too (`isFlat`).
    private func pictures(
        _ make: VehicleMake,
        _ seen: Range<Int>,
        fill: UInt32,
        metre: Double,
        width: CGFloat,
        doors: Bool,
        _ s: VehicleLayer.Scene
    ) -> [VehicleArt.Car] {
        let what = Drawn(
            seen: seen,
            fill: fill,
            metre: (metre * 200).rounded() / 200,
            width: width,
            tilted: s.tilted,
            climbs: climbs,
            parts: make.parts,
            doors: doors ? make.doors : [],
            looks: make.looks.map(\.car)
        )
        isFlat = false
        if let kept, kept.of == what {
            // (what is in the picture is not the first to go: `VehicleTops.keep`)
            let now = CACurrentMediaTime()
            if now - kept.told > 0.4 {
                self.kept!.told = now
                for car in kept.cars { if let top = car.top { VehicleTops.shared.see(top) } }
            }
            return kept.cars
        }
        kept = nil
        var start = 0.0
        var all = make.parts.enumerated().map { i, length in
            defer { start += length + make.gap }
            let look = i < make.looks.count ? make.looks[i] : nil,
                long = max(1, (CGFloat(length * metre) * 2).rounded() / 2)
            return VehicleArt.Car(
                fill: look?.colour ?? fill,
                length: long,
                width: width,
                front: i == seen.upperBound - 1,
                back: i == seen.lowerBound && make.cabs == 2,
                doors: doors ? make.doors.filter { $0 >= start && $0 <= start + length }
                    .map { CGFloat(($0 - start) / length) * long } : [],
                top: look?.car,
                isTurned: make.facesUp ? climbs == false : look?.isTurned == true,
                metre: look == nil ? 0 : long / CGFloat(max(1, length))
            )
        }
        var isThere = true, comes = false
        for (i, car) in all.enumerated() {
            guard let top = car.top else { continue }
            // (what is drawn already needs its model's picture no more, but its walls: that may have gone while the vehicle stood still)
            let isDrawn = i < cars.count && cars[i].art == car || VehicleArt.drawn(car) != nil
            if isDrawn, !s.tilted || VehicleTops.shared.walls(top) != nil { VehicleTops.shared.see(top); continue }
            guard VehicleTops.shared.has(top, walls: s.tilted) else {
                isThere = false
                if VehicleTops.shared.isComing(top, walls: s.tilted) { comes = true }
                continue
            }
            // (a few in each frame)
            if isDrawn { continue }
            if s.art.next() { _ = VehicleArt.image(car) } else { (isThere, comes) = (false, true) }
        }
        if comes { isComing = true }
        /// The walls of all of it: those there are, or else those it had until now.
        func walls(_ cars: [VehicleArt.Car]) -> [VehicleTops.Walls?]? {
            let new = cars.map { $0.top.flatMap(VehicleTops.shared.walls) }
            if zip(cars, new).allSatisfy({ $0.top == nil || $1 != nil }) { return new }
            return facesOf == cars.map(\.top) && !faces.isEmpty ? faces : nil
        }
        if isThere {
            waits = nil
            if s.tilted { (faces, facesOf) = (walls(all) ?? [], all.map(\.top)) }
            kept = (what, all, 0)
            return all
        }
        let was = cars.compactMap(\.art), isSeen = !was.isEmpty && was.count == all.count
        if isSeen, zip(was, all).allSatisfy({ $0.top == $1.top }) {
            if !s.tilted { return was }
            if let w = walls(was) { (faces, facesOf) = (w, was.map(\.top)); return was }
            if comes { isFlat = true; return was }
        }
        // (its pictures are read in a moment: until then only its badge is there, never a plain box that turns into the train. One that was seen is not taken away)
        let now = CACurrentMediaTime()
        if comes, !isSeen || waits != nil, now - (waits ?? now) < Self.patience { waits = waits ?? now; solid = 0 }
        for i in all.indices { (all[i].top, all[i].metre) = (nil, 0) }
        return all
    }
    /// The walls its parts stand with, and of which cars they are.
    private var faces: [VehicleTops.Walls?] = [], facesOf: [Int?] = []
    /// It lies flat on a tilted map: its walls are still being read.
    private var isFlat = false
    /// What says how its parts are drawn, and what came of it: a vehicle whose pictures are there asks for nothing in its next frames.
    private struct Drawn: Equatable {
        var seen: Range<Int>, fill: UInt32, metre: Double, width: CGFloat, tilted: Bool, climbs: Bool?
        var parts: [Double], doors: [Double], looks: [Int]
    }
    private var kept: (of: Drawn, cars: [VehicleArt.Car], told: CFTimeInterval)?
    /// Since when its pictures are being read, and for how long it waits for them unseen.
    private var waits: CFTimeInterval?
    private static let patience = 0.6

    /// Its model's pictures stay read while the world draws it: should that go, the train is there at once.
    func keepArt(_ make: VehicleMake) {
        for l in make.looks { _ = VehicleTops.shared.has(l.car, walls: true) }
    }

    /// (made once for each: a picture made anew is another one to the layer)
    private var wallArt: [Int: UIImage] = [:]
    private var endArt: [Bool: UIImage] = [:]
    private func endArt(_ isFront: Bool, _ picture: CGImage) -> UIImage {
        if let u = endArt[isFront], u.cgImage === picture { return u }
        let u = UIImage(cgImage: picture)
        endArt[isFront] = u
        return u
    }
    private func sideArt(_ i: Int, _ picture: CGImage) {
        if wallArt[i]?.cgImage !== picture { wallArt[i] = UIImage(cgImage: picture) }
    }

    private func part() -> CALayer {
        let l = StillLayer()
        l.allowsEdgeAntialiasing = true
        l.isHidden = true
        roofs.addSublayer(l)
        return l
    }

    private func set(_ l: CALayer, _ image: UIImage) {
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
        if l.contents as! CGImage? !== cg { l.contents = cg; l.contentsScale = image.scale; l.bounds = CGRect(
            origin: .zero,
            size: image.size
        ) }
        l.position = CGPoint(x: p.x + along.dx / 2, y: p.y + along.dy / 2 - up / 2)
        l.setAffineTransform(CGAffineTransform(a: along.dx / w, b: along.dy / w, c: 0, d: up / h, tx: 0, ty: 0))
    }

    /// Points from `p` to its body or badge.
    func distance(to p: CGPoint) -> Double {
        guard shown > 0 else { return .infinity }
        var d = top.isHidden ? .infinity : MapTapPicker.distance(p, to: box)
        guard !body.isHidden else { return d }
        let p = body.convert(p, from: body.superlayer)
        for case let (a, b)? in spans { d = min(d, max(0, MapTapPicker.distance(p, toLine: [a, b]) - half)) }
        return d
    }
}

/// The edge of the plan of a level on the flat map: what is not on that level goes under it there, each pixel by itself, as at the rim of the open level in the world.
final class FlatPit {
    private let mask = StillLayer(), rim = StillLayer(), veil = StillLayer()
    private var beside: [StillLayer] = [], key: String?
    /// The level whose plan is shown, or was until it began to close.
    private(set) var plan: LevelSight?
    /// How far it was open when it last began to open or to close, since when, and whether it opens.
    private var from: Float = 0, at = -Double.infinity, isOpening = false
    /// Metres of what is all round it.
    private static let far = 3000.0, takes = 0.3

    init() {
        beside = (0 ..< 4).map { _ in StillLayer() }
        for l in beside + [veil] { l.backgroundColor = UIColor.black.cgColor }
        for l in [rim, veil] + beside { mask.addSublayer(l) }
        for l in [rim] + beside { l.anchorPoint = .zero }
    }

    /// - Parameter opens: softly; not where the world has shown it like that until now
    /// - Returns: whether it is still opening or closing
    func lies(
        on plan: LevelSight?,
        over l: CALayer,
        _ s: VehicleLayer.Scene,
        now: CFTimeInterval,
        opens: Bool
    ) -> Bool {
        if let plan {
            let k = "\(plan.scene.key)|\(plan.floor)"
            if !isOpening { go(true, now, at: opens || key != nil ? open(now) : 1) }
            if key != k {
                key = k
                rim.contents = Self.picture(plan.scene.mesh.floors[plan.floor].field)
            }
            self.plan = plan
            place(plan, s)
            if l.mask !== mask { l.mask = mask }
            return open(now) < 1
        }
        guard let last = self.plan else { return false }
        if isOpening { go(false, now, at: open(now)) }
        guard open(now) > 0 else {
            (key, self.plan, l.mask, rim.contents) = (nil, nil, nil, nil)
            return false
        }
        // (the map goes on under it)
        place(last, s)
        return true
    }

    /// How far it is open, 0…1.
    func open(_ now: CFTimeInterval) -> Float {
        let by = Float(min(1, max(0, (now - at) / Self.takes)))
        return isOpening ? min(1, from + by) : max(0, from - by)
    }

    /// Opens or closes from as far as it is open now.
    private func go(_ opens: Bool, _ now: CFTimeInterval, at share: Float) {
        (isOpening, from, at) = (opens, share, now)
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1 - share
        a.duration = Self.takes * Double(opens ? 1 - share : share)
        veil.opacity = opens ? 0 : 1
        if a.duration > 0 { veil.add(a, forKey: "fade") } else { veil.removeAnimation(forKey: "fade") }
    }

    #if DEBUG
        var debugVeil: Float { veil.opacity }
        var debugAt: CGPoint { mask.position }
    #endif

    /// One unit of the mask is a metre round the station.
    private func place(_ plan: LevelSight, _ s: VehicleLayer.Scene) {
        let f = plan.scene.mesh.floors[plan.floor].field, frame = plan.scene.frame
        func at(_ x: Double, _ y: Double) -> CGPoint? {
            s.point(frame.place(SIMD2(x, y)))
        }
        guard let o = at(0, 0), let e = at(100, 0), let n = at(0, 100) else { return }
        mask.anchorPoint = .zero
        mask.position = o
        mask.setAffineTransform(CGAffineTransform(
            a: (e.x - o.x) / 100,
            b: (e.y - o.y) / 100,
            c: (n.x - o.x) / 100,
            d: (n.y - o.y) / 100,
            tx: 0,
            ty: 0
        ))
        let r = CGRect(x: f.corner.x, y: f.corner.y, width: f.size.x, height: f.size.y), far = Self.far
        func lay(_ l: CALayer, _ r: CGRect) {
            (l.position, l.bounds) = (r.origin, CGRect(origin: .zero, size: r.size))
        }
        lay(rim, r)
        lay(beside[0], CGRect(x: r.minX - far, y: r.minY - far, width: r.width + 2 * far, height: far))
        lay(beside[1], CGRect(x: r.minX - far, y: r.maxY, width: r.width + 2 * far, height: far))
        lay(beside[2], CGRect(x: r.minX - far, y: r.minY, width: far, height: r.height))
        lay(beside[3], CGRect(x: r.maxX, y: r.minY, width: far, height: r.height))
        veil.position = CGPoint(x: r.midX, y: r.midY)
        veil.bounds = r.insetBy(dx: -far, dy: -far)
    }

    /// What is left of a thing there: one point a cell, its first row the southernmost.
    static func picture(_ f: LevelField) -> CGImage? {
        let bytes = f.bytes.map { UInt8((LevelSight.rim((Float($0) - 128) / 127 * LevelField.reach) * 255).rounded()) }
        // (white, and as much of it as is left)
        let all = bytes.flatMap { [$0, $0, $0, $0] }
        return CGDataProvider(data: Data(all) as CFData).flatMap {
            CGImage(
                width: f.width,
                height: f.height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: f.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: $0,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        }
    }
}
