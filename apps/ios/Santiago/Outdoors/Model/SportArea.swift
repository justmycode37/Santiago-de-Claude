import Foundation

/// The two add-ons over an area's network of ways and lifts. Raw values are the web app's add-on ids, and the folders of
/// their data on the site.
nonisolated enum Sport: String, CaseIterable, Sendable, Identifiable {
    case ski, mtb
    var id: String { rawValue }
}

/// An entry of `ski/areas.json` or `mtb/areas.json`.
nonisolated struct SportAreaInfo: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var box: SportBox

    /// "4 Vallées – Verbier/La Tzoumaz/…" → "4 Vallées – Verbier".
    var shortName: String { Self.short(name) }
    static func short(_ name: String) -> String {
        String(name.prefix { $0 != "/" }).trimmingCharacters(in: .whitespaces)
            .replacing(" - ", with: " – ") // (OpenStreetMap writes "Zermatt - Breuil-Cervinia")
    }
}

/// A lift, drawn from its valley station to its top.
nonisolated struct SportLift: Hashable, Sendable {
    var name: String?
    /// OpenStreetMap's `aerialway`: chair_lift, gondola, cable_car, t-bar …
    var kind: String
    var path: [SportPoint]
    /// The ride's time as mapped (s).
    var seconds: Double?
    /// A piece that goes on from another piece of the same lift: no wait of its own.
    var goesOn = false
    /// Bikes: taken to carry them, not confirmed by OpenStreetMap.
    var unconfirmed = false

    var bottom: SportPoint { path[0] }
    var top: SportPoint { path[path.count - 1] }
    /// Lifts that are also ridden down.
    static let ridesDown: Set<String> = ["gondola", "cable_car", "mixed_lift", "funicular"]
    var ridesDown: Bool { Self.ridesDown.contains(kind) }
    /// Its name on the map says that it does not run any more: "Téléski du Lac (hors service)".
    var isOutOfService: Bool { name.map { n in Self.gone.contains(where: n.lowercased().contains) } == true }
    private static let gone = [
        "hors service",
        "hors-service",
        "ausser betrieb",
        "außer betrieb",
        "stillgelegt",
        "ehemalig",
        "fuori servizio",
        "dismesso",
        "dismessa"
    ]

    /// Metres a second by the kind of lift.
    private static let speed: [String: Double] = [
        "chair_lift": 4, "gondola": 5.5, "cable_car": 8, "mixed_lift": 5, "funicular": 6,
        "drag_lift": 2.8, "t-bar": 2.8, "j-bar": 2.8, "platter": 2.8, "rope_tow": 2, "magic_carpet": 0.6,
    ]

    /// A longer ride is a mistake in the map (s).
    private static let longestS = 7200.0

    /// The ride's time: as mapped, else its length at the kind's usual speed.
    func rideSeconds(length: Double? = nil) -> Double {
        if let seconds, seconds > 0, seconds <= Self.longestS { return seconds }
        return (length ?? SportGeo.lengthM(path)) / (Self.speed[kind] ?? 4)
    }
}

/// A run (drawn downhill) or a trail.
nonisolated struct SportWay: Hashable, Sendable {
    var name: String?
    /// Its number, or a route's.
    var ref: String?
    /// `SkiGrade` or S0…S5; nil: not rated.
    var grade: Int?
    /// Skied or ridden both ways.
    var twoWay: Bool
    /// Trails: OpenStreetMap's `highway` (path, track, …).
    var kind = ""
    var path: [SportPoint]
    /// Trails: the terrain's height at every point (m).
    var heights: [Double] = []

    var label: String { name ?? ref ?? "" }
}

nonisolated struct SportPlace: Hashable, Sendable {
    var name: String
    /// restaurant, cafe, alpine_hut, bicycle_rental …
    var kind: String
    var point: SportPoint
}

/// One area's file: its lifts, its runs or trails, and its places. A class: the stores, the map and the tracker hand the same
/// one around, and tell a file read anew by its identity.
nonisolated final class SportArea: Identifiable, Sendable {
    let id: String
    let name: String
    let box: SportBox
    let lifts: [SportLift]
    let ways: [SportWay]
    let places: [SportPlace]

    init(id: String, name: String, box: SportBox, lifts: [SportLift], ways: [SportWay], places: [SportPlace] = []) {
        self.id = id
        self.name = name
        self.box = box
        self.lifts = lifts
        self.ways = ways
        self.places = places
    }

    var shortName: String { SportAreaInfo.short(name) }
    var info: SportAreaInfo { SportAreaInfo(id: id, name: name, box: box) }
}

