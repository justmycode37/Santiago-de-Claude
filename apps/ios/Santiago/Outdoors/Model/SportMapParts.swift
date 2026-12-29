import CoreLocation
import Foundation

/// A colour of the add-ons' maps, on a light ground and on a dark one (the dark map, satellite pictures).
nonisolated struct SportInk: Hashable, Sendable {
    var light: UInt32
    var dark: UInt32
    init(_ light: UInt32, dark: UInt32? = nil) {
        self.light = light; self.dark = dark ?? light
    }

    /// Lifts: grey, as black is a run.
    static let lift = SportInk(0x767676, dark: 0x8E8E8E)
    /// The names of runs and lifts.
    static let name = SportInk(0x2C2C2E, dark: 0xD1D1D6)
    /// On foot, as dots: as on the map of a journey (`Palette.walk`).
    static let walk = SportInk(0x444444, dark: 0xE5E5E5)
}

nonisolated extension Sport {
    /// The colour of a run or trail: the signs' own.
    func ink(_ grade: Int?) -> SportInk {
        guard self == .ski else {
            switch grade {
            case 0: return SportInk(0x1F8A3A)
            case 1: return SportInk(0x2A6FDB)
            case 2: return SportInk(0xD8312B)
            case 3, 5: return SportInk(0x111111, dark: 0xEEEEEE)
            case 4: return SportInk(0x6B21A8, dark: 0xC99BF5)
            default: return SportInk(0x9A9AA0, dark: 0x7A7A80)
            }
        }
        switch grade.flatMap(SkiGrade.init(rawValue:)) {
        case .novice, .easy: return SportInk(0x2A6FDB)
        case .intermediate: return SportInk(0xD8312B)
        case .advanced, .expert: return SportInk(0x111111, dark: 0xEEEEEE)
        case .freeride: return SportInk(0xE8A200)
        case nil: return SportInk(0x7A7A80, dark: 0x9A9A9F)
        }
    }

    /// The hardest trails are dashed: colour alone does not tell them from S3 and S1.
    func isDashed(_ grade: Int?) -> Bool {
        self == .mtb && (grade ?? 0) >= 4
    }

    /// SF Symbol of a place of the area.
    func placeSymbol(_ kind: String) -> String {
        switch kind {
        case "restaurant": return "fork.knife"
        case "cafe": return "cup.and.saucer.fill"
        case "bar", "pub": return "wineglass.fill"
        case "alpine_hut": return "house.lodge.fill"
        case "bicycle", "bicycle_rental": return "bicycle"
        case "bicycle_repair_station": return "wrench.adjustable.fill"
        default: return "takeoutbag.and.cup.and.straw.fill"
        }
    }

    /// Whose sign is there where two would lie on each other, smaller first: what there is one of before what there are many of.
    func placeRank(_ kind: String) -> Double {
        let all = ["bicycle", "bicycle_rental", "bicycle_repair_station", "alpine_hut", "restaurant", "cafe"]
        return Double(all.firstIndex(of: kind) ?? all.count)
    }
}

/// How strongly the map draws an add-on's areas: what lies over them is what counts, and the colours stay the signs' own.
nonisolated enum SportMapLook: Sendable {
    case full
    /// Connections, or the trip that is followed, are on the map.
    case underJourney
    /// A way of the add-on itself is.
    case underWay

    /// `isOpen`: the card of one of its areas, lifts or places is open.
    init(hasWay: Bool, hasJourney: Bool, isOpen: Bool) {
        self = hasWay ? .underWay : hasJourney && !isOpen ? .underJourney : .full
    }

    /// Runs, trails and lifts.
    var lines: Double { self == .full ? 1 : self == .underJourney ? 0.35 : 0.25 }
    /// (the way's own ends have signs)
    var areaSigns: Double { self == .full ? 1 : self == .underJourney ? 0.45 : 0 }
    var placeSigns: Double { self == .full ? 1 : 0.45 }
    /// Of the runs, lifts and areas.
    var hasNames: Bool { self == .full }
}

