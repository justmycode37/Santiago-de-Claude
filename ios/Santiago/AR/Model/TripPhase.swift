import Foundation

/// Where the live tracking has the traveller on the trip, for the camera's guidance (src/extensions/ar/index.ts `arPhase`).
nonisolated struct TrackedTrip {
    var phase: ARPhase
    /// On board: how many stops are left, the one to get off at included.
    var stopsLeft: Int?
    /// On board: when it gets there, by the live times.
    var arrival: Date?

    /// nil: the tracking follows another journey than `c` (or none), or has nothing to say about it; the camera goes by the position and
    /// the times itself. `now`: seconds. `waiting`: see `ARPhase.of`.
    init?(_ c: ARGuidanceContext, following journeyID: String?, plan: TripPlan, track: TrackState?, place: TripPlace?, now: Double, waiting: Int? = nil) {
        guard let journeyID, journeyID == c.journeyID else { return nil }
        if track?.arrived == true { phase = .arrived; return }
        guard let at = place ?? track.map({ TripPlace(i: $0.i, kmIn: $0.kmIn) }), plan.steps.indices.contains(at.i) else { return nil }
        if let waiting, track == nil { phase = .board(waiting); return }
        func ride(_ s: TripStep) -> Int? {
            c.rides.firstIndex { r in r.tripID.map { id in s.trips.contains { $0 == "\(id)|\(r.serviceDate ?? "")" } } ?? false }
        }
        let last: ARPhase = c.destinationCoordinate == nil ? .arrived : .walk
        // by the times alone the trip is over: the last walk is still to be walked
        if at.ended, track == nil { phase = plan.steps.last?.isRide == false ? last : .arrived; return }
        let step = plan.steps[at.i]
        // it left without the traveller: its stop stays the target, the card says it has gone
        if let gone = track?.missed, plan.steps.indices.contains(gone) {
            guard let i = ride(plan.steps[gone]) else { return nil }
            phase = .board(i)
            return
        }
        if step.isRide {
            guard let i = ride(step) else { return nil }
            let on: Bool
            if i == waiting { on = false }
            else if let track { on = track.i == at.i && !track.off && track.kmIn >= TrackTuning.boardedKm }
            // without GPS: two minutes after it left, by the live times
            else { on = step.departs.map { now > $0 + ARPhase.boardedWithoutGPSS } ?? false }
            phase = on ? .ride(i) : .board(i)
            if on {
                stopsLeft = step.stops.dropFirst().filter { $0.km > at.kmIn + 0.05 }.count
                arrival = step.arrives.map(Date.init(timeIntervalSince1970:))
            }
        } else if step.isFinal || plan.nextRide(after: at.i) == nil {
            phase = last
        } else {
            guard let next = plan.nextRide(after: at.i), let i = ride(next) else { return nil }
            phase = .board(i)
        }
    }
}
