import CoreLocation
import Foundation

// Where the vehicle of a ride is, from the engine's answer for its trip (src/live.ts `advance`, `rideKm`; src/app/tracking.ts
// `vehicleState`, `rideGone`): the position GetTrip gives is moved on to now, going on at the pace of its dep→arr; a vehicle standing
// at a stop past its departure is moved on towards the next stop it serves, marked `stepped` (that departure was not measured). Laid
// onto the ride's line as km. Without the engine's position the ride's live stop times place it.

/// An engine trip answer and when it came.
nonisolated struct FetchedTrip: Sendable {
    var trip: Kante_V1_Trip
    /// Unix seconds, on this device's clock.
    var at: Double
}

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
    /// An answer for a trip counts while it is recent (100 s).
    static let freshS = 100.0

    /// Where the vehicle is at `tNow` (the engine's clock, unix s), going on from the engine's position at `pos.t`: from `frac`, going
    /// on at the pace of its `dep`→`arr`.
    static func advance(_ pos: Kante_V1_Position, calls: [Kante_V1_StopCall], tNow: Double) -> AdvancedPosition? {
        func span(_ d: Double?, _ a: Double?) -> Double? { d != nil && a != nil && a! > d! ? a! - d! : nil }
        let way = pos.hasWay ? HopWayData(pos.way) : nil
        switch pos.state {
        case .between:
            let next = pos.hasNextSeq ? Int(pos.nextSeq) : calls.filter { $0.seq > pos.seq && !$0.skipped }.min { $0.seq < $1.seq }.map { Int($0.seq) }
            var d: Double? = pos.hasDep ? Double(pos.dep) : nil, a: Double? = pos.hasArr ? Double(pos.arr) : nil
            if d == nil || a == nil { // an older engine: time it by the calls
                d = calls.first { $0.seq == pos.seq }?.liveDep.map(Double.init)
                a = next.flatMap { n in calls.first { Int($0.seq) == n }?.liveArr.map(Double.init) }
            }
            let g = span(d, a), t0 = pos.t > 0 ? Double(pos.t) : tNow
            return AdvancedPosition(state: .between, seq: Int(pos.seq), nextSeq: next, frac: VehicleMotion.clamp01(Double(pos.frac) + (g.map { (tNow - t0) / $0 } ?? 0)),
                                    dep: d, arr: a, basis: pos.basis, way: way)
        case .at:
            let leave = pos.hasDep ? Double(pos.dep) : calls.first { $0.seq == pos.seq }?.liveDep.map(Double.init)
            let nc = calls.filter { $0.seq > pos.seq && !$0.skipped }.min { $0.seq < $1.seq }
            let a = nc?.liveArr.map(Double.init), g = span(leave, a)
            if let nc, let g, let leave, tNow > leave {
                return AdvancedPosition(state: .between, seq: Int(pos.seq), nextSeq: Int(nc.seq), frac: VehicleMotion.clamp01((tNow - leave) / g),
                                        dep: leave, arr: a, basis: pos.basis, way: way, stepped: true)
            }
            return AdvancedPosition(state: .at, seq: Int(pos.seq), nextSeq: nil, frac: 0, dep: leave, arr: pos.hasArr ? Double(pos.arr) : nil, basis: pos.basis, way: way)
        default:
            return nil
        }
    }

    /// The ride's stop for a trip's call seq.
    private static func stop(of step: TripStep, trip: String, seq: Int) -> (index: Int, stop: TripStop)? {
        step.stops.enumerated().first { _, s in (s.depTrip == trip && s.depSeq == seq) || (s.arrTrip == trip && s.arrSeq == seq) }.map { ($0.offset, $0.element) }
    }

    /// The position as km along the drawn ride: at a stop (its name), or between two. nil when it is not on this part of the trip.
    static func rideKm(_ p: AdvancedPosition, step: TripStep, trip key: String) -> VehiclePlace? {
        guard p.state == .at || p.state == .between, let a = stop(of: step, trip: key, seq: p.seq) else { return nil }
        if p.state == .at { return VehiclePlace(km: a.stop.km, at: a.stop.name, from: nil, to: nil) }
        guard let b = stop(of: step, trip: key, seq: p.nextSeq ?? p.seq + 1), b.index > a.index else { return nil }
        // speeding up away from the stop and braking into the next, as the engine has it (its `motion`)
        let t = p.dep != nil && p.arr != nil ? p.arr! - p.dep! : 0
        return VehiclePlace(km: a.stop.km + (b.stop.km - a.stop.km) * VehicleMotion.wayShare(p.way?.motion, t, p.frac), at: nil, from: a.stop.name, to: b.stop.name)
    }

    /// The trip a ride is on now: the last of the trips it goes on as that has left the stop where it begins (by the live times).
    static func currentTrip(_ step: TripStep, now: Double) -> String? {
        var n = 0
        for x in 1..<max(1, step.trips.count) {
            if let s = step.stops.first(where: { $0.depTrip == step.trips[x] }), let t = s.dep, now >= t { n = x }
        }
        return step.trips.isEmpty ? nil : step.trips[n]
    }

    /// An answer for the ride's trip: recent, and (unless `anyState`) with live data.
    static func fresh(_ f: FetchedTrip?, now: Double, anyState: Bool = false) -> Kante_V1_Trip? {
        guard let f, now - f.at <= freshS else { return nil }
        return anyState || LiveText.isLive(f.trip.liveInfo) ? f.trip : nil
    }

    /// Where a ride's vehicle is now: the engine's position (timed from measured stops, forecasts or on-board reports), laid onto the
    /// drawn ride, else the ride's live stop times (`TripPlan.timedVehicle`).
    static func place(_ step: TripStep, plan: TripPlan, trips: [String: FetchedTrip], now: Double, engineNow: Double) -> (place: VehiclePlace, position: AdvancedPosition?, trip: Kante_V1_Trip?)? {
        if let key = currentTrip(step, now: now), let trip = fresh(trips[key], now: now), trip.hasPosition,
           let p = advance(trip.position, calls: trip.calls, tNow: engineNow), let place = rideKm(p, step: step, trip: key) {
            return (place, p, trip)
        }
        return plan.timedVehicle(step, now: now).map { ($0, nil, nil) }
    }

    /// Has a ride left where you board it, by the live data? true: its departure there was measured, or the vehicle was measured at a
    /// stop after it; false: nothing measured says so (its time may simply have passed: a late train the live data does not know is
    /// late yet).
    static func gone(_ step: TripStep, trips: [String: FetchedTrip], now: Double) -> Bool {
        guard let key = step.trips.first, let trip = fresh(trips[key], now: now, anyState: true), let seq = step.stops.first?.depSeq,
              trip.liveInfo.hasObservedSeq else { return false }
        return Int(trip.liveInfo.observedSeq) > seq || LiveText.depMeasured(trip.liveInfo, seq: UInt32(seq))
    }

    /// The engine has a forecast for the ride's departure (not only the timetable).
    static func hasForecast(_ step: TripStep, trips: [String: FetchedTrip], now: Double) -> Bool {
        guard let first = step.stops.first, first.live else { return false }
        return step.trips.first.flatMap { fresh(trips[$0], now: now) } != nil
    }
}