nonisolated extension SportWay {
    /// Part of a bike area for getting about only: a street, a farm track, a footway through the village. A trail is a path, or has
    /// a grade or a name that says so ("Flowtrail Weissenstein", a cycleway); runs have no kind.
    var isRoad: Bool {
        guard grade == nil, !["", "path", "bridleway"].contains(kind) else { return false }
        return !["trail", "flow", "downhill", "pumptrack", "bikepark"]
            .contains { label.localizedCaseInsensitiveContains($0) }
    }
}

/// What the map draws of an area: its runs or trails gathered by difficulty, a few shapes instead of hundreds, and where the names
/// of them and of the lifts stand.
nonisolated struct SportMapParts: Sendable {
    struct Lines: Sendable {
        var grade: Int?
        var lines: [[CLLocationCoordinate2D]]
        /// Tells the lines of one area from those of the next.
        var keys: [Int]
    }
    struct Name: Hashable, Sendable {
        var text: String
        var at: SportPoint
        /// How long its line is (m): the longer one's name goes first.
        var metres: Double
    }

    /// Unrated first, then the easiest: the harder one lies on top.
    var ways: [Lines]
    /// Its roads (`SportWay.isRoad`), without names: only while the area is open.
    var roads: [[CLLocationCoordinate2D]]
    var names: [Name]

    /// A line's name is not written again nearer than this to the same one (m): long runs come in pieces.
    static let nameGap = 700.0

    init(_ area: SportArea) {
        let trails = area.ways.filter { !$0.isRoad }
        roads = area.ways.filter(\.isRoad).map { $0.path.map(\.coordinate) }
        let graded: [Int: [SportWay]] = Dictionary(grouping: trails) { $0.grade ?? -1 }
        ways = graded.keys.sorted().map { (g: Int) -> Lines in
            let w = graded[g] ?? []
            return Lines(
                grade: g < 0 ? nil : g,
                lines: w.map { $0.path.map(\.coordinate) },
                keys: w.map { $0.path.hashValue }
            )
        }
        let named: [(String, [SportPoint])] = trails.map { ($0.label, $0.path) } + area.lifts.map { (
            $0.name ?? "",
            $0.path
        ) }
        let all = named.filter { !$0.0.isEmpty && $0.1.count > 1 }
            .map { Name(text: $0.0, at: SportGeo.middle($0.1), metres: SportGeo.lengthM($0.1)) }
            .sorted { ($1.metres, $0.text) < ($0.metres, $1.text) }
        var written: [String: [SportPoint]] = [:]
        names = Self.once(all, &written)
    }

    /// Of areas side by side: what several of them have (the trails between Grindelwald and Wengen) is left to the first one, else its
    /// line would be twice as strong there, and its name written twice.
    static func apart(_ areas: [SportMapParts]) -> [SportMapParts] {
        var drawn: Set<Int> = [], written: [String: [SportPoint]] = [:]
        return areas.map { area in
            var out = area
            for (n, w) in area.ways.enumerated() {
                let own = w.keys.indices.filter { !drawn.contains(w.keys[$0]) }
                // (most areas share nothing: their lines stay the same ones, and the map need not compare them)
                if own.count < w.keys.count { out.ways[n] = Lines(
                    grade: w.grade,
                    lines: own.map { w.lines[$0] },
                    keys: own.map { w.keys[$0] }
                ) }
            }
            // (after all of the area's: within one nothing is left out)
            for w in out.ways { drawn.formUnion(w.keys) }
            out.ways.removeAll { $0.lines.isEmpty }
            out.names = once(area.names, &written)
            return out
        }
    }

    /// The names without those too near to the same one.
    private static func once(_ names: [Name], _ written: inout [String: [SportPoint]]) -> [Name] {
        var out: [Name] = []
        for n in names where written[n.text]?.contains(where: { SportGeo.distM($0, n.at) < nameGap }) != true {
            written[n.text, default: []].append(n.at)
            out.append(n)
        }
        return out
    }
}

