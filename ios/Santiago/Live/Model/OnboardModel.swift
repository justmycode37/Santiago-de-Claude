import CoreLocation
import Foundation

// "Already on board?" (src/app/pill.ts candidateOf, src/app/sheet-content.ts findOnboard / walkFirst / nextStop): the trips around you
// as candidates for `RideDetect.rank`, and what the picking list says. Pure.

nonisolated enum OnboardModel {
    /// A trip as a candidate: its way and its stops along it, in km, with their expected times. nil for a cancelled trip or one
    /// without two stops.
    static func candidate(_ trip: Kante_V1_Trip) -> RideCandidate? {
        let calls = trip.calls
        guard calls.count >= 2, !trip.cancelled else { return nil }
        var path = LiveLine(Polyline.decode(trip.path))
        var kms: [Double]
        if trip.pathAt.count == calls.count, path.points.count > 1 {
            kms = trip.pathAt.map { path.cum[min(Int($0), path.cum.count - 1)] }
        } else {
            path = LiveLine(calls.map { $0.quay.pos.coordinate })
            kms = path.cum
        }
        var stops: [RideStop] = []
        for (c, km) in zip(calls, kms) where !c.skipped {
            stops.append(RideStop(seq: Int(c.seq), km: km, arr: c.hasArr ? Double(c.arr) : nil, dep: c.hasDep ? Double(c.dep) : nil))
        }
        return RideCandidate(key: "\(trip.tripID)|\(trip.serviceDate)", line: ShownLine(trip.line, to: trip.headsign).label,
                             live: LiveText.isLive(trip.liveInfo), path: path, stops: stops)
    }

    /// The stop the vehicle comes to next, as its display says it.
    static func nextStop(_ trip: Kante_V1_Trip, _ m: RideMatch) -> String? {
        m.nextSeq.flatMap { n in trip.calls.first { Int($0.seq) == n }?.quay.stationName }
    }

    /// "I'm walking" heads the list: GPS says you walk, or you stand where no vehicle is close, and none moves with you.
    static func walkFirst(pace: RidePace, ranked: [RideRanked]) -> Bool {
        if ranked.contains(where: \.track) { return false }
        return pace == .walk || (pace == .still && !ranked.contains { $0.distM.map { $0 <= 150 } ?? false })
    }

    /// How far to look for vehicles around you: wider the faster you go (a train can be a few minutes' ride from where its
    /// live times put it), in metres.
    static func halfBox(speed: Double) -> Double { min(4000, max(1500, speed * 180)) }

    /// The box around a place, `half` metres each way.
    static func box(around c: CLLocationCoordinate2D, half: Double) -> LiveBox {
        let dLat = half / 111_320, dLon = half / (111_320 * max(0.2, cos(c.latitude * .pi / 180)))
        return LiveBox(south: c.latitude - dLat, west: c.longitude - dLon, north: c.latitude + dLat, east: c.longitude + dLon)
    }

    /// Sound as the way on from this trip: its first ride is this trip, getting off ahead of where you passed last, not cancelled,
    /// no missed change.
    static func isSound(_ j: Journey, trip: String, date: String, fromSeq: Int) -> Bool {
        guard let leg = j.rides.first?.legs.first, leg.tripID == trip, leg.serviceDate == date, Int(leg.to.seq) > fromSeq else { return false }
        return !j.cancelled && !j.missedConnection && !j.alerts.contains { $0.kind == .cancelled }
    }
}
