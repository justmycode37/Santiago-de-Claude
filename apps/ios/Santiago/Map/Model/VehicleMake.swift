import CoreLocation
import Foundation

/// The makes of the lines asked for so far: to find one looks through many rules, and an answer has hundreds of vehicles.
nonisolated final class VehicleMakes {
    /// What each trip got: it keeps that, also where its line's number means another train.
    private var given: [String: VehicleMake] = [:], older: [String: VehicleMake] = [:]
    private let roster: () -> VehicleRoster?

    /// - Parameter roster: asked for with the first vehicle; the app's own is read in the background until then
    init(roster: @escaping () -> VehicleRoster? = { .shared }) {
        self.roster = roster
        Task.detached(priority: .utility) { _ = VehicleRoster.shared }
    }

    /// - Parameters:
    ///   - near: where it is: some lines' numbers are given in several regions, each with trains of its own
    ///   - trip: which of a line's vehicles it is, where it has several kinds: the same one gets the same each time
    func of(
        mode: Kante_V1_Mode,
        category: String,
        operator owner: String,
        name: String,
        near: CLLocationCoordinate2D? = nil,
        trip: String = ""
    ) -> VehicleMake {
        if let m = given[trip] ?? older[trip] { return keep(m, trip) }
        return keep(VehicleMake.of(
            mode: mode, category: category, operator: owner, name: name,
            roster: roster(), near: near, trip: trip
        ), trip)
    }

    /// (those that have not been asked for while 3000 others were are forgotten)
    private func keep(_ make: VehicleMake, _ trip: String) -> VehicleMake {
        guard !trip.isEmpty, given[trip] == nil else { return make }
        if given.count >= 3000 { (older, given) = (given, [:]) }
        given[trip] = make
        return make
    }
}

/// How large a line's vehicles are (apps/web/src/live.ts `makeOf`): the parts they bend between, for drawing them true to size.
nonisolated struct VehicleMake: Hashable, Sendable, Codable {
    private enum CodingKeys: String, CodingKey {
        case parts, width, cabs, gap, rail, road, looks, facesUp, hangs
        case doorMarks = "doors", measured = "length"
    }
    /// Metres of each part, from the rear.
    var parts: [Double]
    var width: Double
    /// Driver's cabs: at the front, or at both ends.
    var cabs: Int
    /// Metres between two parts.
    var gap: Double
    var rail = true
    var road = false
    /// Metres from the rear to the middle of each door, on its right side.
    var doorMarks: [Double]?
    var doors: [Double] { doorMarks ?? [] }

    /// Which model each part is (`VehicleRoster.cars`), and whether it runs with its own rear ahead.
    struct Look: Hashable, Sendable, Codable {
        private enum CodingKeys: String, CodingKey {
            case car, model, width, height, colour, isTurned = "turned", isJoined = "joined"
        }
        var car: Int, isTurned: Bool, width: Double, height: Double, colour: UInt32 = 0xC8CACC
        /// Whether one can walk on into the next: not where two trains are coupled nose to nose, nor from an engine.
        var isJoined = true
        /// Its file and its name in there ("sbb-rabe511/end"): the map finds its picture from above by it.
        var model = ""
    }
    /// One for each of `parts`; empty: there is no model, it is drawn as a plain shape in the line's colour.
    var looks: [Look] = []
    /// A funicular's car: its model's front is the end uphill, also when it goes down.
    var facesUp = false
    /// A cabin on a rope: it stays level, however steep its way.
    var hangs = false
    /// Metres from its floor to the rope.
    var arm = 0.0

    /// Whether it goes up, by how high its rear and its front are; where the way is nearly level, as `before`.
    static func climbs(rear: Double, front: Double, length: Double,
                       before: Bool) -> Bool
    {
        abs(front - rear) < 0.03 * length ? before : front > rear
    }

    var measured: Double?
    var length: Double { measured ?? parts.reduce(0, +) + gap * Double(parts.count - 1) }

    static let longDistance: Set<String> = Rules.ask(.formation, ["fleet": "longDistance"]) ?? []

    private struct Request: Encodable {
        var line: VehicleRoster.Line, roster: Int?, at: [Double]?, trip: String
    }

    static func of(
        mode: Kante_V1_Mode, category: String, operator op: String, name: String,
        roster: VehicleRoster? = nil, near: CLLocationCoordinate2D? = nil, trip: String = ""
    ) -> VehicleMake {
        let request = Request(
            line: .init(mode: mode.rawValue, category: category, operator: op, name: name),
            roster: roster?.id, at: near.map { [$0.latitude, $0.longitude] }, trip: trip
        )
        guard var m: VehicleMake = Rules.ask(.formation, ["fleet": ["make": request]]) else {
            return VehicleMake(parts: [12], width: 2.5, cabs: 1, gap: 0, rail: false)
        }
        if mode == .cableway {
            m.arm = m.looks.first.flatMap { roster?.cars[$0.car].id }.flatMap { CablewayArm.known[$0] } ?? CablewayArm
                .plain
        }
        return m
    }
}
