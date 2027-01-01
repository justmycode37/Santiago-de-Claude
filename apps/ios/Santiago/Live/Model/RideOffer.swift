import CoreLocation
import Foundation

// "Looks like you're on the 12 to Bern" (docs/journeys.md "Another vehicle than planned"): the rules say when to look around, on which vehicle they are and
// whether the way on from it is worth offering. Here is what they are told of the engine's answers, and how the offer reads.

nonisolated extension FollowWire.Trip {
    init(_ t: Kante_V1_Trip) {
        self.init(
            calls: t.calls.map { c in
                .init(arr: c.hasArr ? Double(c.arr) : nil,
                      at: c.quay.hasPos ? FollowWire.point(c.quay.pos.coordinate) : nil,
                      dep: c.hasDep ? Double(c.dep) : nil, seq: Int(c.seq), skipped: c.skipped,
                      station: c.quay.stationID)
            },
            cancelled: t.cancelled, key: t.tripKey, line: RideOfferText.key(t.line), live: LiveText.isLive(t.liveInfo),
            path: t.path, pathAt: t.pathAt.map(Int.init)
        )
    }
}
nonisolated extension FollowWire.Way {
    /// The way on that a journey is, from the vehicle it begins with.
    init(_ j: Journey) {
        func point(_ c: Kante_V1_StopCall) -> [Double]? {
            c.quay.hasPos ? FollowWire.point(c.quay.pos.coordinate) : nil
        }
        let first = j.rides.first
        self.init(
            arrival: Double(j.arr) * 1000,
            exit: (first?.legs.first?.to.seq).map(Int.init),
            from: first.flatMap { point($0.from) },
            onward: j.rides.dropFirst().first?.stops.compactMap(point) ?? [],
            through: (first?.legs.count ?? 0) > 1
        )
    }
}

/// What the offer says.
nonisolated struct RideOfferText: Sendable, Equatable {
    var line: ShownLine
    var title: String
    var body: String
    var accept: String

    init(_ j: Journey, trip: Kante_V1_Trip, on f: TripFollower, now: Double) {
        let line = j.rides.first?.line ?? ShownLine(trip.line, to: trip.headsign), when = Self.when(j, f)
        func ahead(_ rides: [JourneyRide]) -> [String] {
            rides.filter { ($0.to.live(arrival: true) ?? 0) > now - 60 }
                .map { "\(Self.key($0.legs[0].line))>\($0.to.quay.stationID)" }
        }
        self.line = line
        accept = String(localized: "Update route")
        let mine = f.trip.rides.first { ($0.to.live(arrival: true) ?? 0) > now - 60 }
        if f.trip.rides
            .contains(where: { $0.legs.contains { $0.tripID == trip.tripID && $0.serviceDate == trip.serviceDate } })
        {
            title = String(localized: "Still on the \(line.label)?")
            body = String(localized: "Update the route from here? \(when)")
        } else if let mine, ahead(j.rides) == ahead(f.trip.rides), Self.key(mine.legs[0].line) == Self.key(trip.line) {
            title = Self.title(line, trip: trip, insteadOf: mine)
            body = String(localized: "Update the times? \(when)")
            accept = String(localized: "Update times")
        } else {
            title = trip.headsign
                .isEmpty ? String(localized: "Looks like you’re on the \(line.label)") :
                String(localized: "Looks like you’re on the \(line.label) to \(trip.headsign)")
            body = String(localized: "Update the route? \(when)")
        }
    }
    /// The way on from a vehicle whose times the journey has already.
    init(_ j: Journey, title: String, on f: TripFollower) {
        (line, self.title, accept) = (
            j.rides.first?.line ?? f.trip.rides[0].line,
            title,
            String(localized: "Update route")
        )
        body = String(localized: "Update the route? \(Self.when(j, f))")
    }
    private static func when(_ j: Journey, _ f: TripFollower) -> String {
        let arr = Double(j.arr), later = Int(((arr - f.trip.end) / 60).rounded()), at = Guidance.clock(arr)
        return later >= 1 ? String(localized: "Arrive \(at) (\(later) min later)") : later <= -1 ?
            String(localized: "Arrive \(at) (\(-later) min earlier)") : String(localized: "Arrive \(at)")
    }
    static func title(_ line: ShownLine, trip: Kante_V1_Trip, insteadOf ride: JourneyRide) -> String {
        let dep = trip.calls.first { $0.quay.stationID == ride.from.quay.stationID }?.liveDep.map(Double.init),
            plan = ride.from.live(arrival: false)
        guard let dep, let plan,
              abs(dep - plan) >= 30 else { return String(localized: "Looks like you’re on another \(line.label)") }
        return dep > plan ? String(localized: "Looks like you’re on a later \(line.label)") :
            String(localized: "Looks like you’re on an earlier \(line.label)")
    }
    static func key(_ l: Kante_V1_Line) -> String {
        "\(l.mode)|\(l.category)|\(l.name)"
    }

    static let done = String(localized: "Route updated"),
               failed = String(localized: "Couldn’t update the route. Try again.")
    static func tooLate(_ line: String)
        -> String
    {
        String(localized: "\(line) no longer gets you there in time: route not changed")
    }
}
