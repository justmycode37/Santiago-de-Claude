import CoreLocation
import Foundation

// A journey from on board the vehicle the traveller is on (`onboard`, `rideFrom` of apps/web/src/engine-journey.ts).
nonisolated extension JourneyPlanning {
    /// The ride `leg` of `trip`, boarded at the call `seq` instead; as it is where the trip does not have it so.
    static func ride(_ leg: Kante_V1_RideLeg, of trip: Kante_V1_Trip, from seq: UInt32) -> Kante_V1_RideLeg {
        guard seq != leg.from.seq else { return leg }
        return TimelineWire.board(.init(from: seq, ride: leg.words, trip: trip.words))
            .flatMap(Kante_V1_RideLeg.init(words:)) ?? leg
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
        guard let api = res.journeys.first, isWhole(api) else { return nil }
        var j = Journey(api)
        if let shown = TimelineWire.aboard(.init(
            at: tripAt.timeIntervalSince1970, from: fromSeq, journey: j.words, trip: trip.words
        )) { j.show(.init(shown)) }
        return j
    }
}
