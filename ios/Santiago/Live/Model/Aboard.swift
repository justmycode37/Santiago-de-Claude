import CoreLocation
import Foundation

/// The vehicle the traveller is on, to plan on from it (`aboardNow` of src/app/tracking.ts).
nonisolated struct Aboard: Sendable {
    var leg: Kante_V1_RideLeg
    /// The stop it passed last, and by their numbers in its trip that one and the next.
    var last: Kante_V1_StopCall
    var lastSeq: Int
    var nextSeq: Int
}

nonisolated extension TripFollower {
    /// The vehicle they are on: by GPS past the platform they boarded at and not yet where they get off, or, without a position good enough to
    /// tell (a tunnel, or one that may be a kilometre off), by the live times, where they may be on it (`mayRide`). nil between vehicles, off the way, and
    /// past the last stop before the one they get off at.
    func aboard(now: Double) -> Aboard? {
        let t = activeTrack(now: now)
        if t == nil, hasPosition(now: now), (taken?.accuracy ?? 0) <= T.offAcc || (startsElsewhere && track?.onRoute != true) { return nil }
        guard let p = progress(now: now), case let st = trip.steps[p.i], st.kind == .ride, trip.gotAt(st) == nil, t != nil || mayRide(p.i), t?.missed == nil, t?.arrived != true else { return nil }
        let ride = trip.rides[st.ride!]
        // (a journey planned from on board starts on the vehicle, also while that still stands at its stop)
        guard t.map({ ride.legs[0].onboard || trip.movedOff(p.i, kmIn: $0.kmIn) }) ?? (now < st.t1 ?? 0) else { return nil }
        let k = trip.stopKms(p.i).lastIndex { $0 <= p.kmIn + 0.03 } ?? 0
        // (of the line it goes as there)
        let n = ride.seqIndex.lastIndex { ($0.values.min() ?? .max) <= k } ?? 0, calls = ride.seqIndex[n].sorted { $0.key < $1.key }
        guard let next = calls.first(where: { $0.value > k && !ride.stops[$0.value].skipped }), let last = calls.last(where: { $0.value <= k }) else { return nil }
        return Aboard(leg: ride.legs[n], last: ride.stops[k], lastSeq: Int(last.key), nextSeq: Int(next.key))
    }

    /// The vehicle to go on from with another way: not one that is cancelled, nor, unless a position has shown them on it, one that leaves out the
    /// stop where they were to get on (`rideOn` of src/app/live-line.ts).
    func ridesOn(now: Double) -> Aboard? {
        guard let on = aboard(now: now), let n = trip.rides.firstIndex(where: { r in r.legs.contains { $0.tripID == on.leg.tripID && $0.serviceDate == on.leg.serviceDate } }) else { return nil }
        let trouble = trip.rides[n].trouble(aboard: riding.contains(n))
        return trouble == .cancelled || trouble == .from ? nil : on
    }

    /// Without a position: whether they may be on the ride of step `i`, or have been. Not on one that had left, by its live times, when a good position had
    /// them off the way or still at its stop (`strayed`). On one that leaves later where they can have walked to its stop by then, and on those after it.
    func mayRide(_ i: Int) -> Bool {
        guard let strayed else { return true }
        return trip.steps[...i].contains { st in
            guard st.kind == .ride, let t0 = st.t0, let stop = st.depAt?.coordinate, case let left = t0 - strayed.time / 1000, left > 0 else { return false }
            return LiveGeo.distM(strayed.coordinate, stop) <= strayed.accuracy + options.paceMps * (left + T.catchS)
        }
    }

    /// Without a position, and on no vehicle: the stop where they got off last by the live times, or are about to (`gotOffAt`).
    func gotOff(now: Double) -> Kante_V1_StopCall? {
        guard !hasPosition(now: now) else { return nil }
        return trip.steps.indices.last { i in trip.steps[i].kind == .ride && trip.steps[i].t0.map { $0 <= now } == true && mayRide(i) }.map { ride($0).to }
    }

    /// Where another way begins without a position: at that stop, or, where they can have been on no ride since, where a good position last had them.
    func startAgain(now: Double) -> (from: JourneyEnd, isByPosition: Bool)? {
        guard !hasPosition(now: now) else { return nil }
        if let stop = gotOff(now: now) { return (JourneyEnd(stop), false) }
        return strayed.map { (JourneyEnd(title: JourneyEnd.yourLocation, at: $0.coordinate), true) }
    }

    /// So many vias, from the first, look done with.
    func viasBehind(onBoard: Bool = false, now: Double) -> Int {
        var n = 0
        while isViaDone(n, onBoard: onBoard, now: now) { n += 1 }
        return n
    }
}
