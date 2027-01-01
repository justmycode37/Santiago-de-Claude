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
    private func aboard(_ x: FollowWire.Aboard) -> Aboard? {
        let r = ride(x.step)
        guard let leg = r.legs.first(where: { "\($0.tripID)|\($0.serviceDate)" == x.key }) else { return nil }
        return .init(leg: leg, last: r.stops[x.stop], lastSeq: x.lastSeq, nextSeq: x.nextSeq)
    }

    func aboard(now: Double) -> Aboard? {
        trackingView(now: now)?.onward.aboard.flatMap { aboard($0) }
    }

    func ridesOn(now: Double) -> Aboard? {
        guard let o = trackingView(now: now)?.onward, o.start == .vehicle else { return nil }
        return o.aboard.flatMap { aboard($0) }
    }

    func gotOff(now: Double) -> Kante_V1_StopCall? {
        guard let last = trackingView(now: now)?.onward.last else { return nil }
        let r = ride(last.step)
        return last.call.map { r.stops[$0] } ?? r.to
    }

    /// Where another way begins when neither a vehicle nor a position now says: at that stop, or where a good position last had them.
    func startAgain(now: Double) -> (from: JourneyEnd, isByPosition: Bool)? {
        let onward = trackingView(now: now)?.onward
        return switch onward?.start {
        case .stop: gotOff(now: now).map { (JourneyEnd($0), false) }
        case .restart: onward?.restart.map { (JourneyEnd(title: JourneyEnd.yourLocation, at: .init($0.ll)), true) }
        case .vehicle, .position, nil: nil
        }
    }

    /// So many vias, from the first, look done with.
    func viasBehind(onBoard: Bool = false, now: Double) -> Int {
        var n = 0
        while isViaDone(n, asking: .init(onBoard: onBoard), now: now) { n += 1 }
        return n
    }
}
