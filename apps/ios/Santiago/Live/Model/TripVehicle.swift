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
    private static func passings(_ calls: [Kante_V1_StopCall]) -> [LiveWire.Passing] {
        calls.map { c in .init(
            arr: c.liveArr.map(Double.init), dep: c.liveDep.map(Double.init), seq: Int(c.seq), skipped: c.skipped
        ) }
    }
}
