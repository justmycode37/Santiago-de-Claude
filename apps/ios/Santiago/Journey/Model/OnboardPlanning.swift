import CoreLocation
import Foundation

// A journey from on board the vehicle the traveller is on (`onboard`, `rideFrom` of apps/web/src/engine-journey.ts).
nonisolated extension JourneyPlanning {
    /// The part of `trip` to ask the shared rules for.
    private static func part(of trip: Kante_V1_Trip, from: UInt32, to: UInt32) -> TimelineWire.Cut {
        .init(
            calls: trip.calls.map(\.seq),
            from: from,
            pathAt: trip.pathAt,
            places: trip.calls.map { $0.quay.hasPos ? $0.quay.pos.coordinate.timelinePoint : nil },
            points: Polyline.decode(trip.path).count,
            straightHops: trip.straightHops,
            to: to
        )
    }
    /// The ride `leg` along that part of `trip`.
    private static func ride(_ leg: Kante_V1_RideLeg, along trip: Kante_V1_Trip,
                             _ cut: TimelineWire.Piece) -> Kante_V1_RideLeg
    {
        let own = Array(trip.calls[cut.first ... cut.last])
        var out = leg
        out.from = own[0]
        out.intermediate = Array(own.dropFirst().dropLast())
        out.to = own[own.count - 1]
        out.geometry = Polyline.encode(own.filter { $0.quay.hasPos }.map(\.quay.pos.coordinate))
        out.path = ""
        out.pathAt = []
        out.straightHops = []
        if let track = cut.track {
            out.path = Polyline.encode(Array(Polyline.decode(trip.path)[track.first ... track.last]))
            out.pathAt = track.pathAt.map(UInt32.init)
            out.straightHops = track.straightHops.map(UInt32.init)
        }
        if let bearing = cut.bearing { out.bearing = Float(bearing) } else { out.clearBearing() }
        return out
    }
    /// The ride `leg` of `trip`, boarded at the call `seq` instead; as it is where the trip does not have it so.
    static func ride(_ leg: Kante_V1_RideLeg, of trip: Kante_V1_Trip, from seq: UInt32) -> Kante_V1_RideLeg {
        guard seq != leg.from.seq, let cut = TimelineWire.cut(part(of: trip, from: seq, to: leg.to.seq))
        else { return leg }
        return ride(leg, along: trip, cut)
    }

    /// The request from on board `trip`, whose next call is `nextSeq` (left out once its arrival is more than a minute past).
    /// `lastSeq`: the call passed last; what gets off by then is no way on.
    static func onboardRequest(
        _ trip: Kante_V1_Trip,
        lastSeq: UInt32,
        nextSeq: UInt32?,
        to: JourneyEnd,
        options: Kante_V1_PlanOptions,
        via: JourneyVia? = nil,
        now: Date
    ) -> Kante_V1_PlanRequest {
        var r = request(
            from: to.coordinate,
            to: to.coordinate,
            toKanteID: to.kanteID,
            at: nil,
            arriveBy: false,
            options: options,
            via: via
        )
        var on = Kante_V1_OnboardRef()
        on.tripID = trip.tripID
        on.serviceDate = trip.serviceDate
        let next = nextSeq.flatMap { seq in trip.calls.first { $0.seq == seq && !$0.skipped } }
        let input = PlanWire.Trip(
            nextAt: (next?.expectedArr ?? next?.expectedDep).map(Double.init),
            nextSeq: next?.seq,
            now: now.timeIntervalSince1970,
            onboard: true,
            to: PlanWire.Point(id: to.kanteID, positioned: true)
        )
        let recipe = PlanWire.prepare(input)
        if let seq = recipe?.nextSeq { on.nextSeq = seq }
        r.onboard = on
        r.choose.afterSeq = lastSeq
        return r
    }

    /// The journey the engine chose of those that stay on `trip`, drawn from the call passed last (`fromSeq`) and with the trip's live times.
    static func onboard(_ res: Kante_V1_PlanResponse, trip: Kante_V1_Trip, tripAt: Date, fromSeq: UInt32) -> Journey? {
        guard var api = res.journeys.first, isWhole(api), let leg = api.legs.first?.rideLeg else { return nil }
        if let under = TimelineWire.aboard(.init(
            arr: Double(api.arr), board: leg.from.seq, dep: Double(api.dep),
            times: trip.calls.map {
                .init(arr: $0.expectedArr.map(Double.init), dep: $0.expectedDep.map(Double.init))
            },
            trip: part(of: trip, from: fromSeq, to: leg.to.seq)
        )) {
            api.dep = UInt32(under.dep)
            api.durationS = Int32(clamping: Int(under.durationS))
            if api.hasSaid { api.said.leave = api.dep }
            api.legs[0].ride = ride(leg, along: trip, under.ride)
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
