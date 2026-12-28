import CoreLocation
import Foundation

/// The makes of the lines asked for so far: to find one looks through many rules, and an answer has hundreds of vehicles.
nonisolated final class VehicleMakes {
    private struct Line: Hashable { var mode: Kante_V1_Mode, category: String, owner: String, name: String,
                                        regions: Set<String>
    }
    private var known: [Line: [VehicleMake]] = [:]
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
        let roster = roster(), line = Line(
            mode: mode,
            category: category,
            owner: owner,
            name: name,
            regions: roster?.regions(near) ?? []
        )
        let all = known[line] ?? {
            let own = roster.map { r in r.names(
                mode: mode,
                category: category,
                operator: owner,
                name: name,
                in: line.regions
            ).compactMap(r.make) } ?? []
            let plain = VehicleMake.of(mode: mode, category: category, operator: owner, name: name)
            return own.isEmpty ? [plain] : own.map { m in
                var m = m
                (m.rail, m.road, m.hangs) = (plain.rail, plain.road, plain.hangs)
                if m.hangs, let car = m.looks.first?.car,
                   let id = roster?.cars[car].id { m.arm = CablewayArm.known[id] ?? plain.arm }
                m.facesUp = mode == .funicular && m.parts.count == 1
                return m
            }
        }()
        if known.count >= 500 { known = [:] }
        known[line] = all
        // (its own sum: Swift's hash is another one after each start)
        return keep(
            all[all
                .count == 1 ? 0 : Int(
                    trip.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 } >> 8
                ) %
                all.count],
            trip
        )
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
nonisolated struct VehicleMake: Hashable, Sendable {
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
    var doors: [Double] = []

    /// Which model each part is (`VehicleRoster.cars`), and whether it runs with its own rear ahead.
    struct Look: Hashable, Sendable {
        var car: Int, isTurned: Bool, width: Double, height: Double, colour: UInt32 = 0xC8CACC
        /// Whether one can walk on into the next: not where two trains are coupled nose to nose, nor from an engine.
        var isJoined = true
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

    var length: Double { parts.reduce(0, +) + gap * Double(parts.count - 1) }

    private static func articulated(_ spans: [Double], _ width: Double, _ cabs: Int,
                                    _ doors: [Double] = []) -> VehicleMake
    {
        VehicleMake(
            parts: spans.enumerated().map { i, s in s - (i > 0 ? 0.2 : 0) - (i < spans.count - 1 ? 0.2 : 0) },
            width: width,
            cabs: cabs,
            gap: 0.4,
            doors: doors
        )
    }

    private struct Fleet {
        var op: String; var lines: String?; var spans: [Double]; var width: Double; var cabs: Int; var doors: [Double] =
            []
    }

    /// Trams by operator and line (the operators' data sheets, linked in apps/web/src/live.ts).
    private static let trams: [Fleet] = [
        Fleet(
            op: "basler verkehrs-?betriebe|^BVB$",
            lines: "^(15|16)$",
            spans: [6.89, 6.62, 4.61, 6.62, 6.89],
            width: 2.3,
            cabs: 1,
            doors: [2.08, 8.49, 11.91, 19.72, 23.14, 29.55]
        ),
        Fleet(
            op: "basler verkehrs-?betriebe|^BVB$",
            spans: [6.89, 6.62, 4.61, 6.62, 4.61, 6.62, 6.89],
            width: 2.3,
            cabs: 1,
            doors: [2.08, 8.49, 11.91, 19.72, 23.14, 30.95, 34.37, 40.78]
        ),
        Fleet(
            op: "baselland transport|^BLT$",
            lines: "^19$",
            spans: [7.5, 6.74, 4.5, 6.7, 4.5, 6.74, 7.5],
            width: 2.4,
            cabs: 2
        ),
        Fleet(op: "baselland transport|^BLT$", spans: [10.155, 4.5, 7.79, 7.79, 4.5, 10.155], width: 2.3, cabs: 1),
        Fleet(
            op: "transports publics genevois|^TPG$",
            spans: [10.044, 4.278, 7.678, 7.678, 4.278, 10.044],
            width: 2.3,
            cabs: 2
        ),
        Fleet(
            op: "bernmobil|städtische verkehrsbetriebe bern",
            lines: "^6$",
            spans: [7.35, 6.82, 4.65, 4.86, 4.7, 6.82, 7.3],
            width: 2.3,
            cabs: 2
        ),
        Fleet(
            op: "bernmobil|städtische verkehrsbetriebe bern",
            spans: [6.45, 7.28, 4.14, 5.73, 4.14, 7.28, 6.43],
            width: 2.3,
            cabs: 1,
            doors: [2.2, 8.5, 11.8, 20.7, 29.0, 33.0, 38.7]
        ),
        Fleet(
            op: "^(verkehrsbetriebe zürich( info\\+)?|VBZ)$",
            lines: "^(2|4|7|11|13|14|17)$",
            spans: [7.19, 6.42, 4.61, 6.42, 4.61, 6.42, 7.19],
            width: 2.4,
            cabs: 1,
            doors: [2.3, 8.8, 11.9, 19.8, 23.1, 30.9, 34.1, 40.6]
        ),
        Fleet(
            op: "^(verkehrsbetriebe (zürich( info\\+)?|glattal)|VBZ|VBG)$",
            spans: [8.85, 6.0, 6.35, 5.95, 8.85],
            width: 2.4,
            cabs: 1
        ),
    ]
    private static let longDistance: Set<String> = [
        "IC",
        "ICE",
        "ICN",
        "IR",
        "IRE",
        "EC",
        "EN",
        "NJ",
        "TGV",
        "RJ",
        "RJX",
        "PE",
        "EXT"
    ]

    private static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(
            of: pattern,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    static func of(mode: Kante_V1_Mode, category: String, operator op: String, name: String) -> VehicleMake {
        let line = name.trimmingCharacters(in: .whitespaces).uppercased()
        if mode != .bus, line == "M1" || line == "M2", matches(op, "région lausannoise") {
            return line == "M1" ? articulated([15.5, 15.5], 2.65, 2) : articulated([15, 15], 2.5, 2)
        }
        if mode == .tram,
           let t = trams.first(where: { t in matches(op, t.op) && (t.lines.map { matches(line, $0) } ?? true) })
        {
            return articulated(t.spans, t.width, t.cabs, t.doors)
        }
        switch mode {
        case .rail: return VehicleMake(
                parts: Array(repeating: 25, count: longDistance.contains(category.uppercased()) ? 12 : 4),
                width: 2.9,
                cabs: 2,
                gap: 0.9
            )
        case .tram: return VehicleMake(parts: [9.5, 5.5, 9, 5.5, 9.5], width: 2.4, cabs: 2, gap: 0.5)
        case .metro: return VehicleMake(parts: [20, 20, 20], width: 2.7, cabs: 2, gap: 0.8)
        case .rack: return VehicleMake(parts: [24, 24], width: 2.65, cabs: 2, gap: 0.8)
        // (about the Polybahn's; two of them pass each other in loops whose tracks are 2.3 m apart)
        case .funicular: return VehicleMake(parts: [8.8], width: 2.2, cabs: 2, gap: 0)
        case .cableway: return VehicleMake(
                parts: [8],
                width: 3,
                cabs: 2,
                gap: 0,
                rail: false,
                hangs: true,
                arm: CablewayArm.plain
            )
        case .lift: return VehicleMake(parts: [1.8], width: 1.8, cabs: 2, gap: 0, rail: false, hangs: true)
        case .boat: return VehicleMake(parts: [50], width: 9, cabs: 1, gap: 0, rail: false)
        case .bus, .onDemand:
            return VehicleMake(
                parts: matches(op, "PostAuto|CarPostal|AutoPostale") ? [12] : [10.5, 7.2],
                width: 2.55,
                cabs: 1,
                gap: 0.6,
                rail: false,
                road: true
            )
        default: return VehicleMake(parts: [12], width: 2.5, cabs: 1, gap: 0.6, rail: false, road: true)
        }
    }
}