nonisolated extension SportGeo {
    /// The point half way along a line.
    static func middle(_ c: [SportPoint]) -> SportPoint {
        guard c.count > 1 else { return c[0] }
        var left = lengthM(c) / 2
        for i in 1 ..< c.count {
            let d = distM(c[i - 1], c[i])
            if d >= left, d > 0 { return point(c, i, left / d) }
            left -= d
        }
        return c[c.count - 1]
    }
}

nonisolated extension SportBox {
    init(_ b: GeoBox) {
        self.init(b.west, b.south, b.east, b.north)
    }
    var center: SportPoint { SportPoint((west + east) / 2, (south + north) / 2) }
    var geoBox: GeoBox { GeoBox(west: west, south: south, east: east, north: north) }
}

nonisolated extension SportAreas {
    /// The areas that get a sign on a map this far out: the larger first, none nearer than `gap` points to one before. For all of the
    /// country at once, so that none comes or goes while the map is only moved.
    static func signs(_ areas: [SportAreaInfo], zoom: Double, gap: Double = 58) -> [SportAreaInfo] {
        let points = MapZoom.tile * pow(2, zoom)
        var taken: [(x: Double, y: Double)] = []
        return areas.sorted { ($1.box.size, $0.id) < ($0.box.size, $1.id) }.filter { a in
            let c = a.box.center, x = c.lon / 360 * points, y = MapFit.mercatorY(c.lat) * points
            guard !taken.contains(where: { hypot($0.x - x, $0.y - y) < gap }) else { return false }
            taken.append((x, y))
            return true
        }
    }
}

/// An area in figures, for its card: its runs or trails, as the map draws them. The roads of a bike area are none.
nonisolated struct SportAreaFigures: Hashable, Sendable {
    struct Row: Hashable, Sendable, Identifiable {
        /// "Red run", "S2 trail", "Other runs".
        var name: String
        var grade: Int?
        var km: Double
        var id: String { name }
    }
    /// The easiest first, unrated last. Runs of one name are one row, as on the signs: both black ones.
    var rows: [Row]
    var km: Double

    init(_ area: SportArea, _ sport: Sport) {
        var rows: [Row] = []
        for w in area.ways.filter({ !$0.isRoad }).sorted(by: { ($0.grade ?? .max) < ($1.grade ?? .max) }) {
            let name = sport.wayName(w.grade), km = SportGeo.lengthM(w.path) / 1000
            if let i = rows.firstIndex(where: { $0.name == name }) {
                rows[i].km += km
            } else {
                rows.append(Row(name: name, grade: w.grade, km: km))
            }
        }
        // (beside the others, not on its own)
        if rows.count > 1,
           rows[rows.count - 1]
               .grade ==
               nil
        {
            rows[rows.count - 1]
                .name = sport == .ski ? String(localized: "Other runs") : String(localized: "Other trails")
        }
        self.rows = rows
        km = rows.reduce(0) { $0 + $1.km }
    }
}

nonisolated extension SportText {
    /// "Under 1 km", "12 km".
    static func kilometres(_ km: Double) -> String {
        km < 1 ? String(localized: "Under 1 km") :
            "\(Int(km.rounded())) km"
    }
}

/// The lifts of an area as its card lists them: by name, a lift in pieces once.
nonisolated struct SportLiftRow: Hashable, Sendable, Identifiable {
    /// Its place in the area's `lifts`.
    var index: Int
    var name: String
    /// "Gondola"; nil where that is its name already.
    var kind: String?
    var id: Int { index }

    static func rows(_ area: SportArea, _ sport: Sport) -> [SportLiftRow] {
        area.lifts.enumerated().compactMap { i, l in
            l.goesOn && l.name != nil && area.lifts[..<i].contains { $0.name == l.name } ? nil
                : SportLiftRow(
                    index: i,
                    name: l.name ?? sport.liftName(l.kind),
                    kind: l.name == nil ? nil : sport.liftName(l.kind)
                )
        }
        // (those without a name last)
        .sorted { a, b in
            (a.kind == nil) != (b.kind == nil) ? a.kind != nil : a.name
                .localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}
