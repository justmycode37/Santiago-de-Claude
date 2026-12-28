import CoreLocation
import Foundation

// Where the vehicle of a ride is, from the engine's answer for its trip (apps/web/src/live.ts `advance`, `rideKm`; apps/web/src/app/tracking.ts
// `vehicleState`, `rideGone`): the position GetTrip gives is moved on to now, going on at the pace of its dep→arr; a vehicle standing
// at a stop past its departure is moved on towards the next stop it serves, marked `stepped` (that departure was not measured). Laid
// onto the ride's line as km. Without the engine's position the ride's live stop times place it.

/// The engine's position moved on to a moment.
nonisolated struct AdvancedPosition: Sendable {
    var state: Kante_V1_PositionState
    var seq: Int
    var nextSeq: Int?
    var frac: Double
    var dep: Double?
    var arr: Double?
    var basis: Kante_V1_Basis
    var way: HopWayData?
    /// The departure was not measured: the vehicle was only moved on because its time had passed.
    var stepped = false
}

nonisolated enum TripVehicle {
    /// Where the vehicle is at `tNow` (the engine's clock, unix s), going on from the engine's position at `pos.t`: from `frac`, going
    /// on at the pace of its `dep`→`arr`.
    static func advance(_ pos: Kante_V1_Position, calls: [Kante_V1_StopCall], tNow: Double) -> AdvancedPosition? {
        func span(_ d: Double?, _ a: Double?) -> Double? {
            d != nil && a != nil && a! > d! ? a! - d! : nil
        }
        let way = pos.hasWay ? HopWayData(pos.way) : nil
        switch pos.state {
        case .between:
            let next = pos.hasNextSeq ? Int(pos.nextSeq) : calls.filter { $0.seq > pos.seq && !$0.skipped }
                .min { $0.seq < $1.seq }.map { Int($0.seq) }
            var d: Double? = pos.hasDep ? Double(pos.dep) : nil, a: Double? = pos.hasArr ? Double(pos.arr) : nil
            if d == nil || a == nil { // an older engine: time it by the calls
                d = calls.first { $0.seq == pos.seq }?.liveDep.map(Double.init)
                a = next.flatMap { n in calls.first { Int($0.seq) == n }?.liveArr.map(Double.init) }
            }
            let g = span(d, a), t0 = pos.t > 0 ? Double(pos.t) : tNow
            return AdvancedPosition(
                state: .between,
                seq: Int(pos.seq),
                nextSeq: next,
                frac: VehicleMotion.clamp01(Double(pos.frac) + (g.map { (tNow - t0) / $0 } ?? 0)),
                dep: d,
                arr: a,
                basis: pos.basis,
                way: way
            )
        case .at:
            let leave = pos.hasDep ? Double(pos.dep) : calls.first { $0.seq == pos.seq }?.liveDep.map(Double.init)
            let nc = calls.filter { $0.seq > pos.seq && !$0.skipped }.min { $0.seq < $1.seq }
            let a = nc?.liveArr.map(Double.init), g = span(leave, a)
            if let nc, let g, let leave, tNow > leave {
                return AdvancedPosition(
                    state: .between,
                    seq: Int(pos.seq),
                    nextSeq: Int(nc.seq),
                    frac: VehicleMotion.clamp01((tNow - leave) / g),
                    dep: leave,
                    arr: a,
                    basis: pos.basis,
                    way: way,
                    stepped: true
                )
            }
            return AdvancedPosition(
                state: .at,
                seq: Int(pos.seq),
                nextSeq: nil,
                frac: 0,
                dep: leave,
                arr: pos.hasArr ? Double(pos.arr) : nil,
                basis: pos.basis,
                way: way
            )
        default:
            return nil
        }
    }

    /// The leg of a ride the vehicle runs as now: the last that has begun by the live times.
    static func leg(of r: JourneyRide, now: Double) -> Int {
        r.legs.indices.dropFirst()
            .last { n in
                r.seqIndex[n][r.legs[n].from.seq].flatMap { r.stops[$0].live(arrival: false) }
                    .map { $0 <= now } ?? false
            } ??
            0
    }

    /// The position as km along the drawn ride: at a stop, or between two. nil when it is not on this part of the trip.
    static func rideKm(_ p: AdvancedPosition, ride r: JourneyRide, leg n: Int, kms: [Double]) -> VehiclePlace? {
        func stop(_ seq: Int) -> (k: Int, km: Double)? {
            r.seqIndex[n][UInt32(clamping: seq)]
                .flatMap { kms.indices.contains($0) ? (
                    $0,
                    kms[$0]
                ) : nil }
        }
        guard p.state == .at || p.state == .between, let a = stop(p.seq) else { return nil }
        if p.state == .at { return VehiclePlace(km: a.km, at: r.stops[a.k].stopName) }
        guard let b = stop(p.nextSeq ?? p.seq + 1), b.k > a.k else { return nil }
        // speeding up away from the stop and braking into the next, as the engine has it
        let t = p.dep != nil && p.arr != nil ? p.arr! - p.dep! : 0
        return VehiclePlace(
            km: a.km + (b.km - a.km) * VehicleMotion.wayShare(p.way?.motion, t, p.frac),
            from: r.stops[a.k].stopName,
            to: r.stops[b.k].stopName
        )
    }

    /// Where it is by its stop times alone: at a stop while it is due there, else between two in proportion to time.
    static func timed(_ r: JourneyRide, kms: [Double], now: Double) -> VehiclePlace? {
        let pts = zip(r.stops, kms).compactMap { c, km in
            (c.live(arrival: true) ?? c.live(arrival: false)).map { (
                km: km,
                a: $0,
                d: c.live(arrival: false) ?? $0,
                name: c.stopName
            ) }
        }
        guard pts.count >= 2, let z = pts.last, now >= pts[0].d, now <= z.a else { return nil }
        for (p, q) in zip(pts, pts.dropFirst()) {
            if now <= p.d { return VehiclePlace(km: p.km, at: p.name) }
            if now < q.a { return VehiclePlace(
                km: p.km + (q.km - p.km) * ((now - p.d) / max(1, q.a - p.d)),
                from: p.name,
                to: q.name
            ) }
        }
        return VehiclePlace(km: z.km, at: z.name)
    }

    /// Where a ride's vehicle is now, `kms`: its stops along the drawn ride. The engine's position, else its stop times.
    static func place(_ r: JourneyRide, kms: [Double],
                      now: Double) -> (place: VehiclePlace, position: AdvancedPosition?)?
    {
        let n = leg(of: r, now: now)
        if let trip = r.liveTrip(n, now: Date(timeIntervalSince1970: now)), trip.hasPosition,
           let p = advance(trip.position, calls: trip.calls, tNow: now), let place = rideKm(
               p,
               ride: r,
               leg: n,
               kms: kms
           ) { return (place, p) }
        return timed(r, kms: kms, now: now).map { ($0, nil) }
    }
}

/// Where a ride's vehicle is along the ride's line: at a stop (its name), or between two.
nonisolated struct VehiclePlace: Sendable, Equatable {
    var km: Double
    var at: String?
    var from: String?
    var to: String?
}
