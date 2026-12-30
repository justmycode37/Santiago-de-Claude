import CoreLocation
import Foundation

/// Step identities in the tracking reply are mapped to journey ride identities for the UI.
nonisolated struct BoardingPlace: Sendable, Decodable {
    var ride: Int?, fits: Int?, other: Int?
}

nonisolated extension TripFollower {
    /// They stand where the ride of this step, or the one this walk goes to, is boarded.
    func isAtBoarding(_ i: Int) -> Bool {
        guard trip.steps.indices.contains(i), let n = boarding.ride else { return false }
        return n == (trip.steps[i].kind == .ride ? trip.steps[i].ride : trip.steps[i].nextRide)
    }

    /// The place the ride of step `r` is boarded at: another platform is another one.
    func boardingKey(_ r: Int) -> String? {
        guard trip.steps.indices.contains(r), trip.steps[r].kind == .ride,
              let n = trip.steps[r].ride else { return nil }
        return "\(n)|\(trip.rides[n].from.stopName)|\(trip.rides[n].from.quay.label)"
    }

}
