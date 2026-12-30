import CoreLocation
import Foundation

/// A part of a journey as the map's engine gets it: `Leg` in engine/rust/crates/map/src/transit/route.rs. A walk that was left on the way is two of one step.
nonisolated struct TransitLeg: Encodable, Equatable, Sendable {
    struct Call: Encodable, Equatable, Sendable {
        var at: [Double]
        /// Its station, and the platform with the word for it.
        var name, id, platform, noun: String
    }
    /// A walk changes its level here.
    struct Change: Encodable, Equatable, Sendable {
        var at: [Double], from, to: Float
        /// Of shared/map-glyphs.json.
        var way: String
        /// What VoiceOver says.
        var spoken: String
    }
    /// Between two points of the way there is a roof; `under`: in an underpass.
    struct Cover: Encodable, Equatable, Sendable {
        var from, to: Int, under: Bool
        func encode(to encoder: any Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(from)
            try c.encode(to)
            try c.encode(under)
        }
    }

    var step: Int
    var kind = "walk"
    var path: [[Double]] = []
    var color: UInt32?
    var calls: [Call] = []
    /// The way is only a guess: all of it, or up to one point and from another on.
    var approx = false, approxStart: Int?, approxEnd: Int?
    var levels: [Float?] = []
    var covered: [Cover] = [], changes: [Change] = []
    var door: [Double]?
    /// Where a ride is under the ground, in shares of its length on the map.
    var tunnels: [[Double]] = []
    /// Stretches, by their first and last point, on a level of a station that is not the one looked at.
    var raised: [[Int]] = []
    /// It is not known yet which tracks it goes on.
    var waiting = false
    /// It starts where the traveller was, not at the ride before.
    var detached = false

    /// Of a walk: the station level at each point (`JourneyMapParts.Line.levels`); not the engine's.
    var floors: [Double] = []
    /// What stops there; not the engine's.
    var mode: LineMode?

    private enum CodingKeys: String, CodingKey {
        case step, kind, path, color, calls, approx, approxStart, approxEnd, levels, covered, changes, door, tunnels,
             raised, waiting, detached
    }

    init(step: Int, kind: String = "walk", path: [CLLocationCoordinate2D], floors: [Double] = []) {
        (self.step, self.kind, self.path, self.floors) = (step, kind, path.map(\.pair), floors)
    }

    init(_ r: JourneyRide, step: Int, way: [CLLocationCoordinate2D], color: UInt32) {
        self.init(step: step, kind: "ride", path: way)
        (self.color, mode) = (color, r.line.mode)
        let noun = QuayText.noun(for: r.line)
        calls = r.stops.filter { !$0.quay.pos.coordinate.isZeroCoordinate }.map { s in
            let label = QuayText.label(s).map { QuayText.split($0).num } ?? ""
            return Call(
                at: s.quay.pos.coordinate.pair,
                name: s.stopName,
                id: s.quay.stationID,
                platform: label,
                noun: label.isEmpty ? "" : noun
            )
        }
    }

    init(_ w: Kante_V1_Walk, step: Int, way: [CLLocationCoordinate2D], floors: [Double]) {
        self.init(step: step, path: way, floors: floors)
        approx = w.approximate
        approxStart = w.hasApproxStart ? Int(w.approxStart) : nil
        approxEnd = w.hasApproxEnd ? Int(w.approxEnd) : nil
        levels = w.levels.map { $0.hasLevel ? $0.level : nil }
        covered = w.covered.map { Cover(from: Int($0.from), to: Int($0.to), under: $0.kind == .underpass) }
        changes = w.steps.compactMap { s in
            guard s.hasLevel, s.hasToLevel, s.level != s.toLevel, way.indices.contains(Int(s.from)),
                  let way = Way(s.kind) else { return nil }
            return Change(
                at: path[Int(s.from)],
                from: s.level,
                to: s.toLevel,
                way: way.rawValue,
                spoken: way.spoken(up: s.toLevel > s.level, to: QuayText.level(s.toLevel))
            )
        }
        if w.kind == .egress || w.kind == .direct, w.hasDoor { door = w.door.pos.coordinate.pair }
    }

    private enum Way: String {
        case stairs, escalator, lift, ramp
        init?(_ k: Kante_V1_WalkStepKind) {
            switch k {
            case .stairsUp, .stairsDown: self = .stairs
            case .escalatorUp, .escalatorDown: self = .escalator
            case .lift: self = .lift
            case .rampUp, .rampDown: self = .ramp
            default: return nil
            }
        }
        func spoken(up: Bool, to level: String) -> String {
            let way = switch self {
            case .stairs: String(localized: "Stairs")
            case .escalator: String(localized: "Escalator")
            case .lift: String(localized: "Lift")
            case .ramp: String(localized: "Ramp")
            }
            let floor = SignedNumber.spoken(level)
            return up ? String(localized: "\(way) up to level \(floor)") :
                String(localized: "\(way) down to level \(floor)")
        }
    }
}
