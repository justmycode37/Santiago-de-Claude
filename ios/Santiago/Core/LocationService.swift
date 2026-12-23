import CoreLocation
import Observation

/// The device's position and heading, for the map, planning from here and following a route.
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private(set) var location: CLLocation?
    /// Degrees clockwise from true north, nil when unknown.
    private(set) var heading: CLLocationDirection?
    /// How far off the heading can be, degrees; negative while the compass is disturbed, nil before it has said anything.
    private(set) var headingAccuracy: CLLocationDirectionAccuracy?
    private(set) var authorization: CLAuthorizationStatus
    private let manager = CLLocationManager()
    /// Every fix as it comes (the live tracking filters them all, not only the latest one a view sees).
    @ObservationIgnored var onFix: ((CLLocation) -> Void)?
    /// The fixes of the last two and a half minutes, oldest first: "Already on board?" tells which vehicle you are on from them.
    @ObservationIgnored private(set) var recentFixes: [CLLocation] = []

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.headingFilter = 2
    }

    var isAuthorized: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }

    func requestPermission() { manager.requestWhenInUseAuthorization() }

    func start() {
        if authorization == .notDetermined { requestPermission() }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
    }

    /// Following a trip: fixes keep coming with the screen off and the app in the background (the blue bar says so), at navigation
    /// quality, and are not paused when you stand still. Off again when the trip is left.
    func setTracking(_ on: Bool) {
        manager.allowsBackgroundLocationUpdates = on
        manager.pausesLocationUpdatesAutomatically = !on
        manager.showsBackgroundLocationIndicator = on
        manager.activityType = on ? .otherNavigation : .other
    }

    /// A position that is not the phone's (Settings › Testing tools): the app is there until the next real fix.
    func simulate(_ c: CLLocationCoordinate2D) {
        location = CLLocation(coordinate: c, altitude: 0, horizontalAccuracy: 8, verticalAccuracy: -1, timestamp: Date())
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in
            self.location = last
            self.recentFixes = (self.recentFixes + locations).filter { last.timestamp.timeIntervalSince($0.timestamp) <= 150 }
            for l in locations { self.onFix?(l) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let h = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        let accuracy = newHeading.headingAccuracy
        Task { @MainActor in
            self.heading = h
            self.headingAccuracy = accuracy
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if self.isAuthorized { self.start() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
