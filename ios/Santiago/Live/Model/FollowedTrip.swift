import CoreLocation
import Foundation

/// The trip the followed journey is for, as it was at "Start": its two ends, the via and the options. A new way is planned from this and
/// never from the timetable page, where the traveller may have closed the trip or be planning another one meanwhile.
nonisolated struct FollowedTrip: Equatable, Sendable {
    /// Where it starts; nil where that is not known.
    var from: JourneyEnd?
    /// They start from where they are: a new plan does too.
    var startsHere = false
    var to: JourneyEnd
    /// With the time to stay there.
    var via: JourneyVia?
    var options: Kante_V1_PlanOptions
    var lessOutside = false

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

nonisolated extension FollowedTrip: Codable {
    private enum Key: String, CodingKey { case from, startsHere, to, via, options, lessOutside }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        self.init(from: try c.decodeIfPresent(JourneyEnd.self, forKey: .from), startsHere: try c.decode(Bool.self, forKey: .startsHere),
                  to: try c.decode(JourneyEnd.self, forKey: .to), via: try c.decodeIfPresent(JourneyVia.self, forKey: .via),
                  options: try Kante_V1_PlanOptions(serializedBytes: try c.decode(Data.self, forKey: .options)),
                  lessOutside: try c.decode(Bool.self, forKey: .lessOutside))
        guard to.isValid, from?.isValid != false, via?.isValid != false else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "no trip"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encodeIfPresent(from, forKey: .from)
        try c.encode(startsHere, forKey: .startsHere)
        try c.encode(to, forKey: .to)
        try c.encodeIfPresent(via, forKey: .via)
        try c.encode(options.serializedData() as Data, forKey: .options)
        try c.encode(lessOutside, forKey: .lessOutside)
    }
}
