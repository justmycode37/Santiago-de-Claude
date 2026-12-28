import Foundation

// What the engine says of a journey by the times known last (apps/web/src/said.ts, docs/journeys.md "The engine says it"): what is cancelled, left out,
// tight or missed, and when to leave. Nobody else in the app works that out. Nothing is said of a journey put together here, or of another vehicle than
// planned, until the engine has been asked.

nonisolated extension Kante_V1_JourneySaid {
    /// A change of it, or the way to the first ride, takes too long.
    var isMissed: Bool { first.level == .missed || changes.contains { $0.level == .missed } }
}

nonisolated extension Journey {
    /// It says this now: from the plan, or brought up to date.
    mutating func hear(_ said: Kante_V1_JourneySaid) {
        guard said.leave > 0 else { return }
        (api.said, engineSaid) = (said, nil)
        tellRides()
    }
    /// It says this by the place of the vehicle they are in, until the engine is heard again. (Nothing was said of it yet: nothing is now.)
    mutating func hearOwn(_ said: Kante_V1_JourneySaid) {
        guard said.leave > 0, api.hasSaid else { return }
        engineSaid = engineSaid ?? api.said
        api.said = said
        tellRides()
    }
    /// Each ride with what is said of it.
    mutating func tellRides() {
        for i in parts.indices {
            guard case .ride(var r) = parts[i] else { continue }
            r.said = api.said.rides.first { $0.firstLeg == r.leg }
            parts[i] = .ride(r)
        }
    }
    /// What was said of the ride whose first leg is `leg` is of another vehicle than the one they are on.
    mutating func unsay(leg: Int) {
        api.said.rides.removeAll { $0.firstLeg == leg }
        engineSaid?.rides.removeAll { $0.firstLeg == leg }
        tellRides()
    }

    /// What is said of the change to its ride `n` from the one before.
    func saidChange(to n: Int) -> Kante_V1_SaidChange? {
        let rides = rides
        guard n > 0, rides.indices.contains(n), rides[n - 1].said != nil, rides[n].said != nil,
              api.said.changes.indices.contains(n - 1) else { return nil }
        let change = api.said.changes[n - 1]
        return change.level == .unspecified ? nil : change
    }
    /// Its first departure is so many minutes late (less than 0: early), where the engine holds that for worth a word; else 0. Counted as the two times are shown
    /// (`lateMinutes`), as everywhere in the app.
    var saidLate: Int {
        guard let first = rides.first, first.said != nil, api.said.lateMin != 0 else { return 0 }
        let shown = first.from.lateMinutes(arrival: false)
        return shown != 0 ? shown : Int(api.said.lateMin)
    }

    /// A change of it cannot be made.
    var missedConnection: Bool { api.said.isMissed }
    /// Every ride of it runs and stops where it is to, and every change can be made, as the engine says.
    var canBeMade: Bool { !missedConnection && !rides.contains { $0.trouble() != nil } }

    /// It as the engine is asked for it again. No place and nothing measured on the phone goes with it: which trips, from which stop to which, and the times it
    /// came with, or that the engine has told since.
    func asked() -> Kante_V1_HeldJourney {
        var out = held
        var on = rides.flatMap { r in r.legs.indices.map { (leg: r.legs[$0], known: r.live[$0]) } }[...]
        for i in out.legs.indices {
            guard case .ride(var h)? = out.legs[i].kind, let (leg, known) = on.popFirst() else { continue }
            h.set(leg)
            if let trip = known.told { h.cancelled = trip.cancelled }
            if known.told != nil || known.at > .distantPast {
                let calls = known.told?.calls ?? []
                let from = calls.first { $0.seq == leg.from.seq } ?? leg.from,
                    to = calls.first { $0.seq == leg.to.seq } ?? leg.to
                if let dep = from.expectedDep { h.lastDep = dep }
                if let arr = to.expectedArr { h.lastArr = arr }
                h.lastAt = UInt32(clamping: Int(max(0, known.at.timeIntervalSince1970)))
            }
            out.legs[i].ride = h
        }
        if api.hasSaid { out.said = engineSaid ?? api.said }
        return out
    }
}

nonisolated extension Kante_V1_HeldRide {
    /// The trip it is on, and from where to where.
    mutating func set(_ leg: Kante_V1_RideLeg) {
        (tripID, serviceDate, fromSeq, toSeq, cancelled) = (
            leg.tripID,
            leg.serviceDate,
            leg.from.seq,
            leg.to.seq,
            leg.cancelled
        )
    }
}

nonisolated extension Kante_V1_HeldJourney {
    /// A journey as it was planned.
    init(_ legs: [Kante_V1_Leg]) {
        self.init()
        self.legs = legs.compactMap { leg in
            switch leg.kind {
            case .ride(let r)?:
                return .with {
                    $0.ride.set(r)
                    ($0.ride.stayOnBoard, $0.ride.onboard) = (r.stayOnBoard, r.onboard)
                    if let dep = r.from.expectedDep { $0.ride.dep = dep }
                    if let arr = r.to.expectedArr { $0.ride.arr = arr }
                }
            case .walk(let w)?:
                return .with {
                    ($0.walk.kind, $0.walk.dep, $0.walk.durationS, $0.walk.distanceM, $0.walk.door) = (
                        w.kind,
                        w.dep,
                        w.durationS,
                        w.distanceM,
                        w.hasDoor
                    )
                }
            case nil: return nil
            }
        }
    }
    /// The trips it is asked for on.
    var trips: [String] {
        legs.compactMap { if case .ride(let r)? = $0.kind { "\(r.tripID)|\(r.serviceDate)" } else { nil } }
    }
}