/// The difficulties of runs, easiest first.
nonisolated enum SkiGrade: Int, CaseIterable, Sendable {
    case novice, easy, intermediate, advanced, expert, freeride

    /// OpenStreetMap's word, as the files and the kept history have it.
    var word: String { String(describing: self) }
    init?(word: String) {
        guard let g = Self.allCases.first(where: { $0.word == word }) else { return nil }
        self = g
    }

    /// The share of your speed on an easy run.
    var pace: Double {
        switch self {
        case .novice, .easy: return 1
        case .intermediate: return 0.9
        case .advanced: return 0.75
        case .expert: return 0.65
        case .freeride: return 0.6
        }
    }
}

// MARK: Reading the files

/// Reads the area files of the site. They come from outside: a line without points, a position off the Earth or a kind that
/// is no word is left out, and a file that is not one throws.
nonisolated enum SportParsing {
    struct Bad: Error {}
    /// Larger than any area (the largest is 262 kB).
    static let maxBytes = 8_000_000

    private struct Index: Decodable { var id: String; var n: String; var b: [Double] }
    private struct File: Decodable {
        struct Lift: Decodable {
            var n: String?; var k: String; var c: [[Double]]; var s: Double?; var j: Int?; var u: Int?
        }
        struct Way: Decodable {
            var n: String?, r: String?, d: Grade?, k: String?, w: Int?, o: Int?, c: [[Double]]
        }
        struct Place: Decodable { var n: String; var k: String; var c: [Double] }
        /// "easy" (runs) or 0…5 (trails).
        enum Grade: Decodable {
            case word(String), number(Int)
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let n = try? c.decode(Int.self) { self = .number(n) }
                else { self = .word(try c.decode(String.self)) }
            }
        }
        var n: String
        var b: [Double]
        var lifts: [Lift]
        var pistes: [Way]?
        var trails: [Way]?
        var places: [Place]
    }

    /// An area's id is a file name on the site: small letters, digits and hyphens.
    static func isID(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 200 && s.utf8
            .allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 }
    }

    static func areas(_ data: Data) throws -> [SportAreaInfo] {
        guard data.count <= maxBytes else { throw Bad() }
        return try JSONDecoder().decode([Index].self, from: data).compactMap { a in
            guard isID(a.id), let box = box(a.b) else { return nil }
            return SportAreaInfo(id: a.id, name: a.n, box: box)
        }
    }

    static func area(_ data: Data, id: String, sport: Sport) throws -> SportArea {
        guard data.count <= maxBytes else { throw Bad() }
        let f = try JSONDecoder().decode(File.self, from: data)
        guard let box = box(f.b) else { throw Bad() }
        let lifts = f.lifts.compactMap { l -> SportLift? in
            guard let path = path(l.c) else { return nil }
            return SportLift(
                name: l.n.nonEmpty,
                kind: l.k,
                path: path,
                seconds: l.s,
                goesOn: l.j == 1,
                unconfirmed: l.u == 1
            )
        }
        let ways = ((sport == .ski ? f.pistes : f.trails) ?? []).compactMap { w -> SportWay? in
            guard let path = path(w.c) else { return nil }
            var way = SportWay(
                name: w.n.nonEmpty,
                ref: w.r.nonEmpty,
                grade: grade(w.d, sport),
                twoWay: sport == .ski ? w.w == 1 : w.o != 1,
                kind: w.k ?? "",
                path: path
            )
            if sport == .mtb {
                way.heights = w.c.map { $0.count > 2 && SportGeo.heights.contains($0[2]) ? $0[2] : .nan }
                if way.heights.contains(where: \.isNaN) { return nil }
            }
            return way
        }
        let places = f.places.compactMap { p in point(p.c).map { SportPlace(name: p.n, kind: p.k, point: $0) } }
        return SportArea(id: id, name: f.n, box: box, lifts: lifts, ways: ways, places: places)
    }

    private static func grade(_ g: File.Grade?, _ sport: Sport) -> Int? {
        switch (g, sport) {
        // (a word not known here is no reason to call a run red: it counts as the hardest)
        case (.word(let w), .ski): return w.isEmpty ? nil : (SkiGrade(word: w) ?? .freeride).rawValue
        case (.number(let n), .mtb): return (0 ... 5).contains(n) ? n : nil
        default: return nil
        }
    }

    private static func box(_ b: [Double]) -> SportBox? {
        guard b.count == 4, SportPoint(b[0], b[1]).isValid, SportPoint(b[2], b[3]).isValid, b[0] <= b[2],
              b[1] <= b[3] else { return nil }
        return SportBox(b[0], b[1], b[2], b[3])
    }

    private static func point(_ c: [Double]) -> SportPoint? {
        guard c.count >= 2 else { return nil }
        let p = SportPoint(c[0], c[1])
        return p.isValid ? p : nil
    }

    private static func path(_ c: [[Double]]) -> [SportPoint]? {
        let pts = c.compactMap(point)
        return pts.count == c.count && pts.count > 1 ? pts : nil
    }
}

nonisolated private extension Optional where Wrapped == String {
    var nonEmpty: String? { flatMap { $0.isEmpty ? nil : $0 } }
}
