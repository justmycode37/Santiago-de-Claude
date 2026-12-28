import CoreLocation
import Foundation

// A journey from on board the vehicle the traveller is on (`onboard`, `rideFrom` of apps/web/src/engine-journey.ts).
nonisolated extension JourneyPlanning {
    /// The ride `leg` of `trip`, boarded at the call `seq` instead; as it is where the trip does not have it so.
    static func ride(_ leg: Kante_V1_RideLeg, of trip: Kante_V1_Trip, from seq: UInt32) -> Kante_V1_RideLeg {
        let calls = trip.calls
        guard seq != leg.from.seq, let a = calls.firstIndex(where: { $0.seq == seq }),
              let z = calls.firstIndex(where: { $0.seq == leg.to.seq }), z > a else { return leg }
        let own = Array(calls[a ... z]), line = own.filter { $0.quay.hasPos }.map(\.quay.pos.coordinate)
        var out = leg
        out.from = own[0]
        out.intermediate = Array(own.dropFirst().dropLast())
        out.to = own[own.count - 1]
        out.geometry = Polyline.encode(line)
        out.path = ""
        out.pathAt = []
        out.straightHops = []
        if trip.pathAt.count == calls.count, trip.pathAt[z] > trip.pathAt[a] {
            let way = Polyline.decode(trip.path), lo = trip.pathAt[a], hi = trip.pathAt[z]
            if Int(hi) < way.count, trip.pathAt[a ... z].allSatisfy({ $0 >= lo && $0 <= hi }) {
                out.path = Polyline.encode(Array(way[Int(lo) ... Int(hi)]))
                out.pathAt = trip.pathAt[a ... z].map { $0 - lo }
                out.straightHops = trip.straightHops.filter { $0 >= a && $0 < z }.map { $0 - UInt32(a) }
            }
        }
        if line.count > 1 { out.bearing = Float(bearing(line[0], line[1]).rounded()) }
        return out
    }

    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let rad = Double.pi / 180, dx = (b.longitude - a.longitude) * rad
        let y = sin(dx) * cos(b.latitude * rad),
            x = cos(a.latitude * rad) * sin(b.latitude * rad) - sin(a.latitude * rad) * cos(b.latitude * rad) * cos(dx)
        return (atan2(y, x) / rad + 360).truncatingRemainder(dividingBy: 360)
    }

    /// The request from on board `trip`, whose next call is `nextSeq` (left out once its arrival is more than a minute past).
    /// `lastSeq`: the call passed last; what gets off by then is no way on.
    static func onboardRequest(
        _ trip: Kante_V1_Trip,
        lastSeq: UInt32? = nil,
        nextSeq: UInt32?,
        to: JourneyEnd,
        options: Kante_V1_PlanOptions,
        via: JourneyVia? = nil,
        viaByPlace: Bool = true,
        now: Date
    ) -> Kante_V1_PlanRequest {
        var r = request(
            from: to.coordinate,
            to: to.coordinate,
            toKanteID: to.kanteID,
            at: nil,
            arriveBy: false,
            options: options,
            via: via,
            viaByPlace: viaByPlace
        )
        var on = Kante_V1_OnboardRef()
        on.tripID = trip.tripID
        on.serviceDate = trip.serviceDate
        if let nextSeq, let next = trip.calls.first(where: { $0.seq == nextSeq }),
           let t = next.expectedArr ?? next.expectedDep,
           Double(t) >= now.timeIntervalSince1970 - 60 { on.nextSeq = nextSeq }
        r.onboard = on
        if let lastSeq { r.choose.afterSeq = lastSeq }
        return r
    }

    /// The best journey that stays on `trip`, drawn from the call passed last (`fromSeq`) and with the trip's live times.
    static func onboard(_ res: Kante_V1_PlanResponse, trip: Kante_V1_Trip, tripAt: Date, fromSeq: UInt32) -> Journey? {
        let list = offers(res, arriveBy: false, time: nil).list.filter { j in
            guard let f = j.api.legs.first?.rideLeg else { return false }
            return f.tripID == trip.tripID && f.serviceDate == trip.serviceDate && f.to.seq > fromSeq && !j.cancelled
                && !j.alerts.contains { $0.kind == .missedConnection || $0.kind == .cancelled }
        }
        guard var api = best(list, arriveBy: false)?.api, let leg = api.legs.first?.rideLeg else { return nil }
        if fromSeq < leg.from.seq {
            let from = ride(leg, of: trip, from: fromSeq)
            if from.from.seq != leg.from.seq {
                api.dep = min(from.from.expectedDep ?? from.from.expectedArr ?? api.dep, api.dep)
                api.durationS = Int32(clamping: Int(api.arr) - Int(api.dep))
                api.legs[0].ride = from
            }
        }
        var j = Journey(api)
        j.updateRide(0) { r in
            r.live[0] = RideLive(trip: trip, at: tripAt)
            r.apply(trip, leg: 0)
        }
        return j
    }
}

nonisolated extension Journey {
    /// Changes the journey's `n`th ride in place.
    mutating func updateRide(_ n: Int, _ change: (inout JourneyRide) -> Void) {
        var seen = -1
        for i in parts.indices {
            guard case .ride(var r) = parts[i] else { continue }
            seen += 1
            guard seen == n else { continue }
            change(&r)
            parts[i] = .ride(r)
            return
        }
    }
}
