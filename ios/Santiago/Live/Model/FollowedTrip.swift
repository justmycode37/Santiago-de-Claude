import CoreLocation
import Foundation

/// The trip the followed journey is for, as it was at "Start": its two ends and the via. A new way is planned from this and never from the
/// timetable page, where the traveller may have closed the trip or be planning another one meanwhile. The options are not the trip's: all of
/// them are in Settings, and a new way is planned with the settings as they are then.
nonisolated struct FollowedTrip: Codable, Equatable, Sendable {
    /// Where it starts; nil where that is not known.
    var from: JourneyEnd?
    /// They start from where they are: a new plan does too.
    var startsHere = false
    var to: JourneyEnd
    /// With the time to stay there.
    var via: JourneyVia?

    var withoutVia: FollowedTrip { var t = self; t.via = nil; return t }

    /// It from here on: from where they are, by the via and what is left of its stay.
    /// - Parameters:
    ///   - t: the followed journey as it is now
    ///   - place: where on it GPS has them
    ///   - here: where that is; nil without GPS: the new way starts where this one did
    ///   - isViaDone: they have been at the via (`TripFollower.isViaDone` says when to ask them): the new way leaves it out
    func ahead(on t: JourneyTimeline, place: StepPlace?, here: CLLocationCoordinate2D?, isViaDone: Bool, now: Double) -> FollowedTrip {
        var out = isViaDone ? withoutVia : self
        if !isViaDone, via != nil, t.via != nil {
            out.via = t.viaAhead(place: place, here: here, now: now) ?? via
        }
        if let here { (out.from, out.startsHere) = (JourneyEnd(title: JourneyEnd.yourLocation, at: here), true) }
        return out
    }
}
