import CoreLocation
import Foundation

/// The stops around a place, from the list that comes with the app: without asking anybody.
nonisolated struct NearStop: Hashable, Sendable, Identifiable {
    var stop: OutsideStop
    var mode: PlatformStop.Mode
    /// As the crow flies.
    var metres: Double
    var id: String { stop.uic }
}

nonisolated enum NearStops {
    static func find(at c: CLLocationCoordinate2D, in pack: PlatformPack, limit: Int = 6) -> [NearStop] {
        []
    }
}
