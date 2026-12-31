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

/// Publishes local motion and terrain samples to the Rust map. GroundView hosts VoiceOver only.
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
    /// What the world draws of them, and whether it has any.
    private let traffic = Traffic()
    private var isDriven = false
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

    func heightsChanged() {
        ground3D += 1
        if link != nil, let surface, !surface.isCovered { draw() }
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
        samples = [:]
        behind = []
        looks = []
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
            free: focusedGoes > 0 || isComing,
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
        let state = Self.signposts.beginInterval("draw"), start = CACurrentMediaTime()
        defer { Self.signposts.endInterval("draw", state) }
        drawnAt = start
        let camera = surface.camera, zoom = camera.zoom, screen = surface.bounds, list = source.vehicles
        let wide = screen.insetBy(dx: -screen.width, dy: -screen.height)
        // (the camera has moved the one it goes along with: a moment later it would be ahead of the camera)
        let led = surface.host.leads ? surface.host.isSteered ? surface.host.model.carried?.vehicle : source
            .focusedVehicle : nil
        // (tilted one sees further)
        let reach = 1.5 * hypot(screen.width, screen.height) * camera.metresPerPoint * (camera.pitch > 3 ? 3 : 1)
        MapCost.time("v step") {
            source.layout.step(list, at: source.engineNow(), clock: start, led: led, focus: source.focusedVehicle,
                               view: LiveBox(round: camera.center, metres: reach),
                               isCalm: UIAccessibility.isReduceMotionEnabled)
        }
        source.isSeen(LiveBox(round: camera.center, metres: reach / 3), camera, clock: start)
        (fastest, focusedGoes) = (0, 0)
        var seen = Set<String>()
        var scene = Scene(camera: camera, focus: source.focusedVehicle, stepsBack: source.stepsOthersBack,
                          open: source.openVehicle)
        // (laid flat the map has them again only once the world has gone)
        let drives = surface.host.world?.drives ?? 0
        scene.carried = surface.host.model.showsUser ? surface.host.model.carried : nil
        scene.world = camera.pitch > 0 || drives > 0 ? surface.host.world : nil
        (scene.drives, share) = (drives, drives)
        // (it knows them before its first picture)
        scene.fills = drives > 0 || camera.pitch > WorldFrame.flat && scene.world?.takes == true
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
        scene.ground = ground3D &+ (scene.world?.standVersion ?? 0) &* 4096
        scene.isStill = !surface.isMoving
        var snapshot = Picture(focus: scene.focus, open: scene.open, carried: scene.carried?.vehicle,
                               aside: scene.stepsBack, anyZoom: source.showsAtAnyZoom,
                               reduced: UIAccessibility.isReduceMotionEnabled, strong: surface.theme.strong,
                               terrain: drives)
        MapCost.time("v land") { hideBehindLand(scene) }
        let picture = screen.insetBy(dx: -VehicleLook.edge, dy: -VehicleLook.edge)
        source.layout.drawsBodies = zoom >= VehicleLook.bodyZoom
        if zoom < VehicleLook.bodyZoom {
            placed = []
            let perMetre = (scene.tilted ? 2 : 1) / camera.metresPerPoint
            let shown = source.layout.shown
            for v in list {
                guard let s = shown[v.id] else { continue }
                // (the one that is followed or open: in a tunnel, not on the mountain over it)
                let isUnder = scene.world != nil && scene.isMarked(v.id) && v.make.rail && source.layout.isUnder(v)
                if v.id == led { surface.host.stood(
                    scene.lead(s, v.hop.mode, at: s.coordinate, under: isUnder),
                    isExact: false
                ) }
                guard let p = project.point(s.coordinate, height: scene.height(s, v.hop.mode, under: isUnder)),
                      picture.contains(p) else { continue }
                note(v.id, s.speed * perMetre)
                snapshot.rows.append(row(
                    v,
                    s,
                    z: scene.world == nil ? nil : scene.height(s, v.hop.mode, under: isUnder)
                ))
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
            stand(scene)
            for p in placed {
                let v = p.vehicle, id = v.id
                guard let g = samples[id] else { continue }
                seen.insert(id)
                let h = scene.heights(p)
                // (one that stands on the land as it did is not looked up again in each frame)
                if h == nil, let world = scene.world, g.middle == nil {
                    g.middle = scene.sea(p.shown, v.hop.mode, under: p.tunnel.contains(true), in: world)
                }
                let z = h == nil ? g.middle.flatMap { scene.world?.up($0) } ?? 0 : scene.height(p, h)
                var r = row(v, p.shown, z: scene.world == nil ? nil : z)
                r.at = VehicleBodies.point(p.middle)
                r.tunnel = p.tunnel
                if let parts = p.cars {
                    r.cars = parts.map { [VehicleBodies.point($0.0), VehicleBodies.point($0.1)] }
                    r.make = v.make
                    // (the flat map knows no heights: there the survey says which end of a funicular is the upper one)
                    if v.make.facesUp { for i in v.make.looks.indices where i < parts.count {
                        r.make?.looks[i].isTurned = FunicularTracks.app
                            .climbs(from: parts[i].0, to: parts[i].1) == false
                    } }
                    r.seen = [p.seen.lowerBound, p.seen.upperBound]
                }
                var there: Float = 1
                if let look = plan?.look(
                    flat: p.cars ?? [(p.middle, p.middle)],
                    isUnder: scene.isUnder(p),
                    isMarked: scene.isMarked(id)
                ) {
                    if p.cars != nil { r.hidden = look.parts.map { $0.there <= 0 } }
                    r.tunnel = zip(r.tunnel, look.parts).map { $0 && max($1.clearRear, $1.clearFront) <= 0 }
                    there = look.badge
                }
                if let world = scene.world {
                    r.tunnel = g.under
                    r.heights = g.seas.map { [$0.rear.map(world.up) ?? z, $0.front.map(world.up) ?? z] }
                    // (what a mountain hides is not the world's to draw either, but for what is under it)
                    let isHidden = behind.contains(id) && !scene.isMarked(id) && !g.under.contains(true)
                    if scene.fills, !isHidden, isSeen(p, g, z, project, picture) { there = give(
                        g,
                        marked: scene.isMarked(id),
                        most: there
                    ) }
                    if g.isComing { isComing = true }
                }
                r.strength *= Double(there)
                note(id, p.speed * perMetre * (scene.tilted ? 2 : 1))
                snapshot.rows.append(r)
            }
        }
        samples = samples.filter { seen.contains($0.key) }
        pictured = snapshot.rows.map(\.id)
        #if DEBUG
            debugRows = Dictionary(uniqueKeysWithValues: snapshot.rows.map { ($0.id, $0) })
        #endif
        carry(scene)
        if scene.carried != nil { snapshot.seat = (surface.host.carried?.at).map(VehicleBodies.point) }
        if let json = try? JSONEncoder().encode(snapshot) {
            surface.host.view.engine.update(channel: "vehicles", json: String(decoding: json, as: UTF8.self))
        }
        if scene.fills { isDriven = true; scene.world?.drive(traffic, now: !surface.isMoving) }
        else if isDriven { park() }
    }

    /// Whether any of it is in the picture, by how high its parts are drawn: the world is given no others.
    private func isSeen(_ p: VehicleLayout.Placed, _ g: TerrainSample, _ z: Double, _ project: MapProjection,
                        _ picture: CGRect) -> Bool
    {
        guard let up = surface?.host.world?.up else { return false }
        var ends = [(p.middle, z)]
        for (i, car) in (p.cars ?? []).enumerated() {
            let sea: (rear: Double?, front: Double?) = i < g.seas.count ? g.seas[i] : (nil, nil)
            ends += [(car.0, sea.rear.map(up) ?? z), (car.1, sea.front.map(up) ?? z)]
        }
        let there = ends.map { project.point($0.0, height: $0.1) }
        // (partly behind the camera: nobody knows)
        guard !there.contains(where: { $0 == nil }) else { return there.contains { $0 != nil } }
        return picture.intersects(there.compactMap { $0 }.reduce(CGRect.null) {
            $0.union(CGRect(x: $1.x, y: $1.y, width: 1, height: 1))
        })
    }

    /// Has the shared fleet say how the parts of those stand in the world that have moved or look otherwise since: all of them at once.
    private func stand(_ scene: Scene) {
        var asked: [(sample: TerrainSample, row: VehicleLayout.Standing)] = []
        for p in placed {
            let id = p.vehicle.id
            if samples[id] == nil, scene.awaits(p) { isComing = true; continue }
            let g = samples[id] ?? TerrainSample()
            samples[id] = g
            guard scene.world != nil, let row = g.asks(p, scene.heights(p), scene, dark: surface?.theme.dark == true)
            else { continue }
            asked.append((g, row))
        }
        let stood = source.layout.coaches(
            asked.map(\.row),
            round: scene.fills ? zero : nil,
            zoom: scene.camera.zoom,
            scale: 1 / scene.camera.metresPerPoint
        )
        for (one, answer) in zip(asked, stood) { one.sample.stands(answer) }
    }

    private struct Picture: Encodable {
        var focus, open, carried: String?, seat: [Double]?
        var aside, anyZoom, reduced, strong: Bool
        var terrain: Double, rows: [Row] = [], art = TrafficModels.folder
    }
    struct Row: Encodable {
        var id: String, mode: Int, at: [Double], colors: [UInt32], label, headsign: String
        var live, extra, stale: Bool, strength: Double, z: Double?, behind: Bool
        var make: VehicleMake?, cars: [[[Double]]]?, seen: [Int]?
        var heights: [[Double]] = [], hidden: [Bool] = [], tunnel: [Bool] = []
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
    private func row(_ v: MapVehicle, _ s: VehicleLayout.Mark, z: Double?) -> Row {
        let c = LineColors.color(for: v.line)
        var r = Row(id: v.id, mode: v.hop.mode.rawValue, at: VehicleBodies.point(s.coordinate),
                    colors: [c.bg, c.fg, c.line, c.darkLine], label: v.line.label, headsign: v.headsign,
                    live: v.live, extra: v.extra, stale: s.stale, strength: s.strength, z: z,
                    behind: behind.contains(v.id))
        if v.id == (source.focusedVehicle ?? source.openVehicle), v.hop.mode == .rail {
            r.platform = Platform(to: VehicleBodies.point(s.to), sectors: source.sectors(at: s.to).map {
                Sector(label: $0.letter, at: VehicleBodies.point($0.coordinate))
            })
        }
        return r
    }
    private var samples: [String: TerrainSample] = [:]
    private var zero: CLLocationCoordinate2D?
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
        if link != nil { draw() }
    }

    /// The level of a station that is looked at, and since when; and the one that was until a moment ago.
    private var sight: LevelSight?, sightAt = -Double.infinity, left: LevelSight?
    /// How far the world has opened each of them: it begins once it has the pit, which may be a while after the level was chosen.
    private var opened: (sight: Float, left: Float) = (0, 0)
    /// A vehicle was on its way from one level to the other in the last frame.
    private var goesOver = false
    /// Seconds for which it is asked in each frame whether the pit is there.
    private static let digs = 10.0
    private func look(at new: LevelSight?) {
        if new?.floor != sight?.floor || new?.scene.key != sight?.scene.key {
            (left, sightAt, goesOver) = (sight ?? left, drawnAt, true)
            // (opened again while it was closing)
            if left?.floor == new?.floor, left?.scene.key == new?.scene.key { left = nil }
        }
        sight = new
        let world = surface?.host.world
        func open(_ l: LevelSight?) -> Float {
            l.map { Float(world?.opened($0.scene.key, $0.floor) ?? 0) } ?? 0
        }
        opened = (open(sight), open(left))
        if opened.left == 0, !goesOver { left = nil }
        if left != nil || sight != nil && opened.sight < 1 && drawnAt - sightAt < Self.digs { isComing = true }
        goesOver = false
    }
    /// Hands a vehicle to the world as it is seen where one looks at a level of a station (`LevelSight`).
    /// - Returns: how much of its badge is there, no more than `most`
    private func give(_ g: TerrainSample, marked: Bool, most: Float) -> Float {
        var levels: [(sight: LevelSight, open: Float)] = []
        if let sight { levels.append((sight, opened.sight)) }
        if let left { levels.append((left, opened.left)) }
        guard !levels.isEmpty, !g.coaches.isEmpty, let seen = LevelSight.look(
            levels,
            isLeaving: sight == nil,
            at: g.coaches.map(LevelSight.Part.init),
            round: traffic.zero,
            isMarked: marked,
            on: g.level.on,
            since: g.level.since(drawnAt, isNew: opened.sight < 1)
        ) else {
            g.level.leave(drawnAt)
            traffic.add(g.coaches, joints: g.joints)
            return most
        }
        g.level.goes(seen.on, at: drawnAt)
        if seen.isComing { (isComing, goesOver) = (true, true) }
        traffic.add(seen.coaches(g.coaches), joints: g.joints)
        return min(most, seen.badge)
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
    /// All that were in the last picture, from far away too, where they have no `samples`.
    private var pictured: [String] = []
    private static let stands3D = 6.0

    private func hideBehindLand(_ s: Scene) {
        guard let world = s.world else { if !behind.isEmpty { behind = [] }; looks = []; return }
        let since = drawnAt - lookedAt
        lookedAt = drawnAt
        if looks.isEmpty {
            // (on the resting map once a second)
            guard !s.isStill || drawnAt - looksAt >= 1 else { return }
            (looks, looksOf, looksAt) = (pictured, pictured.count, drawnAt)
        }
        for _ in 0 ..< VehicleLook.looks(of: looksOf, since: since) {
            guard let id = looks.popLast() else { return }
            guard let c = source.layout.mark(id)?.coordinate else { behind.remove(id); continue }
            // (a cabin hangs far above the land)
            let above = samples[id]?.hangsAt.flatMap { h in world.land(at: c).map { h - $0 } } ?? 0
            if world.isHidden(c, above: max(Self.stands3D, above)) { behind.insert(id) } else { behind.remove(id) }
        }
    }
    /// What a frame's vehicles are drawn with.
    struct Scene {
        var camera: MapCameraFrame
        var focus: String?, stepsBack: Bool, open: String?
        /// The one the traveller is in, and where in it their dot is.
        var carried: MapModel.Carried?
        /// The land they stand on; nil on the flat map.
        var world: MapWorld?
        var drives = 0.0, zero: LocalFrame?
        /// Whether the world gets them: also a moment before it draws any.
        var fills = false
        /// Another number whenever they may stand on something else.
        var ground = 0
        /// The map rests, and nothing but the vehicles themselves is another than when they were last drawn.
        var isStill = false
        /// How high one is that is a single point; between its places it goes about straight.
        func height(_ v: VehicleLayout.Mark, _ mode: Kante_V1_Mode, under: Bool = false) -> Double {
            guard let world else { return 0 }
            let d = LiveGeo.xy(v.to, from: v.from)
            return world.height(at: v.coordinate, toward: SIMD2(d.x, d.y), mode, under: under)
        }
        /// The same above the sea; nil: not known.
        func sea(_ v: VehicleLayout.Mark, _ mode: Kante_V1_Mode, under: Bool, in world: MapWorld) -> Double? {
            let d = LiveGeo.xy(v.to, from: v.from)
            return world.stand(at: v.coordinate, toward: SIMD2(d.x, d.y), mode, under: under)?.sea
        }
        /// How high the one stands that the camera goes along with: as it is drawn.
        func lead(_ v: VehicleLayout.Mark, _ mode: Kante_V1_Mode, at c: CLLocationCoordinate2D,
                  under: Bool) -> WorldLead
        {
            guard let world else { return .land }
            let d = LiveGeo.xy(v.to, from: v.from)
            guard let sea = world.stand(at: c, toward: SIMD2(d.x, d.y), mode, under: under)?.sea
            else { return .unknown }
            // (in a tunnel whose rails are not known yet that is the land over it: not up there for the moment until they are. Of a road's there is none to wait for)
            if under, RideTrack.runsOnRails(mode), let top = world.land(at: c), abs(sea - top) < 0.5 { return .unknown }
            return .at(sea)
        }
        func lead(_ p: VehicleLayout.Placed) -> WorldLead {
            guard world != nil, let h = heights(p), let rear = p.along.first?.0,
                  let front = p.along.last?.1
            else { return lead(
                p.shown,
                p.vehicle.hop.mode,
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
                p.vehicle.hop.mode,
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
        var tilted: Bool { camera.pitch > 3 }
        func isAside(_ id: String) -> Bool {
            stepsBack && focus != nil && focus != id
        }
    }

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
        var debugBodies: Float { Float(1 - share) }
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
            (seen[v.id], far[v.id]) = (v, hypot(box.midX - middle.x, box.midY - middle.y))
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

/// What the world knows of the ground under one, and its parts for the terrain renderer, as the shared fleet has them stand on that.
final class TerrainSample {
    var level = LevelStay()
    private(set) var coaches: [Traffic.Coach] = [], joints: [Traffic.Joint?] = []
    /// How high above the sea it hangs on its rope; nil: it stands on something.
    private(set) var hangsAt: Double?
    /// How high above the sea its middle stands, as long as nothing of it changes; nil: to be looked up.
    var middle: Double?
    private let born = CACurrentMediaTime()
    private(set) var isComing = false
    private struct Stood { var stamp: Int, heights: Int?, ground: Int, zero: LocalFrame?, colour: UInt32,
                               flags: UInt32, doors: Bool, scale: Double, isWider = true
    }
    private var stood: Stood?
    private(set) var seas: [(rear: Double?, front: Double?)] = [], under: [Bool] = []
    /// How each part is told from what is drawn under it, and how all of them look.
    private var before: [Float] = [], colour: UInt32 = 0, flags: UInt32 = 0, isRoped = false, width = 0.0
    private static let comes = 0.25

    /// What the shared fleet is to say of it; nil: it stands as it did.
    func asks(_ p: VehicleLayout.Placed, _ h: RideHeights?, _ s: VehicleLayer.Scene,
              dark: Bool) -> VehicleLayout.Standing?
    {
        let v = p.vehicle, color = LineColors.color(for: v.line), isMarked = s.isMarked(v.id)
        isComing = p.shown.change != nil
        colour = Traffic.colour(dark ? color.darkLine : color.bg, there(p, s))
        flags = VehicleLook.inWorld(v, isAside: s.isAside(v.id), isStale: p.shown.stale).flags
        width = v.make.looks.first?.width ?? v.make.width
        guard let parts = p.cars else {
            (stood, seas, under, middle) = (nil, [], [], nil)
            return disc(p, s)
        }
        // (other heights have come and are glided to)
        if let h, h.settles > CACurrentMediaTime() { isComing = true }
        let new = Stood(
            stamp: p.stamp,
            heights: h?.version,
            ground: s.ground,
            zero: s.fills ? s.zero : nil,
            colour: colour,
            flags: flags,
            doors: isMarked && s.camera.zoom >= 17,
            scale: 1 / s.camera.metresPerPoint
        )
        if !isComing, let stood, Self.isAlike(stood, new) { return nil }
        middle = nil
        stood = isComing ? nil : new
        return stand(parts, p, h, s, isMarked: isMarked)
    }

    /// Made anew when the vehicle has moved, stands on something else or looks otherwise, not when only the camera has.
    private static func isAlike(_ o: Stood, _ n: Stood) -> Bool {
        o.stamp == n.stamp && o.heights == n.heights && o.ground == n.ground && o.zero == n.zero && o.colour == n
            .colour && o.flags == n.flags && o.doors == n.doors &&
            // (as wide as before, give or take a hundredth: a metre is not quite as long on the map everywhere. What is drawn as large as it is stays so nearer to it)
            (abs(o.scale - n.scale) < 0.01 * n.scale || !o.isWider && n.scale > o.scale)
    }

    /// How much of it is there in the world, less in the moment in which it comes or changes its track.
    private func there(_ p: VehicleLayout.Placed, _ s: VehicleLayer.Scene) -> Double {
        guard s.fills else { return 1 }
        let come = min(1, (CACurrentMediaTime() - born) / Self.comes)
        if come < 1 { isComing = true }
        return VehicleLook.inWorld(p.vehicle, isAside: s.isAside(p.vehicle.id), isStale: p.shown.stale).share * come * p
            .shown
            .strength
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
    private func disc(_ p: VehicleLayout.Placed, _ s: VehicleLayer.Scene) -> VehicleLayout.Standing? {
        (hangsAt, isRoped, coaches, joints) = (nil, false, [], [])
        let at = p.shown.coordinate
        // (which way it goes tells the bridge it is on from the ground under it, as for its badge)
        let d = LiveGeo.xy(p.shown.to, from: p.shown.from)
        guard s.fills, let on = s.world?.stand(
            at: at,
            toward: SIMD2(d.x, d.y),
            p.vehicle.hop.mode,
            under: false
        ) else { return nil }
        before = [on.before]
        return .init(id: p.vehicle.id, at: VehicleBodies.point(at), cars: nil, seas: [[on.sea, on.sea]], up: nil)
    }

    /// How high the land or its way is under each part, and which of them are under the ground.
    private func stand(
        _ parts: [(CLLocationCoordinate2D, CLLocationCoordinate2D)],
        _ lies: VehicleLayout.Placed,
        _ heights: RideHeights?,
        _ s: VehicleLayer.Scene,
        isMarked: Bool
    ) -> VehicleLayout.Standing {
        let v = lies.vehicle, seen = lies.seen, now = CACurrentMediaTime()
        under = lies.tunnel
        isRoped = heights?.rope != nil
        before.removeAll(keepingCapacity: true)
        var ahead: Float?, high: [[Double?]] = []
        for (i, (a, b)) in parts.enumerated() {
            let h = LiveGeo.bearing(a, b) * .pi / 180, toward = SIMD2(sin(h), cos(h))
            func on(_ c: CLLocationCoordinate2D, under: Bool) -> (sea: Double, before: Float)? {
                s.world?.stand(at: c, toward: toward, v.hop.mode, under: under)
            }
            guard let heights, s.world != nil else {
                let isUnder = i < under.count && under[i], rear = on(a, under: isUnder), front = on(b, under: isUnder)
                before.append(min(rear?.before ?? 5, front?.before ?? 5))
                high.append([rear?.sea, front?.sea])
                continue
            }
            let (from, to) = lies.along[i], rear = heights.at(from, now: now), front = heights.at(to, now: now),
                isUnder = rear.under || front.under
            if i < under.count { under[i] = isUnder }
            if isRoped {
                // (it hangs from its middle, and nothing is under it)
                let sea = heights.at((from + to) / 2, now: now).sea
                high.append([sea, sea])
            } else { high.append([rear.sea, front.sea]) }
            if isUnder || isRoped || !s.fills || !seen.contains(i) { before.append(0); ahead = nil; continue }
            // (its rear is where the front of the one behind it is)
            let next = Self.before(on(b, under: false), front.sea)
            before.append(max(ahead ?? Self.before(on(a, under: false), rear.sea), next))
            ahead = next
        }
        return .init(
            id: v.id,
            cars: parts.map { [VehicleBodies.point($0.0), VehicleBodies.point($0.1)] },
            seas: high,
            roped: isRoped,
            marked: isMarked,
            up: v.make.facesUp ? parts.first.flatMap { FunicularTracks.app.climbs(from: $0.0, to: $0.1) } : nil
        )
    }

    /// Its parts as the shared fleet has them stand.
    func stands(_ said: VehicleLayout.Stood?) {
        seas = said?.seas.map { ($0[0], $0[1]) } ?? []
        hangsAt = isRoped ? seas.last?.rear : nil
        joints = said?.coaches.map(\.joint) ?? []
        coaches = said?.coaches.map { c in
            var doors = SIMD4<Float>(repeating: -1)
            for (k, d) in (c.doors ?? []).prefix(4).enumerated() { doors[k] = d }
            return Traffic.Coach(
                rear: c.rear,
                width: c.width,
                front: c.front,
                height: c.height,
                colour: colour,
                flags: flags | c.flags & Traffic.Coach.shared | Traffic.Coach.model(c.car),
                before: c.part < before.count ? before[c.part] : 0,
                link : isRoped ? -1: c.link,
                doors: doors
            )
        } ?? []
        // (for as long as it is a box: its model has one of its own, `TrafficPart`)
        if let bar = said?.bar { coaches.append(Traffic.Coach(
            rear: bar.rear,
            width: bar.width,
            front: bar.front,
            height: bar.height,
            colour: colour,
            flags: flags | Traffic.Coach.joint,
            before: before.first ?? 0
        )) }
        if let c = said?.coaches.first { stood?.isWider = Double(c.width) > width * 1.001 }
    }
}
