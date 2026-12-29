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
        creditTimer?.cancel()
        settling?.cancel()
        hiding?.cancel()
        creditStays?.cancel()
        ahead?.cancel()
        steps?.cancel()
        fallingAsleep?.cancel()
        scrolledOut?.cancel()
        if let scrolling { CFRunLoopObserverInvalidate(scrolling) }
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
        theme = MapTheme(
            dark: UITraitCollection.current.userInterfaceStyle == .dark,
            satellite: model.style == .satellite,
            textScale: 1
        )
        frame = MapCameraFrame(
            center: model.start.center,
            zoom: model.start.zoom,
            heading: 0,
            pitch: 0,
            metresPerPoint: 1
        )
        ground = MapStyle(theme)
        view = MapCanvasView()
        super.init()
        configure()
        view.cover(ground.ground)
        view.onWindowChange = { [weak self] in self?.updateCreditTimer() }
        view.onLayout = { [weak self] in self?.laidOut() }
        map.onFrame = { [weak self] in self?.drawing() }
        view.registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
            UITraitAccessibilityContrast.self
        ]) { [weak self] (_: MapCanvasView, _) in
            self?.refreshTheme()
        }
        for n in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(cameBack),
                name: n,
                object: nil
            )
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(leavesFront),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(wentBehind),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        view.handle.onZoom = { [weak self] in self?.zoom(by: $0) }
        view.handle.onMove = { [weak self] in self?.pan($0) ?? false }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(shortOfMemory),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
        watchScrolling()
        addGestures()
    }

    private func configure() {
        map.delegate = self
        map.automaticallyAdjustsContentInset = false
        map.contentInset = model.insets
        map.minimumZoomLevel = MapZoom.min
        map.maximumZoomLevel = MapZoom.max
        map.maximumPitch = MapZoom.pitch
        // Switzerland and round it, wide enough for a journey from abroad
        map.maximumScreenBounds = MLNCoordinateBounds(
            sw: CLLocationCoordinate2D(latitude: 40, longitude: 0),
            ne: CLLocationCoordinate2D(latitude: 53, longitude: 17)
        )
        map.preferredFramesPerSecond = .maximum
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
        guard model.isMadeInSteps else { giveStyle(); return }
        waitsToDraw = model.isAway
        hideOrShow()
    }

    // MARK: Made in steps

    /// Behind the app's first page the map is made in steps, with the main thread free between them: the view, the style, the first picture, 3D
    /// (`MapModel.isMadeInSteps`). Who opens it meanwhile has all that is left at once (`hurry`).
    private var steps: Task<Void, Never>?
    private var hasStyle = false
    /// Nothing is drawn yet: it is another step's turn, or its programs are still being made on another thread (`MapWarmUp.prepare`).
    private var waitsToDraw = false
    /// The app went to the background in the middle of it: `cameBack` goes on.
    private var isLeftOff = false
    /// (asked in a task)
    private var goesOn: Bool { !Task.isCancelled && !isClosed && !model.isBehind }

    /// Something of the map is still to be made by itself.
    var isUnderWay: Bool { steps != nil || ahead != nil }

    private func giveStyle() {
        guard !hasStyle else { return }
        (hasStyle, isDrawn) = (true, false)
        map.styleJSON = ground.json
    }

    private func makeInSteps() {
        steps?.cancel()
        steps = nil
        guard !model.isBehind else { isLeftOff = true; return }
        steps = Task { [weak self] in
            await Self.turn(isCalm: self?.model.isAway ?? true)
            guard let self, goesOn else { return }
            giveStyle()
            await Self.turn(isCalm: model.isAway)
            // (drawn before its programs are there, the map would have them made on this thread. Nobody waits for it here: 5 s at most)
            for _ in 0 ..< 100 where waitsToDraw && MapWarmUp.isPreparing {
                guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
            }
            guard goesOn else { return }
            waitsToDraw = false
            hideOrShow()
            steps = nil
            if model.isAway { makeWorldAhead(after: .milliseconds(20)) } else { makeWorld() }
        }
    }

    /// The map is asked for: the style in this turn, 3D in the next.
    private func hurry() {
        let isBegun = steps != nil || !hasStyle || waitsToDraw
        guard isBegun else { return }
        steps?.cancel()
        steps = nil
        waitsToDraw = false
        guard !model.isBehind else { isLeftOff = true; return }
        // (the one it began with goes after a moment)
        if !isDrawn, view.curtain == nil { view.cover(ground.ground) }
        giveStyle()
        steps = Task { [weak self] in
            await Task.yield()
            guard let self, goesOn else { return }
            steps = nil
            if isReady, !model.isAway { makeWorld() }
        }
    }

    /// The main thread is for others now; behind another page for a moment, and as long as that one is scrolled (2 s at most).
    private static func turn(isCalm: Bool) async {
        guard isCalm else { return await Task.yield() }
        try? await Task.sleep(for: .milliseconds(24))
        for _ in 0 ..< 50
            where RunLoop.main.currentMode == .tracking && !Task
            .isCancelled { try? await Task.sleep(for: .milliseconds(40)) }
    }

    // MARK: Size and insets

    /// The part of the map nothing covers. (The camera may be on its way there still, or, while nobody sends it anywhere, look at the middle of what
    /// was free before: MapLibre's content inset is that of the camera.)
    var freeRect: CGRect { view.bounds.inset(by: model.insets) }
    /// What the camera keeps clear of: the sheet, and for one that looks ahead so much at the top that what it follows stands lower than the middle.
    private var edges: UIEdgeInsets {
        var i = model.insets
        i.top += max(0, view.bounds.height - i.top - i.bottom) * max(0, 2 * low - 1)
        return i
    }
    /// How far down the free part that stands which the camera goes along with, 0…1.
    private var low = 0.5
    /// The camera looks at the middle of the free part.
    private var isInMiddle: Bool { map.contentInset == model.insets }
    /// What lies there.
    private var middle: CLLocationCoordinate2D { isInMiddle ? frame.center : view.coordinate(at: CGPoint(
        x: freeRect.midX,
        y: freeRect.midY
    )) }
    /// Metres from the camera to the middle; on the way somewhere, those it will end at.
    var distance: Double {
        let to = move.flatMap { $0.end > CACurrentMediaTime() ? $0.make() : nil }
        return MapZoom.distance(
            zoom: to?.zoom ?? frame.zoom,
            latitude: to?.center.latitude ?? frame.center.latitude,
            height: view.bounds.height
        )
    }

    private var laidSize = CGSize.zero

    private func laidOut() {
        guard view.bounds.height > 0, view.bounds.size != laidSize else { return }
        guard !isClosed else { return }
        let first = !isReady, keep = first ? model.start.center : viewport?.center ?? frame.center,
            zoom = first ? model.start.zoom : (viewport?.zoom ?? frame.zoom) + (model.isFollowing ? further : 0)
        laidSize = view.bounds.size
        placeCredit()
        guard first else { // the phone was turned
            if model.follow != .none { follow(duration: 0, starting: false); return }
            if let move, move.end > CACurrentMediaTime() { perform(
                move.make,
                duration: move.end - CACurrentMediaTime(),
                curve: move.curve,
                over: move.over
            ); return }
            place(Camera(center: keep, zoom: zoom, heading: frame.heading, pitch: frame.pitch))
            return
        }
        refreshTheme()
        if !model.isAway {
            if hasStyle { makeWorld() }
            looksSoon()
        }
        place(Camera(center: keep, zoom: zoom, heading: 0, pitch: lie(at: zoom)))
        // (what covers the map is still being laid out: until something else is asked for this place is the middle of what is free)
        lastFit = ({ [unowned self] in Camera(center: keep, zoom: zoom, heading: 0, pitch: lie(at: zoom)) }, .infinity)
        isLaid = true
        wasFree = freeRect
        readFrame()
        model.ready()
        for s in surfaces { s.layer?.attach(to: s) }
        settleSoon()
        // (the app starts on another page: nobody tells the map so any more)
        if model.isAway { awayChanged() }
        if !hasStyle || waitsToDraw { makeInSteps() }
    }

    /// The sheet goes up or down. What the map goes along with, or was just sent to, comes to the middle of what is free now, as softly as the
    /// sheet; else the ground stays where it is, and only what is chosen comes out from under the sheet.
    func insetsChanged() {
        guard isReady else { map.contentInset = model.insets; return }
        defer { placeCredit(); wasFree = freeRect }
        let now = CACurrentMediaTime()
        if let move, move.flies, move.end > now {
            // (a flight is not begun anew in every frame of the sheet: it comes to the middle when it has landed, `settle`)
        } else if let move, move.end > now + 0.05 {
            perform(
                move.make,
                duration: move.curve == .linear ? move.end - now : Self.withSheet,
                curve: move.curve,
                over: move.over
            )
        } else if along != nil {
            dolly?.set(insets: edges.vector, takes: Self.withSheet)
            if rests { startDriver() }
        } else if let last = lastFit, last.until > now {
            perform(last.make, duration: Self.withSheet, curve: .smooth)
        } else if model.isFollowing { // (somebody who stands: they stay in the middle)
            let was = frame, zoom = chosenZoom
            perform(
                { Camera(center: was.center, zoom: zoom, heading: was.heading, pitch: was.pitch) },
                duration: Self.withSheet,
                curve: .smooth,
                over: standing
            )
        } else {
            keepInSight()
        }
        settleSoon()
    }
    private static let withSheet = 0.5
    private var wasFree = CGRect.zero
    /// It stands still, and nothing holds it any more to where it was sent last.
    var isAtRest: Bool { !isMoving && move == nil && (lastFit?.until ?? 0) < CACurrentMediaTime() }

    /// What is chosen on the map (a stop, a place) and is under the sheet now comes to the middle of the free part, up or down only.
    /// - Parameter isNew: chosen this moment; else only what the sheet has come over: what the traveller has moved away from stays there
    private func keepInSight(isNew: Bool = false) {
        guard isReady, !isHeld, move == nil, !model.isFollowing, let project, freeRect.height > 80 else { return }
        for s in surfaces {
            for a in s.markers.values where a.marker.selected {
                guard let p = project.point(a.seenAt, height: height(a)), view.bounds.contains(p), !freeRect.insetBy(
                    dx: 0,
                    dy: 30
                ).contains(p), isNew || wasFree.contains(p) else { continue }
                let to = view.coordinate(at: CGPoint(x: freeRect.midX, y: p.y)), now = frame
                guard CLLocationCoordinate2DIsValid(to) else { return }
                perform(
                    { Camera(center: to, zoom: now.zoom, heading: now.heading, pitch: now.pitch) },
                    duration: Self.withSheet,
                    curve: .smooth
                )
                return
            }
        }
    }

    /// A finger comes down: what was on its way somewhere stops where it is, whatever comes of the touch. What goes along with something goes on until
    /// the finger moves the map.
    private func touched() {
        dismissCredit()
        (move, lastFit) = (nil, nil)
        if along == nil { stopDolly() }
        world?.stop()
    }

    /// What can really be seen of the map: the sheet may cover more than the camera keeps clear of (`MapModel.covered`).
    private var seenRect: CGRect {
        var i = model.insets
        i.bottom = max(i.bottom, model.covered + 16)
        return CGRect(
            x: i.left,
            y: i.top,
            width: max(0, view.bounds.width - i.left - i.right),
            height: max(0, view.bounds.height - i.top - i.bottom)
        )
    }

    private var creditDismissed = false

    private var creditRemaining: Duration = .seconds(5)
    private var creditStarted: ContinuousClock.Instant?
    private var creditTimer: Task<Void, Never>?
    #if DEBUG
        var debugCreditCounting: Bool { creditTimer != nil }
    #endif

    /// Count only time with the credit on screen, even if a sheet covers it partway through.
    private func updateCreditTimer() {
        guard !isClosed else { return }
        let visible = !view.credit.isHidden && view.window != nil && model.isSeen && !view.credit.bounds.isEmpty
        if !visible {
            if let start = creditStarted { creditRemaining -= start.duration(to: .now) }
            creditStarted = nil
            creditTimer?.cancel()
            creditTimer = nil
        } else if creditTimer == nil {
            creditStarted = .now
            creditTimer = Task { [weak self, creditRemaining] in
                guard (try? await Task.sleep(for: creditRemaining)) != nil, !Task.isCancelled, let self,
                      !isClosed else { return }
                UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) {
                    self.view.credit.alpha = 0
                } completion: { [weak self] _ in self?.dismissCredit() }
            }
        }
    }

    private func dismissCredit() {
        guard !isClosed, !creditDismissed else { return }
        creditDismissed = true
        view.credit.isHidden = true
        updateCreditTimer()
        // Let the next ordinary label layout reclaim the space without interrupting the first drag.
    }

    func placeCredit() {
        let r = seenRect, size = view.credit.bounds.size
        let before = view.credit.frame, wasHidden = view.credit.isHidden
        view.credit.frame.origin = CGPoint(x: r.minX + 16, y: r.maxY - size.height - 4)
        view.credit.isHidden = creditDismissed || r.height < size.height + 8
        updateCreditTimer()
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

    private struct Move {
        var make: () -> Camera; var end: CFTimeInterval; var curve: MapModel
            .Curve; var flies = false; var over: CLLocationCoordinate2D?
    }
    private var move: Move?
    /// Where the camera was last sent, for as long as the sheet may still be on its way up.
    private var lastFit: (make: () -> Camera, until: CFTimeInterval)?

    /// Every move of the camera that is not a finger's ends here.
    private func send(_ c: Camera, duration: TimeInterval = 0) {
        guard c.isValid else { return }
        let size = map.bounds.size
        let to = MLNMapCamera(
            lookingAtCenter: c.center,
            altitude: MLNAltitudeForZoomLevel(c.zoom, c.pitch, c.center.latitude, size),
            pitch: c.pitch,
            heading: c.heading
        )
        if duration > 0 { map.fly(to: to, withDuration: duration, completionHandler: nil) } else { map.setCamera(
            to,
            withDuration: 0,
            animationTimingFunction: nil
        ) }
    }

    private func place(_ c: Camera, over: CLLocationCoordinate2D? = nil) {
        if c.pitch > 0 { world?.fly(to: over ?? c.center, takes: 0, evenly: over != nil) }
        stopDolly()
        if map.contentInset != edges { map.contentInset = edges }
        further = away(c)
        needs = further
        send(Camera(center: c.center, zoom: c.zoom - further, heading: c.heading, pitch: c.pitch))
        guard isReady else { return }
        moved()
        settleSoon() // (MapLibre tells of it only while the app is in front)
    }

    /// - Parameters:
    ///   - make: the camera to end at, worked out anew when the insets change on the way
    ///   - fades: far away it is there at once, and does not fly
    ///   - over: where that stands which the camera follows, if it does not look right at it
    private func go(
        duration: TimeInterval,
        curve: MapModel.Curve,
        fades: Bool = false,
        over: CLLocationCoordinate2D? = nil,
        _ make: @escaping () -> Camera
    ) {
        lastFit = nil
        endFollow(.none)
        (along, standing) = (nil, over)
        perform(make, duration: duration, curve: curve, fades: fades, over: over)
    }
    /// Where that stands which the camera follows and does not look right at: also when only the sheet goes up, or 3D is switched on, the world is as high as the land there.
    private var standing: CLLocationCoordinate2D?

    /// Fingers move the map now.
    var isHeld: Bool {
        #if DEBUG
            if debugHeld { return true }
        #endif
        return isTouched
    }
    #if DEBUG
        /// As if fingers had the map: for the tests, where there are none.
        var debugHeld = false
        func debugLean() {
            lean()
        }
        func debugTilted() {
            tilted()
        }
        /// As if fingers had left it so at a zoom: a scene that is looked at from low down stays there, up to what the map tilts at all.
        func debugTilt(_ pitch: Double, at zoom: Double) {
            tilt = MapTilt.left(
                with: min(pitch, MapZoom.pitch),
                at: zoom
            ) ?? MapTilt()
        }
    #endif

    /// With Reduce Motion only what follows something glides, and only as far as that moves: how the map lies changes at once, or the land
    /// would grow out of it and sink again. (Fingers that tilt the map move it themselves.)
    static func isCalm(_ curve: MapModel.Curve, from pitch: Double,
                       to: Double) -> Bool
    {
        curve == .linear && abs(to - pitch) < 1
    }

    /// What would fly there is there at once with Reduce Motion: far away it fades, too.
    static func fadesToo(_ curve: MapModel.Curve, isReduced: Bool) -> Bool {
        isReduced && curve == .smooth
    }

    private func perform(
        _ make: @escaping () -> Camera,
        duration: TimeInterval,
        curve: MapModel.Curve,
        fades: Bool = false,
        over: CLLocationCoordinate2D? = nil
    ) {
        // What follows something waits while the traveller zooms: the next second it goes on from there.
        if curve == .linear, isHeld { return }
        // (the map goes on along with something: only how it is looked at changes)
        if along != nil { look(as: make()); return }
        let to = make(), metres = LiveGeo.distM(frame.center, to.center), screens = metres / max(
            frame.metresPerPoint * view.bounds.height,
            1
        )
        let fading = (fades || Self.fadesToo(curve, isReduced: UIAccessibility.isReduceMotionEnabled)) && duration >
            0 &&
            view.window != nil && MapFit.isFar(
                screens: screens,
                zooms: to.zoom - chosenZoom
            )
        if fading { view.fade() }
        // (nobody sees it, or nobody wants to: MapLibre moves only what is on a screen)
        guard !fading, duration > 0, view.window != nil, !UIAccessibility.isReduceMotionEnabled || Self.isCalm(
            curve,
            from: frame.pitch,
            to: to.pitch
        ) else { move = nil; place(to, over: over); return }
        // Far away: a flight, out and in again.
        let flying = curve == .smooth && (screens > 3 || abs(to.zoom - chosenZoom) > 4), time = flying ? max(
            duration,
            1.2
        ) : duration
        // (an even move ends to the moment, one on its spring when nothing is seen of it any more)
        move = Move(
            make: make,
            end: CACurrentMediaTime() + (flying || curve == .linear ? time : 2 * time),
            curve: curve,
            flies: flying,
            over: over
        )
        if to.pitch > 0 { world?.fly(to: over ?? to.center, takes: time, evenly: curve == .linear || over != nil) }
        let out = away(to)
        needs = out
        if flying {
            stopDolly()
            if map.contentInset != edges { // (what is seen now stays, looked at from the new middle)
                let free = view.bounds.inset(by: edges), from = Camera(
                    center: view.coordinate(at: CGPoint(x: free.midX, y: free.midY)),
                    zoom: map.zoomLevel,
                    heading: map.direction,
                    pitch: map.camera.pitch
                )
                map.contentInset = edges
                send(from)
            }
            further = out
            send(Camera(center: to.center, zoom: to.zoom - out, heading: to.heading, pitch: to.pitch), duration: time)
        } else {
            var d = dolly ?? MapDolly(seen, insets: map.contentInset.vector, lift: further, at: CACurrentMediaTime())
            d.isCalm = false
            d.go(to: to, takes: time, evenly: curve == .linear)
            d.set(lift: out, takes: curve == .linear ? Self.goesBack : time)
            d.set(insets: model.insets.vector, takes: curve == .linear ? Self.withSheet : time)
            drive(d)
        }
        settleSoon()
    }

    // MARK: The dolly

    /// What moves the camera frame by frame, for all but the flights; nil: it stands, or a finger has it.
    private var dolly: MapDolly?
    private var driver: CADisplayLink?
    private var sent: (shot: MapShot, insets: SIMD4<Double>)?

    private var seen: Camera { Camera(
        center: map.centerCoordinate,
        zoom: map.zoomLevel,
        heading: map.direction,
        pitch: map.camera.pitch
    ) }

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
        if driver?.preferredFrameRateRange.maximum != most { driver?.preferredFrameRateRange = CAFrameRateRange(
            minimum: most / 2,
            maximum: most,
            preferred: most
        ) }
    }

    /// Seconds between two frames of the camera while it moves by itself; 0: it does not.
    var beat: Double { driver.map { $0.isPaused ? 0 : 1 / Double($0.preferredFrameRateRange.maximum) } ?? 0 }

    private func stopDolly() {
        (dolly, sent) = (nil, nil)
        guard along == nil || isClosed else { return }
        driver?.invalidate()
        driver = nil
    }

    /// Who steers the camera has looked again (four times a second): one that rested goes on, should there be something to show. (Without a window no frame asks where the camera is.)
    func looksAgain() {
        if view.window == nil { sitAlong() } else if rests { driven() }
    }
    /// It goes along with somebody who stands: no frame is asked for.
    private var rests: Bool { driver?.isPaused == true && along?.steer != nil && model.isSeen }

    private func driven() {
        let now = CACurrentMediaTime()
        if driver?.isPaused == true { driver?.isPaused = false }
        // The fingers have the map, or a flight has it: it goes on from where they leave it.
        if isHeld || (move?.flies == true && move!.end > now) {
            if isHeld, along != nil, !along!.isTheirs { (along!.isTheirs, along!.before) = (
                true,
                sent?.shot.zoom ?? frame.zoom
            ) }
            (dolly, sent) = (nil, nil)
            // (under a finger the land stands still)
            if along != nil { world?.goAlong(with: .none) }
            if along == nil { stopDolly() } else { pace() }
            return
        }
        var isStill = false
        if let a = along {
            if dolly == nil {
                if a.isTheirs {
                    // (only tilted while it was out of the way of a mountain: it is to be as near as before once that is past)
                    if needs < 0.05 || abs(map.zoomLevel - (a.before ?? .infinity)) > 0.05 { (
                        along!.zoom,
                        further,
                        needs
                    ) = (map.zoomLevel, 0, 0) }
                    along!.pitch = map.camera.pitch
                    a.chosen?(along!.zoom, along!.pitch, true)
                }
                along!.isTheirs = false
                yields = MapYield()
                var d = MapDolly(seen, insets: map.contentInset.vector, lift: further, at: now)
                d.isCalm = UIAccessibility.isReduceMotionEnabled || a.waits
                d.goAlong(zoom: along!.zoom, heading: a.heading, pitch: along!.pitch, takes: Self.over)
                d.set(insets: edges.vector, takes: Self.over)
                dolly = d
            }
            // (seen again it is there at once, though it may take a moment until somebody knows where that is)
            let steer = a.steer?(), at = a.steer == nil ? a.place() : steer?.shot.center
            if let s = steer {
                (along!.zoom, along!.heading, along!.pitch, along!.isVehicle) = (
                    s.shot.zoom,
                    s.shot.heading,
                    s.shot.pitch,
                    s.isVehicle
                )
                dolly!.lie(zoom: s.shot.zoom, heading: s.shot.heading, pitch: s.shot.pitch)
                if !s.isVehicle { stands = stand(s, now) }
                isStill = s.isStill
            }
            dolly!.isCalm = UIAccessibility.isReduceMotionEnabled || a.waits
            dolly!.move(to: now, place: at)
            world?.goAlong(with: stands)
            // (seen again: not before somebody has said how high it stands now, `stood`; on the land the world knows that with the next frame)
            let isKnown = stands == .land || !along!.isVehicle
            if !a.isBack || isKnown { keepOut(now, at: at ?? dolly!.shot.center, atOnce: a.isBack) }
            if at != nil {
                if isKnown, !a.waits { along!.isBack = false }
                along!.waits = false
            }
        } else {
            dolly?.move(to: now)
            if dolly?.isThere == true { dolly!.arrive() }
        }
        guard let d = dolly else { return }
        lay(d)
        pace()
        if isStill, d.isThere, level.isStill, let a = along, !a.waits, !a.isBack { driver?.isPaused = true }
        if along == nil, d.isThere {
            if move?.curve == .smooth { move = nil }
            stopDolly()
            // (let go of something that stood, nothing has moved: the map comes to rest all the same)
            settleSoon()
        }
    }

    /// How much further away the camera is than was chosen, in steps of zoom: out of the way of a mountain while it follows something.
    private var further = 0.0, liftedAt = 0.0
    /// …and how much it is on its way to: how the map lies goes by this, or a touch in the first second would lay it down.
    private var needs = 0.0
    private var yields = MapYield()
    /// Seconds it takes to go out of the way, or to come back.
    private static let goesBack = 1.5
    /// As near as was chosen, whatever stands in the way now: what is compared with a zoom somebody chose, or decides how the map lies, asks for this. `frame.zoom` is what is seen, for all that is drawn.
    var chosenZoom: Double { model.isFollowing ? frame.zoom + further : frame.zoom }
    private func away(_ c: Camera) -> Double {
        model.isFollowing && c.pitch > 0 ? world?
            .away(from: c, pace: .zero) ?? 0 : 0
    }

    /// Out of a mountain that comes nearer, ten times a second.
    private func keepOut(_ now: Double, at: CLLocationCoordinate2D, atOnce: Bool) {
        guard let world, let a = along, atOnce || now - liftedAt > 0.1 else { return }
        liftedAt = now
        needs = yields.needs(
            a.pitch > 0 ? world
                .away(from: Camera(center: at, zoom: a.zoom, heading: a.heading, pitch: a.pitch), pace: dolly!.pace) :
                0,
            at: now,
            atOnce: atOnce
        )
        dolly!.set(lift: needs, takes: atOnce ? 0 : Self.goesBack)
    }

    private func lay(_ d: MapDolly) {
        let shot = d.shot, insets = d.insets
        further = model.isFollowing ? d.lift : 0
        if let s = sent, simd_reduce_max(simd_abs(s.insets - insets)) < 0.02, abs(s.shot.zoom - shot.zoom) < 0.0001,
           abs(s.shot.heading - shot.heading) < 0.005, abs(s.shot.pitch - shot.pitch) < 0.005,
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
        /// Fingers zoomed or tilted the map: so it stays. And how near the map was when they came.
        var isTheirs = false, before: Double?
        /// All of how the map lies, frame by frame, in place of `place`; and who is told what fingers or a button made of it.
        var steer: (() -> MapSteer?)?, chosen: ((Double, Double, Bool) -> Void)?
        var isVehicle = true
    }
    private var along: Along? { didSet { if along == nil, oldValue != nil { low = 0.5; world?.goAlong(with: .none) } } }
    /// The ground under somebody whom no vehicle on the map carries.
    private var level = GroundGlide()
    /// How high they stand: on a ride on rails and bridges, in a station on their level, else on the land.
    private func stand(_ s: MapSteer, _ now: Double) -> WorldLead {
        guard s.shot.pitch > 0, let world else { return .land }
        let at = s.shot.center, way = s.shot.heading * .pi / 180
        if along?.waits == true { level.leap() }
        // (in a tunnel the land is the mountain over it, and where a line crosses one the tunnel is far below: they are on what goes on from where they were. At first a line that lies on a tunnel's is in it)
        func rails(_ m: Kante_V1_Mode, _ isUnder: Bool) -> Double? {
            world.stand(
                at: at,
                toward: SIMD2(sin(way), cos(way)),
                m,
                under: isUnder
            )?.sea
        }
        guard let sea = s.mode.flatMap({ level.nearer(rails($0, true), rails($0, false)) }) ?? model.levels
            .height(at: at) ?? world.land(at: at) else { return .land }
        return .at(level.height(sea, at: now))
    }
    /// How high that stands which the camera goes along with.
    private var stands = WorldLead.land
    /// …as the layer that draws it says, in each frame: the world's plane goes with it, in the same one.
    /// - Parameter isExact: by the heights of its way; else by what stands at that one place, which leaps at each end of a bridge
    func stood(_ l: WorldLead, isExact: Bool = true) {
        guard leads else { return }
        var l = l
        if !isExact, case .at(let sea) = l {
            if along!.isBack { level.leap() }
            l = .at(level.height(sea, at: CACurrentMediaTime()))
        }
        stands = l
        world?.goAlong(with: l)
        // (out of the way of a mountain with the next frame, and not over a second and a half)
        if along!.isBack, !along!.waits, l != .unknown { along!.isBack = false; keepOut(
            CACurrentMediaTime(),
            at: dolly!.shot.center,
            atOnce: true
        ) }
    }
    /// The camera is with it now, frame by frame (no finger has the map, no flight).
    var leads: Bool { along?.isVehicle == true && dolly != nil }
    /// …on a trip: then that is the vehicle the traveller is in.
    var isSteered: Bool { along?.steer != nil }
    /// Seconds the camera takes over to what it goes along with.
    private static let over = 0.9

    /// The camera goes with what is at `place`, asked in every frame: it stays in the middle of the free part.
    func goAlong(zoom: Double?, _ place: @escaping () -> CLLocationCoordinate2D?) {
        endFollow(.none)
        (move, lastFit, stands, standing) = (nil, nil, .land, nil)
        let near = min(max(zoom ?? chosenZoom, MapZoom.min), MapZoom.max), pitch = MapTilt.along(
            in3D: model.in3D,
            has3D: MapModel.has3D,
            well: lie(at: near),
            now: frame.pitch
        )
        along = nil
        // (from far away it flies there first)
        if model.isSeen, let at = place(), view.window != nil {
            let far = LiveGeo
                .distM(frame.center, at) / max(frame.metresPerPoint * view.bounds.height, 1) > 3 ||
                abs(near - chosenZoom) > 4
            if far { perform(
                { [unowned self] in Camera(center: place() ?? at, zoom: near, heading: frame.heading, pitch: pitch) },
                duration: 1.2,
                curve: .smooth,
                fades: true
            ) }
        }
        along = Along(place: place, zoom: near, heading: frame.heading, pitch: pitch)
        map.anchorRotateOrZoomGesturesToCenterCoordinate = true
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

    /// The camera goes with somebody, as `steer` has it in each frame: they stand `at` that much of the free part, from its top.
    func goAlong(at: Double, chosen: @escaping (Double, Double, Bool) -> Void, _ steer: @escaping () -> MapSteer?) {
        guard let s = steer() else { return }
        endFollow(.none)
        (move, lastFit, stands, standing) = (nil, nil, .land, nil)
        // (on its way already, as after Recenter: it goes on as it does)
        along = nil
        low = at
        level.leap()
        let far = LiveGeo
            .distM(frame.center, s.shot.center) / max(frame.metresPerPoint * view.bounds.height, 1) > 3 ||
            abs(s.shot.zoom - chosenZoom) > 4
        if model.isSeen, view.window != nil, far { perform(
            { steer()?.shot ?? s.shot },
            duration: 1.2,
            curve: .smooth,
            fades: true
        ) }
        along = Along(
            place: { nil },
            zoom: s.shot.zoom,
            heading: s.shot.heading,
            pitch: s.shot.pitch,
            steer: steer,
            chosen: chosen,
            isVehicle: s.isVehicle
        )
        map.anchorRotateOrZoomGesturesToCenterCoordinate = true
        guard view.window != nil else { sitAlong(); return }
        if var d = dolly {
            d.isCalm = UIAccessibility.isReduceMotionEnabled
            d.goAlong(zoom: s.shot.zoom, heading: s.shot.heading, pitch: s.shot.pitch, takes: Self.over)
            d.set(insets: edges.vector, takes: Self.over)
            drive(d)
        } else { startDriver() }
        sightChanged()
        settleSoon()
    }

    /// Nobody sees the map, or somebody does again: what goes along with something stands still meanwhile, and is where it belongs at once.
    func sightChanged() {
        updateCreditTimer()
        if model.isSeen, lastFit?.until == .infinity { settleSoon() }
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
        var debugLands: CFTimeInterval? { move.flatMap { $0.flies ? $0.end : nil } }
    #endif

    /// (without a window no frame asks where the camera is: who steers it says when)
    func sitAlong() {
        if view.window == nil, let s = along?.steer?() { place(s.shot) }
    }
    /// (without a window nothing glides)
    private func sit(_ at: CLLocationCoordinate2D) {
        guard let a = along else { return }
        place(Camera(center: at, zoom: a.zoom, heading: a.heading, pitch: a.pitch))
    }

    /// The map lies otherwise now, or is nearer, by the buttons on it.
    private func look(as c: Camera) {
        if let chosen = along!.chosen { chosen(c.zoom, c.pitch, false); if rests { startDriver() }; return }
        (along!.zoom, along!.heading, along!.pitch) = (c.zoom, c.heading, c.pitch)
        dolly?.goAlong(zoom: c.zoom, heading: c.heading, pitch: c.pitch, takes: Self.over)
    }

    /// It goes along with nothing any more: softly to a stand, or at once where a finger has it.
    func stay() {
        (further, needs, standing) = (0, 0, nil)
        guard along != nil else { world?.goAlong(with: .none); settleSoon(); return }
        along = nil
        map.anchorRotateOrZoomGesturesToCenterCoordinate = followed != .none
        guard var d = dolly, !isHeld else { stopDolly(); return }
        d.halt()
        dolly = d
    }

    /// The camera for what a caller gave, the rest as it is now.
    func move(center: CLLocationCoordinate2D?, zoom: Double?, distance: Double?, heading: Double?, pitch: Double?,
              duration: TimeInterval, curve: MapModel.Curve, over: CLLocationCoordinate2D? = nil)
    {
        let c = center ?? middle, h = heading ?? frame.heading, height = view.bounds.height
        let z = zoom ?? distance.map { MapZoom.zoom(distance: $0, latitude: c.latitude, height: height) } ?? chosenZoom
        let near = min(max(z, MapZoom.min), MapZoom.max)
        let wished = pitch.flatMap { $0 > 0 ? $0 : nil }, flat = pitch == nil && !MapModel.has3D ? frame.pitch : 0
        // (3D may be switched on or off before it is asked again)
        let make = { [unowned self] in Camera(
            center: c,
            zoom: near,
            heading: h,
            pitch: wished ?? (model.in3D ? lie(at: near) : flat)
        ) }
        go(duration: duration, curve: curve, over: over, make)
        if center != nil, curve == .smooth { lastFit = (make, CACurrentMediaTime() + 1.2) }
    }

    func fit(_ box: GeoBox, maxZoom: Double, padding: CGFloat, duration: TimeInterval) {
        let make: () -> Camera = { [unowned self] in
            let free = freeRect.insetBy(dx: padding, dy: padding)
            let to = MapFit.camera(for: box, width: max(free.width, 80), height: max(free.height, 80), maxZoom: maxZoom)
            let pitch = lie(at: to.zoom)
            guard pitch > 0 else { return Camera(center: to.center, zoom: to.zoom, heading: 0, pitch: 0) }
            // (what fills less than the free part has room to grow)
            let scale = MapZoom.tile * pow(2, to.zoom) / 2, half = CGSize(
                width: (box.east - box.west) / 360 * scale,
                height: (MapFit.mercatorY(box.south) - MapFit.mercatorY(box.north)) * scale
            )
            let tight = log2(max(
                min(max(free.width, 80) / 2 / max(half.width, 1), max(free.height, 80) / 2 / max(half.height, 1)),
                1
            ))
            let zoom = to.zoom + min(
                0,
                MapTilt.room(half: half, pitch: pitch, focal: view.bounds.height * Self.focal) + tight
            )
            return Camera(center: to.center, zoom: zoom, heading: 0, pitch: lie(at: zoom))
        }
        go(duration: duration, curve: .smooth, fades: true, make)
        lastFit = (make, CACurrentMediaTime() + 1.2)
    }

    /// A place is in the free part of the map, with room for its pin: this moment (the viewport is that of the last rest), or near the middle where the
    /// camera is on its way to.
    func sees(_ c: CLLocationCoordinate2D) -> Bool {
        guard isReady else { return false }
        let free = freeRect.insetBy(dx: 20, dy: 30)
        if let to = move.flatMap({ $0.end > CACurrentMediaTime() ? $0.make() : nil }) {
            return LiveGeo.distM(to.center, c) / MapZoom.metresPerPoint(zoom: to.zoom, latitude: c.latitude) < min(
                free.width,
                free.height
            ) / 2
        }
        return project?.point(c).map(free.contains) ?? false
    }

    /// `fit` would change nothing worth a move: where the camera is, or is on its way to, the box is seen well. (Never on the tilted map.)
    func shows(_ box: GeoBox, maxZoom: Double, padding: CGFloat) -> Bool {
        guard isReady else { return false }
        let to = move.flatMap { $0.end > CACurrentMediaTime() ? $0.make() : nil } ?? Camera(
            center: middle,
            zoom: frame.zoom,
            heading: frame.heading,
            pitch: frame.pitch
        ), free = freeRect
        return to.pitch < 1 && lie(at: to.zoom) == 0 && abs(to.heading) < 1
            && MapFit.holds(
                box,
                at: to.center,
                zoom: to.zoom,
                width: free.width,
                height: free.height,
                padding: padding,
                maxZoom: maxZoom
            )
    }

    /// The first position there is: the map goes there at once. One that sleeps by then is woken for one picture of it, which is there when its page is opened.
    func open(at c: CLLocationCoordinate2D) {
        let was = frame
        move(center: c, zoom: 15, distance: nil, heading: 0, pitch: 0, duration: 0, curve: .smooth)
        lastFit?.until = .infinity
        guard LiveGeo.distM(was.center, c) > 100 || abs(was.zoom - 15) > 0.5 else { return }
        isDrawn = false
        wakeForPicture()
    }

    // MARK: The tilt

    private var tilt = MapTilt()

    /// How the map lies at a zoom.
    private func lie(at zoom: Double) -> Double {
        model.in3D ? tilt.pitch(at: zoom) : 0
    }

    /// Only once it is wanted: a map that stays flat is MapLibre's alone.
    private func makeWorld() {
        ahead?.cancel()
        ahead = nil
        if model.in3D, world == nil { world = makes(self) }
    }
    /// (the tests have one that draws nothing)
    var makes: (MapHost) -> (any MapWorld)? = { WorldMap($0, device: MTLCreateSystemDefaultDevice()) }

    /// Under way until the page in front has been drawn.
    private var ahead: Task<Void, Never>?
    private static let afterFirst = Duration.milliseconds(400)
    /// While another page is on show: nobody is to wait for it when the map is opened. Not in the way of the app's first picture.
    private func makeWorldAhead(after wait: Duration = MapHost.afterFirst) {
        guard hasStyle, !waitsToDraw, ahead == nil, world == nil, model.in3D, model.away == .page,
              !wasShort else { return }
        // (what is begun in it is not in a hurry either, until the map is asked for: `WorldRenderer.hurry`)
        ahead = Task(priority: .utility) { [weak self] in
            guard (try? await Task.sleep(for: wait)) != nil, let self, !isClosed else { return }
            ahead = nil
            // (begun in the background, by a place or a notice, or about to go there: once somebody is there, `cameBack`)
            guard isActive(), model.away == .page, model.mayMake3DAhead() else { return }
            // (before anything of it is there: were the app to go over it, the next start is to know)
            model.makes3DAhead(true)
            makeWorld()
            wakeForPicture()
            tellAhead()
        }
    }
    /// The app began on the map. (Not at once: the shell may be about to say that another page is on show.)
    private func looksSoon() {
        Task { [weak self] in
            try? await Task.sleep(for: Self.afterFirst)
            if let self, !isClosed, !model.isAway, isActive() { model.looksAtMap() }
        }
    }
    /// (the tests say so themselves)
    var isActive: () -> Bool = { UIApplication.shared.applicationState == .active }

    /// 3D is being made behind another page: were the app to go now, the next start leaves it.
    private func tellAhead() {
        model.makes3DAhead(world != nil && model.isAway && !sleeps && isInFront && !model.isBehind)
    }
    /// (from the moment the app is left it may be ended by hand, and that says nothing)
    private var isInFront = true

    /// Nobody has looked at the map since the app was started, and what it keeps for that is needed elsewhere.
    private func letGo() {
        ahead?.cancel()
        ahead = nil
        // (what is on its way to it ends, too)
        world?.asleep(true)
        world = nil
    }
    /// The system was short of memory: nothing is made ahead any more in this start.
    private var wasShort = false

    /// 3D was switched on or off.
    func tiltChanged() {
        guard isReady else { return }
        makeWorld()
        if model.in3D, tilt.chosen < 5 { tilt = MapTilt() }
        if !model.in3D { tilt.from = MapTilt.full }
        let now = frame, at = middle, zoom = chosenZoom
        perform(
            { [unowned self] in Camera(center: at, zoom: zoom, heading: now.heading, pitch: lie(at: zoom)) },
            duration: 0.45,
            curve: .smooth,
            over: standing
        )
    }

    /// Fingers zoom: the map lies down on the way out to the country, and rises again on the way in.
    private func lean() {
        guard model.in3D, !said.contains(.pitch) else { return }
        // (out of the way of a mountain it lies as its chosen zoom has it: the first touch would lay it down else)
        let zoom = map.zoomLevel, to = lie(at: zoom + needs)
        guard abs(to - map.camera.pitch) > 0.3 else { return }
        send(Camera(center: map.centerCoordinate, zoom: zoom, heading: map.direction, pitch: to))
    }

    /// The map is at rest, but not as it should lie there (it went on zooming after the fingers).
    private func lieDown() {
        if chosenZoom >= MapTilt.full { tilt.from = MapTilt.full }
        guard model.in3D, !isHeld, move == nil, dolly == nil, along?.steer == nil, let to = tilt.right(
            from: frame.pitch,
            at: chosenZoom,
            most: map.maximumPitch
        ) else { return }
        let now = frame, at = middle, zoom = chosenZoom
        perform(
            { Camera(center: at, zoom: zoom, heading: now.heading, pitch: to) },
            duration: 0.45,
            curve: .smooth,
            over: standing
        )
    }

    private func tilted() {
        guard MapModel.has3D else { return }
        if let left = MapTilt
            .left(with: frame.pitch, at: frame.zoom + needs)
        {
            tilt = left; if !model.in3D { model.in3D = true; Haptics.answer(.snap) }
        } else if model.in3D { model.in3D = false; Haptics.answer(.snap) }
    }

    /// Two taps lay the map flat, or tilt it all the way, as on the web (apps/web/src/app/follow-cam.ts). Nearer goes with two fingers, or with one after a tap.
    func tiltByTaps() {
        guard isReady else { return }
        said = []
        say(.pitch)
        said = []
        lastFit = nil
        guard MapModel.has3D || world != nil else { model.toggle3D(); return }
        Haptics.answer(.snap)
        guard let new = tilt.tapped(from: frame.pitch, at: chosenZoom, most: map.maximumPitch)
        else { model.in3D = false; return }
        tilt = new
        if model.in3D { tiltChanged() } else { model.in3D = true }
    }

    // MARK: Following

    private var followed = MapFollow.none

    func followChanged() {
        guard model.follow != followed else { return }
        let was = followed
        followed = model.follow
        map.anchorRotateOrZoomGesturesToCenterCoordinate = followed != .none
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
        map.anchorRotateOrZoomGesturesToCenterCoordinate = now != .none
        model.followEnded(now)
    }

    private func endsFollowing() {
        (further, needs) = (0, 0)
        world?.goAlong(with: .none)
    }

    /// The camera goes with the traveller's dot, at its pace.
    private func follow(duration: TimeInterval, starting: Bool, northUp: Bool = false) {
        guard followed != .none, isReady, let at = model.carriedPlace(duration) ?? model.here?.at else { return }
        let heading = followed == .heading ? model.facing ?? frame.heading : northUp ? 0 : frame.heading
        let zoom = starting ? (frame.zoom < 13 ? 15 : frame.zoom) : chosenZoom
        let to = Camera(center: at, zoom: zoom, heading: heading, pitch: model.in3D ? lie(at: zoom) : frame.pitch)
        perform({ to }, duration: duration, curve: starting || northUp ? .smooth : .linear)
        guard model.arrivalIsFelt else { return }
        model.arrivalIsFelt = false
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            if let self, followed != .none { Haptics.play(.snap) }
        }
    }

    private var followedPlace: CLLocationCoordinate2D?, arrives: CFTimeInterval = 0

    /// Another fix, or the phone was turned.
    func travellerChanged() {
        // (behind another page it stays where it is: it would never come to rest there, and goes to them as its page is opened)
        guard followed != .none, !model.isAway, let at = model.carriedPlace(0) ?? model.here?.at else { return }
        // (the way into the middle is not cut short)
        if let move, move.curve == .smooth, move.end > CACurrentMediaTime() { return }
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
    /// How fast the network brings its tiles, and when the last one came.
    nonisolated let flatPace = OSAllocatedUnfairLock(initialState: FlatPace())

    private var ground: MapStyle
    /// The style's own layers are there: ours can go between them.
    private var style: MLNStyle?

    private func readTheme() -> MapTheme {
        let scale = UIFontMetrics(forTextStyle: .caption1)
            .scaledValue(for: 100, compatibleWith: view.traitCollection) / 100
        return MapTheme(
            dark: view.traitCollection.userInterfaceStyle == .dark,
            satellite: model.style == .satellite,
            textScale: min(max(scale, 0.9), 1.5),
            strong: MapModel.has3D && view.traitCollection.accessibilityContrast == .high
        )
    }

    private func refreshTheme(comingBack: Bool = false) {
        let now = readTheme()
        view.credit.show(now)
        placeCredit()
        // (in the background iOS looks at the app in light and in dark for its pictures: not worth another map each time. On the way
        // to the front the app is still said to be there)
        guard now != theme, comingBack || UIApplication.shared.applicationState != .background else { return }
        theme = now
        world?.themeChanged(now)
        if MapStyle(now) != ground {
            ground = MapStyle(now)
            isDrawn = false
            pictures.withLock { $0 = PictureWatch() }
            view.cover(hasStyle ? nil : ground.ground)
            style = nil
            shapes.forEach { $0.forget() }
            if hasStyle { map.styleJSON = ground.json }
        } else {
            shapes.forEach { $0.style(theme) }
            drawFlowing()
        }
        for s in surfaces { for a in s.markers.values { a.view?.update(
            theme: theme,
            heading: frame.heading,
            animated: false
        ) } }
        for s in surfaces { s.layer?.themeChanged(theme) }
        namesSoon()
        wakeForPicture()
    }

    let warmUp = MapWarmUp()
    private var warmed = false
    /// Its pictures load further tiles, as many again as the map itself: on a new installation the houses nearby come first, or some seconds.
    private func warm() {
        Task { [weak self] in
            for _ in 0 ..< 20 {
                guard let self, !isClosed else { return }
                if isWhole { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard let self, !isClosed else { return }
            await warmUp.run(ground, round: frame.center)
        }
    }
    /// All that belongs to the picture where the map is has been drawn once. (The tests, which have no window, say so themselves.)
    var isDrawn = false

    // MARK: Out of sight

    private var fallingAsleep: Task<Void, Never>?
    /// (the tests do not wait that long)
    var dozes = Duration.seconds(2)

    /// A map nobody sees would go on drawing, up to 120 times a second while anything on it moves. Hidden, MapLibre stops its clock.
    /// (Not at once: what comes over the map slides in, and a short look at another page is no reason to begin anew. And the first
    /// map is drawn to its end, so that it is there when its page is opened.)
    func awayChanged() {
        fallingAsleep?.cancel()
        map.preferredFramesPerSecond = model.isAway ? Self.behind : .maximum
        guard model.isAway else {
            // (it may not have been made, or not yet)
            if isReady, hasStyle, steps == nil { makeWorld() }
            (sleeps, isScrolled) = (false, false)
            hurry()
            hideOrShow()
            world?.behind(false)
            tellAhead()
            if model.isAsleep {
                model.isAsleep = false
                world?.asleep(false)
                picturesSeen()
            }
            travellerChanged()
            return
        }
        if isReady { makeWorldAhead() }
        hideOrShow()
        // (from another page to the camera or back)
        guard !sleeps else { return }
        world?.behind(true)
        fallAsleep()
        tellAhead()
    }
    /// Frames a second behind another page: the ones of that page come first.
    private static let behind = MLNMapViewPreferredFramesPerSecond.lowPower

    /// (what is missing is waited for 16 seconds at most: without a network it does not come)
    private func fallAsleep() {
        fallingAsleep?.cancel()
        fallingAsleep = Task { [weak self] in
            var whole = 0, n = 0
            while n < 29 {
                guard let doze = self?.dozes,
                      (try? await Task.sleep(for: n == 0 ? doze : doze / 4)) != nil else { return }
                // (nothing came meanwhile)
                guard let self, !isClosed else { return }
                if isScrolled { continue }
                n += 1
                if model.away == .under { break }
                // (twice: for a moment nothing is on its way between a tile and what is made of it)
                whole = isWhole ? whole + 1 : 0
                if whole > 1 { break }
            }
            guard let self, !Task.isCancelled, !isClosed else { return }
            // (before `sleep`, which takes the mark back)
            if model.away != .under { model.made3DAhead() }
            sleep()
        }
    }
    private func sleep() {
        fallingAsleep?.cancel()
        (sleeps, isScrolled, model.isAsleep) = (true, false, true)
        hideOrShow()
        world?.asleep(true)
        tellAhead()
    }
    /// It draws nothing. (`MapModel.isAsleep` is for the layers: that one also stays while the map is woken for one picture.)
    private var sleeps = false
    private func hideOrShow() {
        let rests = sleeps || waitsToDraw || model.isBehind && model.isAway, now = rests || isScrolled
        if map.isHidden != now { map.isHidden = now }
        let isDrawnBehind = !rests && !isClosed && model.away == .page
        if model.isDrawnBehind != isDrawnBehind { model.isDrawnBehind = isDrawnBehind }
    }

    // While another page is scrolled the map behind it draws nothing: MapLibre waits for the graphics chip on the main thread, and that page would stutter.
    private var isScrolled = false, scrolling: CFRunLoopObserver?, scrolledOut: Task<Void, Never>?
    /// (UIKit's run loop is in a mode of its own as long as anything is dragged or still glides)
    private func watchScrolling() {
        scrolling = CFRunLoopObserverCreateWithHandler(
            nil,
            CFRunLoopActivity.entry.rawValue | CFRunLoopActivity.exit.rawValue,
            true,
            0
        ) { [weak self] _, what in
            MainActor.assumeIsolated { self?.scrolls(what == .entry) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), scrolling, CFRunLoopMode(RunLoop.Mode.tracking.rawValue as CFString))
    }
    private func scrolls(_ now: Bool) {
        scrolledOut?.cancel()
        if now {
            guard model.away == .page, !sleeps else { return }
            isScrolled = true
            hideOrShow()
            return
        }
        guard isScrolled else { return }
        // (between two strokes of a finger it is not worth beginning again)
        scrolledOut = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil, let self, !isClosed else { return }
            isScrolled = false
            hideOrShow()
        }
    }

    /// The picture of where the map is has been drawn, in 3D where it is to be.
    private var isWhole: Bool { isDrawn && steps == nil && ahead == nil && (!model.in3D || world?.isWhole ?? true) }

    /// Behind another page it shows something else from now on: one picture of that, and it sleeps again. Is it awake still, it has all the time for it anew.
    private func wakeForPicture() {
        guard model.isAway else { return }
        sleeps = false
        hideOrShow()
        // (in the background nothing is drawn: `cameBack`)
        guard !model.isBehind else { return }
        world?.behind(true)
        fallAsleep()
        tellAhead()
    }

    @objc func shortOfMemory() {
        spare = []
        // (in the background, kept going by a followed trip, the app is the first that iOS ends: whatever is in front of the map)
        if model.isBehind, world != nil {
            leaves3D()
            if !model.isAway { return }
        }
        guard isReady, model.isAway else { return }
        wasShort = true
        if !model.wasLookedAt { letGo() }
        // (it would fetch again at once what has just been given back)
        sleep()
    }
    @objc func leavesFront() {
        isInFront = false; tellAhead()
    }
    @objc func wentBehind() {
        model.isBehind = true
        if let steps {
            steps.cancel()
            (self.steps, isLeftOff) = (nil, true)
        }
        ahead?.cancel()
        ahead = nil
        // (an app that keeps less is ended later)
        if isReady, model.isAway, !model.wasLookedAt { letGo() }
        // What is under way ends here, and goes on in `cameBack`: a followed trip keeps the app going, and iOS ends one that draws in the background.
        if model.isAway, !sleeps {
            fallingAsleep?.cancel()
            hideOrShow()
            world?.asleep(true)
        }
        if model.goesOnUnseen(), world != nil {
            let wait = keeps3D
            leaving?.cancel()
            leaving = Task { [weak self] in
                while true {
                    let began = CACurrentMediaTime()
                    guard (try? await Task.sleep(for: .seconds(wait))) != nil, let self, !isClosed, model.isBehind,
                          world != nil else { return }
                    // (iOS had stopped the app meanwhile, and lets it go on: maybe because somebody opens it, and they are to see the map as it was. If nobody does, once more)
                    if CACurrentMediaTime() - began < wait + lates { return leaves3D() }
                }
            }
        }
        tellAhead()
    }
    /// A followed trip keeps the app going in the background, for an hour maybe, and iOS ends the biggest of such apps first. What was last in the picture stays there for a short look at something
    /// else; after so many seconds all of 3D goes, and is made anew on the way back: until it is there the map is the flat one, tilted as before.
    var keeps3D = 20.0
    /// Seconds later than that: the app had been stopped.
    var lates = 5.0
    private var leaving: Task<Void, Never>?
    private func leaves3D() {
        leaving?.cancel()
        leaving = nil
        world?.asleep(true)
        world = nil
    }
    @objc func cameBack() {
        leaving?.cancel()
        leaving = nil
        let was = model.isBehind
        (model.isBehind, isInFront) = (false, true)
        hideOrShow()
        refreshTheme(comingBack: true)
        if isReady, isLeftOff {
            isLeftOff = false
            makeInSteps()
        }
        if isReady, model.isAway {
            makeWorldAhead()
            if was, !sleeps { world?.behind(true); fallAsleep() }
        } else if isReady {
            if hasStyle, steps == nil { makeWorld() }
            if isActive() { model.looksAtMap() }
        }
        tellAhead()
        if !model.isAsleep { picturesSeen() }
    }

    func styleChanged() {
        refreshTheme()
    }

    func optionsChanged() {
        map.isRotateEnabled = model.turns
    }

    private func styleLoaded(_ s: MLNStyle) {
        style = s
        (hidden, namesAside) = ([], false)
        for p in shapes { enter(p) }
        drawFlowing()
        room.again(in: s)
        if let world { enter(world, s) }
        if !showsFlat || !showsFlatNames { hideFlat() }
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
        let top = world.layer(), over = MapStyle.overGround(
            s.layers,
            ours: Set(shapes.flatMap { $0.layers.map(\.identifier) } + [FlatLines.identifier])
        )
        worldLayers = [top]
        // (MapLibre ends the app over a second layer of the same name: one that was left behind goes)
        for id in [world.identifier, world.identifier + "-sight"] {
            if let old = s.layer(withIdentifier: id) { s.removeLayer(old) }
        }
        // (the ground's first: without shapes what lies over it may be the first name)
        if let over, let ground = world.ground() { s.insertLayer(ground, below: over); worldLayers.append(ground) }
        if let name = s.layers.first(where: { $0 is MLNSymbolStyleLayer }) { s.insertLayer(top, below: name) }
        else { s.addLayer(top) }
    }

    /// Whether the flat map and the layers' shapes are drawn: the world hides them where it covers them.
    var showsFlat = true { didSet { if showsFlat != oldValue { hideFlat() } } }
    /// Whether the flat map's names are drawn, over the world too: until its own stand.
    var showsFlatNames = true {
        didSet { if showsFlatNames != oldValue { hideFlat(); if showsFlatNames { namesSoon() } } }
    }
    private var hidden: [(layer: MLNStyleLayer, from: Float)] = []

    /// Its names are in its tiles but far beside the map.
    private var namesAside = false

    /// (by the zoom they begin at, not by whether they are visible: MapLibre would throw their tiles away and read them again.
    /// But tiles made meanwhile are without what is hidden, and never get it. The names share theirs with the lines: they are hidden only together with
    /// these, and while the lines are drawn they are put aside, which changes nothing in the tiles)
    private func hideFlat() {
        for p in shapes { p.isHidden = !showsFlat }
        flowing?.isHidden = !showsFlat
        guard let style else { return }
        func isShown(_ l: MLNStyleLayer) -> Bool {
            showsFlat || showsFlatNames && l is MLNSymbolStyleLayer
        }
        if namesAside == showsFlatNames {
            namesAside = !showsFlatNames
            for case let l as MLNSymbolStyleLayer in style.layers { Self.put(l, aside: namesAside) }
        }
        for h in hidden where isShown(h.layer) { h.layer.minimumZoomLevel = h.from }
        hidden.removeAll { isShown($0.layer) }
        let others = Set(shapes.flatMap { $0.layers.map(\.identifier) } + [world?.identifier, FlatLines.identifier]
            .compactMap(\.self) + hidden.map(\.layer.identifier))
        for l in style.layers where !isShown(l) && !others.contains(l.identifier) {
            hidden.append((l, l.minimumZoomLevel))
            l.minimumZoomLevel = MapStyle.never
        }
    }

    private static func put(_ l: MLNSymbolStyleLayer, aside: Bool) {
        let to = aside ? NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 1e5, dy: 0))) : nil,
            atOnce = MLNTransition(
                duration: 0,
                delay: 0
            )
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

    func setMarkers(_ list: [MapMarker], of s: MapSurface, moving: TimeInterval) {
        MapCost.time("markers") { change(
            list,
            of: s,
            moving: moving
        ) }
    }

    private func change(_ list: [MapMarker], of s: MapSurface, moving: TimeInterval) {
        var gone = Set(s.markers.keys), changed = false, moved = false
        for var m in list {
            gone.remove(m.id)
            if let held,
               held.marker === s
                   .markers[m.id]
            {
                m.coordinate = held.marker.coordinate
            } // (it stays at the finger, whatever the layer has to say)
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
            if lastFit?.until == .infinity { lastFit = nil } // (it is what the map shows now, not the start)
            keepInSight(isNew: true)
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

    /// Where the vehicle the traveller is in has their dot, and how high (metres above the sea; nil: as high as the ground).
    private(set) var carried: (at: CLLocationCoordinate2D, sea: Double?)?
    /// With each frame of that vehicle; nil: the dot is where the fixes have it.
    func carry(_ to: (at: CLLocationCoordinate2D, sea: Double?)?) {
        carried = to
        guard let to, let s = surfaces.first(where: { $0.markers["you"] != nil }) else { return }
        let project = projection()
        for a in ["foot", "you", "cone"].compactMap({ s.markers[$0] }) {
            (a.marker.coordinate, a.marker.height, a.coordinate, a.seenAt) = (to.at, to.sea, to.at, to.at)
            glides[ObjectIdentifier(a)] = nil
            if let project { put(a, project, making: .infinity) }
        }
    }

    /// `rolls`: it goes on between the fixes as the camera does that follows the traveller: one of them ahead of the other would be seen as a tremble.
    private struct Glide { var marker: PlacedMarker, from: CLLocationCoordinate2D, start: CFTimeInterval,
                               end: CFTimeInterval; var rolls: FixGlide?
    }
    private var glides: [ObjectIdentifier: Glide] = [:]
    /// Those on their way to another height of the ground (`SignGround`).
    private var settles: [ObjectIdentifier: PlacedMarker] = [:]
    private var glideLink: CADisplayLink?
    /// (for the tests)
    var isGliding: Bool { glideLink != nil }

    private func glide(_ a: PlacedMarker, to c: CLLocationCoordinate2D, _ duration: TimeInterval) {
        a.coordinate = c
        let was = glides.removeValue(forKey: ObjectIdentifier(a)), now = CACurrentMediaTime()
        guard duration > 0, !model.isAsleep else { a.seenAt = c; return }
        if a.marker.band == .user, along?.steer != nil {
            var g = was?.rolls ?? FixGlide(a.seenAt, at: now - duration)
            g.note(c, at: now)
            glides[ObjectIdentifier(a)] = Glide(marker: a, from: c, start: now, end: .infinity, rolls: g)
            return
        }
        glides[ObjectIdentifier(a)] = Glide(marker: a, from: a.seenAt, start: now, end: now + duration)
    }

    private func startGliding() {
        guard !glides.isEmpty || !settles.isEmpty || lead?.isMoving(CACurrentMediaTime()) == true || stand
            .isMoving(CACurrentMediaTime()), glideLink == nil else { return }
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
            if stand.isMoving(now) { for s in surfaces { for a in s.markers.values where a.marker.band == .user { put(
                a,
                project,
                making: .infinity
            ) } } }
            // (while the map moves they are placed with its frame)
            if !isMoving { for g in glides.values { put(g.marker, project, making: .infinity) } }
        }
        glides = glides.filter { $0.value.rolls.map { !$0.isStill(at: now) } ?? ($0.value.end > now) }
        settles = settles.filter { $0.value.land?.ground.isMoving(at: now) == true }
        let isLast = glides.isEmpty && settles.isEmpty && lead?.isMoving(now) != true && !stand.isMoving(now)
        linesGo(now, isLast: isLast)
        if isLast { glideLink?.invalidate(); glideLink = nil }
    }

    private func advance(_ now: CFTimeInterval) {
        for (id, g) in glides {
            if var r = g.rolls {
                // (they stand, and the phone says the same place again: it does not stay ahead of that)
                if now - r.t > 4 { r.note(g.marker.coordinate, at: now) }
                g.marker.seenAt = r.place(at: now)
                glides[id]!.rolls = r
                continue
            }
            let t = min(1, max(0, (now - g.start) / max(g.end - g.start, 1e-6))), to = g.marker.coordinate
            g.marker.seenAt = CLLocationCoordinate2D(
                latitude: g.from.latitude + (to.latitude - g.from.latitude) * t,
                longitude: g.from.longitude + (to.longitude - g.from.longitude) * t
            )
        }
    }

    // Views are there only for what is on the screen; those no longer needed serve others.
    private var spare: [MarkerView] = []
    private var makeLater = false

    private func placeMarkers(of only: MapSurface? = nil) {
        guard isReady, let project = projection() else { return }
        // (many new ones at once come over several frames)
        let until = CACurrentMediaTime() + (isMoving ? 0.003 : 0.008)
        for s in surfaces
            where only == nil || s === only { for a in s.markers.values { put(a, project, making: until) } }
        guard makeLater else { return }
        makeLater = false
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            self?.placeMarkers()
        }
    }

    private func put(_ a: PlacedMarker, _ project: MapProjection, making until: CFTimeInterval) {
        let p = a.alpha > 0 || (a.view != nil && a.fadesUntil > CACurrentMediaTime()) ? project.point(
            a.seenAt,
            height: height(a)
        ) : nil
        guard let p, view.bounds.insetBy(dx: -120, dy: -120).contains(p) else {
            // (kept while it is near: it may well come back)
            if let v = a.view,
               p == nil || !view.bounds.insetBy(dx: -500, dy: -500).contains(p!) { lay(v, aside: a) }
            else { a.view?.isHidden = true }
            return
        }
        if let v = a.view {
            if v.isHidden { v.isHidden = false }
            v.center = p
            return
        }
        // (at least one each time)
        guard !makeLater || CACurrentMediaTime() < until else { return }
        if isOutOfSight(a) {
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
        UIView
            .animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                v.alpha = a.alpha
            }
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
        UIView
            .animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                v.alpha = 0
            } completion: { _ in self.lay(
                v,
                aside: a
            ) }
    }

    /// How high the ground under a marker is, above the map's plane.
    private func height(_ a: PlacedMarker) -> Double {
        guard frame.pitch > 0, let world else { return 0 }
        if let own = a.marker
            .height ?? (a.marker.band == .user ? stand.sea(at: a.seenAt) : nil) { return world.up(own) }
        let c = a.seenAt, version = world.landVersion
        // (looked up once for each state of the land: there are hundreds, in each frame)
        let stays = a.land?.at.latitude == c.latitude && a.land?.at.longitude == c.longitude
        if !stays { a.land = (SignGround(sea: world.land(at: c)), c, version) } else if a.land!.version != version {
            let now = CACurrentMediaTime()
            a.land!.version = version
            a.land!.ground.set(
                sea: world.land(at: c),
                softly: a.view?.isHidden == false && !model.isAsleep && !UIAccessibility.isReduceMotionEnabled,
                at: now
            )
            if a.land!.ground.isMoving(at: now) {
                settles[ObjectIdentifier(a)] = a
                startGliding()
            }
        }
        return a.land!.ground.seen(at: CACurrentMediaTime()).map(world.up) ?? 0
    }

    // MARK: Behind the land

    /// Metres above the ground at which a sign has to be seen to be there.
    private static let stands = 12.0
    /// Those still to be looked at in this round, and whether any is hidden.
    private var round: [PlacedMarker] = [], hides = false
    private var hiding: Task<Void, Never>?

    /// Looks at a few signs, for so many seconds; → whether all have had their turn. In a second or less it has gone round.
    @discardableResult private func hideBehindLand(for seconds: Double) -> Bool {
        let isInStation = model.levels.level != nil
        guard world != nil, frame.pitch > 0 || isInStation else {
            if hides { for s in surfaces { for a in s.markers.values where a.isBehind { goes(a, behind: false) } } }
            (hides, round) = (false, [])
            return true
        }
        let until = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < until {
            guard let a = round.popLast() else {
                round = surfaces
                    .flatMap {
                        $0.markers.values
                            .filter {
                                ($0.view != nil || $0.isBehind) &&
                                    ($0.marker.goesBehindLand || isInStation || $0.isBehind)
                            }
                    }
                return true
            }
            let behind = isOutOfSight(a)
            if behind != a.isBehind { goes(a, behind: behind) }
        }
        return false
    }

    /// A mountain stands before it; or a level of a station is looked at, and it stands over that.
    private func isOutOfSight(_ a: PlacedMarker) -> Bool {
        if a.marker.height == nil, a.marker.band != .user, model.levels.level != nil, model.levels.hides(
            a.seenAt,
            land: world?.land(at: a.seenAt),
            eye: world?.eye
        ) { return true }
        return frame.pitch > 0 && a.marker.goesBehindLand && world?.isHidden(a.seenAt, above: Self.stands) == true
    }

    /// Another level of a station is shown, or none any more.
    func levelChanged() {
        placeMarkers()
        hideSoon()
        for s in surfaces { s.layer?.heightsChanged() }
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
    private let room = NameRoom()
    private var namesZoom = 0.0, namesAt: CFTimeInterval = 0
    /// Seconds from one layout to the next while the map moves, about as on MapLibre's own (0.3); in the world as often as the ground's
    /// names are (`NamePart`). (Once it rests they are laid out at once.)
    private static let namesOften = 0.25

    /// For the vehicles once they are the world's: where the names and signs are that go before their labels: of what is chosen, the traveller's own, and who the map is from. Points of the map's view, as of the last layout.
    var firstLabels: [CGRect] { zip(placed.items, placed.sides).flatMap { item, side in
        item.isFirst ? [item.icon] + (side.map { [item.places[$0]] } ?? []) : []
    } + placed.reserved }
    private var placed: (items: [MapLabelLayout.Item], sides: [Int?], reserved: [CGRect]) = ([], [], [])

    /// For the vehicles' badges, which keep clear of them: where the railway stations' names are. Points of the map's view, this moment.
    var stationNames: [CGRect] {
        guard let project else { return [] }
        // (asked for in each frame of the vehicles: whoever is there now, not at the last layout)
        return surfaces.flatMap { s in s.markers.values.lazy.filter(\.marker.isStation) }.compactMap { a in
            guard a.isThere, let side = a.nameSide, side < a.marker.nameStyle.sides.count, let size = a.marker.nameSize(
                      theme,
                      orMeasure: false
                  ),
                  let p = project.point(a.seenAt, height: height(a)) else { return nil }
            return PlacedMarker.nameRect(a.marker.nameStyle.sides[side], icon: a.iconRect(at: p), size: size)
        }
    }
    /// The world shows other labels of vehicles than before, or they have moved on (`MapWorld.labels`).
    func labelsMoved() {
        namesSoon()
    }

    private func namesSoon() {
        guard !namesQueued else { return }
        namesQueued = true
        Task { @MainActor [weak self] in
            if let self, isMoving { try? await Task.sleep(for: .seconds(max(
                0.016,
                namesAt + Self.namesOften - CACurrentMediaTime()
            ))) }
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
                let icon = a.iconRect(at: .zero), at = MapSignRoom.at(
                    a.coordinate,
                    zoom: frame.zoom,
                    heading: frame.heading,
                    pitch: frame.pitch
                )
                let p = project?.point(a.seenAt, height: height(a)).map { CGPoint(
                    x: $0.x + icon.midX,
                    y: $0.y + icon.midY
                ) }
                signs.append(.init(
                    id: a.marker.id,
                    at: at + SIMD2(icon.midX, icon.midY),
                    radius: icon.width / 2,
                    priority: a.marker.importance,
                    isShown: a.hasRoom,
                    always: a.marker.selected,
                    onScreen: p
                ))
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
            for a in s.markers.values where a.isThere {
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
        let sides = MapLabelLayout.place(items, taken: world?.labels ?? [], reserved: reserved)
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
                taken.append(.init(
                    at: view.coordinate(at: CGPoint(x: c.midX, y: c.midY)),
                    area: CGRect(x: -c.width / 2, y: -c.height / 2, width: c.width, height: c.height)
                ))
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

    private static func height(_ s: MapShape) -> Double {
        (s.aboveLabels ? 1e9 : 0) + Double(s.band.rawValue) * 1e6 + s
            .order
    }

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
        if changed || !gone.isEmpty { world?.shapesChanged(); drawFlowing() }
    }

    /// The journey's lines, which the map draws by itself; in the world in 3D that does.
    /// Made with the first journey.
    private(set) var flowing: FlatLines?
    private func makeFlowing() -> FlatLines {
        if let flowing { return flowing }
        let f = FlatLines()
        f.isHidden = !showsFlat
        f.broke = { [weak self] in self?.flowingBroke() }
        f.came = { [weak self] in self?.flowingCame() }
        flowing = f
        return f
    }
    private func drawFlowing() {
        let all = shapes.filter(\.shape.flows)
        lead = all.lazy.compactMap(\.shape.passed?.lead).first
        guard let flowing else { return }
        flowing.isHidden = !showsFlat
        flowing.lines = all.compactMap { LinePart.Line(flat: $0.shape, theme) }
    }
    /// MapLibre does it instead.
    private func flowingBroke() {
        if let style, let l = style.layer(withIdentifier: FlatLines.identifier) { style.removeLayer(l) }
        for p in shapes where p.shape.flows { enter(p) }
    }
    /// It does it itself from now on: until this frame MapLibre's lines stood.
    private func flowingCame() {
        for p in shapes where p.shape.flows { p.leave(style) }
    }
    /// What draws a shape, the lowest of it.
    private func lowest(_ p: PlacedShape, in s: MLNStyle) -> MLNStyleLayer? {
        p.layers
            .first ??
            (p.shape.flows && flowing?.isBroken == false ? s.layer(withIdentifier: FlatLines.identifier) : nil)
    }

    /// Whom the journey's lines go with, and where that was when they were last drawn for it.
    private(set) var lead: JourneyLead?
    private var drawnAt: JourneyLead.Progress?
    /// Points it goes on before they are drawn again: half of what the dot covers to each side of the line's end. (The map drew itself for each step of the screen's, for as long as a ride takes.)
    static var goesOn = 5.0
    /// They have gone on, or their dot has.
    func linesMoved() {
        if lead != nil, !model.isAsleep { startGliding() }
    }
    private func linesGo(_ now: CFTimeInterval, isLast: Bool) {
        // (a map that moves draws them in each frame)
        guard let at = lead?.at(now), !isMoving else { return }
        if !isLast, let was = drawnAt, was.step == at.step,
           abs(was.km - at.km) * 1000 < Self.goesOn * frame.metresPerPoint { return }
        drawnAt = at
        if showsFlat { flowing?.layer?.setNeedsDisplay() }
        world?.linesMoved()
    }
    /// How high the traveller's dot is.
    private(set) lazy var stand = DotStand(self)
    /// Where the traveller's dot is this moment.
    var dot: CLLocationCoordinate2D? { surfaces.lazy.compactMap { $0.markers["you"]?.seenAt }.first }

    /// Puts a shape into the style: under the next one that is there, else under the names, or on top of all.
    private func enter(_ p: PlacedShape) {
        guard let style, p.layers.isEmpty, let k = shapes.firstIndex(where: { $0 === p }) else { return }
        let next = shapes[(k + 1)...].lazy.filter { $0.shape.aboveLabels == p.shape.aboveLabels }
            .compactMap { self.lowest(
                $0,
                in: style
            ) }.first
            ?? (p.shape.aboveLabels ? nil : style.layer(withIdentifier: MapStyle.shapes))
        if p.shape.flows, case let flowing = makeFlowing(), !flowing.isBroken {
            if style.layer(withIdentifier: FlatLines.identifier) == nil {
                let l = flowing.make()
                if let next { style.insertLayer(l, below: next) } else { style.addLayer(l) }
            }
            if flowing.isThere { return }
        }
        p.isHidden = !showsFlat
        p
            .enter(style, theme: theme) { l in
                if let next { style.insertLayer(l, below: next) } else { style.addLayer(l) }
            }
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
    func projection() -> MapProjection? {
        project
    }

    private func readFrame() {
        let c = map.centerCoordinate, camera = map.camera
        guard CLLocationCoordinate2DIsValid(c) else { return }
        let zoom = map.zoomLevel, mpp = MapZoom.metresPerPoint(zoom: zoom, latitude: c.latitude)
        // (sent to 17 the camera may say 16.99999: rounded, a threshold is met where it was meant)
        let pitch = camera.pitch < 0.05 ? 0 : camera.pitch, heading = map.direction
        frame = MapCameraFrame(
            center: c,
            zoom: (zoom * 1000).rounded() / 1000,
            heading: heading,
            pitch: pitch,
            metresPerPoint: mpp
        )
        let looks = view.bounds.inset(by: map.contentInset), lens = MapProjection.Lens(
            focal: view.bounds.height * Self.focal,
            middle: CGPoint(x: looks.midX, y: looks.midY)
        )
        project = MapProjection(round: c, reach: 60 * mpp, lens: lens) { map.convert($0, toPointTo: map) }
        projectEdges = map.contentInset
    }

    /// MapLibre's lens sees 0.6435 rad of the map's height.
    private static let focal = 0.5 / tan(0.6435011087932844 / 2)

    /// MapLibre is about to draw a frame: what lies over the map goes to where the camera is in it.
    private func drawing() {
        guard isReady else { return }
        let c = map.centerCoordinate, was = frame
        guard c.latitude != was.center.latitude || c.longitude != was.center
            .longitude || abs(map.zoomLevel - was.zoom) > 0.0006
            || map.direction != was.heading || project == nil || abs(map.camera.pitch - was.pitch) > 0.05
            // (the sheet alone moves it, too: the place looked at stays the same then, and comes to lie elsewhere on the screen)
            || map.contentInset != projectEdges else { return }
        moved()
        settleSoon()
    }

    private func moved() {
        if rests, isHeld { startDriver() }
        guard isReady else { return }
        let before = frame
        isMoving = true
        MapCost.time("frame") { readFrame() }
        if world != nil { tiltLimit() }
        if !glides.isEmpty { advance(CACurrentMediaTime()) }
        if abs(frame.zoom - before.zoom) > 0.0005 { MapCost.time("zoom") { zoomed() } }
        if abs(frame.heading - before.heading) > 0.05 || abs(frame.pitch - before.pitch) > 0.05 {
            for s in surfaces {
                for a in s.markers.values where a.marker.rotation != nil { a.view?.turned(heading: frame.heading) }
            }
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
        let most = model.isFollowing ? MapZoom.pitch : min(MapZoom.pitch, world?.highestPitch ?? MapZoom.pitch),
            now = map.maximumPitch
        if abs(most - now) > 0.1, most > now || move == nil { map.maximumPitch = most > now ? most : max(
            most,
            min(now, frame.pitch) - 1.5
        ) }
    }

    /// The world's ground has another height now: what stands on it goes along.
    func heightsChanged() {
        placeMarkers(); if !isMoving { hideSoon(); for s in surfaces { s.layer?.heightsChanged() } }
    }
    /// The world draws more or less of the vehicles than a frame ago (`MapWorld.drives`): said in the middle of that frame, also while the map moves.
    func drivesChanged() {
        for s in surfaces { s.layer?.drivesChanged() }
    }
    /// Finer land has come where the map's middle is.
    func middleMoved() {
        if !isMoving, !isHeld { settleSoon() }
    }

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
        return rest.wait(
            now: now,
            arrives: along == nil && move?.curve == .smooth ? move?.end : nil,
            glides: along != nil || move?.curve == .linear
        )
    }

    private func settle() {
        guard isReady else { return }
        if let was = move, was.end <= CACurrentMediaTime() {
            move = nil
            // (the sheet moved while it flew: it was let finish)
            if was.flies, along == nil, !isInMiddle { perform(was.make, duration: Self.withSheet, curve: .smooth) }
        }
        // (the start is laid out now: from here on the ground stays under the sheet)
        if model.isSeen, lastFit?.until == .infinity { lastFit!.until = CACurrentMediaTime() + 1.2 }
        isMoving = false
        readFrame()
        if world != nil { tiltLimit() }
        if frame.pitch > 0, model.follow == .none, move == nil, dolly == nil, along == nil, let r = world?.rest() {
            send(Camera(center: r.center, zoom: r.zoom, heading: frame.heading, pitch: frame.pitch))
            readFrame()
        }
        let all = box(of: view.bounds), free = box(of: freeRect)
        let region = MKCoordinateRegion(
            center: free.center,
            span: MKCoordinateSpan(latitudeDelta: free.north - free.south, longitudeDelta: free.east - free.west)
        )
        let v = MapViewport(
            center: middle,
            region: region,
            bounds: all,
            zoom: frame.zoom,
            heading: frame.heading,
            pitch: frame.pitch,
            distance: distance,
            size: view.bounds.size
        )
        viewport = v
        placeMarkers()
        MapCost.time("settled") {
            model.settled(v)
            for s in surfaces { s.layer?.cameraSettled(v) }
        }
        placeNames()
        hideSoon()
        lieDown()
    }

    /// What a part of the screen shows.
    private func box(of r: CGRect) -> GeoBox {
        let corners = [
            CGPoint(x: r.minX, y: r.minY),
            CGPoint(x: r.maxX, y: r.minY),
            CGPoint(x: r.minX, y: r.maxY),
            CGPoint(x: r.maxX, y: r.maxY)
        ]
        return GeoBox(corners.map(view.coordinate)) ?? GeoBox(
            center: frame.center,
            latitudeDelta: 0.01,
            longitudeDelta: 0.01
        )
    }

    // MARK: VoiceOver

    /// (as a pinch does: what is followed is followed on)
    private func zoom(by steps: Double) {
        dismissCredit()
        model.gesture(.zoom)
        step(zoom: steps)
    }

    /// (while the map goes along with something the steps add up, however quickly they come)
    private func step(zoom steps: Double) {
        lastFit = nil
        let now = frame, at = middle, zoom = min(
            max(((along?.zoom ?? chosenZoom) + steps).rounded(), MapZoom.min),
            MapZoom.max
        )
        perform(
            { [unowned self] in Camera(
                center: at,
                zoom: zoom,
                heading: now.heading,
                pitch: model.in3D ? lie(at: zoom) : now.pitch
            ) },
            duration: 0.3,
            curve: .smooth,
            over: standing
        )
    }

    /// Two thirds of what is seen on, that way on the screen.
    private func pan(_ way: CGVector) -> Bool {
        guard isReady else { return false }
        dismissCredit()
        endFollow(.none)
        model.gesture(.pan)
        lastFit = nil
        let r = freeRect, now = frame, to = view.coordinate(at: CGPoint(
            x: r.midX + way.dx * r.width * 2 / 3,
            y: r.midY + way.dy * r.height * 2 / 3
        ))
        guard CLLocationCoordinate2DIsValid(to) else { return false }
        perform(
            { Camera(center: to, zoom: now.zoom, heading: now.heading, pitch: now.pitch) },
            duration: 0.3,
            curve: .smooth
        )
        return true
    }

    // MARK: Touches

    private let tap = UITapGestureRecognizer(), twice = UITapGestureRecognizer(), press = UILongPressGestureRecognizer()
    private let pan = UIPanGestureRecognizer(), pinch = UIPinchGestureRecognizer(), turn = UIRotationGestureRecognizer()
    private var tapCount = 1
    private var said: Set<MapGesture> = []
    private var pitchBefore = 0.0
    private var north = HapticPoint(0, slack: 1.5, isPast: false)

    private func addGestures() {
        twice.numberOfTapsRequired = 2
        press.minimumPressDuration = 0.5
        press.allowableMovement = 12
        for case let g as UITapGestureRecognizer in map.gestureRecognizers ?? [] {
            // (MapLibre's own two taps zoom. It stays, as a tap and then a drag waits for it, but does nothing)
            if g.numberOfTouchesRequired == 2 { g.addTarget(self, action: #selector(tappedWithTwo)) }
            else if g.numberOfTapsRequired == 2 { g.removeTarget(
                nil,
                action: nil
            ) }
        }
        tap.require(toFail: press) // (a press that dropped a pin is not a tap on it too)
        for (g, action) in [(tap, #selector(tapped)), (twice, #selector(tappedTwice)), (press, #selector(pressed)), (
            pan,
            #selector(panned)
        ),
        (pinch, #selector(pinched)), (turn, #selector(turned))] as [(
            UIGestureRecognizer,
            Selector
        )] {
            g.addTarget(self, action: action)
            g.delegate = self
            g.cancelsTouchesInView = false
            view.addGestureRecognizer(g)
        }
    }

    var isTouched: Bool { [pan, pinch, turn].contains { $0.state == .began || $0.state == .changed } }

    private func say(_ g: MapGesture) {
        guard said.insert(g).inserted else { return } // (once a gesture)
        move = nil
        if along == nil { stopDolly(); if g == .zoom { (further, needs) = (0, 0) } }
        if g == .pan { endFollow(.none) } else if g == .rotate, followed == .heading { endFollow(.location) }
        model.gesture(g)
    }

    @objc private func panned() {
        switch pan.state {
        case .began:
            said = []
            pitchBefore = frame.pitch
            if tapCount >= 2 { say(.zoom) } else if pan.numberOfTouches == 1 { say(.pan) }
        case .changed:
            if tapCount >= 2 { return }
            let t = pan.translation(in: view)
            if abs(frame.pitch - pitchBefore) > 2 { say(.pitch) } else if hypot(t.x, t.y) > 24, !said.contains(.pitch),
                                                                          !said.contains(.zoom),
                                                                          !said.contains(.rotate) { say(.pan) }
        case .ended, .cancelled:
            if said.contains(.pitch) { readFrame(); tilted() }
        default: break
        }
    }

    @objc private func pinched() {
        if pinch.state == .began { said.remove(.zoom) }
        if pinch.state == .changed, abs(log2(max(pinch.scale, 0.01))) > 0.08 { say(.zoom) }
        if pinch.state == .changed { lean() }
    }

    @objc private func turned() {
        let off = map.direction > 180 ? map.direction - 360 : map.direction
        if turn.state == .began { said.remove(.rotate); north = HapticPoint(0, slack: 1.5, isPast: off > 0) }
        if turn.state == .changed, abs(turn.rotation) > 0.2 { say(.rotate) }
        // (felt as the fingers turn it past north; the other side, where the angle jumps, is not north)
        if turn.state == .changed {
            if abs(off) > 90 { _ = north.settles(off > 0) } else if north.passes(off) { Haptics.play(.select) }
        }
    }

    @objc private func tappedTwice() {
        tiltByTaps()
    }
    /// A tap with two fingers. MapLibre zooms by it itself, but not while the camera goes along with something: every frame would undo it.
    @objc private func tappedWithTwo() {
        zoomed(byTaps: -1)
    }
    func zoomed(byTaps steps: Double) {
        said = []
        say(.zoom)
        if along != nil { step(zoom: steps) }
    }

    /// The place a finger is on.
    private func place(under p: CGPoint) -> CLLocationCoordinate2D {
        (frame.pitch > 0 ? world?.place(under: p) : nil) ??
            view.coordinate(at: p)
    }

    @objc private func tapped() {
        // (an open list goes first, as a menu does)
        if model.levels.isListed { model.levels.isListed = false; return }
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
        let p = press.location(in: view)
        switch press.state {
        case .began: break
        case .changed: return drag(to: p)
        default: return letGo(isCancelled: press.state != .ended)
        }
        guard model.pickPoint == nil else { return }
        Haptics.play(.lift)
        if lift(at: p) { return }
        model.pressListeners.send(place(under: p))
    }

    // MARK: A marker in the hand

    /// The marker a long press has taken hold of (`MapMarker.isMovable`).
    private struct Held {
        let marker: PlacedMarker
        /// Where it was, on the map and under the finger, and how far its foot is from the finger.
        let home: CLLocationCoordinate2D, start: CGPoint, foot: CGVector
        var finger: CGPoint
        /// What would move the map with the same finger, off until it is let go.
        let still: [UIGestureRecognizer]
    }
    private var held: Held?
    /// Its foot stands so far above where it was taken: under the finger nobody sees where it points.
    private static let lifted: CGFloat = 28
    /// Less than this is no move: the finger was only held there.
    private static let slack: CGFloat = 8

    /// Takes hold of the movable marker at `p`; false: there is none.
    func lift(at p: CGPoint) -> Bool {
        guard let project else { return false }
        var best: (marker: PlacedMarker, at: CGPoint, far: CGFloat)?
        for s in surfaces {
            for a in s.markers.values where a.marker.isMovable && a.isThere {
                guard let at = project.point(a.seenAt, height: height(a)) else { continue }
                let icon = a.iconRect(at: at), far = hypot(p.x - icon.midX, p.y - icon.midY)
                if icon.insetBy(dx: min(0, (icon.width - 44) / 2), dy: min(0, (icon.height - 44) / 2)).contains(p),
                   far < best?.far ?? .infinity
                { best = (
                    a,
                    at,
                    far
                ) }
            }
        }
        guard let best else { return false }
        let still = ((map.gestureRecognizers ?? []) + [pan, pinch, turn]).filter(\.isEnabled)
        still.forEach { $0.isEnabled = false }
        held = Held(
            marker: best.marker,
            home: best.marker.coordinate,
            start: p,
            foot: CGVector(dx: best.at.x - p.x, dy: best.at.y - p.y - Self.lifted),
            finger: p,
            still: still
        )
        best.marker.isLifted = true
        best.marker.view?.update(theme: theme, heading: frame.heading, animated: true)
        carry(in: 0.15)
        return true
    }

    func drag(to p: CGPoint) {
        guard held != nil else { return }
        held?.finger = p
        carry(in: 0)
    }

    private func foot(of h: Held) -> CGPoint {
        CGPoint(x: h.finger.x + h.foot.dx, y: h.finger.y + h.foot.dy)
    }

    private func carry(in duration: TimeInterval) {
        guard let held, held.marker.surface.markers[held.marker.marker.id] === held.marker else { return }
        let c = place(under: foot(of: held))
        if CLLocationCoordinate2DIsValid(c) { moveMarkers(
            [held.marker.marker.id: c],
            of: held.marker.surface,
            moving: duration
        ) }
    }

    /// It stays where it was let go if its layer takes it there. Held but not moved, or let go over the sheet or off the map, it goes back.
    func letGo(isCancelled: Bool = false) {
        guard let h = held else { return }
        held = nil
        h.still.forEach { $0.isEnabled = true }
        let a = h.marker, s = a.surface
        a.isLifted = false
        a.view?.update(theme: theme, heading: frame.heading, animated: true)
        guard s.markers[a.marker.id] === a else { return } // (its layer has taken it away meanwhile)
        let isMoved = !isCancelled && hypot(h.finger.x - h.start.x, h.finger.y - h.start.y) >= Self.slack && seenRect
            .contains(foot(of: h))
        if isMoved, s.layer?.moved(a.marker.id, to: a.coordinate) == true { Haptics.play(.snap) } else { moveMarkers(
            [a.marker.id: h.home],
            of: s,
            moving: 0.25
        ) }
        namesSoon()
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
                guard let rank = a.marker.rank, a.isThere, let at = project.point(a.seenAt, height: height(a)),
                      near.contains(at) else { continue }
                let icon = a.iconRect(at: at)
                var d = MapTapPicker.distance(p, to: icon)
                if let side = a.nameSide, let size = a.marker.nameSize(theme), case let places = a.marker.nameRects(
                    icon: icon,
                    size: size
                ), side < places.count {
                    d = min(d, MapTapPicker.distance(p, to: places[side]))
                }
                hits.append(MapHit(rank: rank, distance: d, target: Target(surface: s, id: a.marker.id),
                                   z: Double(a.marker.band
                                       .zPriority(order: a.marker.selected ? 1 : a.marker.order * 0.9)), centre: hypot(
                                       p.x - icon.midX,
                                       p.y - icon.midY
                                   )))
            }
            for shape in s.shapes.values {
                guard let rank = shape.shape.rank, !shape.isOut else { continue }
                let d = max(
                    0,
                    shape.outline.distance(to: ground) * points - shape.shape.width.value(at: frame.zoom) / 2
                )
                hits.append(MapHit(
                    rank: rank,
                    distance: d,
                    target: Target(surface: s, id: shape.shape.id),
                    z: Self.height(shape.shape),
                    centre: d
                ))
            }
            for h in s.layer?.hits(at: p) ?? [] { hits.append(MapHit(
                rank: h.rank,
                distance: h.distance,
                target: Target(surface: s, id: h.target),
                z: h.z,
                centre: h.centre
            )) }
        }
        return MapTapPicker.pick(hits)
    }
}

private extension UIEdgeInsets {
    var vector: SIMD4<Double> { SIMD4(top, left, bottom, right) }
    init(_ v: SIMD4<Double>) {
        self.init(top: v[0], left: v[1], bottom: v[2], right: v[3])
    }
}

private final class LinkTarget: NSObject {
    private weak var host: MapHost?
    private let run: (MapHost) -> Void
    init(_ host: MapHost, _ run: @escaping (MapHost) -> Void) {
        (self.host, self.run) = (host, run)
    }
    /// (a link lives until it is ended: without the map nobody else would)
    @objc func fire(_ link: CADisplayLink) {
        if let host { run(host) } else { link.invalidate() }
    }
}

extension MapHost: MLNMapViewDelegate {
    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
        styleLoaded(style)
    }
    func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
        settleSoon()
    }
    func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) {
        // (one without a style is nothing to be seen, and whole at once)
        guard hasStyle else { return }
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
        WorldStages.reach("map whole")
        if !warmed {
            warmed = true
            WorldStages.reach("flat map's tiles: \(flatPace.withLock { $0.middle } ?? -1) s each")
            warm()
        }
    }
    func mapView(_ mapView: MLNMapView,
                 didFailToLoadImage imageName: String) -> UIImage?
    {
        MapPictures.image(imageName)
    }
    /// (some of it did not come: better what there is than nothing)
    func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: any Error) {
        view.lift()
    }

    /// (from whichever thread works on the tile)
    nonisolated func mapView(
        _ mapView: MLNMapView,
        tileDidTriggerAction operation: MLNTileOperation,
        x: Int,
        y: Int,
        z: Int,
        wrap: Int,
        overscaledZ: Int,
        sourceID: String
    ) {
        #if DEBUG
            TileCount.now.withLock { $0[operation.rawValue, default: 0] += 1 }
        #endif
        let now = CACurrentMediaTime()
        let which = FlatPace.Tile(source: sourceID, x: x, y: y, z: z)
        switch operation {
        case .requestedFromNetwork: flatPace.withLock { $0.asked(which, at: now) }
        case .loadFromNetwork, .loadFromCache: flatPace.withLock { $0.came(
                which,
                at: now,
                fromNetwork: operation == .loadFromNetwork
            ) }
        case .error, .cancelled: flatPace.withLock { $0.gone(which) }
        default: break
        }
        guard sourceID == MapStyle.pictures else { return }
        let tile = PictureWatch.Tile(x: x, y: y, z: z)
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
            let isSeen = !model.isAsleep && UIApplication.shared.applicationState != .background,
                screen = isSeen ? placesSeen() : []
            switch pictures.withLock({ $0.look(at: CACurrentMediaTime(), isSeen: isSeen, screen: screen) }) {
            case .nothing: break
            case .say: model.picturesMissed += 1
            case .lookAgain(let s): lookForPictures(after: s)
            }
        }
    }

    /// Places all over the part of the map that nothing covers, 0…1 from the west and from the north.
    private func placesSeen() -> [SIMD2<Double>] {
        let free = map.bounds.inset(by: model.insets), box = free.width > 50 && free.height > 50 ? free : map.bounds
        return (0 ..< 40).map { k in
            let c = map.convert(
                CGPoint(x: box.minX + box.width * (Double(k % 5) + 0.5) / 5,
                        y: box.minY + box.height * (Double(k / 5) + 0.5) / 8),
                toCoordinateFrom: map
            )
            return SIMD2((c.longitude + 180) / 360, MapFit.mercatorY(c.latitude))
        }
    }

    private func picturesSeen() {
        if pictures.withLock({ $0.seen(at: CACurrentMediaTime()) }) { lookForPictures() }
    }

    func mapView(_ mapView: MLNMapView, viewFor annotation: any MLNAnnotation) -> MLNAnnotationView? {
        let v = MLNAnnotationView(annotation: annotation, reuseIdentifier: nil)
        v.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        v.isEnabled = false
        v.isHidden = true
        return v
    }
}

extension MapHost: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool
    {
        true
    }

    /// A tap on something opens it at once; on the empty map it waits whether a second one tilts it.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        g === tap && other === twice && model.pickPoint == nil && hit(at: g.location(in: view)) == nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view is UIControl { return false } // (the map's source)
        if g === tap { touched() }
        if g === twice { return model.pickPoint == nil } // (the first of them picks the place)
        if g === pan, pan.numberOfTouches == 0 { tapCount = touch.tapCount }
        return true
    }
}
