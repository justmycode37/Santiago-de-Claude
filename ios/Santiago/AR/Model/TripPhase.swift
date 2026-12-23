import Foundation

/// Where the live tracking has the traveller on the trip, for the camera's guidance (src/extensions/ar/index.ts `arPhase`).
nonisolated struct TrackedTrip {
    var phase: ARPhase
    /// On board: how many stops are left, the one to get off at included.
    var stopsLeft: Int?
    /// On board: when it gets there, by the live times.
    var arrival: Date?

    /// nil: the tracking has nothing to say about this journey, the camera goes by the position and the timetable itself.
    init?(_ c: ARGuidanceContext, plan: TripPlan, track: TrackState?, place: TripPlace?) {
        if track?.arrived == true { phase = .arrived; return }
        guard let at = place ?? track.map({ TripPlace(i: $0.i, kmIn: $0.kmIn) }), plan.steps.indices.contains(at.i) else { return nil }
        func ride(_ s: TripStep) -> Int? {
            c.rides.firstIndex { r in r.tripID.map { id in s.trips.contains { $0 == "\(id)|\(r.serviceDate ?? "")" } } ?? false }
        }
        let step = plan.steps[at.i]
        // it left without the traveller: its stop stays the target, the card says it has gone
        if let gone = track?.missed, plan.steps.indices.contains(gone) {
            guard let i = ride(plan.steps[gone]) else { return nil }
            phase = .board(i)
            return
        }
        if step.isRide {
            guard let i = ride(step), let track else { return nil }
            let on = track.i == at.i && !track.off && track.kmIn >= TrackTuning.boardedKm
            phase = on ? .ride(i) : .board(i)
            if on {
                stopsLeft = step.stops.dropFirst().filter { $0.km > at.kmIn + 0.05 }.count
                arrival = step.arrives.map(Date.init(timeIntervalSince1970:))
            }
        } else if step.isFinal || plan.nextRide(after: at.i) == nil {
            phase = c.destinationCoordinate == nil ? .arrived : .walk
        } else {
            guard let next = plan.nextRide(after: at.i), let i = ride(next) else { return nil }
            phase = .board(i)
        }
    }
}
