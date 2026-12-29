import CoreLocation
import Observation

/// Where the Now page takes the traveller to be, for the cards and the departures alike (`HereLook`).
@Observable
final class HereFinder {
    private(set) var place = HereLook.Place.looking
    @ObservationIgnored private var look = HereLook()
    @ObservationIgnored private let now: () -> Double

    init(now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        self.now = now
    }

    /// Looked for anew: the page is on show again, or was pulled down.
    func begin(_ location: LocationService) {
        look.begin()
        update(location)
    }

    func update(_ location: LocationService) {
        let fix = location.location.map { HereLook.Fix(
            at: LatLon($0.coordinate),
            accuracy: $0.horizontalAccuracy,
            age: now() - $0.timestamp.timeIntervalSince1970
        ) }
        let found = look.look(isGood: location.goodFix != nil, fix, isPrecise: location.isPrecise, now: now())
        if found != place { place = found }
    }
}
