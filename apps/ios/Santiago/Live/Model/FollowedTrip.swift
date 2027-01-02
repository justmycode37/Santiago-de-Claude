import CoreLocation
import Foundation

/// The trip the followed journey is for, as it was at "Start": its two ends and the vias. A new way is planned from this and never from the
/// timetable page, where the traveller may have closed the trip or be planning another one meanwhile. The options are not the trip's: all of
/// them are in Settings, and a new way is planned with the settings as they are then.
nonisolated struct FollowedTrip: Codable, Equatable, Sendable {
    /// Where it starts; nil where that is not known.
    var from: JourneyEnd?
    /// They start from where they are: a new plan does too.
    var startsHere = false
    var to: JourneyEnd
    /// The first via with those after it, each with the time to stay there.
    var via: JourneyVia?

    /// It by these stops on the way.
    func by(_ vias: [JourneyVia]) -> FollowedTrip {
        var t = self
        t.via = .chain(vias)
        return t
    }

    /// It by those the rules leave of them, each with what is left of its stay. Of a journey that goes without them they know none: the next one
    /// is to go by them again.
    func by(_ stays: [FollowWire.Stay], after journey: Journey) -> FollowedTrip {
        if journey.viaLeftOut { return self }
        let all = via?.all ?? []
        return by(stays.map { JourneyVia(place: all[$0.n].place, stayS: Int($0.stayS)) })
    }
}
