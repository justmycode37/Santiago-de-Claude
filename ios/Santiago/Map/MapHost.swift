import CoreLocation
import MapKit
import MapLibre
import Metal
import UIKit
import os
import simd

/// The map view itself: the one place that talks to MapLibre. `MapModel` tells it where to go, layers what to draw; it
/// tells them what the map shows and what the traveller did to it.
final class MapHost: NSObject {
    /// Whom the map belongs to. Once that one has gone it is nobody's: what still comes late finds a model nothing hangs on, and `isReady` says no.
    /// (The last to hold it may be on another thread, and until `close` has its turn on this one, all that waited here goes first: `MapModel.deinit`.)
    var model: MapModel { own ?? Self.nobody }
    private weak var own: MapModel?
    private static let nobody = MapModel(defaults: UserDefaults(suiteName: "santiago.map.nobody") ?? .standard)
    let view: MapCanvasView
    private(set) var theme: MapTheme
    private(set) var frame: MapCameraFrame
    /// It has a size, and somebody it belongs to.
    var isReady: Bool { isLaid && !isClosed }
    private var isLaid = false, wasClosed = false
    /// Its model has gone: what is still on its way ends here.
    private var isClosed: Bool { wasClosed || own == nil }
    func close() {
        wasClosed = true
        settling?.cancel()
        hiding?.cancel()
        creditStays?.cancel()
        fallingAsleep?.cancel()
        glideLink?.invalidate()
        glideLink = nil
        (glides, settles) = ([:], [:])
        stopDolly()
    }

    private var map: GroundMap { view.map }
    private(set) var surfaces: [MapSurface] = []
    /// All shapes, the lowest first, as they lie on the map.
    private(set) var shapes: [PlacedShape] = []
    private var stops: [ObjectIdentifier: MapStops] = [:]

