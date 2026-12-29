import Foundation

/// What Explore can suggest and list without asking anybody: Resources/Data/Explore, worked out by apps/ios/scripts/build-explore-data.mjs
/// from the ski and bike areas, swisstopo's signed routes and the places the web app has.
nonisolated struct ExploreData: Sendable {
    /// A ski or bike area.
    struct Area: Identifiable, Hashable, Sendable {
        /// As in `ski/areas.json`.
        var id: String
        /// "First – Grindelwald"
        var name: String
        var lifts: Int
        /// Of runs or trails.
        var km: Int
        /// The lift to go to; nil: no stop is near one.
        var door: SportPoint?
        /// All of its name ("4 Vallées – Verbier/La Tzoumaz/Nendaz/…"), and the towns with a stop in it or what else it is looked for by, `Folding.plain`.
        var fullName = "", towns: [String] = []

        /// Whether it has the text in its name, or is in a town whose name starts with it (Davos: Parsenn, Jakobshorn …), `findAreas` of
        /// apps/web/src/extensions/ski/day.ts.
        /// - Parameter text: `Folding.plain`
        func isFound(by text: String) -> Bool {
            !text
                .isEmpty && (fullName.contains(text) || (text.count >= 3 && towns.contains { $0.hasPrefix(text) }))
        }
    }

    /// A signed route, or a stage of one.
    struct Hike: Identifiable, Hashable, Sendable {
        /// swisstopo's ("38.01").
        var id: String
        /// "ViaBerna"
        var name: String
        var from: String
        var to: String
        var km: Int
        var up: Int
        /// The walking time on the signposts.
        var minutes: Int
        /// The highest point (m).
        var top: Int
        /// 0 easy, 1 a mountain path, 2 difficult; of a barrier-free way: for a wheelchair.
        var level: Int
        var isBarrierFree: Bool
        /// A stop of public transport near its start and near its end.
        var hasStops: Bool
        var start: SportPoint
        /// The route has no other stage.
        var isWhole = false

        var isRound: Bool { from == to }
        /// Where it goes says more than the name of the long route it is a part of: "Magglingen – Biel/Bienne", and a round's name.
        var title: String { isRound ? name : Self.title(from, to) }
        /// What one looks forward to, on a photo: the route's own name where this is all of it ("Eiger Trail"), else the two towns without the
        /// names of their stops, "Bern – Münsingen".
        var invitation: String { isRound || isWhole ? name : Self.towns(from, to) }

        static func towns(_ from: String, _ to: String) -> String {
            let towns = [from, to]
                .map { String($0.prefix { $0 != "," && $0 != "(" }).trimmingCharacters(in: .whitespaces).replacing(
                    #/ [A-Z]{2}$/#,
                    with: ""
                ) }
            return towns[0] == towns[1] || towns.contains("") ? title(from, to) : towns.joined(separator: " – ")
        }

        /// The hike's page (`OutdoorRoute.hike`).
        var pageID: String { "s:" + id }

        /// The town once where both ends are in it, and without its canton: "Zermatt, Blauherd – Sunnegga", "Furi – Zermatt".
        static func title(_ from: String, _ to: String) -> String {
            let ends = [from, to].map { $0.replacing(#/ \([A-Z]{1,2}\)$/#, with: "") }
            let parts = ends.map { e in
                e.wholeMatch(of: #/(.+?)(?:, (.+)| \((.+)\))/#).map { (
                    town: String($0.1),
                    spot: ($0.2 ?? $0.3).map(String.init)
                ) } ?? (town: e, spot: nil)
            }
            guard parts[0].town == parts[1].town else { return ends.joined(separator: " – ") }
            return switch (parts[0].spot, parts[1].spot) {
            case (let a?, let b?): "\(parts[0].town), \(a) – \(b)"
            case (let a, let b): "\(a ?? ends[0]) – \(b ?? ends[1])"
            }
        }
    }

    /// A museum, a castle, a zoo … with its opening hours, or a sight in the open.
    struct Trip: Identifiable, Hashable, Sendable {
        /// OpenStreetMap's ("node/372").
        var id: String
        var kind: String
        var name: String
        var town: String
        /// As OpenStreetMap has them ("Tu-Su 10:00-17:00").
        var hours: String
        var website: String
        /// "yes", "limited", "no" or nothing.
        var wheelchair: String
        var at: SportPoint
        /// A historic town, a viewpoint, a park, a bridge or a fountain: it has no door, and no hours.
        var isOutside = false
        /// It has hours, or nobody shuts it, and lies in the open: nobody goes there in the dark.
        var isOpenAir = false
        /// How high up one walks to it (m); 0: a stop is right there, or it is none of the mountains'.
        var top = 0
    }

    var ski: [Area] = []
    var mtb: [Area] = []
    var hikes: [Hike] = []
    var trips: [Trip] = []

    func areas(_ sport: Sport) -> [Area] {
        sport == .ski ? ski : mtb
    }

    // MARK: Reading

    /// The files of the app, read once beside the main thread.
    static let bundled = Task.detached(priority: .userInitiated) {
        ExploreData { name in
            Bundle.main.url(forResource: name, withExtension: "json", subdirectory: nil)
                .flatMap { try? Data(contentsOf: $0) }
        }
    }

    init() {}

    init(file: (_ name: String) -> Data?) {
        func rows(_ name: String) -> [Row] {
            file("explore-\(name)").flatMap { try? JSONDecoder().decode(
                [Row].self,
                from: $0
            ) } ?? []
        }
        ski = rows("ski").compactMap(Area.init)
        mtb = rows("mtb").compactMap(Area.init)
        hikes = rows("hikes").compactMap(Hike.init)
        let stages = Dictionary(hikes.map { ($0.name, 1) }, uniquingKeysWith: +)
        for i in hikes.indices { hikes[i].isWhole = stages[hikes[i].name] == 1 }
        trips = rows("trips").compactMap { Trip($0) } + rows("sights").compactMap(Trip.init(outside:))
    }

    /// A row of a file: texts and numbers in the order the script writes them.
    fileprivate struct Row: Decodable {
        enum Cell: Decodable {
            case text(String), number(Double)
            init(from decoder: any Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let n = try? c.decode(Double.self) { self = .number(n) }
                else { self = .text(try c.decode(String.self)) }
            }
        }
        var cells: [Cell]
        init(from decoder: any Decoder) throws {
            cells = try decoder.singleValueContainer().decode([Cell].self)
        }

        func text(_ i: Int) -> String? {
            if cells.indices.contains(i), case .text(let s) = cells[i] { s } else { nil }
        }
        func number(_ i: Int) -> Double? {
            if cells.indices.contains(i),
               case .number(let n) = cells[i] { n } else { nil }
        }
        func int(_ i: Int) -> Int? {
            number(i).map { Int($0) }
        }
        /// Latitude and longitude.
        func point(_ i: Int) -> SportPoint? {
            number(i).flatMap { lat in number(i + 1).map { SportPoint($0, lat) } }
        }
    }
}

nonisolated private extension ExploreData.Area {
    init?(_ r: ExploreData.Row) {
        guard let id = r.text(0), let name = r.text(1), let lifts = r.int(2), let km = r.int(3) else { return nil }
        self.init(
            id: id,
            name: SportAreaInfo.short(name),
            lifts: lifts,
            km: km,
            door: r.point(5),
            fullName: Folding.plain(name),
            towns: r.text(4)?.split(separator: " ").map(String.init) ?? []
        )
    }
}

nonisolated private extension ExploreData.Hike {
    init?(_ r: ExploreData.Row) {
        guard let id = r.text(0), let name = r.text(1), let from = r.text(2), let to = r.text(3), let km = r.int(4),
              let up = r.int(5), let minutes = r.int(6),
              let top = r.int(7), let level = r.int(8), let free = r.int(9), let stops = r.int(10),
              let start = r.point(11) else { return nil }
        self.init(
            id: id,
            name: name,
            from: from,
            to: to,
            km: km,
            up: up,
            minutes: minutes,
            top: top,
            level: level,
            isBarrierFree: free == 1,
            hasStops: stops == 1,
            start: start
        )
    }
}

nonisolated private extension ExploreData.Trip {
    init?(_ r: ExploreData.Row) {
        guard let id = r.text(0), let kind = r.text(1), let name = r.text(2), let town = r.text(3),
              let hours = r.text(4), let website = r.text(5), let chair = r.text(6),
              let at = r.point(7) else { return nil }
        self.init(
            id: id,
            kind: kind,
            name: name,
            town: town,
            hours: hours,
            website: website,
            wheelchair: chair,
            at: at,
            isOpenAir: r.int(9) == 1
        )
    }

    init?(outside r: ExploreData.Row) {
        guard let id = r.text(0), let kind = r.text(1), let name = r.text(2), let town = r.text(3), let at = r.point(4),
              let top = r.int(6) else { return nil }
        self.init(
            id: id,
            kind: kind,
            name: name,
            town: town,
            hours: "",
            website: "",
            wheelchair: "",
            at: at,
            isOutside: true,
            top: top
        )
    }
}
