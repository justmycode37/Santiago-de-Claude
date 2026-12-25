import CoreLocation
import Foundation

/// The camera of the tour's first page: from high over the old town, in the Aare's bend, down to the station and its trains, and then slowly round them until it
/// stands. A pure function of the seconds since it began.
nonisolated enum TourFlight {
    /// The town in the river's bend; the pages without a scene of their own have it too.
    static let town = MapShot(center: .init(latitude: 46.9484, longitude: 7.4512), zoom: 14.3, heading: 28, pitch: 50)
    static let station = MapShot(center: .init(latitude: 46.9482, longitude: 7.4366), zoom: 16.8, heading: 64, pitch: 60)

    static let takes = 4.2, drifts = 20.0
    /// How far round the station it goes, degrees.
    static let turn = 24.0
    /// It is there and goes round: from here on.
    static let turns = takes * 0.62
    static var end: Double { turns + drifts }

    static func shot(at t: Double) -> MapShot {
        // (over the town a metre is few points: it goes sideways first and comes down to the end, or the ground would rush by)
        let down = ease(t / takes), over = ease(t / (takes * 0.8)), round = softly((t - turns) / drifts)
        return MapShot(center: .init(latitude: mix(town.center.latitude, station.center.latitude, over), longitude: mix(town.center.longitude, station.center.longitude, over)),
                       zoom: mix(town.zoom, station.zoom, down), heading: mix(town.heading, station.heading, down) + turn * round, pitch: mix(town.pitch, station.pitch, down))
    }

    /// Out of rest and into rest.
    static func ease(_ u: Double) -> Double { let u = min(max(u, 0), 1); return u * u * u * (u * (u * 6 - 15) + 10) }
    /// At one pace but for its first and last sixth.
    static func softly(_ u: Double) -> Double {
        let u = min(max(u, 0), 1), a = 1.0 / 6, pace = 1 / (1 - a)
        if u < a { return pace * u * u / (2 * a) }
        if u > 1 - a { return 1 - pace * (1 - u) * (1 - u) / (2 * a) }
        return pace * (u - a / 2)
    }
    static func mix(_ a: Double, _ b: Double, _ u: Double) -> Double { a + (b - a) * u }
}