    init(model: MapModel) {
        own = model
        theme = MapTheme(dark: UITraitCollection.current.userInterfaceStyle == .dark, satellite: model.shownStyle == .satellite, textScale: 1)
        frame = MapCameraFrame(center: model.start.center, zoom: model.start.zoom, heading: 0, pitch: 0, metresPerPoint: 1)
        steer = MapSteer(MapEye(Camera(center: model.start.center, zoom: model.start.zoom, heading: 0, pitch: 0), size: .zero))
        ground = MapStyle(theme)
        view = MapCanvasView()
        super.init()
        configure()
        view.cover(ground.ground)
        view.onLayout = { [weak self] in self?.laidOut() }
        map.onFrame = { [weak self] in self?.drawing() }
        view.registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { [weak self] (_: MapCanvasView, _) in
            self?.refreshTheme()
        }
        for n in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] { NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: n, object: nil) }
        NotificationCenter.default.addObserver(self, selector: #selector(wentBehind), name: UIApplication.didEnterBackgroundNotification, object: nil)
        view.handle.onZoom = { [weak self] in self?.zoom(by: $0) }
        view.handle.onMove = { [weak self] in self?.pan($0) ?? false }
        NotificationCenter.default.addObserver(self, selector: #selector(shortOfMemory), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        addGestures()
    }

    private func configure() {
        map.delegate = self
        map.automaticallyAdjustsContentInset = false
        map.contentInset = model.insets
        map.minimumZoomLevel = MapZoom.min
        map.maximumZoomLevel = MapZoom.max
        map.maximumPitch = MapZoom.pitch
        // (as far as it may ever go: `MapEye.land` says how far that is now)
        let all = MapEye.abroad
        map.maximumScreenBounds = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: all.south, longitude: all.west), ne: CLLocationCoordinate2D(latitude: all.north, longitude: all.east))
        map.preferredFramesPerSecond = .maximum
        map.isUserInteractionEnabled = false // (`MapTouches` has the fingers, and `MapSteer` the camera)
        map.showsLogoView = false // (`MapCredit` says who it is from, MapControls has the compass)
        map.showsAttributionButton = false
        map.showsCompassView = false
        MLNOfflineStorage.shared.setMaximumAmbientCacheSize(MapStyle.kept) { _ in }
        place(Camera(center: model.start.center, zoom: model.start.zoom, heading: 0, pitch: 0))
        // Views over the map go with it only while MapLibre sends its frames together with UIKit's: it does as long as it has an
        // annotation with a view of its own. This one is never seen.
        let anchor = MLNPointAnnotation()
        anchor.coordinate = model.start.center
        map.addAnnotation(anchor)
        optionsChanged()
        map.styleJSON = ground.json
    }

    // MARK: Size and insets

    /// The part of the map nothing covers. (The camera may be on its way there still, or, while nobody sends it anywhere, look at the middle of what
    /// was free before: MapLibre's content inset is that of the camera.)
    var freeRect: CGRect { view.bounds.inset(by: model.insets) }
    /// The camera looks at the middle of the free part.
    private var isInMiddle: Bool { map.contentInset == model.insets }
    /// What lies there.
    private var middle: CLLocationCoordinate2D { isInMiddle ? frame.center : view.coordinate(at: CGPoint(x: freeRect.midX, y: freeRect.midY)) }
    /// Metres from the camera to the middle; on the way somewhere, those it will end at.
    var distance: Double {
        let to = move.flatMap { $0.end > CACurrentMediaTime() ? $0.make() : nil }
        return MapZoom.distance(zoom: to?.zoom ?? frame.zoom, latitude: to?.center.latitude ?? frame.center.latitude, height: view.bounds.height)
    }

    private var laidSize = CGSize.zero

    private func laidOut() {
        guard view.bounds.height > 0, view.bounds.size != laidSize else { return }
        guard !isClosed else { return }
        let first = !isReady, keep = first ? model.start.center : viewport?.center ?? frame.center, zoom = first ? model.start.zoom : (viewport?.zoom ?? frame.zoom) + (model.isFollowing ? further : 0)
        laidSize = view.bounds.size
        placeCredit()
        guard first else { // the phone was turned
            if model.follow != .none { follow(duration: 0, starting: false); return }
            if let move, move.end > CACurrentMediaTime() { perform(move.make, duration: move.end - CACurrentMediaTime(), curve: move.curve == .linear ? .linear : .smooth, over: move.over); return }
            place(Camera(center: keep, zoom: zoom, heading: frame.heading, pitch: frame.pitch))
            return
        }
        refreshTheme()
        place(Camera(center: keep, zoom: zoom, heading: 0, pitch: 0))
        // (what covers the map is still being laid out: until something else is asked for this place is the middle of what is free)
        lastFit = Sent(make: { Camera(center: keep, zoom: zoom, heading: 0, pitch: 0) }, isStart: true)
        showStart()
        isLaid = true
        wasFree = freeRect
        readFrame()
        model.ready()
        for s in surfaces { s.layer?.attach(to: s) }
        settleSoon()
    }

    /// The sheet goes up or down. What the map goes along with, or was just sent to, comes to the middle of what is free now, as softly as the
    /// sheet; so does what the home sheet has in the middle. Else the ground stays where it is, and only what is chosen comes out from under the sheet.
    func insetsChanged() {
        guard isReady else { map.contentInset = model.insets; return }
        defer { placeCredit(); wasFree = freeRect }
        if let page = lastFit?.page, page != model.page() { lastFit = nil }
        if let move, move.end > CACurrentMediaTime() + 0.05 {
            // (it ends where it would have: `settle` looks after what is chosen)
            if move.wasFree != nil, !model.isFollowing, !model.keepsMiddle { return }
            if steer.glide != nil { steer.aim(goal(move.make())) } else if move.curve == .linear {
                perform(move.make, duration: move.end - CACurrentMediaTime(), curve: .linear, over: move.over)
            } else { goWithSheet(over: move.over, move.make) }
        } else if along != nil {
            dolly?.set(insets: model.insets.vector, takes: Self.withSheet)
        } else if let lastFit {
            goWithSheet(over: standing, lastFit.make)
        } else if model.isFollowing || model.keepsMiddle { // (somebody who stands: they stay in the middle)
            let was = frame, zoom = chosenZoom
            goWithSheet(over: standing) { Camera(center: was.center, zoom: zoom, heading: was.heading, pitch: was.pitch) }
        } else {
            keepInSight(from: wasFree)
        }
        settleSoon()
    }
    private static let withSheet = 0.5

    /// A journey is shown, or none any more, and the map ends elsewhere (`setMaxBounds` in src/app/journey-map.ts): it goes on to a journey abroad it was sent to
    /// before it might go so far, and is back at home at once.
    func landChanged() {
        steer.set(land: model.land)
        guard isReady, along == nil, !isHeld else { return }
        let coming = move.flatMap { $0.end > CACurrentMediaTime() ? $0.make : nil }
        if let coming, steer.glide != nil { steer.aim(goal(coming())); return }
        func eye(_ c: Camera, _ land: GeoBox) -> MapEye { MapEye(c, size: size, edges: model.insets.vector, land: land) }
        if model.showsJourney {
            guard coming == nil, let make = lastFit?.make, !eye(make(), model.land).sees(as: eye(seen, model.land)) else { return }
            perform(make, duration: Self.fitTakes, curve: .flight())
        } else {
            let to = coming?() ?? Camera(center: frame.center, zoom: chosenZoom, heading: frame.heading, pitch: frame.pitch)
            if !eye(to, model.land).sees(as: eye(to, MapEye.abroad)) { place(to) }
        }
    }
    /// Seconds of the way to a box.
    static let fitTakes = 0.7
    private var wasFree = CGRect.zero
    var isAtRest: Bool { !isMoving && move == nil }

    /// What is chosen on the map (a stop, a place) and is under the sheet now comes to the middle of the free part, up or down only.
    /// - Parameter was: what was free until now: only what the sheet has come over, as what the traveller has moved away from stays there
    private func keepInSight(from was: CGRect = .infinite) {
        guard isReady, !isHeld, move == nil, !model.isFollowing, let project, freeRect.height > 80 else { return }
        for s in surfaces {
            for a in s.markers.values where a.marker.selected {
                guard let p = project.point(a.seenAt, height: height(a)), view.bounds.contains(p), !freeRect.insetBy(dx: 0, dy: 30).contains(p), was.contains(p) else { continue }
                let to = view.coordinate(at: CGPoint(x: freeRect.midX, y: p.y)), now = frame
                guard CLLocationCoordinate2DIsValid(to) else { return }
                goWithSheet { Camera(center: to, zoom: now.zoom, heading: now.heading, pitch: now.pitch) }
                return
            }
        }
    }

    /// What can really be seen of the map: the sheet may cover more than the camera keeps clear of (`MapModel.covered`).
    private var seenRect: CGRect {
        var i = model.insets
        i.bottom = max(i.bottom, model.covered)
        return CGRect(x: i.left, y: i.top, width: max(0, view.bounds.width - i.left - i.right), height: max(0, view.bounds.height - i.top - i.bottom))
    }

    func placeCredit() {
        let r = seenRect, size = view.credit.bounds.size
        let before = view.credit.frame, wasHidden = view.credit.isHidden
        // (right above the sheet, or what else is at the foot of the screen)
        let foot = model.covered > 0 ? model.covered : view.safeAreaInsets.bottom
        view.credit.frame.origin = CGPoint(x: model.insets.left + (model.covered > 0 ? 10 : 8), y: view.bounds.height - foot - 6 - size.height)
        view.credit.isHidden = view.credit.frame.minY < max(view.safeAreaInsets.top, model.insets.top - 32)
        view.handle.frame = r
        guard isReady, view.credit.frame != before || view.credit.isHidden != wasHidden else { return }
        // (not in every frame in which a finger pulls the sheet)
        creditStays?.cancel()
        creditStays = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, !isMoving else { return }
            namesSoon()
        }
    }
    private var creditStays: Task<Void, Never>?

    // MARK: Moving the camera

    typealias Camera = MapShot

    /// (`over`: where that stands which the camera follows, if it does not look right at it)
    private struct Move {
        var make: () -> Camera, end: CFTimeInterval, curve: MapModel.Curve, over: CLLocationCoordinate2D?
        /// What was free as it was let go (`letGo`): it goes on to there, and no longer by the sheet.
        var wasFree: CGRect?
    }
    private var move: Move?
    /// Where the camera was last sent. It holds, however long the sheet takes to come up, until a finger moves the map or the sheet, the camera is sent
    /// elsewhere, or something else is open.
    private var lastFit: Sent?
    private struct Sent {
        var make: () -> Camera
        /// The start: what is chosen on the map takes its place, and it is not over before it was laid out and seen.
        var isStart = false
        /// What was open; nil: that is about to be known.
        var page: AnyHashable?
    }

    /// (who sends the map somewhere also opens what belongs to it, before or after: a turn later both are done)
    private func hold(_ make: @escaping () -> Camera) {
        lastFit = Sent(make: make)
        fits += 1
        DispatchQueue.main.async { [weak self, fits] in
            guard let self, !isClosed, fits == self.fits, lastFit?.isStart == false else { return }
            lastFit?.page = model.page()
        }
    }
    private var fits = 0

    /// What the map was sent to holds no longer: the ground stays where it is, whatever the sheet does. Still on its way, it ends where it would have.
    func letGo() {
        lastFit = nil
        guard let to = move?.make() else { return }
        (move!.make, move!.wasFree) = ({ to }, move!.wasFree ?? freeRect)
    }

    private func send(_ c: Camera) {
        map.setCamera(MLNMapCamera(lookingAtCenter: c.center, altitude: MLNAltitudeForZoomLevel(c.zoom, c.pitch, c.center.latitude, map.bounds.size), pitch: c.pitch, heading: c.heading),
                      withDuration: 0, animationTimingFunction: nil)
    }

    /// There at once.
    private func place(_ c: Camera, over: CLLocationCoordinate2D? = nil) {
        if c.pitch > 0 { makeWorld(); world?.fly(to: over ?? c.center, takes: 0, evenly: over != nil) }
        stopDolly()
        steer.put(MapEye(outOfTheWay(c), size: size, edges: model.insets.vector, land: model.land))
        lay(steer.eye.shot, model.insets.vector)
        guard isReady else { return }
        moved()
        settleSoon() // (MapLibre tells of it only while the app is in front)
    }
    private var size: SIMD2<Double> { SIMD2(view.bounds.width, view.bounds.height) }

    /// - Parameters:
    ///   - make: the camera to end at, worked out anew when the insets change on the way
    ///   - over: where that stands which the camera follows, if it does not look right at it
    private func go(duration: TimeInterval?, curve: MapModel.Curve, over: CLLocationCoordinate2D? = nil, _ make: @escaping () -> Camera) {
        lastFit = nil
        endFollow(.none)
        (along, standing) = (nil, over)
        perform(make, duration: duration, curve: curve, over: over)
    }
    /// Where that stands which the camera follows and does not look right at: also when only the sheet goes up, or 3D is switched on, the world is as high as the land there.
    private var standing: CLLocationCoordinate2D?

    /// Fingers move the map now.
    var isHeld: Bool { !steer.moving.isEmpty }

    /// With Reduce Motion only what follows something glides, and only as far as that moves: how the map lies changes at once, or the land
    /// would grow out of it and sink again. (Fingers that tilt the map move it themselves.)
    static func isCalm(_ curve: MapModel.Curve, from pitch: Double, to: Double) -> Bool { curve == .linear && abs(to - pitch) < 1 }

    /// What would fly there is there at once with Reduce Motion: far away it fades.
    static func fadesToo(_ curve: MapModel.Curve, isReduced: Bool) -> Bool { isReduced && curve != .linear }

    /// - Parameter duration: nil: as long as it is with the web's map
    private func perform(_ make: @escaping () -> Camera, duration: TimeInterval?, curve: MapModel.Curve, over: CLLocationCoordinate2D? = nil) {
        // What follows something waits while the traveller zooms: the next second it goes on from there.
        if curve == .linear, isHeld { return }
        // (the map goes on along with something: only how it is looked at changes)
        if along != nil { look(as: make()); return }
        let to = make(), now = CACurrentMediaTime()
        guard goesSoftly(curve, to: to, duration) else {
            let screens = LiveGeo.distM(frame.center, to.center) / max(frame.metresPerPoint * view.bounds.height, 1)
            if Self.fadesToo(curve, isReduced: UIAccessibility.isReduceMotionEnabled), duration != 0, view.window != nil, MapFit.isFar(screens: screens, zooms: to.zoom - chosenZoom) { view.fade() }
            move = nil
            place(to, over: over)
            return
        }
        if curve == .linear {
            let time = duration ?? MapGlide.usual
            ride(to, takes: time, evenly: true, over: over)
            move = Move(make: make, end: now + time, curve: curve, over: over)
        } else {
            takeOver()
            stopDolly()
            if case .flight(let most) = curve { steer.fly(goal(to), at: now, takes: duration, speed: Self.flight, most: most) } else { steer.go(goal(to), at: now, takes: duration ?? MapGlide.usual) }
            guard let glide = steer.glide else { move = nil; place(to, over: over); return }
            move = Move(make: make, end: glide.end, curve: curve, over: over)
            if to.pitch > 0 { makeWorld(); world?.fly(to: over ?? to.center, takes: glide.takes, evenly: over != nil) }
            startDriver()
        }
        settleSoon()
    }
    /// How fast the web's map flies.
    private static let flight = 1.4

    /// (nobody sees it, or nobody wants to: it is there at once)
    private func goesSoftly(_ curve: MapModel.Curve, to: Camera, _ duration: TimeInterval?) -> Bool {
        duration != 0 && view.window != nil && (!UIAccessibility.isReduceMotionEnabled || Self.isCalm(curve, from: frame.pitch, to: to.pitch))
    }

    private func goal(_ to: Camera) -> MapGlide.Goal {
        let c = outOfTheWay(to)
        return .init(place: MapEye.square(c.center), zoom: c.zoom, heading: c.heading, pitch: c.pitch, edges: model.insets.vector)
    }

    /// To the middle of what the sheet leaves free, as softly as the sheet: each time it moves on, the camera goes on at the pace it has.
    private func goWithSheet(over: CLLocationCoordinate2D? = nil, _ make: @escaping () -> Camera) {
        let to = make()
        guard along == nil else { return }
        guard goesSoftly(.smooth, to: to, Self.withSheet) else { move = nil; place(to, over: over); return }
        ride(to, takes: Self.withSheet, evenly: false, over: over)
        // (nothing is seen of it any more by then)
        move = Move(make: make, end: CACurrentMediaTime() + 2 * Self.withSheet, curve: .smooth, over: over)
        settleSoon()
    }

    private func ride(_ to: Camera, takes: Double, evenly: Bool, over: CLLocationCoordinate2D?) {
        var d = dolly ?? MapDolly(seen, insets: map.contentInset.vector, lift: further, at: CACurrentMediaTime())
        steer.stop()
        d.isCalm = false
        d.go(to: to, takes: takes, evenly: evenly)
        d.set(lift: away(to), takes: evenly ? Self.goesBack : takes)
        d.set(insets: model.insets.vector, takes: Self.withSheet)
        if to.pitch > 0 { makeWorld(); world?.fly(to: over ?? to.center, takes: takes, evenly: evenly || over != nil) }
        drive(d)
    }

    // MARK: Frame by frame

    /// Has the camera while fingers move it, while it runs on, and on its way to a place.
    private var steer: MapSteer
    /// Has it while it goes along with something, and with the sheet; nil: it stands, or `steer` has it.
    private var dolly: MapDolly?
    private var driver: CADisplayLink?
    private var sent: (shot: MapShot, insets: SIMD4<Double>)?

    private var seen: Camera { Camera(center: map.centerCoordinate, zoom: map.zoomLevel, heading: map.direction, pitch: map.camera.pitch) }

    /// `steer` goes on from where the camera is.
    private func takeOver() {
        steer.isCalm = UIAccessibility.isReduceMotionEnabled
        if !steer.isMoving { steer.put(MapEye(seen, size: size, edges: map.contentInset.vector, land: model.land)) }
    }

    private func drive(_ d: MapDolly) {
        dolly = d
        startDriver()
    }

    private func startDriver() {
        guard driver == nil else { driver?.isPaused = false; return }
        let l = CADisplayLink(target: LinkTarget(self) { $0.driven() }, selector: #selector(LinkTarget.fire(_:)))
        l.add(to: .main, forMode: .common)
        driver = l
        pace()
    }

    /// (what moves with a vehicle needs no more frames than the vehicle has)
    private func pace() {
        let most: Float = along != nil && dolly?.isBeside ?? true ? 60 : 120
        if driver?.preferredFrameRateRange.maximum != most { driver?.preferredFrameRateRange = CAFrameRateRange(minimum: most / 2, maximum: most, preferred: most) }
    }

    /// Seconds between two frames of the camera while it moves by itself; 0: it does not.
    var beat: Double { driver.map { $0.isPaused ? 0 : 1 / Double($0.preferredFrameRateRange.maximum) } ?? 0 }

    private func stopDolly() {
        (dolly, sent) = (nil, nil)
        guard (along == nil && !steer.isMoving) || isClosed else { return }
        driver?.invalidate()
        driver = nil
    }

    private func driven() {
        let now = CACurrentMediaTime()
        // The fingers have the map, or it runs on from them: what it goes along with has it again when it is still.
        if steer.isMoving {
            // (under a finger the land stands still)
            if along != nil, !along!.isTheirs { along!.isTheirs = true; world?.goAlong(with: .none) }
            let before = (steer.moving, steer.eye.pitch)
            if steer.step(to: now) { lay(steer.eye.shot, steer.eye.edges) }
            heard(since: before)
            (dolly, sent) = (nil, nil)
            pace()
            if !steer.isMoving {
                afterTilt?()
                afterTilt = nil
                settleSoon()
                stopDolly()
            }
            return
        }
        if let a = along {
            if dolly == nil {
                // (only tilted while it was out of the way of a mountain, it is to be as near as before once that is past)
                if a.isTheirs { (along!.zoom, along!.pitch) = (map.zoomLevel + further, map.camera.pitch) }
                along!.isTheirs = false
                var d = MapDolly(seen, insets: map.contentInset.vector, lift: further, at: now)
                d.isCalm = UIAccessibility.isReduceMotionEnabled || a.waits
                d.goAlong(zoom: along!.zoom, heading: a.heading, pitch: along!.pitch, takes: Self.over)
                d.set(insets: model.insets.vector, takes: Self.over)
                dolly = d
            }
            // (seen again it is there at once, though it may take a moment until somebody knows where that is)
            let at = a.place()
            dolly!.isCalm = UIAccessibility.isReduceMotionEnabled || a.waits
            dolly!.move(to: now, place: at)
            world?.goAlong(with: stands)
            // (seen again: not before somebody has said how high it stands now, `stood`; on the land the world knows that with the next frame)
            if !a.isBack || stands == .land { keepOut(now, at: at ?? dolly!.shot.center, atOnce: a.isBack) }
            if at != nil {
                if stands == .land, !a.waits { along!.isBack = false }
                along!.waits = false
            }
        } else {
            dolly?.move(to: now)
            if dolly?.isThere == true { dolly!.arrive() }
        }
        guard let d = dolly else { stopDolly(); return }
        further = model.isFollowing ? d.lift : 0
        lay(d.shot, d.insets)
        pace()
        if along == nil, d.isThere {
            if move?.wasFree != nil { move!.end = now } else if move?.curve != .linear { move = nil }
            stopDolly()
            // (let go of something that stood, nothing has moved: the map comes to rest all the same)
            settleSoon()
        }
    }

    /// How much further away the camera is than was chosen, in steps of zoom: out of the way of a mountain while it follows something.
    private var further = 0.0, liftedAt = 0.0
    /// Seconds it takes to go out of the way, or to come back.
    private static let goesBack = 1.5
    /// As near as was chosen, whatever stands in the way now: what is compared with a zoom somebody chose asks for this. `frame.zoom` is what is seen, for all that is drawn.
    var chosenZoom: Double { model.isFollowing ? frame.zoom + further : frame.zoom }
    private func away(_ c: Camera) -> Double { model.isFollowing && c.pitch > 0 ? world?.away(from: c, pace: .zero) ?? 0 : 0 }
    /// Where the camera goes to be there: as far back as the land asks for.
    private func outOfTheWay(_ c: Camera) -> Camera {
        further = away(c)
        return Camera(center: c.center, zoom: c.zoom - further, heading: c.heading, pitch: c.pitch)
    }

    /// Out of a mountain that comes nearer, ten times a second.
    private func keepOut(_ now: Double, at: CLLocationCoordinate2D, atOnce: Bool) {
        guard let world, let a = along, atOnce || now - liftedAt > 0.1 else { return }
        liftedAt = now
        let needs = a.pitch > 0 ? world.away(from: Camera(center: at, zoom: a.zoom, heading: a.heading, pitch: a.pitch), pace: dolly!.pace) : 0
        dolly!.set(lift: needs, takes: atOnce ? 0 : Self.goesBack)
    }

    /// Every move of the camera ends here.
    private func lay(_ shot: MapShot, _ insets: SIMD4<Double>) {
        if let s = sent, simd_reduce_max(simd_abs(s.insets - insets)) < 0.02, abs(s.shot.zoom - shot.zoom) < 0.0001, abs(s.shot.heading - shot.heading) < 0.005, abs(s.shot.pitch - shot.pitch) < 0.005,
           LiveGeo.distM(s.shot.center, shot.center) < frame.metresPerPoint * 0.03 { return }
        sent = (shot, insets)
        let edges = UIEdgeInsets(insets)
        if map.contentInset != edges { map.contentInset = edges }
        send(shot)
    }

    // MARK: Along with something

    private struct Along {
        var place: () -> CLLocationCoordinate2D?
        var zoom: Double, heading: Double, pitch: Double
        /// Nobody saw the map for a while: it is there at once.
        var waits = false
        /// …and how high it stands now nobody has said yet since then.
        var isBack = false
        /// Fingers zoomed or tilted the map: so it stays.
        var isTheirs = false
    }
    private var along: Along? { didSet { if along == nil, oldValue != nil { world?.goAlong(with: .none) } } }
    /// How high that stands which the camera goes along with.
    private var stands = WorldLead.land
    /// …as the layer that draws it says, in each frame: the world's plane goes with it, in the same one.
    func stood(_ l: WorldLead) {
        guard leads else { return }
        stands = l
        world?.goAlong(with: l)
        // (out of the way of a mountain with the next frame, and not over a second and a half)
        if along!.isBack, !along!.waits, l != .unknown { along!.isBack = false; keepOut(CACurrentMediaTime(), at: dolly!.shot.center, atOnce: true) }
    }
    /// The camera is with it now, frame by frame (no finger has the map, no flight).
    var leads: Bool { along != nil && dolly != nil }
    /// Seconds the camera takes over to what it goes along with.
    private static let over = 0.9

    /// The camera goes with what is at `place`, asked in every frame: it stays in the middle of the free part.
    func goAlong(zoom: Double?, _ place: @escaping () -> CLLocationCoordinate2D?) {
        endFollow(.none)
        (move, lastFit, stands, standing) = (nil, nil, .land, nil)
        let near = min(max(zoom ?? chosenZoom, MapZoom.min), MapZoom.max), pitch = frame.pitch
        steer.stop()
        along = Along(place: place, zoom: near, heading: frame.heading, pitch: pitch)
        guard view.window != nil else { if let at = place() { sit(at) }; return }
        if var d = dolly {
            d.isCalm = UIAccessibility.isReduceMotionEnabled
            d.goAlong(zoom: near, heading: frame.heading, pitch: pitch, takes: Self.over)
            d.set(insets: model.insets.vector, takes: Self.over)
            drive(d)
        } else { startDriver() }
        sightChanged()
        settleSoon()
    }

    /// Nobody sees the map, or somebody does again: what goes along with something stands still meanwhile, and is where it belongs at once.
    func sightChanged() {
        if model.isSeen, lastFit?.isStart == true { settleSoon() }
        guard along != nil else { return }
        if model.isSeen { if driver?.isPaused == true { startDriver() }; return }
        (along!.waits, along!.isBack) = (true, true)
        // (it goes on without the map: how high it stood says nothing about where it is then)
        if case .at = stands { stands = .unknown }
        world?.leap()
        (dolly, sent) = (nil, nil)
        driver?.isPaused = true
    }
    #if DEBUG
    var debugDrives: Bool { driver?.isPaused == false }
    var debugLands: CFTimeInterval? { steer.glide?.end }
    #endif

    /// (without a window nothing glides)
    private func sit(_ at: CLLocationCoordinate2D) {
        guard let a = along else { return }
        place(Camera(center: at, zoom: a.zoom, heading: a.heading, pitch: a.pitch))
    }

    /// The map lies otherwise now, or is nearer, by the buttons on it.
    private func look(as c: Camera) {
        (along!.zoom, along!.heading, along!.pitch, along!.isTheirs) = (c.zoom, c.heading, c.pitch, false)
        dolly?.goAlong(zoom: c.zoom, heading: c.heading, pitch: c.pitch, takes: Self.over)
    }

    /// It goes along with nothing any more: softly to a stand, or at once where a finger has it.
    func stay() {
        (further, standing) = (0, nil)
        guard along != nil else { world?.goAlong(with: .none); settleSoon(); return }
        along = nil
        guard var d = dolly, !isHeld else { stopDolly(); return }
        d.halt()
        dolly = d
    }

    /// The camera for what a caller gave, the rest as it is now.
    func move(center: CLLocationCoordinate2D?, zoom: Double?, distance: Double?, heading: Double?, pitch: Double?,
              duration: TimeInterval?, curve: MapModel.Curve, over: CLLocationCoordinate2D? = nil) {
        let c = center ?? middle, h = heading ?? frame.heading, height = view.bounds.height
        let z = zoom ?? distance.map { MapZoom.zoom(distance: $0, latitude: c.latitude, height: height) } ?? chosenZoom
        let near = min(max(z, MapZoom.min), MapZoom.max)
        let to = Camera(center: c, zoom: near, heading: h, pitch: min(max(pitch ?? frame.pitch, 0), MapZoom.pitch))
        go(duration: duration, curve: curve, over: over) { to }
        if center != nil, curve != .linear { hold { to } }
    }

    func show(_ c: CLLocationCoordinate2D, zoom: Double, down: Double, most: Double) {
        let near = min(max(zoom, MapZoom.min), MapZoom.max)
        let make: () -> Camera = { [unowned self] in
            let south = (freeRect.midY - view.bounds.height * down) * MapZoom.metresPerPoint(zoom: near, latitude: c.latitude)
            return Camera(center: LiveGeo.offset(c, east: 0, north: -south), zoom: near, heading: 0, pitch: 0)
        }
        go(duration: nil, curve: .flight(most: most), make)
        hold(make)
    }

    /// - Parameter duration: from far nearer or further (3 steps of zoom) it is there at once, as with the web, and what was seen fades
    func fit(_ box: GeoBox, maxZoom: Double, room: MapFit.Room, duration: TimeInterval) {
        let make: () -> Camera = { [unowned self] in
            let to = MapFit.camera(for: box, free: freeRect.size, maxZoom: maxZoom, room: room)
            return Camera(center: to.center, zoom: to.zoom, heading: 0, pitch: 0)
        }
        let isFar = abs(make().zoom - frame.zoom) > 3
        if isFar, duration > 0, view.window != nil, along == nil { view.fade() }
        go(duration: isFar ? 0 : duration, curve: .flight(), make)
        hold(make)
    }

    /// A place is in the free part of the map, with room for its pin: this moment (the viewport is that of the last rest), or near the middle where the
    /// camera is on its way to.
    /// - Parameter above: points that are free over it, too
    func sees(_ c: CLLocationCoordinate2D, above: Double = 0) -> Bool {
        guard isReady else { return false }
        let free = freeRect.insetBy(dx: MapFit.side, dy: 0).inset(by: UIEdgeInsets(top: above, left: 0, bottom: 0, right: 0))
        if let to = move.flatMap({ $0.end > CACurrentMediaTime() ? $0.make() : nil }) {
            return LiveGeo.distM(to.center, c) / MapZoom.metresPerPoint(zoom: to.zoom, latitude: c.latitude) < min(free.width, free.height) / 2
        }
        return project?.point(c).map(free.contains) ?? false
    }

    /// `fit` would change nothing worth a move: where the camera is, or is on its way to, the box is seen well. (Never on the tilted map.)
    func shows(_ box: GeoBox, maxZoom: Double) -> Bool {
        guard isReady else { return false }
        let to = move.flatMap { $0.end > CACurrentMediaTime() ? $0.make() : nil } ?? Camera(center: middle, zoom: frame.zoom, heading: frame.heading, pitch: frame.pitch)
        return to.pitch < 1 && abs(to.heading) < 1
            && MapFit.holds(box, at: to.center, zoom: to.zoom, free: freeRect.size, maxZoom: maxZoom)
    }

    /// The first position there is: the map goes there at once. One that sleeps by then is woken for one picture of it, which is there when it is seen again.
    func open(at c: CLLocationCoordinate2D) {
        let was = frame
        move(center: c, zoom: 15, distance: nil, heading: 0, pitch: 0, duration: 0, curve: .smooth)
        lastFit = lastFit.map { Sent(make: $0.make, isStart: true) }
        guard LiveGeo.distM(was.center, c) > 100 || abs(was.zoom - 15) > 0.5 else { return }
        isDrawn = false
        wakeForPicture()
    }

    // MARK: The tilt

    /// How far two taps tilt it.
    static let tilted = 45.0

    /// The world in 3D is made when the map is tilted for the first time: a flat one is MapLibre's alone.
    private func makeWorld() { if world == nil, model.allows3D { world = makes(self) } }
    func comesBackTo3D() { if frame.pitch > 0 { makeWorld() } }
    /// (the tests have one that draws nothing)
    var makes: (MapHost) -> (any MapWorld)? = { MapModel.has3D ? WorldMap($0, device: MTLCreateSystemDefaultDevice()) : nil }

    /// The iPhone does not keep up with the world: tilted, too, the map is the flat one from here on.
    func leaveWorld() { world = nil }

    /// Two taps, or fingers that tilted it.
    /// - Parameter chosen: true: they want it flat, false: tilted; nil: they hardly moved it, it goes back
    private func tilt(flat: Bool, chosen: Bool?, takes: Double) {
        if chosen != nil { Haptics.answer(.snap) }
        if model.onTilt?(chosen) == true { return }
        let at = middle, now = frame, zoom = chosenZoom
        lastFit = nil
        perform({ Camera(center: at, zoom: zoom, heading: now.heading, pitch: flat ? 0 : Self.tilted) }, duration: takes, curve: .smooth, over: standing)
    }
    /// How it lay when the fingers began, and what comes once it has run out after them.
    private var tiltedFrom = 0.0, afterTilt: (() -> Void)?

    // MARK: Following

    private var followed = MapFollow.none

    func followChanged() {
        guard model.follow != followed else { return }
        let was = followed
        followed = model.follow
        if followed == .none { endsFollowing() }
        guard isReady, followed != .none else { return }
        (move, lastFit, standing) = (nil, nil, nil)
        follow(duration: 0.6, starting: was == .none, northUp: was == .heading)
    }

    /// The map itself ends following, or stops turning.
    private func endFollow(_ now: MapFollow) {
        guard model.follow != now else { return }
        followed = now
        if now == .none { model.arrivalIsFelt = false; endsFollowing() }
        model.followEnded(now)
    }

    private func endsFollowing() {
        further = 0
        world?.goAlong(with: .none)
    }

    /// The camera goes with the traveller's dot, at its pace.
    private func follow(duration: TimeInterval, starting: Bool, northUp: Bool = false) {
        guard followed != .none, isReady, let at = model.here?.at else { return }
        let heading = followed == .heading ? model.facing?.degrees ?? frame.heading : northUp ? 0 : frame.heading
        // (it begins as the web's locate button: over there, near, flat and north up)
        let to = Camera(center: at, zoom: starting ? max(frame.zoom, 16) : chosenZoom, heading: starting && followed == .location ? 0 : heading, pitch: starting ? 0 : frame.pitch)
        perform({ to }, duration: starting ? nil : duration, curve: starting ? .flight() : northUp ? .smooth : .linear)
        guard model.arrivalIsFelt else { return }
        model.arrivalIsFelt = false
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, (self?.move?.end ?? 0) - CACurrentMediaTime())))
            if let self, followed != .none { Haptics.play(.snap) }
        }
    }

    private var followedPlace: CLLocationCoordinate2D?, arrives: CFTimeInterval = 0

    /// Another fix, or the phone was turned.
    func travellerChanged() {
        // (out of sight it stays where it is: it would never come to rest there, and goes to them as it is seen again)
        guard followed != .none, !model.isAway, let at = model.here?.at else { return }
        // (the way into the middle is not cut short)
        if let move, move.curve != .linear, move.end > CACurrentMediaTime() { return }
        let now = CACurrentMediaTime()
        if followedPlace?.latitude != at.latitude || followedPlace?.longitude != at.longitude {
            arrives = now + max(WhereYouAre.seconds(from: followedPlace, to: at), 0.2)
            followedPlace = at
        }
        follow(duration: max(arrives - now, 0.2), starting: false)
    }

    // MARK: What it looks like

    /// (asked from MapLibre's threads)
    private nonisolated let pictures = OSAllocatedUnfairLock(initialState: PictureWatch())

    private var ground: MapStyle
    /// The style's own layers are there: ours can go between them.
    private var style: MLNStyle?

    private func readTheme() -> MapTheme {
        let scale = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 100, compatibleWith: view.traitCollection) / 100
        return MapTheme(dark: view.traitCollection.userInterfaceStyle == .dark, satellite: model.shownStyle == .satellite, textScale: min(max(scale, 0.9), 1.5), strong: MapModel.has3D && view.traitCollection.accessibilityContrast == .high,
                        hasHouses: model.hasHouses)
    }

    private func refreshTheme(comingBack: Bool = false) {
        let now = readTheme()
        placeCredit()
        // (in the background iOS looks at the app in light and in dark for its pictures: not worth another map each time. On the way
        // to the front the app is still said to be there)
        guard now != theme, comingBack || UIApplication.shared.applicationState != .background else { return }
        theme = now
        world?.themeChanged(now)
        if MapStyle(now) != ground {
            ground = MapStyle(now)
            isDrawn = false
            model.awaitsPictures = ground == .satellite
            pictures.withLock { $0 = PictureWatch() }
            view.cover(nil)
            style = nil
            shapes.forEach { $0.forget() }
            map.styleJSON = ground.json
        } else {
            shapes.forEach { $0.style(theme) }
        }
        for s in surfaces { for a in s.markers.values { a.view?.update(theme: theme, heading: frame.heading, animated: false) } }
        for s in surfaces { s.layer?.themeChanged(theme) }
        namesSoon()
        wakeForPicture()
    }

    // MARK: The picture of the start

    /// The ground as it was here at the last start, until the map has drawn itself.
    private func showStart() {
        guard let p = model.picture.kept, p.fits(view.bounds.size, zoom: model.start.zoom, style: ground.rawValue), let by = p.shift(to: model.start.center),
              let image = model.picture.image.flatMap(UIImage.init) else { return }
        view.cover(image, of: p, movedBy: by)
    }

    private var isPictured = false
    /// A tile did not come: a picture of the map would have a hole. (told by MapLibre's threads)
    private nonisolated let misses = OSAllocatedUnfairLock(initialState: false)

    /// The first map drawn, if it is where the next start will be: a picture of it, unless the one kept is as good.
    private func keepStart() {
        guard !isPictured, isReady, !isMoving, frame.pitch == 0, frame.heading == 0, frame.zoom == model.start.zoom, shapes.isEmpty, showsFlat, view.window != nil,
              !misses.withLock({ $0 }), let at = project?.point(model.nextStart), freeRect.contains(at) else { return }
        isPictured = true
        let size = view.bounds.size, centre = view.coordinate(at: CGPoint(x: size.width / 2, y: size.height / 2))
        let new = StartPicture(latitude: centre.latitude, longitude: centre.longitude, at: at, zoom: frame.zoom, size: size, style: ground.rawValue, taken: Date())
        guard model.picture.kept?.isAsGood(as: new) != true else { return }
        let format = UIGraphicsImageRendererFormat()
        (format.scale, format.opaque) = (2, true)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in map.drawHierarchy(in: map.bounds, afterScreenUpdates: false) }
        Task { [store = model.picture] in if let data = await Self.jpeg(image) { store.keep(new, data) } }
    }
    @concurrent private nonisolated static func jpeg(_ i: UIImage) async -> Data? { i.jpegData(compressionQuality: 0.8) }

    let warmUp = MapWarmUp()
    private var warmed = false
    /// All that belongs to the picture where the map is has been drawn once. (The tests, which have no window, say so themselves.)
    var isDrawn = false

    // MARK: Out of sight

    private var fallingAsleep: Task<Void, Never>?
    /// (the tests do not wait that long)
    var dozes = Duration.seconds(2)

    /// A map nobody sees would go on drawing, up to 120 times a second while anything on it moves. Hidden, MapLibre stops its clock.
    /// (Not at once: what comes over the map slides in, and a short look at something else is no reason to begin anew.)
    func awayChanged() {
        fallingAsleep?.cancel()
        guard model.isAway else {
            sleeps = false
            hideOrShow()
            if model.isAsleep {
                model.isAsleep = false
                world?.asleep(false)
                picturesSeen()
            }
            travellerChanged()
            return
        }
        fallAsleep()
    }

    private func fallAsleep() {
        fallingAsleep?.cancel()
        fallingAsleep = Task { [weak self] in
            guard let doze = self?.dozes, (try? await Task.sleep(for: doze)) != nil, let self, !isClosed else { return }
            sleep()
        }
    }
    private func sleep() {
        fallingAsleep?.cancel()
        (sleeps, model.isAsleep) = (true, true)
        hideOrShow()
        world?.asleep(true)
    }
    /// It draws nothing. (`MapModel.isAsleep` is for the layers: that one also stays while the map is woken for one picture.)
    private var sleeps = false
    private func hideOrShow() {
        let now = sleeps || model.isBehind && model.isAway
        if map.isHidden != now { map.isHidden = now }
    }

    /// Out of sight it shows something else from now on: one picture of that, and it sleeps again.
    private func wakeForPicture() {
        guard model.isAway else { return }
        sleeps = false
        hideOrShow()
        // (in the background nothing is drawn: `cameBack`)
        if !model.isBehind { fallAsleep() }
    }

    @objc func shortOfMemory() {
        spare = []
        // (it would fetch again at once what has just been given back)
        if isReady, model.isAway { sleep() }
    }
    @objc func wentBehind() {
        model.isBehind = true
        // What is under way ends here, and goes on in `cameBack`: a followed trip keeps the app going, and iOS ends one that draws in the background.
        guard model.isAway, !sleeps else { return }
        fallingAsleep?.cancel()
        hideOrShow()
        world?.asleep(true)
    }
    @objc func cameBack() {
        model.isBehind = false
        hideOrShow()
        refreshTheme(comingBack: true)
        if isReady, model.isAway, !sleeps { fallAsleep() }
        if !model.isAsleep { picturesSeen() }
    }

    func styleChanged() { refreshTheme() }

    func optionsChanged() { steer.allow(tilting: model.onTilt != nil, turning: model.turns) }

    private func styleLoaded(_ s: MLNStyle) {
        style = s
        (began, namesAside) = ([:], false)
        if let slot = s.layer(withIdentifier: MapStyle.shapes) { s.insertLayer(veil, below: slot) }
        for p in shapes { enter(p) }
        room.again(in: s)
        tunnels.again(in: s, theme)
        if let world { enter(world, s) }
        if !showsFlat || !showsFlatNames || !plans.isEmpty { hideGround() }
    }

    /// The world in 3D, once there is one.
    var world: MapWorld? {
        didSet {
            guard world !== oldValue else { return }
            if let style { for l in worldLayers { style.removeLayer(l) } }
            worldLayers = []
            if let style, let world { enter(world, style) }
            if world == nil { (showsFlat, showsFlatNames) = (true, true); hideBehindLand(for: 0) } else { namesSoon() }
        }
    }

    private var worldLayers: [MLNStyleLayer] = []
    /// Over everything of the map's own but its names: those are seen until the world has written its own. What looks at the ground lies right on it, under the lines and shapes.
    private func enter(_ world: MapWorld, _ s: MLNStyle) {
        let top = world.layer(), over = MapStyle.overGround(s.layers, ours: Set(shapes.flatMap { $0.layers.map(\.identifier) } + [Self.veil]))
        worldLayers = [top]
        // (the ground's first: without shapes what lies over it may be the first name)
        if let over, let ground = world.ground() { s.insertLayer(ground, below: over); worldLayers.append(ground) }
        if let name = s.layers.first(where: { Self.isName($0) }) { s.insertLayer(top, below: name) } else { s.addLayer(top) }
    }

    /// Whether the flat map and the layers' shapes are drawn: the world hides them where it covers them.
    var showsFlat = true {
        didSet {
            guard showsFlat != oldValue else { return }
            hideGround()
            for s in surfaces { s.layer?.groundChanged() }
        }
    }
    /// Whether the flat map's names are drawn, over the world too: until its own stand.
    var showsFlatNames = true { didSet { if showsFlatNames != oldValue { hideGround(); if showsFlatNames { namesSoon() } } } }
    /// (the signs of the tunnels lie on the ground, and go with it)
    private static func isName(_ l: MLNStyleLayer) -> Bool { l is MLNSymbolStyleLayer && l.identifier != TunnelSigns.id }
    /// Who draws as on a plan, on a ground that steps back.
    private var plans: Set<ObjectIdentifier> = []
    /// Where each layer of the ground begins that is not drawn now.
    private var began: [String: Float] = [:]

    func setPlan(_ on: Bool, by surface: MapSurface) {
        let was = plans.isEmpty
        if on { plans.insert(ObjectIdentifier(surface)) } else { plans.remove(ObjectIdentifier(surface)) }
        if was != plans.isEmpty { hideGround() }
    }

    /// Its names are in its tiles but far beside the map.
    private var namesAside = false

    /// (by the zoom they begin at, not by whether they are visible: MapLibre would throw their tiles away and read them again.
    /// But tiles made meanwhile are without what is hidden, and never get it. The names share theirs with the lines: they are hidden only together with
    /// these, and while the lines are drawn they are put aside, which changes nothing in the tiles. What a plan leaves out is little of each tile, and the ground
    /// stays: that is made anew as with the web's map)
    private func hideGround() {
        for p in shapes { p.isHidden = !showsFlat }
        guard let style else { return }
        if namesAside == showsFlatNames {
            namesAside = !showsFlatNames
            for case let l as MLNSymbolStyleLayer in style.layers where Self.isName(l) { Self.put(l, aside: namesAside) }
        }
        let ours = Set(shapes.flatMap { $0.layers.map(\.identifier) } + [world?.identifier, Self.veil].compactMap(\.self))
        for l in style.layers where !ours.contains(l.identifier) {
            if !(showsFlat || showsFlatNames && Self.isName(l)) {
                if began[l.identifier] == nil { (began[l.identifier], l.minimumZoomLevel) = (l.minimumZoomLevel, MapStyle.never) }
            } else if let from = began.removeValue(forKey: l.identifier) { l.minimumZoomLevel = from }
        }
        for id in MapStyle(theme).hides.union([TunnelSigns.id]) {
            if let l = style.layer(withIdentifier: id), l.isVisible != plans.isEmpty { l.isVisible = plans.isEmpty }
        }
        (style.layer(withIdentifier: Self.veil) as? MLNBackgroundStyleLayer)?.backgroundOpacity = veiled
    }

    /// The veil over the ground under a plan (`route-veil` in the web's src/app/journey-map.ts).
    private static let veil = "veil"
    private var veil: MLNStyleLayer {
        let l = MLNBackgroundStyleLayer(identifier: Self.veil)
        l.backgroundColor = NSExpression(forConstantValue: UIColor(hex: theme.dark ? 0x141A24 : 0xF6F8FA))
        l.backgroundOpacityTransition = MLNTransition(duration: 0.18, delay: 0)
        l.backgroundOpacity = veiled
        return l
    }
    private var veiled: NSExpression {
        guard !plans.isEmpty, showsFlat else { return NSExpression(forConstantValue: 0) }
        return PlacedShape.expression(ZoomCurve(theme.dark ? [(8, 0.38), (12, 0.58), (14, 0.78), (15.5, 0.8), (16.6, 0)] : [(8, 0.44), (12, 0.6), (14, 0.7), (15.5, 0.68), (16.6, 0)]))
    }

    private static func put(_ l: MLNSymbolStyleLayer, aside: Bool) {
        let to = aside ? NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 1e5, dy: 0))) : nil, atOnce = MLNTransition(duration: 0, delay: 0)
        (l.textTranslationTransition, l.iconTranslationTransition) = (atOnce, atOnce)
        (l.textTranslation, l.iconTranslation) = (to, to)
    }

    func setStops(_ left: MapStops?, by surface: MapSurface) {
        stops[ObjectIdentifier(surface)] = left
        model.stopsAsked(stops.values.min() ?? .all)
    }

    // MARK: Layers

    func attach(_ layer: MapLayer) {
        let s = MapSurface(host: self, layer: layer)
        surfaces.append(s)
        if isReady {
            layer.attach(to: s)
            if let v = model.viewport { layer.cameraSettled(v) }
        }
    }

    func detach(_ layer: MapLayer) {
        guard let k = surfaces.firstIndex(where: { $0.layer === layer }) else { return }
        let s = surfaces.remove(at: k)
        layer.detach()
        s.close()
    }

    private var grounds: [MapGround] = []

    func add(_ g: MapGround) {
        grounds.append(g)
        view.board.addSubview(g.view)
        if let project = projection() { g.follow(project) }
    }

    func remove(_ g: MapGround) {
        grounds.removeAll { $0 === g }
        g.view.removeFromSuperview()
    }

    // MARK: Markers

    func setMarkers(_ list: [MapMarker], of s: MapSurface, moving: TimeInterval) { MapCost.time("markers") { change(list, of: s, moving: moving) } }

    private func change(_ list: [MapMarker], of s: MapSurface, moving: TimeInterval) {
        var gone = Set(s.markers.keys), changed = false, moved = false
        for m in list {
            gone.remove(m.id)
            guard let a = s.markers[m.id] else {
                s.markers[m.id] = PlacedMarker(m, surface: s, zoom: frame.zoom)
                changed = true
                continue
            }
            let old = a.marker
            guard old != m else { continue }
            var same = old
            same.rotation = m.rotation
            if same == m, old.rotation != nil, m.rotation != nil { // (the cone, with each turn of the phone)
                a.marker = m
                a.view?.turned(heading: frame.heading)
                continue
            }
            changed = true
            a.marker = m
            a.zoomed(frame.zoom)
            if old.coordinate.latitude != m.coordinate.latitude || old.coordinate.longitude != m.coordinate.longitude {
                glide(a, to: m.coordinate, moving)
                moved = true
            }
            var look = old
            look.coordinate = m.coordinate
            if look != m { a.view?.update(theme: theme, heading: frame.heading, animated: true) }
        }
        for id in gone { if let a = s.markers.removeValue(forKey: id) { takeOff(a) } }
        guard changed || !gone.isEmpty else { return }
        if moved { startGliding() }
        placeMarkers(of: s)
        if let now = list.first(where: \.selected)?.id, now != s.chosen {
            s.chosen = now
            if lastFit?.isStart == true { lastFit = nil } // (it is what the map shows now, not the start)
            keepInSight()
        } else if !list.contains(where: \.selected) { s.chosen = nil }
        namesSoon()
    }

    func moveMarkers(_ to: [String: CLLocationCoordinate2D], of s: MapSurface, moving: TimeInterval) {
        for (id, c) in to {
            guard let a = s.markers[id] else { continue }
            a.marker.coordinate = c
            glide(a, to: c, moving)
        }
        startGliding()
        placeMarkers(of: s)
    }

    private struct Glide { var marker: PlacedMarker, from: CLLocationCoordinate2D, start: CFTimeInterval, end: CFTimeInterval }
    private var glides: [ObjectIdentifier: Glide] = [:]
    /// Those on their way to another height of the ground (`SignGround`).
    private var settles: [ObjectIdentifier: PlacedMarker] = [:]
    private var glideLink: CADisplayLink?
    /// (for the tests)
    var isGliding: Bool { glideLink != nil }

    private func glide(_ a: PlacedMarker, to c: CLLocationCoordinate2D, _ duration: TimeInterval) {
        a.coordinate = c
        glides[ObjectIdentifier(a)] = nil
        guard duration > 0, !model.isAsleep else { a.seenAt = c; return }
        let now = CACurrentMediaTime()
        glides[ObjectIdentifier(a)] = Glide(marker: a, from: a.seenAt, start: now, end: now + duration)
    }

    private func startGliding() {
        guard !glides.isEmpty || !settles.isEmpty, glideLink == nil else { return }
        let l = CADisplayLink(target: LinkTarget(self) { $0.glided() }, selector: #selector(LinkTarget.fire(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        glideLink = l
    }

    private func glided() {
        let now = CACurrentMediaTime()
        advance(now)
        if let project = projection() {
            // (also just after the map's last frame, while it does not yet count as at rest: they would stop on their way)
            for a in settles.values { put(a, project, making: .infinity) }
            // (while the map moves they are placed with its frame)
            if !isMoving { for g in glides.values { put(g.marker, project, making: .infinity) } }
        }
        glides = glides.filter { $0.value.end > now }
        settles = settles.filter { $0.value.land?.ground.isMoving(at: now) == true }
        if glides.isEmpty, settles.isEmpty { glideLink?.invalidate(); glideLink = nil }
    }

    private func advance(_ now: CFTimeInterval) {
        for g in glides.values {
            let t = min(1, max(0, (now - g.start) / max(g.end - g.start, 1e-6))), to = g.marker.coordinate
            g.marker.seenAt = CLLocationCoordinate2D(latitude: g.from.latitude + (to.latitude - g.from.latitude) * t, longitude: g.from.longitude + (to.longitude - g.from.longitude) * t)
        }
    }

    // Views are there only for what is on the screen; those no longer needed serve others.
    private var spare: [MarkerView] = []
    private var makeLater = false

    private func placeMarkers(of only: MapSurface? = nil) {
        guard isReady, let project = projection() else { return }
        // (many new ones at once come over several frames)
        let until = CACurrentMediaTime() + (isMoving ? 0.003 : 0.008)
        for s in surfaces where only == nil || s === only { for a in s.markers.values { put(a, project, making: until) } }
        guard makeLater else { return }
        makeLater = false
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            self?.placeMarkers()
        }
    }

    private func put(_ a: PlacedMarker, _ project: MapProjection, making until: CFTimeInterval) {
        let p = a.alpha > 0 || (a.view != nil && a.fadesUntil > CACurrentMediaTime()) ? project.point(a.seenAt, height: height(a)) : nil
        guard let p, view.bounds.insetBy(dx: -120, dy: -120).contains(p) else {
            // (kept while it is near: it may well come back)
            if let v = a.view, p == nil || !view.bounds.insetBy(dx: -500, dy: -500).contains(p!) { lay(v, aside: a) } else { a.view?.isHidden = true }
            return
        }
        if let v = a.view {
            if v.isHidden { v.isHidden = false }
            v.center = p
            return
        }
        // (at least one each time)
        guard !makeLater || CACurrentMediaTime() < until else { return }
        if let world, a.marker.goesBehindLand, world.isHidden(a.seenAt, above: Self.stands) {
            a.goes(behind: true, at: 0)
            hides = true
            // (the room it was given is another's)
            if a.marker.band == .places { namesSoon() }
            return
        }
        let v = spare.popLast() ?? MarkerView()
        v.take(a)
        v.update(theme: theme, heading: frame.heading, animated: false)
        v.center = p
        view.board.addSubview(v)
        v.alpha = 0
        UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { v.alpha = a.alpha }
        if CACurrentMediaTime() >= until { makeLater = true }
    }

    private func lay(_ v: MarkerView, aside a: PlacedMarker) {
        a.view = nil
        v.removeFromSuperview()
        if spare.count < 150 { spare.append(v) }
    }

    private func takeOff(_ a: PlacedMarker) {
        glides[ObjectIdentifier(a)] = nil
        settles[ObjectIdentifier(a)] = nil
        guard let v = a.view else { return }
        UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { v.alpha = 0 } completion: { _ in self.lay(v, aside: a) }
    }

    /// How high the ground under a marker is, above the map's plane.
    private func height(_ a: PlacedMarker) -> Double {
        guard frame.pitch > 0, let world else { return 0 }
        let c = a.seenAt, version = world.landVersion
        // (looked up once for each state of the land: there are hundreds, in each frame)
        let stays = a.land?.at.latitude == c.latitude && a.land?.at.longitude == c.longitude
        if !stays { a.land = (SignGround(sea: world.land(at: c)), c, version) } else if a.land!.version != version {
            let now = CACurrentMediaTime()
            a.land!.version = version
            a.land!.ground.set(sea: world.land(at: c), softly: a.view?.isHidden == false && !model.isAsleep && !UIAccessibility.isReduceMotionEnabled, at: now)
            if a.land!.ground.isMoving(at: now) {
                settles[ObjectIdentifier(a)] = a
                startGliding()
            }
        }
        return a.land!.ground.seen(at: CACurrentMediaTime()).map(world.up) ?? 0
    }

    /// Where a place on the ground is seen; nil: nowhere.
    func point(onGround c: CLLocationCoordinate2D) -> CGPoint? {
        projection()?.point(c, height: frame.pitch > 0 ? world.flatMap { w in w.land(at: c).map(w.up) } ?? 0 : 0)
    }

    // MARK: Behind the land

    /// Metres above the ground at which a sign has to be seen to be there.
    private static let stands = 12.0
    /// Those still to be looked at in this round, and whether any is hidden.
    private var round: [PlacedMarker] = [], hides = false
    private var hiding: Task<Void, Never>?

    /// Looks at a few signs, for so many seconds; → whether all have had their turn. In a second or less it has gone round.
    @discardableResult private func hideBehindLand(for seconds: Double) -> Bool {
        guard let world, frame.pitch > 0 else {
            if hides { for s in surfaces { for a in s.markers.values where a.isBehind { goes(a, behind: false) } } }
            (hides, round) = (false, [])
            return true
        }
        let until = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < until {
            guard let a = round.popLast() else {
                round = surfaces.flatMap { $0.markers.values.filter { ($0.view != nil || $0.isBehind) && ($0.marker.goesBehindLand || $0.isBehind) } }
                return true
            }
            let behind = a.marker.goesBehindLand && world.isHidden(a.seenAt, above: Self.stands)
            if behind != a.isBehind { goes(a, behind: behind) }
        }
        return false
    }

    private func goes(_ a: PlacedMarker, behind: Bool) {
        a.goes(behind: behind, at: CACurrentMediaTime())
        if behind { hides = true }
        a.view?.zoomed(theme: theme, went: true)
        namesSoon()
    }

    /// The map stands still, or finer land has come: all are looked at once more, a little at a time.
    private func hideSoon() {
        guard hiding == nil, world != nil else { return }
        round = []
        hiding = Task { [weak self] in
            var rounds = 0
            while rounds < 2 {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, !isMoving, !isClosed else { break }
                if hideBehindLand(for: 0.001) { rounds += 1 }
            }
            self?.hiding = nil
            self?.placeMarkers()
            // (the views of those that have faded serve others)
            guard self?.hides == true else { return }
            try? await Task.sleep(for: .milliseconds(220))
            if let self, !isMoving { placeMarkers() }
        }
    }

    // MARK: Names

    private var namesQueued = false
    private let room = NameRoom(), tunnels = TunnelSigns()
    private var namesZoom = 0.0, namesAt: CFTimeInterval = 0
    /// Seconds from one layout to the next while the map moves, about as on MapLibre's own (0.3); in the world as often as the ground's
    /// names are (`NamePart`). (Once it rests they are laid out at once.)
    private static let namesOften = 0.25

    /// For the vehicles once they are the world's: where the names and signs are that go before their labels: of what is chosen, the traveller's own, and who the map is from. Points of the map's view, as of the last layout.
    var firstLabels: [CGRect] { zip(placed.items, placed.sides).flatMap { item, side in item.isFirst ? [item.icon] + (side.map { [item.places[$0]] } ?? []) : [] } + placed.reserved }
    private var placed: (items: [MapLabelLayout.Item], sides: [Int?], reserved: [CGRect]) = ([], [], [])

    /// The world shows other labels of vehicles than before, or they have moved on (`MapWorld.labels`).
    func labelsMoved() { namesSoon() }

    private func namesSoon() {
        guard !namesQueued else { return }
        namesQueued = true
        Task { @MainActor [weak self] in
            if let self, isMoving { try? await Task.sleep(for: .seconds(max(0.016, namesAt + Self.namesOften - CACurrentMediaTime()))) }
            self?.namesQueued = false
            self?.placeNames()
        }
    }

    /// Shows the names that have room, the most important first.
    private func placeNames() {
        guard isReady else { return }
        MapCost.time("signs") { makeRoom() }
        MapCost.time("names") { layOutNames() }
    }

    /// Of the places' signs that would lie on each other only the most important one is there, and none on who the map is from.
    private func makeRoom() {
        let credit = view.credit.isHidden ? [] : [view.credit.frame], project = projection()
        var signs: [MapSignRoom.Sign] = [], owners: [PlacedMarker] = [], came = false
        for s in surfaces {
            for a in s.markers.values where a.marker.band == .places {
                guard a.strength > 0.05 else { a.hasRoom = false; continue }
                let icon = a.iconRect(at: .zero), at = MapSignRoom.at(a.coordinate, zoom: frame.zoom, heading: frame.heading, pitch: frame.pitch)
                let p = project?.point(a.seenAt, height: height(a)).map { CGPoint(x: $0.x + icon.midX, y: $0.y + icon.midY) }
                signs.append(.init(id: a.marker.id, at: at + SIMD2(icon.midX, icon.midY), radius: icon.width / 2, priority: a.marker.importance, isShown: a.hasRoom, always: a.marker.selected, onScreen: p))
                owners.append(a)
            }
        }
        for (a, isShown) in zip(owners, MapSignRoom.shown(signs, taken: credit)) where a.hasRoom != isShown {
            a.hasRoom = isShown
            if !isShown { a.fades(at: CACurrentMediaTime()) }
            a.view?.zoomed(theme: theme, went: true)
            came = came || isShown
        }
        if came { placeMarkers() }
    }

    private func layOutNames() {
        guard let project = projection() else { return }
        namesZoom = frame.zoom
        namesAt = CACurrentMediaTime()
        let seen = view.bounds.insetBy(dx: -60, dy: -60), until = namesAt + 0.004
        // (each time at least one new name, however busy the phone is: else they might never come)
        var later = false, measured = 0, shown = 0
        var items: [MapLabelLayout.Item] = [], owners: [PlacedMarker] = []
        for s in surfaces {
            for a in s.markers.values where a.isThere && !a.marker.isLight {
                guard let p = project.point(a.seenAt, height: height(a)), seen.contains(p) else { continue }
                let m = a.marker
                let icon = a.iconRect(at: p)
                var places: [CGRect] = []
                if m.name != nil {
                    // (many new names at once are measured over several frames)
                    var known = m.nameSize(theme, orMeasure: false)
                    if known == nil, measured == 0 || CACurrentMediaTime() < until {
                        known = m.nameSize(theme)
                        measured += 1
                    }
                    guard let size = known else { later = true; continue }
                    places = m.nameRects(icon: icon, size: size)
                }
                let priority = (m.selected ? -1e9 : 0) - Double(m.band.rawValue) * 1e6 + m.importance
                items.append(.init(priority: priority, icon: icon, places: places, always: m.selected,
                                   isFirst: m.selected || m.band > .vehicles, isShown: a.nameSide != nil))
                owners.append(a)
            }
        }
        let credit = view.credit.isHidden ? nil : view.credit.frame, reserved = credit.map { [$0] } ?? []
        // (the letters may reach up to it: round them is room for their halo, and what lies between two names)
        let edge = MapNameStyle.halo + MapLabelLayout.apart
        let sides = MapLabelLayout.place(items, taken: world?.labels ?? [], reserved: reserved.map { $0.insetBy(dx: edge, dy: edge) })
        placed = (items, sides, reserved)
        for (a, side) in zip(owners, sides) where a.nameSide != side {
            if side != nil {
                guard shown == 0 || CACurrentMediaTime() < until + 0.004 else { later = true; continue }
                shown += 1
            }
            a.nameSide = side
            a.view?.placeName(theme: theme, animated: true)
        }
        // (hidden, it is not laid out; when it comes back it has its own names in place of the world's)
        if showsFlatNames {
            var taken = owners.compactMap { $0.nameRoom(theme) }
            // (its place on the map is another in every frame of a move: only at rest)
            if !isMoving, let c = credit {
                taken.append(.init(at: view.coordinate(at: CGPoint(x: c.midX, y: c.midY)), area: CGRect(x: -c.width / 2, y: -c.height / 2, width: c.width, height: c.height)))
            }
            room.take(taken, in: style)
        }
        // (the flat map has its own names)
        if let world, frame.pitch > 0 {
            // (all there are, seen or not: the world's names keep clear of them wherever the camera goes until the next layout)
            NameCost.time {
                var signs: [WorldSign] = []
                for s in surfaces { for a in s.markers.values where a.isThere { a.addSigns(to: &signs, theme) } }
                world.laidOut(signs, reserved: reserved)
            }
        }
        if later { namesSoon() }
    }

    // MARK: Shapes

    private static func height(_ s: MapShape) -> Double { (s.aboveLabels ? 1e9 : 0) + Double(s.band.rawValue) * 1e6 + s.order }

    func setShapes(_ list: [MapShape], of s: MapSurface) {
        var gone = Set(s.shapes.keys), changed = false
        for shape in list {
            gone.remove(shape.id)
            let old = s.shapes[shape.id]
            if old?.shape == shape { continue }
            changed = true
            if let old, old.become(shape, theme: theme, zoom: frame.zoom) { continue }
            let p = PlacedShape(shape, surface: s, zoom: frame.zoom), height = Self.height(shape)
            s.shapes[shape.id] = p
            shapes.insert(p, at: shapes.firstIndex { Self.height($0.shape) > height } ?? shapes.count)
            enter(p)
            if let old { lift(old) } // (after the new one is there: no frame without either)
        }
        for id in gone { if let p = s.shapes.removeValue(forKey: id) { lift(p) } }
        if changed || !gone.isEmpty { world?.shapesChanged() }
    }

    /// Puts a shape into the style: under the next one that is there, else under the names, or on top of all.
    private func enter(_ p: PlacedShape) {
        guard let style, p.layers.isEmpty, let k = shapes.firstIndex(where: { $0 === p }) else { return }
        let next = shapes[(k + 1)...].first { $0.shape.aboveLabels == p.shape.aboveLabels && !$0.layers.isEmpty }?.layers.first
            ?? (p.shape.aboveLabels ? nil : style.layer(withIdentifier: MapStyle.shapes))
        p.isHidden = !showsFlat
        p.enter(style, theme: theme) { l in if let next { style.insertLayer(l, below: next) } else { style.addLayer(l) } }
    }

    private func lift(_ p: PlacedShape) {
        shapes.removeAll { $0 === p }
        p.leave(style)
    }

    // MARK: The camera moves and comes to rest

    private var settling: Task<Void, Never>?
    /// What the map showed when it last came to rest.
    private(set) var viewport: MapViewport?

    /// The camera is on its way, or came to rest a moment ago.
    private(set) var isMoving = false

    private var project: MapProjection?
    /// The edges set aside when it was worked out.
    private var projectEdges = UIEdgeInsets.zero

    /// Where places are on the screen this moment.
    func projection() -> MapProjection? { project }

    private func readFrame() {
        let c = map.centerCoordinate, camera = map.camera
        guard CLLocationCoordinate2DIsValid(c) else { return }
        let zoom = map.zoomLevel, mpp = MapZoom.metresPerPoint(zoom: zoom, latitude: c.latitude)
        // (sent to 17 the camera may say 16.99999: rounded, a threshold is met where it was meant)
        let pitch = camera.pitch < 0.05 ? 0 : camera.pitch, heading = map.direction
        frame = MapCameraFrame(center: c, zoom: (zoom * 1000).rounded() / 1000, heading: heading, pitch: pitch, metresPerPoint: mpp)
        let looks = view.bounds.inset(by: map.contentInset), lens = MapProjection.Lens(focal: view.bounds.height * Self.focal, middle: CGPoint(x: looks.midX, y: looks.midY))
        project = MapProjection(round: c, reach: 60 * mpp, lens: lens) { map.convert($0, toPointTo: map) }
        projectEdges = map.contentInset
    }

    /// MapLibre's lens sees 0.6435 rad of the map's height.
    private static let focal = 0.5 / tan(0.6435011087932844 / 2)

    /// MapLibre is about to draw a frame: what lies over the map goes to where the camera is in it.
    private func drawing() {
        guard isReady else { return }
        let c = map.centerCoordinate, was = frame
        guard c.latitude != was.center.latitude || c.longitude != was.center.longitude || abs(map.zoomLevel - was.zoom) > 0.0006
                || map.direction != was.heading || project == nil || abs(map.camera.pitch - was.pitch) > 0.05
                // (the sheet alone moves it, too: the place looked at stays the same then, and comes to lie elsewhere on the screen)
                || map.contentInset != projectEdges else { return }
        moved()
        settleSoon()
    }

    private func moved() {
        guard isReady else { return }
        let before = frame
        isMoving = true
        MapCost.time("frame") { readFrame() }
        if view.still != nil, let project { view.moveStill(frame, project) }
        if world != nil { tiltLimit() }
        if !glides.isEmpty { advance(CACurrentMediaTime()) }
        if abs(frame.zoom - before.zoom) > 0.0005 { MapCost.time("zoom") { zoomed() } }
        if abs(frame.heading - before.heading) > 0.05 {
            for s in surfaces { for a in s.markers.values where a.marker.rotation != nil { a.view?.turned(heading: frame.heading) } }
        }
        MapCost.time("place") {
            placeMarkers()
            if let project { grounds.forEach { $0.follow(project) } }
        }
        if world != nil { _ = MapCost.time("hide") { hideBehindLand(for: 0.00006) } }
        MapCost.time("layers") { for s in surfaces { s.layer?.cameraMoved(frame) } }
        model.moveListeners.send(frame)
        // (as the map begins to tilt the world hears where the signs are. In the world names stand upright: as it turns they come to lie on each other, and
        // the world's own would take the room of what comes into view)
        if let world, frame.pitch > 0, before.pitch == 0 || world.isSeen { namesSoon() }
        if abs(frame.zoom - namesZoom) > 0.2, CACurrentMediaTime() - namesAt > 0.2 { placeNames() }
    }

    /// The camera stays above the land: softly down, at once up again. Not down on the way somewhere: MapLibre would end the move there. Nor while it follows something:
    /// then the tilt stays as it was chosen, and the camera goes further away (`keepOut`).
    private func tiltLimit() {
        let most = model.isFollowing ? MapZoom.pitch : min(MapZoom.pitch, world?.highestPitch ?? MapZoom.pitch), now = map.maximumPitch
        if abs(most - now) > 0.1, most > now || move == nil { map.maximumPitch = most > now ? most : max(most, min(now, frame.pitch) - 1.5) }
    }

    /// The world's ground has another height now: what stands on it goes along.
    func heightsChanged() { placeMarkers(); if !isMoving { hideSoon(); for s in surfaces { s.layer?.heightsChanged() } } }
    /// The world draws more or less of the vehicles than a frame ago (`MapWorld.drives`): said in the middle of that frame, also while the map moves.
    func drivesChanged() { for s in surfaces { s.layer?.drivesChanged() } }
    /// Finer land has come where the map's middle is.
    func middleMoved() { if !isMoving, !isHeld { settleSoon() } }

    private func zoomed() {
        for p in shapes { p.zoomed(frame.zoom) }
        var some = false
        for s in surfaces {
            for a in s.markers.values {
                let (changed, went) = a.zoomed(frame.zoom)
                if changed { a.view?.zoomed(theme: theme, went: went) }
                some = some || went
            }
        }
        if some { namesSoon() }
    }

    private var rest = MapRest(began: 0, lastMoved: 0)

    /// Every frame that moves the camera ends here, and so does all that asks for a layout: after the last of them the map comes
    /// to rest once, for certain, whether MapLibre tells of it or not (`MapRest`).
    private func settleSoon() {
        rest.lastMoved = CACurrentMediaTime()
        guard settling == nil else { return }
        rest.began = rest.lastMoved
        settling = Task { [weak self] in
            while true {
                guard let wait = self?.untilRest() else { return }
                if wait <= 0 { break }
                try? await Task.sleep(for: .seconds(max(wait, 0.005)))
            }
            guard let self, !isClosed else { return }
            settling = nil
            settle()
        }
    }

    private func untilRest() -> Double {
        let now = CACurrentMediaTime()
        // (a move on its spring is over when it is there: that may be sooner)
        return rest.wait(now: now, arrives: along == nil && move?.curve != .linear ? move?.end : nil, glides: along != nil || move?.curve == .linear)
    }

    private func settle() {
        guard isReady else { return }
        var letGo: CGRect?
        if let was = move, was.end <= CACurrentMediaTime() { (move, letGo) = (nil, was.wasFree) }
        // (the start is laid out now: from here on the ground stays under the sheet)
        if model.isSeen, lastFit?.isStart == true, let make = lastFit?.make { hold(make) }
        isMoving = false
        readFrame()
        if world != nil { tiltLimit() }
        if frame.pitch > 0, model.follow == .none, move == nil, dolly == nil, along == nil, !steer.isMoving, let r = world?.rest() {
            send(Camera(center: r.center, zoom: r.zoom, heading: frame.heading, pitch: frame.pitch))
            readFrame()
        }
        let all = box(of: view.bounds), free = box(of: freeRect)
        let region = MKCoordinateRegion(center: free.center, span: MKCoordinateSpan(latitudeDelta: free.north - free.south, longitudeDelta: free.east - free.west))
        let v = MapViewport(center: middle, region: region, bounds: all, zoom: frame.zoom, heading: frame.heading, pitch: frame.pitch, distance: distance, size: view.bounds.size)
        viewport = v
        placeMarkers()
        MapCost.time("settled") {
            model.settled(v)
            for s in surfaces { s.layer?.cameraSettled(v) }
        }
        placeNames()
        hideSoon()
        if isDrawn { keepStart() }
        // (the sheet may have come over it on the way)
        if let letGo { keepInSight(from: letGo) }
    }

    /// What a part of the screen shows.
    private func box(of r: CGRect) -> GeoBox {
        let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
        return GeoBox(corners.map(view.coordinate)) ?? GeoBox(center: frame.center, latitudeDelta: 0.01, longitudeDelta: 0.01)
    }

    // MARK: VoiceOver

    /// (as a pinch does: what is followed is followed on)
    private func zoom(by steps: Double) {
        model.gesture(.zoom)
        step(zoom: steps)
    }

    /// (while the map goes along with something the steps add up, however quickly they come)
    private func step(zoom steps: Double) {
        lastFit = nil
        let now = frame, at = middle, zoom = min(max(((along?.zoom ?? chosenZoom) + steps).rounded(), MapZoom.min), MapZoom.max)
        perform({ Camera(center: at, zoom: zoom, heading: now.heading, pitch: now.pitch) }, duration: 0.3, curve: .smooth, over: standing)
    }

    /// Two thirds of what is seen on, that way on the screen.
    private func pan(_ way: CGVector) -> Bool {
        guard isReady else { return false }
        endFollow(.none)
        model.gesture(.pan)
        lastFit = nil
        let r = freeRect, now = frame, to = view.coordinate(at: CGPoint(x: r.midX + way.dx * r.width * 2 / 3, y: r.midY + way.dy * r.height * 2 / 3))
        guard CLLocationCoordinate2DIsValid(to) else { return false }
        perform({ Camera(center: to, zoom: now.zoom, heading: now.heading, pitch: now.pitch) }, duration: 0.3, curve: .smooth)
        return true
    }

    // MARK: Touches

    private let tap = UITapGestureRecognizer(), press = UILongPressGestureRecognizer(), fingers = MapTouches()
    private var twice = MapDoubleTap(), north = HapticPoint(0, slack: 1.5, isPast: false)

    private func addGestures() {
        press.minimumPressDuration = 0.55
        press.allowableMovement = 10
        tap.require(toFail: press) // (a press that dropped a pin is not a tap on it too)
        tap.addTarget(self, action: #selector(tapped))
        press.addTarget(self, action: #selector(pressed))
        fingers.onTouch = { [weak self] in self?.touched($0, $1, at: $2) }
        for g in [tap, press, fingers] {
            g.delegate = self
            g.cancelsTouchesInView = false
            view.addGestureRecognizer(g)
        }
    }

    func touched(_ phase: MapHand.Phase, _ all: [MapHand.Finger], at t: Double) {
        guard isReady else { return }
        if phase == .start {
            takeOver()
            // What was on its way somewhere stops where it is, whatever comes of the touch. What goes along with something goes on until the finger moves the map.
            (move, lastFit) = (nil, nil)
            afterTilt = nil
            if along == nil { stopDolly() }
            world?.stop()
        }
        let isOut = steer.touch(phase, all, at: t)
        if isOut { say(.zoom) }
        if steer.isMoving { startDriver() } else if all.isEmpty { settleSoon() }
        if twice.touch(phase, all, at: t), model.pickPoint == nil {
            let flat = frame.pitch > Self.tilted / 2
            tilt(flat: flat, chosen: flat, takes: 0.25)
        }
    }

    /// What the fingers took hold of in this frame, and what they let go: both, where all of a short move came between two frames.
    private func heard(since before: (moving: Set<MapHand.Kind>, pitch: Double)) {
        let now = steer.moving, began = steer.began, heading = steer.eye.heading
        for k in began {
            switch k {
            case .drag: if steer.dragging < 2 { say(.pan) }
            case .zoom: say(.zoom)
            case .turn: say(.rotate); north = HapticPoint(0, slack: 1.5, isPast: heading > 0)
            case .tilt: tiltedFrom = before.pitch; makeWorld(); say(.pitch)
            }
        }
        // (felt as the fingers turn it past north; the other side, where the angle jumps, is not north)
        if now.contains(.turn) { if abs(heading) > 90 { _ = north.settles(heading > 0) } else if north.passes(heading) { Haptics.play(.select) } }
        if before.moving.union(began).contains(.tilt), !now.contains(.tilt) {
            let by = steer.eye.pitch - tiltedFrom, isMeant = abs(by) >= 16
            let flat = isMeant ? by < 0 : tiltedFrom <= Self.tilted / 2
            afterTilt = { [unowned self] in tilt(flat: flat, chosen: isMeant ? flat : nil, takes: 0.3) }
        }
    }

    private func say(_ g: MapGesture) {
        move = nil
        if g == .zoom { further = 0 } // (what they see is as near as they want it)
        if g == .pan { endFollow(.none) } else if g == .rotate, followed == .heading { endFollow(.location) }
        model.gesture(g)
    }

    /// The place a finger is on.
    private func place(under p: CGPoint) -> CLLocationCoordinate2D { (frame.pitch > 0 ? world?.place(under: p) : nil) ?? view.coordinate(at: p) }

    @objc private func tapped() {
        let p = tap.location(in: view), c = place(under: p)
        if let pick = model.pickPoint { pick(c); Haptics.answer(.select); return }
        if let hit = hit(at: p) {
            hit.target.surface.layer?.tapped(hit.target.id, at: c)
            Haptics.answer(.select) // (what opens says more)
        } else {
            model.tapListeners.send(c)
        }
    }

    /// VoiceOver opens something: a tap in the middle of it.
    func activated(_ id: String, of s: MapSurface, at c: CLLocationCoordinate2D) {
        if let pick = model.pickPoint { pick(c) } else { s.layer?.tapped(id, at: c) }
    }

    @objc private func pressed() {
        guard press.state == .began, model.pickPoint == nil else { return }
        let p = press.location(in: view)
        Haptics.play(.lift)
        model.pressListeners.send(place(under: p))
    }

    /// The nearest of swisstopo's signs for a stop.
    func groundStop(at p: CGPoint, within r: Double) -> (uic: Int, at: CLLocationCoordinate2D, distance: Double)? {
        guard showsFlat, let style else { return nil }
        let layers = Set(style.layers.compactMap { l in (l as? MLNVectorStyleLayer)?.sourceLayerIdentifier == "poi" ? l.identifier : nil })
        return map.visibleFeatures(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r), styleLayerIdentifiers: layers).compactMap { f in
            guard let id = f.attribute(forKey: "station_id"), let uic = Int("\(id)"), uic > 0 else { return nil }
            let q = view.point(for: f.coordinate)
            return (uic, f.coordinate, hypot(q.x - p.x, q.y - p.y))
        }.min { $0.distance < $1.distance }
    }

    private struct Target { var surface: MapSurface; var id: String }

    /// What lies under or near a point of the map.
    private func hit(at p: CGPoint) -> MapHit<Target>? {
        guard let project else { return nil }
        var hits: [MapHit<Target>] = []
        let near = CGRect(x: p.x, y: p.y, width: 0, height: 0).insetBy(dx: -150, dy: -150)
        let ground = place(under: p), points = MapZoom.tile * pow(2, frame.zoom)
        for s in surfaces {
            for a in s.markers.values {
                guard let rank = a.marker.rank, a.isThere, let at = project.point(a.seenAt, height: height(a)), near.contains(at) else { continue }
                let icon = a.iconRect(at: at)
                var d = MapTapPicker.distance(p, to: icon)
                if let side = a.nameSide, let size = a.marker.nameSize(theme), case let places = a.marker.nameRects(icon: icon, size: size), side < places.count {
                    d = min(d, MapTapPicker.distance(p, to: places[side]))
                }
                hits.append(MapHit(rank: rank, distance: d, target: Target(surface: s, id: a.marker.id),
                                   z: Double(a.marker.band.zPriority(order: a.marker.selected ? 1 : a.marker.order * 0.9)), centre: hypot(p.x - icon.midX, p.y - icon.midY)))
            }
            for shape in s.shapes.values {
                guard let rank = shape.shape.rank, !shape.isOut else { continue }
                let d = max(0, shape.outline.distance(to: ground) * points - shape.shape.width.value(at: frame.zoom) / 2)
                hits.append(MapHit(rank: rank, distance: d, target: Target(surface: s, id: shape.shape.id), z: Self.height(shape.shape), centre: d))
            }
            for h in s.layer?.hits(at: p) ?? [] { hits.append(MapHit(rank: h.rank, distance: h.distance, target: Target(surface: s, id: h.target), z: h.z, centre: h.centre)) }
        }
        return MapTapPicker.pick(hits)
    }
}

