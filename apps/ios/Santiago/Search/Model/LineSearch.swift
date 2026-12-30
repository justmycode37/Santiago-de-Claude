import Foundation

/// "Bus 10", "S1", "IC 8" typed into the search: the line's vehicles that are on the way nearby (apps/web/src/live.ts `lineQuery`,
/// `groupLines`; the rows of apps/web/src/app/search-pins.ts).
nonisolated enum LineSearch {
    enum Mode: String, Codable, Sendable { case tram, bus, rail, boat }

    struct Query: Codable, Equatable, Sendable {
        enum CodingKeys: String, CodingKey { case mode, category = "cat", number = "num" }
        var mode: Mode?
        var category: String
        var number: String
    }

    /// The vehicles of one line, the nearest first.
    struct Group: Identifiable, Sendable {
        var id: String
        var line: Kante_V1_Line
        var vehicles: [Kante_V1_Vehicle] = []
        /// Its two most frequent destinations.
        var headsigns: [String] = []
        var nearestKm = Double.infinity
        /// The part of the map it was found in.
        var box = GeoBox(west: 0, south: 0, east: 0, north: 0)

        /// "Bus 10", "S 1", "IC 8".
        var title: String {
            let s = ShownLine(line, to: ""), label = s.label
            switch s.mode {
            case .train: return label
            case .tram: return String(localized: "Tram \(label)")
            case .boat: return String(localized: "Boat \(label)")
            case .cable: return String(localized: "Cable car \(label)")
            default: return String(localized: "Bus \(label)")
            }
        }

        /// "to Wabern · to Wankdorf · 3 on the way nearby"
        var subtitle: String {
            let where_ = headsigns.map { String(localized: "to \($0)") }.joined(separator: " · ")
            let away = Distance.engine(nearestKm * 1000)
            let many = vehicles
                .count == 1 ? String(localized: "1 on the way, \(Distance.shown(kept: away) ?? away) away") :
                String(localized: "\(vehicles.count) on the way nearby")
            return where_.isEmpty ? many : "\(where_) · \(many)"
        }
    }

    private static func ask<T: Decodable>(_ event: String, _ input: some Encodable) -> T? {
        Rules.ask(.searchIntent, ["lines": [event: input]])
    }

    struct Windows: Decodable {
        var boxes: [[Double]], limit: Int, delay: Int, refresh: Double, cache: Double
    }

    static func windows(_ p: LatLon) -> Windows? {
        ask("windows", [p.lon, p.lat])
    }

    static var maxRows: Int { windows(LatLon(lat: 0, lon: 0))?.limit ?? 0 }

    private static func box(_ b: [Double]) -> GeoBox {
        GeoBox(west: b[0], south: b[1], east: b[2], north: b[3])
    }

    static func box(around p: LatLon, _ i: Int) -> GeoBox {
        box(windows(p)!.boxes[i])
    }

    static func query(_ text: String) -> Query? {
        ask("parse", text)
    }

    private struct Row: Encodable {
        var mode: Int, category: String, name: String, `operator`: String
        var point: [Double]?, trip: String, date: String, sign: String
        init(_ line: Kante_V1_Line, vehicle: Kante_V1_Vehicle? = nil) {
            mode = line.mode.rawValue
            category = line.category
            name = line.name
            self.operator = line.operator
            trip = vehicle?.tripID ?? ""
            date = vehicle?.serviceDate ?? ""
            sign = vehicle?.headsign ?? ""
            if let v = vehicle {
                let p = LatLon((v.hasPoint ? v.point : v.from).coordinate)
                point = [p.lon, p.lat]
            }
        }
    }

    static func matches(_ q: Query, _ line: Kante_V1_Line) -> Bool {
        struct Test: Encodable { var q: Query, row: Row }
        return ask("matches", Test(q: q, row: Row(line))) ?? false
    }

    /// What makes two vehicles run on the same line (`Group.id`).
    static func key(_ line: Kante_V1_Line) -> String {
        LineColors.show(LineRequest(line)).key
    }

    /// The lines the vehicles belong to that the text names, the nearest first.
    static func groups(_ q: Query, _ vehicles: [Kante_V1_Vehicle], from: LatLon) -> [Group] {
        struct Input: Encodable { var q: Query, from: [Double], rows: [Row] }
        struct Result: Decodable { var indices: [Int], headsigns: [String], nearestKm: Double }
        let source = vehicles.filter(\.hasLine)
        let input = Input(q: q, from: [from.lon, from.lat], rows: source.map { Row($0.line, vehicle: $0) })
        let results: [Result] = ask("groups", input) ?? []
        return results.map { group in
            let line = source[group.indices[0]].line
            return Group(id: key(line), line: line, vehicles: group.indices.map { source[$0] },
                         headsigns: group.headsigns, nearestKm: group.nearestKm)
        }
    }

    /// The rows for a text: the lines of that name on the way around `from`, looked for further out when none is near. `ask`
    /// gives the vehicles in a box; nil when they cannot be had.
    static func find(_ q: Query, from: LatLon, ask: (GeoBox) async -> [Kante_V1_Vehicle]?) async -> [Group] {
        guard let plan = windows(from) else { return [] }
        for bounds in plan.boxes {
            let box = Self.box(bounds)
            guard let vehicles = await ask(box) else { return [] }
            let found = groups(q, vehicles, from: from)
            if !found.isEmpty { return found.map { var g = $0; g.box = box; return g } }
        }
        return []
    }
}

nonisolated extension GeoBox {
    /// To a hundredth of a degree, so the same part of the map asks for the same answer.
    var rounded: GeoBox {
        func r(_ x: Double) -> Double {
            (x * 100 + 0.5).rounded(.down) / 100
        }
        return GeoBox(west: r(west), south: r(south), east: r(east), north: r(north))
    }

    var bbox: Kante_V1_BBox {
        var b = Kante_V1_BBox()
        b.southWest = Kante_V1_Coord(LatLon(lat: south, lon: west).coordinate)
        b.northEast = Kante_V1_Coord(LatLon(lat: north, lon: east).coordinate)
        return b
    }
}
