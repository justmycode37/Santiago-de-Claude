import Foundation

/// What the camera needs to know of the journey that is followed.
nonisolated struct TrackedPlan {
    struct Step {
        var isRide = false
        /// The last walk, to the destination.
        var isFinal = false
        /// `tripID|serviceDate` of each trip a ride goes on as.
        var trips: [String] = []
        /// Km along the ride they are on from which the vehicle has moved off with them, and of the stops it calls at.
        var boardedKm = 0.0
        var stops: [Double] = []
        var departs: Double?
        var arrives: Double?
    }
    var steps: [Step]
    /// When it is over, by the live times.
    var end: Double

    func nextRide(after i: Int) -> Step? {
        steps.dropFirst(i + 1).first(where: \.isRide)
    }
}

extension TrackedPlan {
    init(_ f: TripFollower) {
        end = f.trip.end
        steps = f.trip.steps.enumerated().map { i, st in
            guard st.kind == .ride, let n = st.ride else { return Step(isFinal: st.isFinal) }
            let r = f.trip.rides[n], kms = f.layout.steps[i].stops
            return Step(
                isRide: true,
                trips: r.legs.map { "\($0.tripID)|\($0.serviceDate)" },
                boardedKm: f.view?.boardedKm ?? .infinity,
                stops: zip(kms, r.stops).filter { !$1.skipped }.map(\.0),
                departs: st.t0,
                arrives: st.t1
            )
        }
    }
}

/// Where the live tracking has the traveller on the trip, for the camera's guidance (apps/web/src/extensions/ar/index.ts `arPhase`).
nonisolated struct TrackedTrip {
    var phase: ARPhase
    /// On board: how many stops are left, the one to get off at included.
    var stopsLeft: Int?
    /// On board: when it gets there, by the live times.
    var arrival: Date?

    /// nil: the tracking follows another journey than `c` (or none), or has nothing to say about it; the camera goes by the position and
    /// the times itself. `now`: seconds. `waiting`: see `ARPhase.of`.
    init?(
        _ c: ARGuidanceContext,
        following journeyID: String?,
        plan: TrackedPlan,
        track: FollowWire.On?,
        place: StepPlace?,
        now: Double,
        waiting: Int? = nil
    ) {
        guard let journeyID, journeyID == c.journeyID else { return nil }
        if track?.arrived == true { phase = .arrived; return }
        if let waiting, track == nil { phase = .board(waiting); return }
        func ride(_ s: TrackedPlan.Step) -> Int? {
            c.rides
                .firstIndex { r in r.tripID.map { id in
                    s.trips.contains { $0 == "\(id)|\(r.serviceDate ?? "")" }
                } ?? false }
        }
        let last: ARPhase = c.destinationCoordinate == nil ? .arrived : .walk
        // by the times alone the trip is over: the last walk is still to be walked
        if track == nil, now > plan.end { phase = plan.steps.last?.isRide == false ? last : .arrived; return }
        guard let at = place ?? track?.place, plan.steps.indices.contains(at.i) else { return nil }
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
            else if let track { on = track.i == at.i && !track.off && track.kmIn > step.boardedKm }
            // without GPS: two minutes after it left, by the live times
            else { on = step.departs.map { now > $0 + ARPhase.boardedWithoutGPSS } ?? false }
            phase = on ? .ride(i) : .board(i)
            if on {
                stopsLeft = step.stops.dropFirst().filter { $0 > at.kmIn + 0.05 }.count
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
