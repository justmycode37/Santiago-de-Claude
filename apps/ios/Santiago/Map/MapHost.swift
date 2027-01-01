import CoreLocation
import KanteEngine
import MapKit
import UIKit
import os
import simd

/// The map view itself: the one place that talks to the map's engine (docs/map-engine.md). `MapModel` tells it where to go, layers what to
/// draw; it tells them what the map shows and what the traveller did to it.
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
        creditStays?.cancel()
        steps?.cancel()
        fallingAsleep?.cancel()
        leaving?.cancel()
        scrolledOut?.cancel()
        watch.close()
        if let scrolling { CFRunLoopObserverInvalidate(scrolling) }
        glideLink?.invalidate()
        glideLink = nil
        glides = [:]
        stopDolly()
    }

    private(set) var surfaces: [MapSurface] = []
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
        view = MapCanvasView(style: ground, look: KanteMapView(
            lon: frame.center.longitude, lat: frame.center.latitude, zoom: frame.zoom, bearing: 0, pitch: 0
        ))
        super.init()
        view.engine.onLook = { [weak self] in self?.looks($0) }
        view.engine.onHand = { [weak self] in self?.taken($0) }
        view.engine.onTilt = { [weak self] _ in self?.tilted() }
        view.engine.onReleased = { [weak self] in self?.isReleased = true }
        view.engine.onStep = { [weak self] in self?.stepped() }
        view.engine.onState = { [weak self] in self?.engineIs($0, $1) }
        view.engine.onPicture = { [weak self] tile, result in
            guard let self else { return }
            let now = CACurrentMediaTime()
            var check = false
            if let result {
                if result { pictures.came(tile, at: now, fromNetwork: true) } else { check = pictures.failed(
                    tile,
                    at: now
                ) }
            } else { check = pictures.asked(tile, at: now) }
            if check { lookForPictures() }
        }
        configure()
        view.cover(ground.ground)
        view.onWindowChange = { [weak self] in
            self?.hasHand = false
            self?.updateCreditTimer()
        }
        view.onLayout = { [weak self] in self?.laidOut() }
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
        watch.tooMuch = { [weak self] in self?.model.giveUp3D() }
        model.keeper.tidy()
        view.engine.tilt(model.in3D)
        view.engine.turns(model.turns)
        waitsToDraw = model.isMadeInSteps
        hideOrShow()
    }

    // MARK: The engine

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "santiago", category: "map")

    /// After each of the engine's frames.
    private func stepped() {
        let now = view.engine.now
        if !now.isMoving { (hasHand, turnsNorth) = (false, nil) }
        // (fingers that turn the map take it from what it follows; the traveller's dot stays in the middle all the same)
        if isReleased, !now.isHeld {
            isReleased = false
            if followed != .none { follow(duration: 0.3, starting: false) }
        }
        guard let state = MapState(rawValue: Int(now.state)), [.draws, .whole, .heldUp].contains(state) else { return }
        watch.frame(CACurrentMediaTime(), isMoving: now.isMoving, is3D: now.view.pitch > 0, isWhole: state != .draws,
                    due: view.engine.beat)
        for s in surfaces { s.layer?.stepped() }
        // (the land comes, and is drawn higher or lower, under a camera that stands still; or a level of a station is opened)
        if frame.pitch > 0 || model.levels.station != nil, !isMoving { placeMarkers() }
        if !model.hasDrawn { model.hasDrawn = true }
        // (files that cannot be had now: better what there is than nothing)
        guard state != .draws else { isWhole = false; return }
        (isDrawn, isWhole) = (true, true)
        view.lift()
    }
    /// All of the ground, the names and what stands on it was there in the engine's last frame. (The tests, which have no window, say so themselves.)
    var isWhole = false
    /// Keeps the diary of the map in 3D.
    let watch = MapWatch()
    private var isReleased = false

    /// A map that was lost begins again by itself, with all it was told. One that cannot be drawn here says so.
    private func engineIs(_ state: MapState, _ why: String?) {
        guard state == .failed else { return }
        Self.log.error("the map cannot be drawn: \(why ?? "", privacy: .public)")
        view.lift()
        model.failures += 1
    }

    // MARK: Made in steps

    /// Behind the app's first page the map is made in steps, with the main thread free between them: the view, then the engine and its first picture
    /// (`MapModel.isMadeInSteps`). Who opens it meanwhile has all that is left at once (`hurry`).
    private var steps: Task<Void, Never>?
    /// It shows nothing yet, and the engine has not begun.
    private var waitsToDraw = false
    /// The app went to the background in the middle of it: `cameBack` goes on.
    private var isLeftOff = false
    /// (asked in a task)
    private var goesOn: Bool { !Task.isCancelled && !isClosed && !model.isBehind }

    /// Something of the map is still to be made by itself.
    var isUnderWay: Bool { steps != nil }

    private func makeInSteps() {
        steps?.cancel()
        steps = nil
        // (begun in the background, by a place or a notice, or about to go there: once somebody is there, `cameBack`)
        guard !model.isBehind, !model.isAway || isActive() else { isLeftOff = true; return }
        // (not at all behind another page, where nobody uses the map or the app went over it: once it is asked for, `hurry`)
        if model.isAway, model.in3D, !model.mayMakeAhead() { return }
        steps = Task { [weak self] in
            await Self.turn(isCalm: self?.model.isAway ?? true)
            guard let self, goesOn else { return }
            steps = nil
            // (before anything of it is there: were the app to go over it, the next start is to know)
            if model.isAway { model.makesAhead(true) }
            draws()
        }
    }
    private func draws() {
        waitsToDraw = false
        hideOrShow()
    }

    /// The map is asked for.
    private func hurry() {
        guard waitsToDraw else { return }
        steps?.cancel()
        steps = nil
        guard !model.isBehind else { isLeftOff = true; return }
        // (the one it began with goes after a moment)
        if view.curtain == nil { view.cover(ground.ground) }
        draws()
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
    /// was free before: what covers the map for the camera is in the engine's `now`.)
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
    private var isInMiddle: Bool { view.engine.now.covered.isLike(model.insets) }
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
            zoom = first ? model.start.zoom : viewport?.zoom ?? frame.zoom
        laidSize = view.bounds.size
        placeCredit()
        guard first else { // the phone was turned
            if model.follow != .none { follow(duration: 0, starting: false); return }
            if let move, move.end > CACurrentMediaTime() { perform(
                move.make,
                duration: move.end - CACurrentMediaTime(),
                curve: move.curve
            ); return }
            place(Camera(center: keep, zoom: zoom, heading: frame.heading, pitch: frame.pitch))
            return
        }
        refreshTheme()
        if !model.isAway { looksSoon() }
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
        if waitsToDraw { makeInSteps() }
    }

    /// The sheet goes up or down. What the map goes along with, or was just sent to, comes to the middle of what is free now, as softly as the
    /// sheet; else the ground stays where it is, and only what is chosen comes out from under the sheet.
    func insetsChanged() {
        guard isReady else { return }
        defer { placeCredit(); wasFree = freeRect }
        let now = CACurrentMediaTime()
        if let move, move.flies, move.end > now {
            // (a flight is not begun anew in every frame of the sheet: it comes to the middle when it has landed, `settle`)
        } else if let move, move.end > now + 0.05 || isOnItsWay {
            perform(
                move.make,
                duration: move.curve == .linear ? move.end - now : Self.withSheet,
                curve: move.curve
            )
        } else if followed != .none {
            follow(duration: Self.withSheet, starting: false)
        } else if along != nil {
            dolly?.set(insets: edges.vector, takes: Self.withSheet)
            if rests { startDriver() }
        } else if let last = lastFit, last.until > now {
            perform(last.make, duration: Self.withSheet, curve: .smooth)
        } else if model.isFollowing { // (somebody who stands: they stay in the middle)
            let was = seen
            perform({ was }, duration: Self.withSheet, curve: .smooth)
        } else {
            // (tilted, another middle would be another picture: the camera keeps the one it has until it is sent somewhere)
            if frame.pitch == 0, !isHeld { view.engine.recentre(edges) }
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
        guard isReady, !isHeld, move == nil, !model.isFollowing, freeRect.height > 80 else { return }
        let chosen = surfaces.lazy.flatMap { s in
            (s.markers.values.filter(\.marker.selected).map(\.seenAt) + [s.chosenAt].compactMap(\.self))
                .map { self.view.engine.spot($0)?.at }
        }
        for case let p? in chosen {
            guard view.bounds.contains(p), !freeRect.insetBy(dx: 0, dy: 30).contains(p), isNew || wasFree.contains(p)
            else { continue }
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
    func choose(_ id: String?, at c: CLLocationCoordinate2D?, of s: MapSurface) {
        let isNew = id != nil && id != s.chosen
        (s.chosen, s.chosenAt) = (id, c)
        guard isNew else { return }
        if lastFit?.until == .infinity { lastFit = nil } // (it is what the map shows now, not the start)
        keepInSight(isNew: true)
    }

    /// A finger comes down: what was on its way somewhere stops where it is, whatever comes of the touch. What goes along with something goes on until
    /// the finger moves the map.
    private func touched() {
        dismissCredit()
        (move, lastFit) = (nil, nil)
        if along == nil { stopDolly() }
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
        sendAvoided()
        updateCreditTimer()
        // Let the next ordinary label layout reclaim the space without interrupting the first drag.
    }

    /// Where the engine writes no names: under the sheet, the bar and who the map is from.
    private struct Avoided: Encodable, Equatable { var edges: [Double], boxes: [[Double]] }
    private var avoided: Avoided?
    private func sendAvoided() {
        let r = seenRect, size = view.bounds.size, c = view.credit.frame
        let now = Avoided(
            edges: [r.minX, r.minY, size.width - r.maxX, size.height - r.maxY].map { max(0, Double($0)) },
            boxes: view.credit.isHidden ? [] : [[c.minX, c.minY, c.maxX, c.maxY].map { Double($0) }]
        )
        guard now != avoided else { return }
        avoided = now
        view.engine.transit("avoid", now)
    }

    func placeCredit() {
        let r = seenRect, size = view.credit.bounds.size
        let before = view.credit.frame, wasHidden = view.credit.isHidden
        view.credit.frame.origin = CGPoint(x: r.minX + 16, y: r.maxY - size.height - 4)
        view.credit.isHidden = creditDismissed || r.height < size.height + 8
        sendAvoided()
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
        var make: () -> Camera, end: CFTimeInterval, curve: MapModel.Curve, flies = false
    }
    private var move: Move?
    /// It was sent somewhere and has not come to rest: where frames come late, long after it was to be there.
    private var isOnItsWay: Bool { move?.curve == .smooth && along == nil && followed == .none }
    /// Where the camera was last sent, for as long as the sheet may still be on its way up.
    private var lastFit: (make: () -> Camera, until: CFTimeInterval)?

    /// Every move of the camera that is not a finger's ends here.
    /// - Returns: the seconds it takes; 0: it is there
    @discardableResult
    private func send(_ c: Camera, covered: UIEdgeInsets, _ way: MapWay = .atOnce) -> Double {
        guard c.isValid else { return 0 }
        (hasHand, isReleased) = (false, false)
        return view.engine.travel(to: c.view, covered: covered, way)
    }

    /// The camera is another than in the last frame: what lies over the map goes with it, in the same one.
    private func looks(_ now: KanteMapNow) {
        if isReady { moved(); settleSoon() } else { readFrame() }
        // (felt as the fingers turn it past north; the other side, where the angle jumps, is not north)
        guard turnsNorth != nil else { return }
        let off = now.view.bearing
        if abs(off) > 90 { _ = turnsNorth!.settles(off > 0) } else if turnsNorth!.passes(off) { Haptics.play(.select) }
    }

    private func place(_ c: Camera) {
        stopDolly()
        send(c, covered: edges)
        guard isReady else { return }
        moved()
        settleSoon()
    }

    /// - Parameters:
    ///   - make: the camera to end at, worked out anew when the insets change on the way
    private func go(duration: TimeInterval, curve: MapModel.Curve, _ make: @escaping () -> Camera) {
        lastFit = nil
        endFollow(.none)
        along = nil
        perform(make, duration: duration, curve: curve)
    }

    /// A hand moves the map now, or it still goes on by itself from there.
    var isHeld: Bool {
        #if DEBUG
            if debugHeld { return true }
        #endif
        // (the engine says so before anybody has heard that a hand took it)
        return hasHand || isTouched
    }
    private var hasHand = false
    #if DEBUG
        /// As if fingers had the map: for the tests, where there are none.
        var debugHeld = false
        /// …and laid it so.
        func debugLay(_ change: (inout Camera) -> Void) {
            var c = seen
            change(&c)
            send(c, covered: view.engine.now.covered)
        }
    #endif

    private func perform(_ make: @escaping () -> Camera, duration: TimeInterval, curve: MapModel.Curve) {
        // What follows something waits while the traveller zooms: the next second it goes on from there.
        if curve == .linear, isHeld { return }
        // (the map goes on along with something: only how it is looked at changes)
        if along != nil { look(as: make()); return }
        let to = make()
        // (nobody sees it on its way: nothing moves it there)
        guard duration > 0, view.engine.isRunning else { move = nil; place(to); return }
        let isFar = MapFit.isFar(
            screens: LiveGeo.distM(frame.center, to.center) / max(frame.metresPerPoint * view.bounds.height, 1),
            zooms: to.zoom - frame.zoom
        )
        stopDolly()
        let takes = send(to, covered: edges, curve == .linear ? .glides(duration) : .suits)
        guard takes > 0 else { // (far away, or with Reduce Motion)
            move = nil
            if isFar { view.fade() }
            moved()
            settleSoon()
            return
        }
        move = Move(
            make: make,
            end: CACurrentMediaTime() + takes,
            curve: curve,
            flies: curve == .smooth && takes > Self.near
        )
        settleSoon()
    }
    /// What the engine sends straight there takes so long (`MapWay.suits`); a flight takes longer.
    private static let near = 0.35

    // MARK: The dolly

    /// What moves the camera frame by frame, for all but the flights; nil: it stands, or a finger has it.
    private var dolly: MapDolly?
    private var driver: CADisplayLink?
    private var sent: (shot: MapShot, insets: SIMD4<Double>)?

    /// How the camera lies this moment.
    private var seen: Camera { Camera(view.engine.now.view) }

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
        let most: Float = along != nil && dolly?.isThere ?? true ? 60 : 120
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
            if isHeld, along != nil { along!.isTheirs = true }
            (dolly, sent) = (nil, nil)
            if along == nil { stopDolly() } else { pace() }
            return
        }
        var isStill = false
        if let a = along {
            if dolly == nil {
                if a.isTheirs {
                    (along!.zoom, along!.pitch) = (seen.zoom, seen.pitch)
                    a.chosen?(along!.zoom, along!.pitch, true)
                }
                along!.isTheirs = false
                var d = MapDolly(seen, insets: view.engine.now.covered.vector, at: now)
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
                isStill = s.isStill
            }
            dolly!.isCalm = UIAccessibility.isReduceMotionEnabled || a.waits
            dolly!.move(to: now, place: at)
            if at != nil { along!.waits = false }
        } else {
            dolly?.move(to: now)
            if dolly?.isThere == true { dolly!.arrive() }
        }
        guard let d = dolly else { return }
        lay(d)
        pace()
        if isStill, d.isThere, let a = along, !a.waits { driver?.isPaused = true }
        if along == nil, d.isThere {
            if move?.curve == .smooth { move = nil }
            stopDolly()
            // (let go of something that stood, nothing has moved: the map comes to rest all the same)
            settleSoon()
        }
    }

    private func lay(_ d: MapDolly) {
        let shot = d.shot, insets = d.insets
        if let s = sent, simd_reduce_max(simd_abs(s.insets - insets)) < 0.02, abs(s.shot.zoom - shot.zoom) < 0.0001,
           abs(s.shot.heading - shot.heading) < 0.005, abs(s.shot.pitch - shot.pitch) < 0.005,
           LiveGeo.distM(s.shot.center, shot.center) < frame.metresPerPoint * 0.03 { return }
        sent = (shot, insets)
        send(shot, covered: UIEdgeInsets(insets))
    }

    // MARK: Along with something

    private struct Along {
        var place: () -> CLLocationCoordinate2D?
        var zoom: Double, heading: Double, pitch: Double
        /// Nobody saw the map for a while: it is there at once.
        var waits = false
        /// Fingers zoomed or tilted the map: so it stays.
        var isTheirs = false
        /// All of how the map lies, frame by frame, in place of `place`; and who is told what fingers or a button made of it.
        var steer: (() -> MapSteer?)?, chosen: ((Double, Double, Bool) -> Void)?
        var isVehicle = true
    }
    private var along: Along? { didSet { if along == nil, oldValue != nil { low = 0.5 } } }
    /// The camera is with it now, frame by frame (no finger has the map, no flight).
    var leads: Bool { along?.isVehicle == true && dolly != nil }
    /// …on a trip: then that is the vehicle the traveller is in.
    var isSteered: Bool { along?.steer != nil }
    /// Seconds the camera takes over to what it goes along with.
    private static let over = 0.9

    /// The camera goes with what is at `place`, asked in every frame: it stays in the middle of the free part.
    func goAlong(zoom: Double?, _ place: @escaping () -> CLLocationCoordinate2D?) {
        endFollow(.none)
        (move, lastFit) = (nil, nil)
        let near = min(max(zoom ?? frame.zoom, MapZoom.min), MapZoom.max),
            pitch = model.in3D || MapModel.has3D ? lie(at: near) : frame.pitch
        along = nil
        // (from far away it flies there first)
        if model.isSeen, let at = place(), view.window != nil {
            let far = LiveGeo
                .distM(frame.center, at) / max(frame.metresPerPoint * view.bounds.height, 1) > 3 ||
                abs(near - frame.zoom) > 4
            if far { perform(
                { [unowned self] in Camera(center: place() ?? at, zoom: near, heading: frame.heading, pitch: pitch) },
                duration: 1.2,
                curve: .smooth
            ) }
        }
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

    /// The camera goes with somebody, as `steer` has it in each frame: they stand `at` that much of the free part, from its top.
    func goAlong(at: Double, chosen: @escaping (Double, Double, Bool) -> Void, _ steer: @escaping () -> MapSteer?) {
        guard let s = steer() else { return }
        endFollow(.none)
        (move, lastFit) = (nil, nil)
        // (on its way already, as after Recenter: it goes on as it does)
        along = nil
        low = at
        let far = LiveGeo
            .distM(frame.center, s.shot.center) / max(frame.metresPerPoint * view.bounds.height, 1) > 3 ||
            abs(s.shot.zoom - frame.zoom) > 4
        if model.isSeen, view.window != nil, far { perform(
            { steer()?.shot ?? s.shot },
            duration: 1.2,
            curve: .smooth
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
        along!.waits = true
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
        // (what followed something had it lie as that needs it)
        liesAgain = true
        guard along != nil else { settleSoon(); return }
        along = nil
        guard var d = dolly, !isHeld else {
            stopDolly()
            // (let go before it went on from where fingers had left it: no frame of it is to come that would say so)
            if !isHeld { settleSoon() }
            return
        }
        d.halt()
        dolly = d
    }

    /// The camera for what a caller gave, the rest as it is now.
    func move(center: CLLocationCoordinate2D?, zoom: Double?, distance: Double?, heading: Double?, pitch: Double?,
              duration: TimeInterval, curve: MapModel.Curve)
    {
        let c = center ?? middle, h = heading ?? frame.heading, height = view.bounds.height
        let z = zoom ?? distance.map { MapZoom.zoom(distance: $0, latitude: c.latitude, height: height) } ?? frame.zoom
        let near = min(max(z, MapZoom.min), MapZoom.max)
        let wished = pitch.flatMap { $0 > 0 ? $0 : nil }, flat = pitch == nil && !MapModel.has3D ? frame.pitch : 0
        // (3D may be switched on or off before it is asked again)
        let make = { [unowned self] in Camera(
            center: c,
            zoom: near,
            heading: h,
            pitch: wished ?? (model.in3D ? lie(at: near) : flat)
        ) }
        go(duration: duration, curve: curve, make)
        if center != nil, curve == .smooth { lastFit = (make, CACurrentMediaTime() + 1.2) }
    }

    func fit(_ box: GeoBox, maxZoom: Double, padding: CGFloat, duration: TimeInterval) {
        let corners = [(box.west, box.south), (box.east, box.south), (box.east, box.north), (box.west, box.north)]
            .map { CLLocationCoordinate2D(latitude: $0.1, longitude: $0.0) }
        let make: () -> Camera = { [unowned self] in
            let all = model.insets
            let free = UIEdgeInsets(
                top: all.top + padding,
                left: all.left + padding,
                bottom: all.bottom + padding,
                right: all.right + padding
            )
            return view.engine.now.covered(by: edges).fit(corners, in: free, nearest: maxZoom).map(Camera.init) ?? seen
        }
        go(duration: duration, curve: .smooth, make)
        lastFit = (make, CACurrentMediaTime() + 1.2)
    }

    /// A place is in the free part of the map, with room for its pin: this moment (the viewport is that of the last rest), or where the camera is on
    /// its way to.
    func sees(_ c: CLLocationCoordinate2D) -> Bool {
        guard isReady else { return false }
        let i = model.insets, free = UIEdgeInsets(
            top: i.top + 30,
            left: i.left + 20,
            bottom: i.bottom + 30,
            right: i.right + 20
        )
        let now = view.engine.now, to = move.flatMap { $0.end > CACurrentMediaTime() ? $0.make() : nil }
        return (to.map { now.covered(by: edges).at($0.view) } ?? now).shows([c], in: free)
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

    /// How the map lies at a zoom, as it was chosen.
    private func lie(at zoom: Double) -> Double {
        model.in3D ? view.engine.now.lies(at: zoom) : 0
    }

    /// The app began on the map. (Not at once: the shell may be about to say that another page is on show.)
    private func looksSoon() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if let self, !isClosed, !model.isAway, isActive() { model.looksAtMap() }
        }
    }
    /// (the tests say so themselves)
    var isActive: () -> Bool = { UIApplication.shared.applicationState == .active }

    /// The map is being made behind another page: were the app to go now, the next start leaves it.
    private func tellAhead() {
        model.makesAhead(!waitsToDraw && model.in3D && model.isAway && !sleeps && isInFront && !model.isBehind)
    }
    /// (from the moment the app is left it may be ended by hand, and that says nothing)
    private var isInFront = true

    /// 3D was switched on or off, by a button or by fingers.
    func tiltChanged() {
        view.engine.tilt(model.in3D)
        guard isReady else { return }
        let to = Camera(center: middle, zoom: frame.zoom, heading: frame.heading, pitch: lie(at: frame.zoom))
        if along != nil { look(as: to) } else if !view.engine.isRunning { place(to) }
        settleSoon()
    }
    /// Seconds the engine takes to tilt the map.
    private static let tilts = 0.45

    /// What the map followed had it lie otherwise than it was chosen to: it goes back to that at rest.
    private var liesAgain = false
    private func lieDown() {
        guard liesAgain, !model.isFollowing, !isHeld, move == nil, dolly == nil, along == nil else { return }
        liesAgain = false
        let now = seen, zoom = now.zoom, well = lie(at: zoom)
        guard model.in3D, abs(now.pitch - well) > 1 else { return }
        perform(
            { Camera(center: now.center, zoom: zoom, heading: now.heading, pitch: well) },
            duration: Self.tilts,
            curve: .smooth
        )
    }

    /// The engine lies flat, or tilted, by fingers. (What was heard may be over by now: it counts what it says itself.)
    private func tilted() {
        let on = view.engine.now.isTilted
        guard model.in3D != on else { return }
        model.in3D = on
        Haptics.answer(.snap)
    }

    #if DEBUG
        /// As if somebody tapped twice in the middle.
        func tiltByTaps() {
            view.engine.debugTapTwice(at: CGPoint(x: freeRect.midX, y: freeRect.midY))
        }
    #endif

    // MARK: Following

    private var followed = MapFollow.none

    func followChanged() {
        guard model.follow != followed else { return }
        let was = followed
        followed = model.follow
        if followed == .none { endsFollowing() }
        guard isReady, followed != .none else { return }
        (move, lastFit) = (nil, nil)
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
        view.engine.follow(nil)
    }

    /// The camera goes with the traveller's dot, at its pace. Fingers that zoom or tilt it only hold it up: the engine goes back to the dot by itself.
    private func follow(duration: TimeInterval, starting: Bool, northUp: Bool = false) {
        guard followed != .none, isReady, let at = model.carriedPlace(duration) ?? model.here?.at else { return }
        let heading = followed == .heading ? model.facing : northUp ? 0 : nil
        let zoom = starting && frame.zoom < 13 ? 15 : frame.zoom
        let to = Camera(center: at, zoom: zoom, heading: heading ?? frame.heading,
                        pitch: model.in3D ? lie(at: zoom) : frame.pitch)
        if starting || !view.engine.isRunning {
            perform({ to }, duration: duration, curve: .smooth)
        } else {
            stopDolly()
            // (as near as fingers left it)
            if isTheirs { isTheirs = false; view.engine.follow(nil) }
            view.engine.follow(at, heading: heading, covered: edges, takes: duration)
            settleSoon()
        }
        guard model.arrivalIsFelt else { return }
        model.arrivalIsFelt = false
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            if let self, followed != .none { Haptics.play(.snap) }
        }
    }

    /// Fingers have zoomed it meanwhile.
    private var isTheirs = false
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

    private var pictures = PictureWatch()

    private var ground: MapStyle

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
        if MapStyle(now) != ground {
            ground = MapStyle(now)
            isDrawn = false
            pictures = PictureWatch()
            view.cover(waitsToDraw ? ground.ground : nil)
            view.engine.show(style: ground.rawValue)
        }
        surfaces.forEach(sendShapes)
        for s in surfaces { for a in s.markers.values { a.view?.update(
            theme: theme,
            heading: frame.heading,
            animated: false
        ) } }
        for s in surfaces { s.layer?.themeChanged(theme) }
        namesSoon()
        wakeForPicture()
    }

    /// All that belongs to the picture where the map is has been drawn once. (The tests, which have no window, say so themselves.)
    var isDrawn = false

    // MARK: Out of sight

    private var fallingAsleep: Task<Void, Never>?
    /// (the tests do not wait that long)
    var dozes = Duration.seconds(2)

    /// A map nobody sees would go on drawing, up to 120 times a second while anything on it moves. Hidden, the engine has no clock.
    /// (Not at once: what comes over the map slides in, and a short look at another page is no reason to begin anew. And the first
    /// map is drawn to its end, so that it is there when its page is opened.)
    func awayChanged() {
        fallingAsleep?.cancel()
        guard model.isAway else {
            (sleeps, isScrolled) = (false, false)
            hurry()
            hideOrShow()
            tellAhead()
            if model.isAsleep {
                model.isAsleep = false
                picturesSeen()
            }
            travellerChanged()
            return
        }
        hideOrShow()
        // (from another page to the camera or back)
        guard !sleeps else { return }
        fallAsleep()
        tellAhead()
    }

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
                whole = isDrawn && isWhole && steps == nil ? whole + 1 : 0
                if whole > 1 { break }
            }
            guard let self, !Task.isCancelled, !isClosed else { return }
            // (before `sleep`, which takes the mark back)
            if model.away != .under { model.madeAhead() }
            sleep()
        }
    }
    private func sleep() {
        fallingAsleep?.cancel()
        (sleeps, isScrolled, model.isAsleep) = (true, false, true)
        hideOrShow()
        tellAhead()
    }
    /// It draws nothing. (`MapModel.isAsleep` is for the layers: that one also stays while the map is woken for one picture.)
    private var sleeps = false
    private func hideOrShow() {
        let rests = sleeps || waitsToDraw || model.isBehind && model.isAway, now = rests || isScrolled
        watch.isBehind = model.isAway
        if view.engine.isHidden != now {
            view.engine.isHidden = now
            if now { hasHand = false }
        }
        let isDrawnBehind = !rests && !isClosed && model.away == .page
        if model.isDrawnBehind != isDrawnBehind { model.isDrawnBehind = isDrawnBehind }
    }

    // While another page is scrolled the map behind it draws nothing: it waits for the graphics chip on the main thread, and that page would stutter.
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

    /// Behind another page it shows something else from now on: one picture of that, and it sleeps again. Is it awake still, it has all the time for it anew.
    private func wakeForPicture() {
        guard model.isAway else { return }
        sleeps = false
        hideOrShow()
        // (in the background nothing is drawn: `cameBack`)
        guard !model.isBehind else { return }
        fallAsleep()
        tellAhead()
    }

    @objc func shortOfMemory() {
        spare = []
        watch.warned()
        // (in the background, kept going by a followed trip, the app is the first that iOS ends: whatever is in front of the map)
        if model.isBehind { letsGo() }
        // (it would fetch again at once what has just been given back)
        if isReady, model.isAway { sleep() }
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
        watch.isAway = true
        // What is under way ends here, and goes on in `cameBack`: a followed trip keeps the app going, and iOS ends one that draws in the background.
        if model.isAway, !sleeps {
            fallingAsleep?.cancel()
            hideOrShow()
        }
        // (an app that keeps less is ended later)
        if isReady, model.isAway, !model.wasLookedAt { letsGo() } else if model.goesOnUnseen() {
            let wait = keeps
            leaving?.cancel()
            leaving = Task { [weak self] in
                while true {
                    let began = CACurrentMediaTime()
                    guard (try? await Task.sleep(for: .seconds(wait))) != nil, let self, !isClosed,
                          model.isBehind else { return }
                    // (iOS had stopped the app meanwhile, and lets it go on: maybe because somebody opens it, and they are to see the map as it was. If nobody does, once more)
                    if CACurrentMediaTime() - began < wait + lates { return letsGo() }
                }
            }
        }
        tellAhead()
    }
    /// A followed trip keeps the app going in the background, for an hour maybe, and iOS ends the biggest of such apps first. What was last in the picture stays there for a short look at something
    /// else; after so many seconds all the engine has of it goes, and is there again on the way back.
    var keeps = 20.0
    /// Seconds later than that: the app had been stopped.
    var lates = 5.0
    private var leaving: Task<Void, Never>?
    private func letsGo() {
        leaving?.cancel()
        leaving = nil
        isWhole = false
        view.engine.letGo()
    }
    @objc func cameBack() {
        leaving?.cancel()
        leaving = nil
        let was = model.isBehind
        (model.isBehind, isInFront, watch.isAway) = (false, true, false)
        hideOrShow()
        refreshTheme(comingBack: true)
        if isReady, isLeftOff {
            isLeftOff = false
            makeInSteps()
        }
        if isReady, model.isAway {
            if was, !sleeps { fallAsleep() }
        } else if isReady, isActive() { model.looksAtMap() }
        tellAhead()
        if !model.isAsleep { picturesSeen() }
    }

    func styleChanged() {
        refreshTheme()
    }

    func optionsChanged() {
        view.engine.turns(model.turns)
    }

    func setStops(_ left: MapStops?, by surface: MapSurface) {
        stops[ObjectIdentifier(surface)] = left
        model.stopsAsked(stops.values.min() ?? .all)
    }

    // MARK: Layers

    private var attached = 0
    func attach(_ layer: MapLayer) {
        let s = MapSurface(host: self, layer: layer)
        attached += 1
        s.number = attached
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
        g.follow()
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

    /// Where the vehicle the traveller is in has their dot.
    private(set) var carried: CLLocationCoordinate2D?
    /// Where the dot is drawn now, on its way from fix to fix.
    var seenDot: CLLocationCoordinate2D? { surfaces.lazy.compactMap { $0.markers["you"]?.seenAt }.first }
    /// With each frame of that vehicle; nil: the dot is where the fixes have it.
    func carry(_ to: CLLocationCoordinate2D?) {
        carried = to
        guard let to, let s = surfaces.first(where: { $0.markers["you"] != nil }) else { return }
        for a in ["foot", "you", "cone"].compactMap({ s.markers[$0] }) {
            (a.marker.coordinate, a.coordinate, a.seenAt) = (to, to, to)
            glides[ObjectIdentifier(a)] = nil
            put(a, making: .infinity)
        }
    }

    /// `rolls`: it goes on between the fixes as the camera does that follows the traveller: one of them ahead of the other would be seen as a tremble.
    private struct Glide { var marker: PlacedMarker, from: CLLocationCoordinate2D, start: CFTimeInterval,
                               end: CFTimeInterval; var rolls: FixGlide?
    }
    private var glides: [ObjectIdentifier: Glide] = [:]
    private var glideLink: CADisplayLink?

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
        guard !glides.isEmpty || lead?.isMoving(CACurrentMediaTime()) == true, glideLink == nil else { return }
        let l = CADisplayLink(target: LinkTarget(self) { $0.glided() }, selector: #selector(LinkTarget.fire(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        glideLink = l
    }

    private func glided() {
        let now = CACurrentMediaTime()
        advance(now)
        // (while the map moves they are placed with its frame)
        if !isMoving { for g in glides.values { put(g.marker, making: .infinity) } }
        glides = glides.filter { $0.value.rolls.map { !$0.isStill(at: now) } ?? ($0.value.end > now) }
        let isLast = glides.isEmpty && lead?.isMoving(now) != true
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
        guard isReady else { return }
        // (many new ones at once come over several frames)
        let until = CACurrentMediaTime() + (isMoving ? 0.003 : 0.008)
        for s in surfaces
            where only == nil || s === only { for a in s.markers.values { put(a, making: until) } }
        guard makeLater else { return }
        makeLater = false
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            self?.placeMarkers()
        }
    }

    private func put(_ a: PlacedMarker, making until: CFTimeInterval) {
        let spot = view.engine.spot(a.seenAt), isBehind = isOutOfSight(a, spot?.isHidden == true)
        if isBehind != a.isBehind {
            a.goes(behind: isBehind, at: a.view == nil ? 0 : CACurrentMediaTime())
            a.view?.zoomed(theme: theme, went: true)
            // (the room it was given is another's)
            namesSoon()
        }
        let p = a.alpha > 0 || (a.view != nil && a.fadesUntil > CACurrentMediaTime()) ? spot?.at : nil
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
        guard let v = a.view else { return }
        UIView
            .animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                v.alpha = 0
            } completion: { _ in self.lay(
                v,
                aside: a
            ) }
    }

    /// A mountain stands before it and it is no more than a sign of the ground; or a level of a station is looked at, and it stands over that.
    private func isOutOfSight(_ a: PlacedMarker, _ isHidden: Bool) -> Bool {
        isHidden && a.marker.goesBehindLand
    }

    // MARK: Names

    private var namesQueued = false
    private let room = NameRoom()
    private var namesZoom = 0.0, namesAt: CFTimeInterval = 0
    /// Seconds from one layout to the next while the map moves, as often as the engine lays out its own. (Once it rests they are laid out at once.)
    private static let namesOften = 0.25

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
        let credit = view.credit.isHidden ? [] : [view.credit.frame]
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
                let p = (view.engine.spot(a.seenAt)?.at).map { CGPoint(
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
        namesZoom = frame.zoom
        namesAt = CACurrentMediaTime()
        let seen = view.bounds.insetBy(dx: -60, dy: -60), until = namesAt + 0.004
        // (each time at least one new name, however busy the phone is: else they might never come)
        var later = false, measured = 0, shown = 0
        var items: [MapLabelLayout.Item] = [], owners: [PlacedMarker] = []
        for s in surfaces {
            for a in s.markers.values where a.isThere {
                guard let p = view.engine.spot(a.seenAt)?.at, seen.contains(p) else { continue }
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
        let sides = MapLabelLayout.place(items, reserved: reserved)
        for (a, side) in zip(owners, sides) where a.nameSide != side {
            if side != nil {
                guard shown == 0 || CACurrentMediaTime() < until + 0.004 else { later = true; continue }
                shown += 1
            }
            a.nameSide = side
            a.view?.placeName(theme: theme, animated: true)
        }
        var taken = owners.compactMap { $0.nameRoom(theme) }
        // (its place on the map is another in every frame of a move: only at rest)
        if !isMoving, let c = credit {
            taken.append(.init(
                at: view.coordinate(at: CGPoint(x: c.midX, y: c.midY)),
                area: CGRect(x: -c.width / 2, y: -c.height / 2, width: c.width, height: c.height)
            ))
        }
        room.take(taken, in: view.engine)
        if later { namesSoon() }
    }

    // MARK: Shapes

    func setShapes(_ list: [MapShape], of s: MapSurface) {
        guard list != s.shapes else { return }
        s.shapes = list
        sendShapes(of: s)
    }
    private func sendShapes(of s: MapSurface) {
        let told = s.shapes.compactMap { $0.told(theme) }
        if told != s.told {
            s.told = told
            view.engine.update(channel: "shapes.\(s.number)", told)
        }
        let over = surfaces.lazy.flatMap(\.shapes).compactMap(\.overlay).first
        if over != overlay { overlay = over; view.engine.update(channel: "overlay", over) }
    }
    private var overlay: MapShape.Overlay?

    /// nil: nobody goes along a journey's lines.
    func setLead(_ lead: JourneyLead?) {
        self.lead = lead
    }
    /// Whom the journey's lines go with, and where that was when they were last drawn for it.
    private(set) var lead: JourneyLead?
    private var drawnAt: JourneyLead.Progress?
    /// Points it goes on before they are drawn again: half of what the dot covers to each side of the line's end. (The map drew itself for each step of the screen's, for as long as a ride takes.)
    static var goesOn = 5.0
    /// They have gone on, or their dot has.
    func linesMoved() {
        guard lead != nil, !model.isAsleep else { return }
        startGliding()
        linesGo(CACurrentMediaTime(), isLast: glideLink == nil)
    }
    private func linesGo(_ now: CFTimeInterval, isLast: Bool) {
        guard let lead, let at = lead.at(now) else { return }
        if !isLast, let was = drawnAt, was.step == at.step,
           abs(was.km - at.km) * 1000 < Self.goesOn * frame.metresPerPoint { return }
        drawnAt = at
        lead.went(at)
    }
    /// Where the traveller's dot is this moment.
    var dot: CLLocationCoordinate2D? { surfaces.lazy.compactMap { $0.markers["you"]?.seenAt }.first }

    // MARK: The camera moves and comes to rest

    private var settling: Task<Void, Never>?
    /// What the map showed when it last came to rest.
    private(set) var viewport: MapViewport?

    /// The camera is on its way, or came to rest a moment ago.
    private(set) var isMoving = false

    private func readFrame() {
        let v = view.engine.now.view, zoom = (v.zoom * 1000).rounded() / 1000
        // (sent to 17 the camera may say 16.99999: rounded, a threshold is met where it was meant)
        frame = MapCameraFrame(
            center: CLLocationCoordinate2D(latitude: v.lat, longitude: v.lon),
            zoom: zoom,
            heading: Camera(v).heading,
            pitch: v.pitch < 0.05 ? 0 : v.pitch,
            metresPerPoint: MapZoom.metresPerPoint(zoom: v.zoom, latitude: v.lat)
        )
    }

    private func moved() {
        if rests, isHeld { startDriver() }
        guard isReady else { return }
        let before = frame
        isMoving = true
        MapCost.time("frame") { readFrame() }
        if !glides.isEmpty { advance(CACurrentMediaTime()) }
        if abs(frame.zoom - before.zoom) > 0.0005 { MapCost.time("zoom") { zoomed() } }
        if abs(frame.heading - before.heading) > 0.05 || abs(frame.pitch - before.pitch) > 0.05 {
            for s in surfaces {
                for a in s.markers.values where a.marker.rotation != nil { a.view?.turned(heading: frame.heading) }
            }
        }
        MapCost.time("place") {
            placeMarkers()
            grounds.forEach { $0.follow() }
        }
        MapCost.time("layers") { for s in surfaces { s.layer?.cameraMoved(frame) } }
        linesGo(CACurrentMediaTime(), isLast: false)
        model.moveListeners.send(frame)
        // (far off on a tilted map all goes its own way: what has room is another in a moment)
        if frame.pitch > 0 { namesSoon() }
        if abs(frame.zoom - namesZoom) > 0.2, CACurrentMediaTime() - namesAt > 0.2 { placeNames() }
    }

    private func zoomed() {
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
    /// to rest once, for certain (`MapRest`).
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
        // (frames that come later than a rest lasts: the engine still has it on its way)
        if isOnItsWay, view.engine.isRunning, !model.isBehind, view.engine.now.isMoving { return 0.03 }
        // (a move on its spring is over when it is there: that may be sooner)
        return rest.wait(
            now: now,
            arrives: along == nil && move?.curve == .smooth ? move?.end : nil,
            glides: along != nil || followed != .none || move?.curve == .linear
        )
    }

    private func settle() {
        guard isReady else { return }
        if let was = move, was.end <= CACurrentMediaTime() {
            move = nil
            // (the sheet moved while it flew: it was let finish)
            if was.flies, along == nil, !isInMiddle { perform(was.make, duration: Self.withSheet, curve: .smooth) }
            // (it is with the dot: from here on the engine keeps it there)
            else if was.curve == .smooth, followed != .none, !model.isAway { follow(duration: 0.3, starting: false) }
        }
        // (the start is laid out now: from here on the ground stays under the sheet)
        if model.isSeen, lastFit?.until == .infinity { lastFit!.until = CACurrentMediaTime() + 1.2 }
        isMoving = false
        readFrame()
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
        // (over the horizon there is no place)
        return GeoBox(corners.compactMap(view.engine.place)) ?? GeoBox(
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

    /// Where several things lie too close to tell which one a tap meant: from nearer they are apart.
    func nearer(_ c: CLLocationCoordinate2D) {
        guard along == nil else { zoomed(byTaps: 1); return }
        let now = frame
        perform(
            { [unowned self] in
                let zoom = min(now.zoom + 1, MapZoom.max)
                return Camera(
                    center: c,
                    zoom: zoom,
                    heading: now.heading,
                    pitch: model.in3D ? lie(at: zoom) : now.pitch
                )
            },
            duration: 0.3,
            curve: .smooth
        )
    }

    /// (while the map goes along with something the steps add up, however quickly they come)
    private func step(zoom steps: Double) {
        lastFit = nil
        let now = frame, at = middle, zoom = min(
            max(((along?.zoom ?? frame.zoom) + steps).rounded(), MapZoom.min),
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
            curve: .smooth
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
    /// While fingers turn the map: whether it has passed north.
    private var turnsNorth: HapticPoint?

    private func addGestures() {
        twice.numberOfTapsRequired = 2
        press.minimumPressDuration = 0.5
        press.allowableMovement = 12
        tap.require(toFail: press) // (a press that dropped a pin is not a tap on it too)
        tap.addTarget(self, action: #selector(tapped))
        press.addTarget(self, action: #selector(pressed))
        // (what two taps do is the engine's; here a tap on the empty map waits whether there is a second one)
        for g in [tap, twice, press] {
            g.delegate = self
            g.cancelsTouchesInView = false
            // (the engine counts the taps: held back until `twice` is sure, the end of the first came after the second had begun, and was a tap with two fingers)
            g.delaysTouchesEnded = false
            view.addGestureRecognizer(g)
        }
    }

    /// Fingers move the map now.
    var isTouched: Bool { view.engine.now.isHeld }

    /// A hand begins to move the map: what fingers do to it is the engine's.
    private func taken(_ hand: MapHand) {
        hasHand = true
        lastFit = nil
        switch hand {
        case .drags: say(.pan)
        case .zooms: say(.zoom)
        case .turns:
            turnsNorth = HapticPoint(0, slack: 1.5, isPast: view.engine.now.view.bearing > 0)
            say(.rotate)
        case .tilts: say(.pitch)
        }
    }

    private func say(_ g: MapGesture) {
        move = nil
        if along == nil {
            stopDolly()
            if g == .zoom { isTheirs = true }
        }
        if g == .pan { endFollow(.none) } else if g == .rotate, followed == .heading { endFollow(.location) }
        model.gesture(g)
    }

    func zoomed(byTaps steps: Double) {
        say(.zoom)
        if along != nil { step(zoom: steps) }
    }

    @objc private func tapped() {
        // (an open list goes first, as a menu does)
        if model.levels.isListed { model.levels.isListed = false; return }
        let p = tap.location(in: view), c = view.coordinate(at: p)
        if let pick = model.pickPoint { pick(c); Haptics.answer(.select); return }
        if let hit = hit(at: p) {
            hit.target.surface.layer?.tapped(hit.target.id, at: c)
            Haptics.answer(.select) // (what opens says more)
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
        model.pressListeners.send(view.coordinate(at: p))
    }

    // MARK: Something in the hand

    /// What a long press has taken hold of (`MapLayer.grip`).
    private struct Held {
        let surface: MapSurface, id: String
        /// Where the finger took it, and how far its foot is from the finger.
        let start: CGPoint, foot: CGVector
        var finger: CGPoint, at: CLLocationCoordinate2D
    }
    private var held: Held?
    /// Its foot stands so far above where it was taken: under the finger nobody sees where it points.
    private static let lifted: CGFloat = 28
    /// Less than this is no move: the finger was only held there.
    private static let slack: CGFloat = 8

    /// Takes hold of what is at `p`; false: nothing there can be moved.
    func lift(at p: CGPoint) -> Bool {
        guard let (s, grip) = surfaces.lazy.compactMap({ s in s.layer?.grip(at: p).map { (s, $0) } }).first,
              let at = view.engine.spot(grip.at)?.at else { return false }
        // (the map stays where it is under this finger)
        view.engine.cancelFingers()
        held = Held(
            surface: s,
            id: grip.id,
            start: p,
            foot: CGVector(dx: at.x - p.x, dy: at.y - p.y - Self.lifted),
            finger: p,
            at: grip.at
        )
        drag(to: p)
        return true
    }

    func drag(to p: CGPoint) {
        guard var h = held else { return }
        h.finger = p
        let c = view.coordinate(at: foot(of: h))
        if CLLocationCoordinate2DIsValid(c) { h.at = c }
        held = h
        h.surface.layer?.held(h.id, at: h.at)
    }

    private func foot(of h: Held) -> CGPoint {
        CGPoint(x: h.finger.x + h.foot.dx, y: h.finger.y + h.foot.dy)
    }

    /// It stays where it was let go if its layer takes it there. Held but not moved, or let go over the sheet or off the map, it goes back.
    func letGo(isCancelled: Bool = false) {
        guard let h = held else { return }
        held = nil
        let isMoved = !isCancelled && hypot(h.finger.x - h.start.x, h.finger.y - h.start.y) >= Self.slack && seenRect
            .contains(foot(of: h))
        if isMoved, h.surface.layer?.moved(h.id, to: h.at) == true { Haptics.play(.snap) }
        h.surface.layer?.held(h.id, at: nil)
    }

    private struct Target { var surface: MapSurface; var id: String }

    /// What lies under or near a point of the map.
    private func hit(at p: CGPoint) -> MapHit<Target>? {
        var hits: [MapHit<Target>] = []
        let near = CGRect(x: p.x, y: p.y, width: 0, height: 0).insetBy(dx: -150, dy: -150)
        let shape = view.engine.hit(channel: "shapes", at: p)
            .flatMap { try? JSONDecoder().decode(MapShape.Hit.self, from: Data($0.utf8)) }
        for s in surfaces {
            for a in s.markers.values {
                guard let rank = a.marker.rank, a.isThere, let at = view.engine.spot(a.seenAt)?.at,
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
            if let shape, shape.set == "\(s.number)", let of = s.shapes.first(where: { $0.id == shape.tap }),
               let rank = of.rank
            {
                hits.append(MapHit(rank: rank, distance: shape.distance, target: Target(surface: s, id: of.id),
                                   z: of.height, centre: shape.distance))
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
    /// (the engine takes less for the same)
    func isLike(_ o: UIEdgeInsets) -> Bool {
        simd_reduce_max(simd_abs(vector - o.vector)) < 0.25
    }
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

// MARK: The pictures from above

extension MapHost {
    /// In a while: whether one has come.
    private func lookForPictures(after s: Double = PictureWatch.patience) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(s + 0.1))
            guard let self, ground == .satellite else { return }
            let isSeen = !model.isAsleep && UIApplication.shared.applicationState != .background,
                screen = isSeen ? placesSeen() : []
            switch pictures.look(at: CACurrentMediaTime(), isSeen: isSeen, screen: screen) {
            case .nothing: break
            case .say: model.picturesMissed += 1
            case .lookAgain(let s): lookForPictures(after: s)
            }
        }
    }

    /// Places all over the part of the map that nothing covers, 0…1 from the west and from the north.
    private func placesSeen() -> [SIMD2<Double>] {
        let free = view.bounds.inset(by: model.insets), box = free.width > 50 && free.height > 50 ? free : view.bounds
        return (0 ..< 40).compactMap { k in
            guard let c = view.engine.place(at: CGPoint(
                x: box.minX + box.width * (Double(k % 5) + 0.5) / 5,
                y: box.minY + box.height * (Double(k / 5) + 0.5) / 8
            )) else { return nil }
            return SIMD2((c.longitude + 180) / 360, MapFit.mercatorY(c.latitude))
        }
    }

    private func picturesSeen() {
        if pictures.seen(at: CACurrentMediaTime()) { lookForPictures() }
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
        return true
    }
}
