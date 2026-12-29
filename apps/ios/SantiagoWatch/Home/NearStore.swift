import CoreLocation
import Foundation
import Observation

/// The stops around them, from the list that comes with the app: looked up again once they have gone a few steps.
@Observable final class NearStore {
    private(set) var stops: [NearStop] = []
    @ObservationIgnored private var at: CLLocationCoordinate2D?
    @ObservationIgnored var isMadeUp = false
    /// The others are one search away.
    private static let most = 3
    /// Less than this far on nothing is looked up again (m).
    private static let stepM = 25.0

    func look(at c: CLLocationCoordinate2D) async {
        guard !isMadeUp else { return }
        if let at, PlatformPack.metres(at, c.latitude, c.longitude) < Self.stepM { return }
        guard let pack = await PlatformStore.shared.pack(), !Task.isCancelled else { return }
        at = c
        let found = NearStops.find(at: c, in: pack, limit: Self.most)
        if found != stops { stops = found }
    }
    /// It is no longer known where they are: these may be the stops of another town.
    func forget() {
        guard !isMadeUp else { return }
        at = nil
        if !stops.isEmpty { stops = [] }
    }

    #if DEBUG
        func make(_ all: [NearStop]) {
            (stops, isMadeUp) = (all, true)
        }
    #endif
}
