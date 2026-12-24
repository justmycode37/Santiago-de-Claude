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
    /// With the time to stay at each.
    var vias: [JourneyVia] = []
    /// When it was planned for: until they set out, a changed via leaves that as it is. nil in one kept before there was this.
    var query: JourneyTimeQuery?

    /// Without the first `been` vias.
    func dropping(_ been: Int) -> FollowedTrip { var t = self; t.vias.removeFirst(min(been, vias.count)); return t }

    /// It from here on: from where they are, by the vias still ahead and what is left of the stay at the first.
    /// - Parameters:
    ///   - t: the followed journey as it is now
    ///   - place: where on it GPS has them
    ///   - here: where that is; nil without GPS: the new way starts where this one did
    ///   - been: at so many vias they have been (`TripFollower.isViaDone` says when to ask them): the new way leaves those out
    func ahead(on t: JourneyTimeline, place: StepPlace?, here: CLLocationCoordinate2D?, been: Int, now: Double) -> FollowedTrip {
        var out = dropping(been)
        if !out.vias.isEmpty, let left = t.viaLeft(been, place: place, here: here, now: now) { out.vias[0] = left }
        if let here { out.starts(at: here) }
        return out
    }

    mutating func starts(at here: CLLocationCoordinate2D) { (from, startsHere) = (JourneyEnd(title: JourneyEnd.yourLocation, at: here), true) }
}

nonisolated extension FollowedTrip {
    private enum CodingKeys: String, CodingKey { case from, startsHere, to, vias = "via", query }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(from: try c.decodeIfPresent(JourneyEnd.self, forKey: .from), startsHere: try c.decode(Bool.self, forKey: .startsHere),
                  to: try c.decode(JourneyEnd.self, forKey: .to), vias: try c.decodeVias(forKey: .vias), query: try c.decodeIfPresent(JourneyTimeQuery.self, forKey: .query))
    }
}
