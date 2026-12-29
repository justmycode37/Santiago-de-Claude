import CoreLocation
import Observation
import UIKit

/// The device's position and heading, for the map, planning from here and following a route.
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private(set) var location: CLLocation? {
        didSet {
            if isKnown != (location != nil) { isKnown = location != nil }
            lookAtFix()
        }
    }
    /// There is a position, whichever. (For a view that needs no more than that: `location` draws it again with every fix, once a second.)
    private(set) var isKnown = false
    /// There is a `goodFix`, for a view that needs no more than that. It runs out by the clock: noticed while `keepFixGood` runs.
    private(set) var hasGoodFix = false
    func lookAtFix() {
        if hasGoodFix != (goodFix != nil) { hasGoodFix.toggle() }
    }
    /// How old the fix is, in seconds (by the phone's own clock, which stamps the fixes: `AppClock` may be at another time).
    var fixAge: TimeInterval? { location.map { -$0.timestamp.timeIntervalSinceNow } }
    /// It is where the traveller is now: not the one from before the iPhone was locked, nor a first guess kilometres wide.
    var isCurrent: Bool { isSimulated || StartPosition.isCurrent(location, isPrecise: isPrecise) }
    /// Degrees clockwise from true north, nil when unknown.
    private(set) var heading: CLLocationDirection?
    /// How far off the heading can be, degrees; negative while the compass is disturbed, nil before it has said anything.
    private(set) var headingAccuracy: CLLocationDirectionAccuracy?
    /// Half the angle it may be off, for turning the map by it.
    var headingSpread: Double { headingAccuracy.map { $0 >= 0 ? max(5, $0) : 60 } ?? 25 }
    private(set) var authorization: CLAuthorizationStatus
    /// "Precise Location" is on for the app; without it a fix is kilometres off.
    private(set) var isPrecise: Bool
    /// The place is only roughly the traveller's, kilometres off perhaps: it came without "Precise Location".
    private(set) var isRough = false
    private let manager = CLLocationManager()
    /// Every fix as it comes (the live tracking filters them all, not only the latest one a view sees).
    @ObservationIgnored var onFix: ((CLLocation) -> Void)?
    /// The same for others, by who listens. (Not from a view: SwiftUI tells it nothing while the app is in the background.)
    @ObservationIgnored private var listeners: [String: (CLLocation) -> Void] = [:]
    /// Those of the last minutes first, then each as it comes.
    func listen(_ who: String, _ body: @escaping (CLLocation) -> Void) {
        listeners[who] = body
        recentFixes.forEach(body)
    }
    func stopListening(_ who: String) {
        listeners[who] = nil
    }
    /// The fixes of the last two and a half minutes, oldest first: "Already on board?" tells which vehicle you are on from them.
    @ObservationIgnored private(set) var recentFixes: [CLLocation] = []

    override init() {
        authorization = manager.authorizationStatus
        isPrecise = manager.accuracyAuthorization == .fullAccuracy
        super.init()
        manager.delegate = self
        manager.headingFilter = 2
    }

    var isAuthorized: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }

    /// What the exact position is asked for: the reasons in Info.plist.
    enum PreciseReason: String { case follow = "FollowJourney", plan = "PlanJourney" }
    /// Asks for the exact position until the app is left.
    func askForPrecise(to reason: PreciseReason = .follow) {
        manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: reason.rawValue)
    }

    func requestPermission() {
        manager.requestWhenInUseAuthorization()
    }

    func start() {
        if authorization == .notDetermined { requestPermission() }
        if !isStarted { unsettle() }
        // (asked anew even where it runs: the first fix then comes at once)
        (isStarted, plan) = (true, nil)
        adjust()
        watchTheScreen()
    }

    /// Asks for a position of now, also where the iPhone has not moved since the last one. (iOS gives one at once only after a stop.)
    /// Not in the background, where a stop could end the app, and not again while the last time may still bring one.
    func renew() {
        guard isAuthorized, isStarted, isInFront, !isSimulated,
              renewedAt.map({ $0.duration(to: .now) > .seconds(10) }) ?? true else { return }
        renewedAt = .now
        manager.stopUpdatingLocation()
        plan = nil
        unsettle()
        adjust()
    }
    @ObservationIgnored private var renewedAt: ContinuousClock.Instant?

    @ObservationIgnored private var turning: NSKeyValueObservation?

    /// The compass says where the top of the screen points, also with the phone on its side.
    private func watchTheScreen() {
        guard turning == nil,
              let scene = UIApplication.shared.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        turning = scene.observe(\.effectiveGeometry, options: .initial) { [weak self] scene, _ in
            MainActor
                .assumeIsolated {
                    self?.manager.headingOrientation = Self.heading(scene.effectiveGeometry.interfaceOrientation)
                }
        }
    }

    /// (the screen on its left side is the phone on its right one)
    static func heading(_ o: UIInterfaceOrientation) -> CLDeviceOrientation {
        switch o {
        case .landscapeLeft: .landscapeRight
        case .landscapeRight: .landscapeLeft
        case .portraitUpsideDown: .portraitUpsideDown
        default: .portrait
        }
    }

    // MARK: How closely

    /// Following a trip (Live/TrackingStore.swift), as closely as it needs, also with the screen off and the app in the background.
    func setTracking(_ mode: GpsMode) {
        guard mode != tracking else { return }
        tracking = mode
        adjust()
    }
    @ObservationIgnored private(set) var tracking = GpsMode.off

    /// In the background fixes keep coming only while there is a reason to (`LocationPlan.goesOnUnseen`), where the blue indicator says so.
    /// They never pause then: iOS would not start them again.
    private func goOnUnseen(_ on: Bool) {
        guard on != goesOnUnseen else { return }
        goesOnUnseen = on
        manager.activityType = on ? .otherNavigation : .other
        manager.pausesLocationUpdatesAutomatically = !on
        manager.showsBackgroundLocationIndicator = on
        manager.allowsBackgroundLocationUpdates = on
    }
    @ObservationIgnored private(set) var goesOnUnseen = false

    /// What wants the position and the compass, by who says so.
    func want(_ needs: Set<LocationNeed>, for who: String) {
        guard self.needs[who] != needs else { return }
        self.needs[who] = needs
        adjust()
    }
    @ObservationIgnored private var needs: [String: Set<LocationNeed>] = [:]

    /// The app is in sight, or in the background: there only a journey that is followed, or a day that is measured, asks for anything.
    func setInFront(_ on: Bool) {
        guard on != isInFront else { return }
        isInFront = on
        if on { unsettle() }
        adjust()
    }
    @ObservationIgnored private var isInFront = true

    /// Started, and allowed to (without the permission it has ended).
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var isSettled = false
    @ObservationIgnored private var unsettledAt = ContinuousClock.now
    @ObservationIgnored private(set) var plan: LocationPlan?

    private func unsettle() {
        (isSettled, unsettledAt) = (false, .now)
    }

    private func adjust() {
        let needs = needs.values.reduce(into: Set<LocationNeed>()) { $0.formUnion($1) }
        goOnUnseen(LocationPlan.goesOnUnseen(tracking: tracking, needs: needs))
        guard isStarted else { return }
        let next = LocationPlan.of(
            tracking: tracking,
            needs: needs,
            isInFront: isInFront,
            isSettled: isSettled || !isPrecise
        ) // (without "Precise Location" no better one is to be had)
        guard next != plan else { return }
        let was = plan
        plan = next
        manager.desiredAccuracy = switch next.accuracy {
        case .best: kCLLocationAccuracyBest
        case .tenMetres: kCLLocationAccuracyNearestTenMeters
        case .hundredMetres: kCLLocationAccuracyHundredMeters
        }
        manager.distanceFilter = next.filterM ?? kCLDistanceFilterNone
        if next.runs != was?
            .runs { if next.runs { manager.startUpdatingLocation() } else { manager.stopUpdatingLocation() } }
        if next.compass != was?.compass, CLLocationManager.headingAvailable() {
            if next.compass { manager.startUpdatingHeading() } else { manager.stopUpdatingHeading() }
        }
    }

    #if DEBUG
        /// For scenes and tests, supply a fix or no location and ignore subsequent device callbacks.
        func pretend(_ l: CLLocation?, heading h: Double? = nil, isRough rough: Bool? = nil) {
            isPretending = true
            guard let l else { forget(); return }
            take([l])
            if let rough { isRough = rough }
            if let h { (heading, headingAccuracy) = (h, 10) }
        }
        @ObservationIgnored private var isPretending = false
    #else
        private let isPretending = false
    #endif

    @ObservationIgnored private var sieve = FixSieve()

    private func take(_ all: [CLLocation]) {
        // (whoever simulates a place is there until the next fix, near or not)
        if isSimulated { sieve = FixSieve() }
        let locations = all.filter { sieve.passes(
            LatLon($0.coordinate),
            time: $0.timestamp.timeIntervalSince1970,
            plan?.spacing
        ) }
        guard let last = locations.last else { return }
        (isSimulated, location) = (false, last) // (in this order: a simulated place always counts as good)
        // (once allowed, the next fix may still be an old one)
        let rough = !isPrecise || (isRough && last.horizontalAccuracy > StartPosition.roughM)
        if rough != isRough { isRough = rough }
        if !isSettled, LocationPlan.isSettled(
            accuracy: last.horizontalAccuracy,
            waited: unsettledAt.duration(to: .now) / .seconds(1)
        ) {
            isSettled = true
            adjust()
        }
        recentFixes = (recentFixes + locations).filter { last.timestamp.timeIntervalSince($0.timestamp) <= 150 }
        for l in locations {
            onFix?(l)
            for tell in listeners.values { tell(l) }
        }
    }

    /// A position that is not the phone's (Settings › Testing tools): the app is there until the next real fix.
    func simulate(_ c: CLLocationCoordinate2D) {
        (isRough, isSimulated) = (false, true)
        location = CLLocation(
            coordinate: c,
            altitude: 0,
            horizontalAccuracy: 8,
            verticalAccuracy: -1,
            timestamp: Date()
        )
    }

    @ObservationIgnored private(set) var isSimulated = false

    private func stop() {
        (isStarted, plan) = (false, nil)
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    /// The app may not know the place any more (taken away in Settings, or "Allow Once" has run out): what it knew is forgotten too.
    private func forget() {
        stop()
        (location, heading, headingAccuracy, recentFixes, isRough, isSimulated) = (nil, nil, nil, [], false, false)
        sieve = FixSieve()
    }

    /// What the traveller lets the app know, as iOS says it.
    func changed(_ status: CLAuthorizationStatus, isPrecise: Bool) {
        let was = authorization
        authorization = status
        if self.isPrecise != isPrecise { self.isPrecise = isPrecise; lookAtFix() }
        if isAuthorized { start() } else if was != status { forget() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in if !self.isPretending { self.take(locations) } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let h = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        let accuracy = newHeading.headingAccuracy
        Task { @MainActor in
            guard !self.isPretending else { return }
            self.heading = h
            self.headingAccuracy = accuracy
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus, isPrecise = manager.accuracyAuthorization == .fullAccuracy
        Task { @MainActor in if !self.isPretending { self.changed(status, isPrecise: isPrecise) } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
