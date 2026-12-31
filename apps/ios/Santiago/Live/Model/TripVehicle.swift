import CoreLocation
import Foundation

// Where the vehicle of a ride is: the shared rules' answer (engine/rust/crates/rules/src/live/vehicle.rs) with the names of its stops.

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
    /// Where the vehicle is at `tNow` (the engine's clock, unix s). nil: it has not set out, or has ended.
    static func advance(_ pos: Kante_V1_Position, calls: [Kante_V1_StopCall], tNow: Double) -> AdvancedPosition? {
        guard let p = LiveWire.advance(.init(calls: passings(calls), now: tNow, position: input(pos))),
              let state = Kante_V1_PositionState(rawValue: p.state) else { return nil }
        return AdvancedPosition(
            state: state, seq: p.seq, nextSeq: p.nextSeq, frac: p.frac, dep: p.dep, arr: p.arr, basis: pos.basis,
            way: pos.hasWay ? HopWayData(pos.way) : nil, stepped: p.stepped
        )
    }

    /// The leg of a ride the vehicle runs as now.
    static func leg(of r: JourneyRide, now: Double) -> Int {
        guard r.legs.count > 1 else { return 0 }
        let starts = r.legs.indices.map { n in first(n, of: r).flatMap { r.stops[$0].live(arrival: false) } }
        return LiveWire.riding(.init(now: now, starts: starts)) ?? 0
    }

    /// Where a ride's vehicle is now, `kms`: its stops along the drawn ride.
    static func place(_ r: JourneyRide, kms: [Double], now: Double) -> VehiclePlace? {
        let stops = zip(r.stops, kms).map { c, km in
            LiveWire.Halt(arr: c.live(arrival: true), dep: c.live(arrival: false), km: km, skipped: c.skipped)
        }
        let legs = r.legs.indices.map { n in
            let live = r.live[n], trip = live.trip.flatMap { $0.hasPosition ? $0 : nil }
            return LiveWire.Run(
                age: now - live.at.timeIntervalSince1970,
                calls: trip.map { passings($0.calls) { r.seqIndex[n][$0] } } ?? [],
                first: first(n, of: r),
                live: trip?.isLive == true,
                position: trip.map { input($0.position) }
            )
        }
        guard let p = LiveWire.vehicle(.init(legs: legs, now: now, stops: stops)) else { return nil }
        func name(_ k: Int?) -> String? {
            k.map { r.stops[$0].stopName }
        }
        return VehiclePlace(km: p.km, at: name(p.at), from: name(p.from), to: name(p.to), isMeasured: p.engine != nil)
    }

    private static func first(_ n: Int, of r: JourneyRide) -> Int? {
        r.seqIndex[n][r.legs[n].from.seq]
    }
    private static func input(_ p: Kante_V1_Position) -> LiveWire.Position {
        .init(
            arr: p.hasArr ? Double(p.arr) : nil, dep: p.hasDep ? Double(p.dep) : nil, frac: Double(p.frac),
            motion: p.hasWay && p.way.hasMotion ? .init(
                accel: Double(p.way.motion.accel), brake: Double(p.way.motion.brake),
                cruise: Double(p.way.motion.cruise), lenM: Double(p.way.motion.lenM)
            ) : nil,
            nextSeq: p.hasNextSeq ? Int(p.nextSeq) : nil, seq: Int(p.seq), state: p.state.rawValue, t: Double(p.t)
        )
    }
    /// - Parameter stop: which of the ride's stops has that number
    private static func passings(_ calls: [Kante_V1_StopCall],
                                 stop: (UInt32) -> Int? = { _ in nil }) -> [LiveWire.Passing]
    {
        calls.map { c in .init(
            arr: c.liveArr.map(Double.init), dep: c.liveDep.map(Double.init), seq: Int(c.seq), skipped: c.skipped,
            stop: stop(c.seq)
        ) }
    }
}

/// Where a ride's vehicle is along the ride's line: at a stop (its name), or between two.
nonisolated struct VehiclePlace: Sendable, Equatable {
    var km: Double
    var at: String?
    var from: String?
    var to: String?
    /// By the engine's position, not only by the stop times.
    var isMeasured = false
}
