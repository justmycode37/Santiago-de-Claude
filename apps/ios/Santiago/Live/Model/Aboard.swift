import CoreLocation
import Foundation

/// The vehicle the traveller is on, to plan on from it (`aboardNow` of apps/web/src/app/tracking.ts).
nonisolated struct Aboard: Sendable {
    var leg: Kante_V1_RideLeg
    /// The stop it passed last, and by their numbers in its trip that one and the next.
    var last: Kante_V1_StopCall
    var lastSeq: Int
    var nextSeq: Int
}

nonisolated extension TripFollower {
    private func aboard(_ x: Onward.Ride) -> Aboard {
        let r = ride(x.step)
        return .init(leg: r.legs[x.leg], last: r.stops[x.stop], lastSeq: x.lastSeq, nextSeq: x.nextSeq)
    }

    func aboard(now: Double) -> Aboard? {
        trackingView(now: now)?.onward.aboard.map { aboard($0) }
    }

    func ridesOn(now: Double) -> Aboard? {
        guard let x = trackingView(now: now)?.onward.aboard, x.runs else { return nil }
        return aboard(x)
    }

    func gotOff(now: Double) -> Kante_V1_StopCall? {
        guard let last = trackingView(now: now)?.onward.last else { return nil }
        let r = ride(last[0]!)
        return last[1].map { r.stops[$0] } ?? r.to
    }

    /// Where another way begins without a position: at that stop, or, where they can have been on no ride since, where a good position last had them.
    func startAgain(now: Double) -> (from: JourneyEnd, isByPosition: Bool)? {
        guard !hasPosition(now: now) else { return nil }
        if let stop = gotOff(now: now) { return (JourneyEnd(stop), false) }
        // (or had them on a ride that was cancelled since, or at its stop)
        return (strayed ?? lastOnWay).map { (JourneyEnd(title: JourneyEnd.yourLocation, at: $0.coordinate), true) }
    }

    /// So many vias, from the first, look done with.
    func viasBehind(onBoard: Bool = false, now: Double) -> Int {
        var n = 0
        while isViaDone(n, onBoard: onBoard, now: now) { n += 1 }
        return n
    }
}