private extension UIEdgeInsets {
    var vector: SIMD4<Double> { SIMD4(top, left, bottom, right) }
    init(_ v: SIMD4<Double>) { self.init(top: v[0], left: v[1], bottom: v[2], right: v[3]) }
}

private final class LinkTarget: NSObject {
    private weak var host: MapHost?
    private let run: (MapHost) -> Void
    init(_ host: MapHost, _ run: @escaping (MapHost) -> Void) { (self.host, self.run) = (host, run) }
    /// (a link lives until it is ended: without the map nobody else would)
    @objc func fire(_ link: CADisplayLink) { if let host { run(host) } else { link.invalidate() } }
}

extension MapHost: MLNMapViewDelegate {
    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) { styleLoaded(style) }
    func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) { settleSoon() }
    func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) {
        world?.drawn(whole: fullyRendered)
        // (not all of it: the first trains come long before the last tile. Without its style yet it has drawn nothing)
        if !model.hasDrawn, mapView.style != nil { model.hasDrawn = true }
        // (under a world that hides it the flat map is whole at once, wherever it is: the world's ground has to be there as well. When that comes
        // the flat map may be at work again under it, and nobody sees that: once whole is enough)
        if view.curtain != nil {
            if fullyRendered { view.mapWasWhole = true }
            if view.mapWasWhole, world?.isBare != true { view.lift() }
        }
        guard fullyRendered else { return }
        isDrawn = true
        if model.awaitsPictures { model.awaitsPictures = false }
        WorldStages.reach("map whole")
        keepStart()
        if !warmed { warmed = true; Task { await warmUp.run(ground, round: frame.center) } }
    }
    func mapViewDidBecomeIdle(_ mapView: MLNMapView) {
        if let style, isReady, !isMoving, showsFlat { tunnels.look(in: style, frame, box: box(of: view.bounds), width: view.bounds.width) }
    }
    func mapView(_ mapView: MLNMapView, didFailToLoadImage imageName: String) -> UIImage? { MapPictures.image(imageName) }
    /// (some of it did not come: better what there is than nothing)
    func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: any Error) { view.lift() }

    /// (from whichever thread works on the tile)
    nonisolated func mapView(_ mapView: MLNMapView, tileDidTriggerAction operation: MLNTileOperation, x: Int, y: Int, z: Int, wrap: Int, overscaledZ: Int, sourceID: String) {
        #if DEBUG
        TileLog.add(operation, sourceID)
        #endif
        if operation == .error { misses.withLock { $0 = true } }
        guard sourceID == MapStyle.pictures else { return }
        let tile = PictureWatch.Tile(x: x, y: y, z: z), now = CACurrentMediaTime()
        let isToLook = pictures.withLock { w in
            switch operation {
            case .loadFromCache, .loadFromNetwork:
                w.came(tile, at: now, fromNetwork: operation == .loadFromNetwork)
                return false
            case .requestedFromNetwork: return w.asked(tile, at: now)
            case .error: return w.failed(tile, at: now)
            default: return false
            }
        }
        if isToLook { Task { @MainActor [weak self] in self?.lookForPictures() } }
    }

    /// In a while: whether one has come.
    private func lookForPictures(after s: Double = PictureWatch.patience) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(s + 0.1))
            guard let self, ground == .satellite else { return }
            let isSeen = !model.isAsleep && UIApplication.shared.applicationState != .background, screen = isSeen ? placesSeen() : []
            switch pictures.withLock({ $0.look(at: CACurrentMediaTime(), isSeen: isSeen, screen: screen) }) {
            case .nothing: break
            case .say: (model.picturesMissed, model.awaitsPictures) = (model.picturesMissed + 1, false)
            case .lookAgain(let s): lookForPictures(after: s)
            }
        }
    }

    /// Places all over the part of the map that nothing covers, 0…1 from the west and from the north.
    private func placesSeen() -> [SIMD2<Double>] {
        let free = map.bounds.inset(by: model.insets), box = free.width > 50 && free.height > 50 ? free : map.bounds
        return (0..<40).map { k in
            let c = map.convert(CGPoint(x: box.minX + box.width * (Double(k % 5) + 0.5) / 5, y: box.minY + box.height * (Double(k / 5) + 0.5) / 8), toCoordinateFrom: map)
            return SIMD2((c.longitude + 180) / 360, MapFit.mercatorY(c.latitude))
        }
    }

    private func picturesSeen() { if pictures.withLock({ $0.seen(at: CACurrentMediaTime()) }) { lookForPictures() } }

    func mapView(_ mapView: MLNMapView, viewFor annotation: any MLNAnnotation) -> MLNAnnotationView? {
        let v = MLNAnnotationView(annotation: annotation, reuseIdentifier: nil)
        v.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        v.isEnabled = false
        v.isHidden = true
        return v
    }
}

extension MapHost: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is UIControl) // (the map's source)
    }
}
