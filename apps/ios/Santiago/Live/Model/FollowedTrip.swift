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

    /// It without its first `been` vias.
    func after(_ been: Int) -> FollowedTrip {
        var t = self
        t.via = via.flatMap { v in been < v.number ? v.all[been] : nil }
        return t
    }

    /// It by these stops on the way.
    func by(_ vias: [JourneyVia]) -> FollowedTrip {
        var t = self
        t.via = .chain(vias)
        return t
    }

    /// It from here on: from where they are, by the vias still to come and what is left of the first one's stay.
    /// - Parameters:
    ///   - t: the followed journey as it is now
    ///   - place: where on it GPS has them
    ///   - here: where that is; nil without GPS: the new way starts where this one did
    ///   - been: at how many of the vias they have been (`TripFollower.isViaDone` says when to ask them): the new way leaves these out
    func ahead(on t: JourneyTimeline, place: StepPlace?, here: CLLocationCoordinate2D?, been: Int = 0,
               now: Double) -> FollowedTrip
    {
        var out = after(been)
        // (the journey's own: its number is another where there is one more or less by now; of two at one place the one in the same place)
        let same = out.via
            .flatMap { next in t.via.flatMap { v in
                ([v.numbered(next.number)].compactMap { $0 } + v.all).first { $0.place == next.place }
            } }
        // (one that looks done with, and they say it is not: with all of its stay)
        if let next = out.via, let same, let s = t.viaNow(same.number, place: place, here: here, now: now), !s.behind,
           let at = s.since
        {
            out.via!.stayS = Int(max(0, Double(next.stayS) - (now - at)))
        }
        if let here { (out.from, out.startsHere) = (JourneyEnd(title: JourneyEnd.yourLocation, at: here), true) }
        return out
    }
}
