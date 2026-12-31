import CoreLocation
import Foundation
import SwiftProtobuf

/// A part of a journey as the map's engine gets it: `Leg` in engine/rust/crates/map/src/transit/route.rs. It is told as the planner's own records, and the engine
/// makes its way, colour, stops, platforms, levels and tunnels of them. A walk that was left on the way is two of one step.
nonisolated struct TransitLeg: Encodable, Equatable, Sendable {
    /// The legs the vehicle goes on as, and the stops as they are today: `kante.v1.RideLeg` and `StopCall`.
    struct Ride: Encodable, Equatable, Sendable { var legs, stops: [Data] }

    var step: Int
    var kind = "walk"
    var ride: Ride?
    /// `kante.v1.Walk`
    var walk: Data?
    /// Where it goes. The engine reads it from the records, unless it is another one than planned.
    var path: [[Double]] = [], isOwnWay = false
    /// Of one laid on surveyed tracks, for each point whether what leads to it is in a tunnel (1), on a bridge (2) or neither (0): they are not where the map's tunnels are.
    var bores: [Int]?
    /// Stretches, by their first and last point, on a level of a station that is not the one looked at.
    var raised: [[Int]] = []
    /// It is not known yet which tracks it goes on.
    var waiting = false
    /// It starts where the traveller was, not at the ride before.
    var detached = false

    // For the levels of a station and the world in 3D; not the engine's:
    /// Of a walk: the station level at each point (`JourneyMapParts.Line.levels`).
    var floors: [Double] = []
    /// Where a ride stops, and at which platform.
    struct Call: Equatable, Sendable { var at: [Double], platform: String }
    var calls: [Call] = []
    /// What stops there.
    var mode: LineMode?

    private enum CodingKeys: String, CodingKey { case step, kind, ride, walk, path, bores, raised, waiting, detached }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(step, forKey: .step)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(ride, forKey: .ride)
        try c.encodeIfPresent(walk, forKey: .walk)
        if isOwnWay {
            try c.encode(path, forKey: .path)
            try c.encodeIfPresent(bores, forKey: .bores)
        }
        try c.encode(raised, forKey: .raised)
        try c.encode(waiting, forKey: .waiting)
        try c.encode(detached, forKey: .detached)
    }

    /// A way of which nothing else is known.
    init(step: Int, kind: String = "walk", path: [CLLocationCoordinate2D], floors: [Double] = []) {
        (self.step, self.kind, self.path, self.floors) = (step, kind, path.map(\.pair), floors)
        isOwnWay = true
    }

    /// - Parameter isLed: over other tracks than the planner's (`TrackWays`)
    init(_ r: JourneyRide, step: Int, way: [CLLocationCoordinate2D], bores: [Int]? = nil, isLed: Bool) {
        self.init(step: step, kind: "ride", path: way)
        (isOwnWay, mode, self.bores) = (isLed, r.line.mode, bores)
        ride = Ride(legs: r.legs.compactMap(Self.record), stops: r.stops.compactMap(Self.record))
        calls = r.stops.filter { !$0.quay.pos.coordinate.isZeroCoordinate }.map { s in
            Call(at: s.quay.pos.coordinate.pair, platform: QuayText.label(s).map { QuayText.split($0).num } ?? "")
        }
    }

    /// - Parameter isMoved: it goes another way than its record says
    init(_ w: Kante_V1_Walk, step: Int, way: [CLLocationCoordinate2D], floors: [Double], isMoved: Bool = false) {
        self.init(step: step, path: way, floors: floors)
        (isOwnWay, walk) = (isMoved, Self.record(w))
    }

    private static func record(_ message: some SwiftProtobuf.Message) -> Data? {
        try? message.serializedData()
    }
}

/// The engine's words, in the app's language: `Words` in engine/rust/crates/map/src/transit/trip.rs.
nonisolated struct TransitWords: Encodable, Equatable, Sendable {
    var platform = QuayText.Kind.platform.word, bay = QuayText.Kind.bay.word, pier = QuayText.Kind.pier.word
    var stairs = String(localized: "Stairs"), escalator = String(localized: "Escalator"),
        lift = String(localized: "Lift"), ramp = String(localized: "Ramp")
    /// What VoiceOver says where a walk changes its level. The engine puts in what stands in braces.
    var up = String(localized: "\(Gap.way) up to level \(Gap.level)"),
        down = String(localized: "\(Gap.way) down to level \(Gap.level)")
    private enum Gap { static let way = "{way}", level = "{level}" }
}

/// The journey's lines as the engine has them for a ground of the app's own, the world in 3D: `Laid` in engine/rust/crates/map/src/transit/route.rs. Which there are,
/// where one looks different from the next, their colours, widths, dots and tunnels are the engine's to choose, as on the flat map; the world knows how high they lie.
nonisolated struct TransitLines: Decodable, Equatable, Sendable {
    struct Look: Decodable, Equatable, Sendable {
        /// edge, line or roof.
        var part: String
        /// On the light map and on the dark one; nil: it is not there.
        var colors: [UInt32?]
        /// Zooms with the points of the screen it has there.
        var width: [[Double]]
        var dash: [Double]?
        var round: Bool
        var strength, order: Double
    }
    struct Line: Decodable, Equatable, Sendable {
        /// Which of the told legs it is a piece of, and from which to which point of that.
        var leg, from, to: Int
        /// Instead of that a short way of its own, before the leg (`to` is 0) or after it.
        var join: [[Double]]?
        /// Shares of the whole leg's length on the map.
        var tunnels: [[Double]]
        /// The lowest first.
        var looks: [Look]
    }
    /// How strong they are behind the traveller.
    var past: Double
    var lines: [Line]
}

nonisolated extension CLLocationCoordinate2D {
    /// Longitude, latitude, as the engine has places.
    var pair: [Double] { [longitude, latitude] }
    init(pair: [Double]) {
        self.init(latitude: pair[1], longitude: pair[0])
    }
}
