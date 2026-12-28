import Foundation

/// "Bus 10", "S1", "IC 8" typed into the search: the line's vehicles that are on the way nearby (apps/web/src/live.ts `lineQuery`,
/// `groupLines`; the rows of apps/web/src/app/search-pins.ts).
nonisolated enum LineSearch {
    enum Mode: Sendable { case tram, bus, rail, boat }

    struct Query: Equatable, Sendable {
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
            let s = LineSearch.shown(line), label = LineColors.label(category: s.category, number: s.number)
            switch LineColors.categoryMode(s.category) {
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

    /// Looked for in this box around the middle first, then in the wider one (degrees either way); this many rows at most.
    static let boxes: [(lon: Double, lat: Double)] = [(0.06, 0.04), (0.3, 0.2)]
    static let maxRows = 4

    static func box(around p: LatLon, _ i: Int) -> GeoBox {
        GeoBox(
            west: p.lon - boxes[i].lon,
            south: p.lat - boxes[i].lat,
            east: p.lon + boxes[i].lon,
            north: p.lat + boxes[i].lat
        )
    }

    // MARK: What is typed

    private static let form = Rx(#"^(?:([a-z-]+)\.?\s+)?([a-z-]*?)\s*-?\s*([0-9]{1,4}[a-z]?)\z"#),
                       short = Rx(#"^[a-z]{1,4}\z"#)
    private static let modeWords: [(Rx, Mode?)] = [
        (Rx(#"^(tram|tramway|strassenbahn|trambahn)\z"#), .tram), (Rx(#"^(bus|autobus|postauto|car|postbus)\z"#), .bus),
        (Rx(#"^(train|zug|s-?bahn|bahn|treno)\z"#), .rail), (Rx(#"^(boat|ship|schiff|bateau|battello)\z"#), .boat),
        (Rx(#"^(line|linie|ligne|linea|nr|no|number|nummer)\z"#), nil),
    ]
    private static let modeLetters: [String: Mode] = ["t": .tram, "b": .bus]

    /// The line a text names; nil for anything else ("Kramgasse 9", "3011").
    static func query(_ text: String) -> Query? {
        guard let m = form.exec(Folding.fold(text)), let number = m[3] else { return nil }
        let before = m[1], own = m[2] ?? ""
        let word = modeWords.first { $0.0.test(before ?? own) }
        if let before, word == nil, !own.isEmpty || !short.test(before) { return nil }
        var mode = word?.1
        var category = before != nil && word == nil ? before! : word != nil && before == nil ? "" : own
        if !category.isEmpty, !short.test(category) { return nil }
        if let letter = modeLetters[category], mode == nil || mode == letter { (mode, category) = (letter, "") }
        if category.isEmpty, mode == nil, number.count > 3 { return nil }
        return Query(mode: mode, category: category, number: withoutZeros(number))
    }

    // MARK: Lines

    private static func withoutZeros(_ s: String) -> String {
        let rest = s.drop { $0 == "0" }
        return rest.first?.isNumber == true ? String(rest) : s.hasSuffix("0") && rest.isEmpty ? "0" : s
    }

    private static func mode(_ m: Kante_V1_Mode) -> Mode? {
        switch m {
        case .tram, .metro: return .tram
        case .bus, .onDemand: return .bus
        case .rail: return .rail
        case .boat: return .boat
        default: return nil
        }
    }

    /// The category and number a line is shown by: its own, or its mode's plain one where its own says another mode.
    static func shown(_ line: Kante_V1_Line) -> (category: String, number: String) {
        let own = line.category, says = LineColors.categoryMode(own)
        let category: String
        switch line.mode {
        case .unspecified: category = own
        case .rail: category = says == .train ? own : "R"
        case .tram, .metro: category = says == .tram ? own : "T"
        case .boat: category = says == .boat ? own : "BAT"
        case .bus, .onDemand: category = says == .bus ? own : "B"
        default: category = says == .cable ? own : "FUN"
        }
        var number = line.name
        if !category.isEmpty, category == own, number.uppercased().hasPrefix(category.uppercased()) {
            number = String(number.dropFirst(category.count)).trimmingCharacters(in: .whitespaces)
        }
        return (category, number.isEmpty ? line.name : number)
    }

    private static let plainCategories: Set<String> = ["", "b", "t", "bus", "tram", "nfb", "nft"]

    static func matches(_ q: Query, _ line: Kante_V1_Line) -> Bool {
        if let m = q.mode, mode(line.mode) != m { return false }
        let s = shown(line), category = Folding.plain(s.category), number = withoutZeros(Folding.plain(s.number)),
            name = Folding.plain(line.name)
        if q.category
            .isEmpty
        {
            return number == q.number && (name == q.number || plainCategories.contains(category) || q.mode != nil)
        }
        return (category == q.category && number == q.number) || name == q.category + q.number
    }

    /// What makes two vehicles run on the same line (`Group.id`).
    static func key(_ line: Kante_V1_Line) -> String {
        [
            String(line.mode.rawValue),
            Folding.plain(line.category),
            Folding.plain(line.name),
            line.operator
        ].joined(separator: "|")
    }

    /// The lines the vehicles belong to that the text names, the nearest first.
    static func groups(_ q: Query, _ vehicles: [Kante_V1_Vehicle], from: LatLon) -> [Group] {
        var found: [String: Group] = [:], order: [String] = []
        for v in vehicles where v.hasLine && matches(q, v.line) {
            let key = key(v.line)
            if found[key] == nil { found[key] = Group(id: key, line: v.line); order.append(key) }
            found[key]!.vehicles.append(v)
        }
        return order.map { key in
            var g = found[key]!
            let near = g.vehicles.map { v in (from.km(to: LatLon((v.hasPoint ? v.point : v.from).coordinate)), v) }
                .stableSorted { $0.0 < $1.0 }
            g.vehicles = near.map(\.1)
            g.nearestKm = near[0].0
            var counts: [(String, Int)] = []
            for v in g.vehicles where !v.headsign.isEmpty {
                if let i = counts.firstIndex(where: { $0.0 == v.headsign }) { counts[i].1 += 1 } else { counts.append((
                    v.headsign,
                    1
                )) }
            }
            g.headsigns = counts.stableSorted { $0.1 > $1.1 }.prefix(2).map(\.0)
            return g
        }.stableSorted { $0.nearestKm < $1.nearestKm }
    }

    /// The rows for a text: the lines of that name on the way around `from`, looked for further out when none is near. `ask`
    /// gives the vehicles in a box; nil when they cannot be had.
    static func find(_ q: Query, from: LatLon, ask: (GeoBox) async -> [Kante_V1_Vehicle]?) async -> [Group] {
        for i in boxes.indices {
            let box = box(around: from, i)
            guard let vehicles = await ask(box) else { return [] }
            let found = groups(q, vehicles, from: from)
            if !found.isEmpty { return found.prefix(maxRows).map { var g = $0; g.box = box; return g } }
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
